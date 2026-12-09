#!/usr/bin/env perl
# ABOUTME: An instalment invoice from a Registry-made schedule leads back to that schedule through its subscription.
# ABOUTME: Requires STRIPE_SECRET_KEY (sk_test_); skips entirely without one.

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

plan skip_all => 'STRIPE_SECRET_KEY (sk_test_) not set'
    unless Test::Registry::StripeConnect::available();

# Set once the tenant account exists; cleanup acts on that account.
my $stripe;
my @schedules;
my @customers;
my @clocks;
END {
    local $?;
    my $s = $stripe or return;

    # Schedules first: a customer with a live schedule cannot be deleted.
    for my $id (@schedules) {
        eval { $s->cancel_subscription_schedule($id); 1 }
            or warn "# could not cancel $id: $@";
    }
    # Deleting a test clock deletes its customers and their schedules.
    for my $id (@clocks) {
        eval { $s->_await( $s->_request_async( 'DELETE', "test_helpers/test_clocks/$id" ) ); 1 }
            or warn "# could not delete $id: $@";
    }
    for my $id (@customers) {
        eval { $s->_await( $s->delete_customer_async($id) ); 1 }
            or warn "# could not delete $id: $@";
    }
}

# The webhook reads the subscription on event.account, so everything lives on
# a connected account, as production's seller-bound client puts it there.
my $acct = Test::Registry::StripeConnect::ready_account();
like $acct, qr/^acct_/, "a charges_enabled connected account ($acct)";
$stripe = Registry::Service::Stripe->from_env->for_account($acct);

my $customer = $stripe->create_customer({
    email               => 'instalments@tamarou.com',
    'metadata[purpose]' => 'registry-test-suite',
});
push @customers, $customer->{id};

my $pm = $stripe->_await( $stripe->create_payment_method_async({
    type => 'card', 'card[token]' => 'tok_visa' }) );
$stripe->_await( $stripe->attach_payment_method_async( $pm->{id}, $customer->{id} ) );

my $product = $stripe->_await( $stripe->create_product_async({
    name => 'Summer Camp', 'metadata[purpose]' => 'registry-test-suite' }) );

subtest "an invoice's subscription names the schedule Registry stored" => sub {
    my $params = Registry::DAO::Payment::instalment_schedule_params({
        product           => $product->{id},
        customer          => $customer->{id},
        payment_method    => $pm->{id},
        revenue_share_pct => 2.5,
        currency          => 'usd',
        description       => 'Summer Camp',
        cadence           => 'monthly',
        entitlement_id    => '00000000-0000-4000-8000-000000000001',
        instalments       => [
            { amount_cents => 3333, due_date => '2027-07-01' },
            { amount_cents => 3334, due_date => '2027-08-01' },
        ],
    });
    # Starting now, so Stripe makes the subscription and its first invoice at
    # once rather than on a due date months away.
    $params->{start_date} = 'now';
    my $entitlement_id = $params->{'metadata[entitlement_id]'};

    my $schedule = eval { $stripe->create_subscription_schedule($params) };
    ok $schedule, 'the schedule was created' or do { diag $@; return };
    push @schedules, $schedule->{id};

    my $sub_id = $schedule->{subscription};
    like $sub_id, qr/^sub_/, 'and it has a subscription';

    # What the Connect webhook does with an invoice: read its subscription on
    # the account and take the schedule Stripe set there, expanded.
    my $subscription = $stripe->_await(
        $stripe->retrieve_subscription_async( $sub_id, { 'expand[]' => 'schedule' } ) );
    is $subscription->{schedule}{id}, $schedule->{id},
        'the subscription names the schedule id Registry stores';
    is $subscription->{schedule}{metadata}{entitlement_id}, $entitlement_id,
        'and the expanded schedule carries the entitlement id Registry wrote';

    my $invoice = $stripe->_await( $stripe->retrieve_invoice_async( $subscription->{latest_invoice} ) );
    is $invoice->{subscription}, $sub_id, "and the invoice's subscription is that subscription";
    ok !exists $invoice->{schedule} && !exists $invoice->{subscription_schedule},
        'while the invoice itself carries no schedule field';
    is $invoice->{billing_reason}, 'subscription_create',
        'and its billing_reason is one the Connect webhook accepts as an instalment';
};

# At a phase change Stripe raises the invoice for the next phase's price. The Connect webhook takes
# subscription_create, _cycle and _update as the schedule's (Webhooks.pm), the last never seen live
# until this ran on a test clock: unverified until CI.
subtest 'the invoice at a schedule phase change has a billing_reason the webhook accepts' => sub {
    my $first = '2027-01-15';
    my $noon  = sub ($ymd) { Registry::DAO::Payment::_epoch_for_date($ymd) };
    my $api   = sub ( $method, $path, $params = {} ) { $stripe->_await( $stripe->_request_async( $method, $path, $params ) ) };
    my $clock = $api->( POST => 'test_helpers/test_clocks',
        { frozen_time => $noon->($first) + 3600, name => 'registry billing_reason' } );
    push @clocks, $clock->{id};
    my $cus  = $stripe->create_customer( { test_clock => $clock->{id}, 'metadata[purpose]' => 'registry-test-suite' } );
    my $card = $api->( POST => 'payment_methods', { type => 'card', 'card[token]' => 'tok_visa' } );
    $api->( POST => "payment_methods/$card->{id}/attach", { customer => $cus->{id} } );

    # $100.01 in four: 2500, 2500, 2500, 2501, so after the first part the schedule has a phase of two and one of one.
    my $parts = Registry::PriceOps::Instalments::parts( 10001, { count => 4, cadence => 'monthly' }, $first );
    my $made  = eval { $stripe->create_subscription_schedule( Registry::DAO::Payment::instalment_schedule_params( {
        product => $product->{id}, customer => $cus->{id}, payment_method => $card->{id},
        revenue_share_pct => 2.5, currency => 'usd', description => 'Summer Camp', cadence => 'monthly',
        entitlement_id => '00000000-0000-4000-8000-000000000002', instalments => [ @{$parts}[ 1 .. 3 ] ],
    } ) ) };
    ok $made, 'a schedule of three parts in two phases' or do { diag $@; return };
    is scalar @{ $made->{phases} }, 2, 'in two phases';

    for my $part ( @{$parts}[ 1 .. 3 ] ) {
        $api->( POST => "test_helpers/test_clocks/$clock->{id}/advance", { frozen_time => $noon->( $part->{due_date} ) + 2 * 3600 } );
        for ( 1 .. 120 ) {
            last if $api->( GET => "test_helpers/test_clocks/$clock->{id}" )->{status} eq 'ready';
            sleep 2;
        }
    }
    my $sub = $stripe->retrieve_subscription_schedule( $made->{id} )->{subscription};
    $sub = $sub->{id} if ref $sub;
    my @invoices = sort { $a->{created} <=> $b->{created} }
        @{ $stripe->list_invoices( { subscription => $sub, limit => 100 } )->{data} // [] };
    is scalar @invoices, 3, 'Stripe raised one invoice per part';
    my @reasons = map { $_->{billing_reason} } @invoices;
    note "billing_reason of the invoices, oldest first: @reasons";
    like $_, qr/\Asubscription_(?:create|cycle|update)\z/, "billing_reason '$_' is one the webhook accepts" for @reasons;
    note "the phase change invoice, the third, has billing_reason $reasons[2]";
    # Not yet pinned to one value: it can only be asserted once CI has observed it, and it will be pinned
    # (replacing the accepted set above) after the first stripe-e2e run that shows it.
};

done_testing;
