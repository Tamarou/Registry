#!/usr/bin/env perl
# ABOUTME: The update Registry sends to re-price and re-point an instalment schedule is one the real Stripe API accepts.
# ABOUTME: Runs each schedule on a test clock and reads back the invoices Stripe raises; requires STRIPE_SECRET_KEY (sk_test_).

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(signatures);
use Test::More;
use Test::Registry::StripeConnect;
use Registry::Service::Stripe;
use Registry::DAO::Payment;
use Registry::PriceOps::Instalments ();
use Test::Registry::DB;
use Test::Registry::Async qw( settle );
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Registry::DAO::Tenant;
use Registry::DAO::User;

plan skip_all => 'STRIPE_SECRET_KEY (sk_test_) not set'
    unless Test::Registry::StripeConnect::available();

my $platform = Registry::Service::Stripe->from_env;

# Set once the tenant account exists; cleanup acts on that account.
my $stripe;
my @clocks;
END {
    local $?;
    my $s = $stripe or return;

    # Deleting a test clock deletes its customers and their schedules.
    for my $id (@clocks) {
        eval { $s->_await( $s->_request_async( 'DELETE', "test_helpers/test_clocks/$id" ) ); 1 }
            or warn "# could not delete $id: $@";
    }
    # The product is left behind on purpose: Stripe refuses to delete a product that has prices.
}

my $acct = Test::Registry::StripeConnect::ready_account();
like $acct, qr/^acct_/, "a charges_enabled connected account ($acct)";
$stripe = $platform->for_account($acct);

my $product = $stripe->_await( $stripe->create_product_async( {
    name => 'Summer Camp', 'metadata[purpose]' => 'registry-test-suite' } ) );
like $product->{id}, qr/^prod_/, 'a product for the session being sold';

sub api ( $method, $path, $params = {} ) { $stripe->_await( $stripe->_request_async( $method, $path, $params ) ) }
sub noon ($ymd) { Registry::DAO::Payment::_epoch_for_date($ymd) }
sub ymd ($epoch) { my @t = gmtime $epoch; sprintf '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3] }

sub clocked_customer ($at) {
    my $clock = api( POST => 'test_helpers/test_clocks', { frozen_time => $at, name => 'registry resettle' } );
    push @clocks, $clock->{id};
    my $cus  = $stripe->create_customer( { test_clock => $clock->{id}, 'metadata[purpose]' => 'registry-test-suite' } );
    my $card = api( POST => 'payment_methods', { type => 'card', 'card[token]' => 'tok_visa' } );
    api( POST => "payment_methods/$card->{id}/attach", { customer => $cus->{id} } );
    return ( $clock, $cus->{id}, $card->{id} );
}

sub advance ( $clock, $to ) {
    api( POST => "test_helpers/test_clocks/$clock->{id}/advance", { frozen_time => $to } );
    for ( 1 .. 120 ) {
        return if api( GET => "test_helpers/test_clocks/$clock->{id}" )->{status} eq 'ready';
        sleep 2;
    }
    die "test clock $clock->{id} did not reach " . ymd($to) . "\n";
}

# The schedule Registry makes for a child's $100 in $count monthly parts, checked out at 13:00 UTC on
# $first, on a test clock. Returns the clock, the parts and the schedule as Stripe made it.
my $OLD = '00000000-0000-4000-8000-0000000000e1';
my $NEW = '00000000-0000-4000-8000-0000000000e2';
sub scheduled ( $first, $count, $price = 10000 ) {
    my $parts = Registry::PriceOps::Instalments::parts( $price, { count => $count, cadence => 'monthly' }, $first );
    my ( $clock, $cus, $card ) = clocked_customer( noon($first) + 3600 );
    my $made = $stripe->create_subscription_schedule( Registry::DAO::Payment::instalment_schedule_params( {
        product => $product->{id}, customer => $cus, payment_method => $card,
        revenue_share_pct => 2.5, currency => 'usd', description => 'Summer Camp',
        cadence => 'monthly', entitlement_id => $OLD,
        instalments => [ @{$parts}[ 1 .. $#$parts ] ],
    } ) );
    return ( $clock, $parts, $made );
}

# What Registry sends to settle $amounts against the parts of $parts from index $from on.
sub resettle ( $schedule, $parts, $from, $amounts ) {
    return Registry::DAO::Payment::resettle_params( {
        schedule => $schedule, entitlement_id => $NEW, key => "resettle:$$:" . time,
        cadence => 'monthly', currency => 'usd', description => 'Summer Camp', product => $product->{id},
        rows => [ map { { due_date => $parts->[ $from + $_ ]{due_date}, amount_cents => $amounts->[$_] } } 0 .. $#$amounts ],
    } );
}

# The invoices Stripe raised for the schedule's subscription: [ date, subtotal, proration lines ], oldest first.
sub invoiced ($id) {
    my $sub = $stripe->retrieve_subscription_schedule($id)->{subscription};
    $sub = $sub->{id} if ref $sub;
    my $invoices = $stripe->list_invoices( { subscription => $sub, limit => 100 } )->{data} // [];
    return [ map { [ ymd( $_->{created} ), $_->{subtotal}, scalar grep { $_->{proration} } @{ $_->{lines}{data} // [] } ] }
        sort { $a->{created} <=> $b->{created} } @$invoices ];
}

subtest 'stripe accepts a re-priced schedule that has not started, and bills the new parts' => sub {
    my ( $clock, $parts, $made ) = eval { scheduled( '2027-01-15', 4 ) };
    ok $made, 'a schedule of three parts after the first' or do { diag $@; return };

    # $10 cheaper over three parts: 2167, 2167, 2166 (the remainder on the last).
    my $params = resettle( $stripe->retrieve_subscription_schedule( $made->{id} ), $parts, 1, [ 2167, 2167, 2166 ] );
    is $params->{proration_behavior}, 'none', 'with no proration';
    my $updated = eval { $stripe->_await( $stripe->update_subscription_schedule_async( $made->{id}, $params ) ) };
    ok $updated, 'Stripe accepts the update' or do { diag $@; return };
    is $updated->{metadata}{entitlement_id}, $NEW, 'which names the new entitlement';
    is $updated->{phases}[0]{start_date}, $made->{phases}[0]{start_date}, 'and has not moved when the schedule starts';

    advance( $clock, noon( $_->{due_date} ) + 2 * 3600 ) for @{$parts}[ 1 .. $#$parts ];
    my $charged = invoiced( $made->{id} );
    is_deeply $charged, [ map { [ $parts->[$_]{due_date}, ( 2167, 2167, 2166 )[ $_ - 1 ], 0 ] } 1 .. 3 ],
        'Stripe raised each part at its new price on its stored date, unprorated';
    is_deeply Registry::DAO::Payment::schedule_charge_dates( monthly => $stripe->retrieve_subscription_schedule( $made->{id} ), 3 ),
        [ map { $_->[0] } @$charged ], 'and the dates Registry stores from the schedule are the invoices\' dates';
};

subtest 'stripe accepts a re-priced schedule that is running, from two phases, and bills only what follows at the new price' => sub {
    # $100.01 in five: 2000, 2000, 2000, 2000, 2001, so the schedule has a phase of three and one of one.
    my ( $clock, $parts, $made ) = eval { scheduled( '2027-01-15', 5, 10001 ) };
    ok $made, 'a schedule of four parts after the first' or do { diag $@; return };
    is scalar @{ $made->{phases} }, 2, 'in two phases';

    # Part two is billed; then $10.00 is added to the three parts still to come, unevenly: 2333, 2333, 2335.
    advance( $clock, noon( $parts->[1]{due_date} ) + 2 * 3600 );
    my $running = $stripe->retrieve_subscription_schedule( $made->{id} );
    is $running->{status}, 'active', 'the schedule is running';
    my $params = resettle( $running, $parts, 2, [ 2333, 2333, 2335 ] );
    my $updated = eval { $stripe->_await( $stripe->update_subscription_schedule_async( $made->{id}, $params ) ) };
    ok $updated, 'Stripe accepts the update' or do { diag $@; return };
    is $updated->{metadata}{entitlement_id}, $NEW, 'which names the new entitlement';
    is $updated->{current_phase}{start_date}, $running->{current_phase}{start_date}, 'and leaves the running phase\'s start where it was';

    advance( $clock, noon( $_->{due_date} ) + 2 * 3600 ) for @{$parts}[ 2 .. $#$parts ];
    my $charged = invoiced( $made->{id} );
    is_deeply $charged, [ [ $parts->[1]{due_date}, 2000, 0 ], map { [ $parts->[ $_ + 2 ]{due_date}, ( 2333, 2333, 2335 )[$_], 0 ] } 0 .. 2 ],
        'Stripe billed the part already due at its old price and the rest at the new, on their stored dates, unprorated';
    is_deeply Registry::DAO::Payment::schedule_charge_dates( monthly => $stripe->retrieve_subscription_schedule( $made->{id} ), 4 ),
        [ map { $_->[0] } @$charged ], 'and the dates Registry stores from the schedule are the invoices\' dates';
    # A schedule ends with its last phase, one period after the last part is billed (seen in CI, PR #518).
    my $last_end = ( sort { $b <=> $a } map { $_->{end_date} } @{ $stripe->retrieve_subscription_schedule( $made->{id} )->{phases} } )[0];
    advance( $clock, $last_end + 2 * 3600 );
    is $stripe->retrieve_subscription_schedule( $made->{id} )->{status}, 'completed', 'the schedule ended when its last phase did';
    is scalar @{ invoiced( $made->{id} ) }, scalar @$charged, 'and billed nothing more';
};

subtest 'stripe accepts a schedule re-pointed with no change of price' => sub {
    my ( undef, $parts, $made ) = eval { scheduled( '2027-01-15', 3 ) };
    ok $made, 'a schedule' or do { diag $@; return };
    my $params = resettle( $made, $parts, 1, [] );
    is_deeply [ sort grep { !/\A_/ } keys %$params ], [ qw( metadata[entitlement_id] proration_behavior ) ], 'asking only for its metadata';
    my $updated = eval { $stripe->_await( $stripe->update_subscription_schedule_async( $made->{id}, $params ) ) };
    ok $updated, 'Stripe accepts it' or do { diag $@; return };
    is $updated->{metadata}{entitlement_id}, $NEW, 'and names the new entitlement';
    is scalar @{ $updated->{phases} }, scalar @{ $made->{phases} }, 'with its phases as they were';
};

# A final instalment's retry can succeed after its schedule ended (end_behavior cancel). The Connect
# webhook finds the schedule through the invoice's subscription, so what a subscription of a completed
# schedule still names decides whether that paid invoice can be placed; where it names none the webhook
# warns (instalment-invoice-webhooks.t). Unverified until CI.
subtest 'a subscription whose schedule has completed: does it still name the schedule' => sub {
    my ( $clock, $parts, $made ) = eval { scheduled( '2027-01-15', 3 ) };
    ok $made, 'a schedule of two parts after the first' or do { diag $@; return };
    advance( $clock, noon( $_->{due_date} ) + 2 * 3600 ) for @{$parts}[ 1 .. $#$parts ];
    my $last_end = ( sort { $b <=> $a } map { $_->{end_date} } @{ $stripe->retrieve_subscription_schedule( $made->{id} )->{phases} } )[0];
    advance( $clock, $last_end + 2 * 3600 );
    my $ended = $stripe->retrieve_subscription_schedule( $made->{id} );
    is $ended->{status}, 'completed', 'the schedule has completed';

    # $made is the create response, whose subscription is null while the start is in the future; the
    # ended schedule is read again.
    my $sub_id = $ended->{subscription} // $ended->{released_subscription};
    $sub_id = $sub_id->{id} if ref $sub_id;
    ok defined $sub_id, 'the completed schedule still names its subscription' or return;
    my $sub = $stripe->_await( $stripe->retrieve_subscription_async( $sub_id, { 'expand[]' => 'schedule' } ) );
    # end_behavior cancel ends the subscription; as Stripe still names the schedule on a subscription a studio
    # cancels directly (seen live, Webhooks.pm), the answer asserted for 2024-12-18.acacia is that the
    # completed schedule is still named. If CI shows otherwise, the webhook's "names no schedule" warning is
    # what records such a final retry, and this assertion is to be changed to what CI saw.
    is $sub->{status}, 'canceled', 'the subscription ended with its schedule';
    is( ( ref $sub->{schedule} ? $sub->{schedule}{id} : $sub->{schedule} ), $made->{id},
        'and still names the completed schedule, so a late paid invoice finds it' );
};

# Registry's own settlement, from its rows to Stripe and back: the rows of a schedule on the tenant's account.
subtest 'resettle_instalments re-prices a running schedule from the rows, and the invoices carry the fee' => sub {
    my $t_db   = Test::Registry::DB->new;
    my $dao    = $t_db->db;
    my $db     = $dao->db;
    my $slug   = "rsl_$$";
    my $admin  = Registry::DAO::User->create( $db, { username => "rsl_admin_$$", email => "rsl_$$\@test.example", name => 'Rsl', user_type => 'admin' } );
    Registry::DAO::Tenant->provision( $db, { name => "Rsl $$", slug => $slug, users => [$admin],
        stripe_connect_account_id => $acct, stripe_charges_enabled => 1, stripe_details_submitted => 1 } );
    give_tenant_terms( $db, $slug, { rate => '0.025' } );
    my $studio = $dao->connect_schema($slug)->db;

    my $c = instalment_checkout( $studio, slug => $slug, count => 5, price_cents => 10001, first_date => '2027-01-15' );
    my $parts = Registry::PriceOps::Instalments::parts( 10001, $c->{plan}, '2027-01-15' );
    my ( $clock, $cus, $card ) = clocked_customer( noon('2027-01-15') + 3600 );
    my $made = $stripe->create_subscription_schedule( Registry::DAO::Payment::instalment_schedule_params( {
        product => $product->{id}, customer => $cus, payment_method => $card, revenue_share_pct => 2.5, currency => 'usd',
        description => 'Summer Camp', cadence => 'monthly', entitlement_id => $OLD, instalments => [ @{$parts}[ 1 .. $#$parts ] ],
    } ) );
    my @ids = map { $studio->insert( 'payments', {
        user_id => $c->{parent}, amount_cents => $parts->[$_]{amount_cents}, currency => 'USD', status => 'pending',
        instalment_seq => $_ + 1, instalment_count => 5, due_date => $parts->[$_]{due_date}, stripe_schedule_id => $made->{id},
        entitlement_id => $c->{entitlement}->id,
        metadata => { -json => { instalment_of => $c->{payment}->id, stripe_account_id => $acct, tenant_slug => $slug, description => 'Summer Camp' } },
    }, { returning => 'id' } )->hash->{id} } 1 .. 4;

    # Part two is billed and paid as Stripe's invoice says it is; then the place is $10.00 dearer.
    advance( $clock, noon( $parts->[1]{due_date} ) + 2 * 3600 );
    Registry::DAO::Payment->complete_instalment( $studio, $ids[0], 'pi_live_part_two', 'in_live_part_two' );
    my $settled = eval { settle( Registry::DAO::Payment->resettle_instalments( $studio, $c->{entitlement}, 1000, key => "resettle:$$:" . time ) ) };
    ok $settled, 'Registry settles it against Stripe' or do { diag $@; return };
    is_deeply $studio->query( q{SELECT amount_cents FROM payments WHERE stripe_schedule_id = ? ORDER BY instalment_seq}, $made->{id} )->arrays->flatten->to_array,
        [ 2000, 2333, 2333, 2335 ], 'the rows still to come carry $10.00 between them, the remainder on the last';
    is $stripe->retrieve_subscription_schedule( $made->{id} )->{metadata}{entitlement_id}, $c->{entitlement}->id, 'and Stripe\'s schedule names the entitlement';

    advance( $clock, noon( $_->{due_date} ) + 2 * 3600 ) for @{$parts}[ 2 .. $#$parts ];
    my $sub = $stripe->retrieve_subscription_schedule( $made->{id} )->{subscription};
    $sub = $sub->{id} if ref $sub;
    my @invoices = sort { $a->{created} <=> $b->{created} } @{ $stripe->list_invoices( { subscription => $sub, limit => 100 } )->{data} // [] };
    is_deeply [ map { $_->{subtotal} } @invoices ], [ 2000, 2333, 2333, 2335 ], 'Stripe billed the rows\' amounts';
    is_deeply $studio->query( q{SELECT due_date::text FROM payments WHERE stripe_schedule_id = ? ORDER BY instalment_seq}, $made->{id} )->arrays->flatten->to_array,
        [ map { ymd( $_->{created} ) } @invoices ], 'on the rows\' dates';
    # Our share is the application fee on each invoice, re-priced or not: 2.5%, to the cent Stripe rounds to.
    ok !grep( { abs( ( $_->{application_fee_amount} // -1 ) - $_->{subtotal} * 0.025 ) > 1 } @invoices ),
        'each invoice carries our 2.5% as its application fee' or diag join ', ', map { "$_->{subtotal}:" . ( $_->{application_fee_amount} // 'none' ) } @invoices;
};

done_testing;
