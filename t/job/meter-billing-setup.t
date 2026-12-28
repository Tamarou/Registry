#!/usr/bin/env perl
# ABOUTME: The meter_billing_setup sweep gives each published version's meters a Stripe Billing Meter and a $0 metered price.
# ABOUTME: Real Minion on real Postgres; Stripe is stood in only through local *Registry::Service::Stripe::*_async.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::Promise;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Registry::DAO::Offer;
use Test::Registry::Fixtures;
use Test::Registry::SoloVersion qw( accept_solo publish_solo_version solo_current_id );
use Registry::DAO::Entitlement;
use Registry::DAO::Tenant;
use Registry::DAO::OfferVersion;
use Registry::PriceOps::PlatformTerms;
use Registry::Service::Stripe;
use Test::Registry::Offers qw( offer_terms move_period );

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my $t       = Test::Registry::Mojo->new('Registry');
my $app     = $t->app;
$app->log->level('fatal');

my $SOLO = $Registry::PriceOps::PlatformTerms::SOLO_OFFER_ID;

sub run_task ($task) {
    my $id = $app->minion->enqueue($task);
    $app->minion->perform_jobs_in_foreground( { id => $id } );
    return $app->minion->job($id)->info;
}
sub capture ( $into, $reply ) {
    return sub ( $self, $params ) { push @$into, {%$params}; Mojo::Promise->resolve($reply) };
}
my ( @meters, @prices, @customers, @subs, @cancels, @calls, @accounts, @listed, %existing );

# The current Solo version's meters: each subtest that needs unlinked ones publishes its own version.
sub v5_meters () {
    return $db->query( q{SELECT * FROM registry.offer_version_meters WHERE offer_version_id = ? ORDER BY meter_key},
        solo_current_id($db) )->hashes->to_array;
}

# A new current Solo version, so its meters start unlinked. What earlier subtests left unlinked
# is swept first, as production would, so it cannot bleed into this one.
sub fresh_version () {
    %existing = ();
    run_task('meter_billing_setup');
    publish_solo_version( $db, 0.05 );
    @meters = @prices = @listed = ();
}

my $n_admin = 0;
sub new_holder ($slug) {
    my $admin = Test::Registry::Fixtures::create_user( $test_db->db,
        { username => "${slug}_admin", name => "$slug Admin", email => "$slug\@meter.test", user_type => 'admin' } );
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => "Studio $slug", slug => $slug, users => [$admin] } );
    accept_solo( $db, $tenant );
    return $tenant;
}
sub tenant_row ($slug) { Registry::DAO::Tenant->find( $db, { slug => $slug } ) }
sub entitlements_of ($tenant) {
    return Registry::DAO::Entitlement->find( $db, { holder_tenant_id => $tenant->id }, { -asc => 'created_at' } );
}

# What Stripe already holds: customers by tenant id, subscriptions by customer id; listed $PAGE at a time.
my ( %found_customers, %found_subs, @searches, @sublists, $PAGE, %sub_items, @item_calls, @retrieves );
$PAGE = 100;
{
    no warnings 'redefine';
    my $n = 0;
    local *Registry::Service::Stripe::list_billing_meters_async  = sub { Mojo::Promise->resolve( { data => [] } ) };
    local *Registry::Service::Stripe::create_billing_meter_async = sub ( $self, $p ) {
        push @meters, {%$p}; Mojo::Promise->resolve( { id => 'mtr_' . $p->{event_name}, status => 'active' } ) };
    # A price listed by lookup key is whatever %existing holds for it, else none.
    local *Registry::Service::Stripe::list_prices_async          = sub ( $self, $q ) {
        push @listed, {%$q};
        Mojo::Promise->resolve( { data => [ grep { defined } $existing{ $q->{'lookup_keys[]'} } ] } ) };
    local *Registry::Service::Stripe::create_price_async         = sub ( $self, $p ) {
        push @prices, {%$p}; Mojo::Promise->resolve( { id => 'price_' . ++$n } ) };
    my ( $c, $sn ) = ( 0, 0 );
    local *Registry::Service::Stripe::search_customers_async = sub ( $self, $q ) {
        push @searches, {%$q};
        my ($id) = $q->{query} =~ /^metadata\['tenant_id'\]:'([^']+)'$/ or die "unexpected customer search: $q->{query}";
        Mojo::Promise->resolve( { data => [ ( $found_customers{$id} // [] )->@* ], has_more => 0 } ) };
    local *Registry::Service::Stripe::list_subscriptions_async = sub ( $self, $q ) {
        push @sublists, {%$q};
        my @all   = ( $found_subs{ $q->{customer} } // [] )->@*;
        my $from  = defined $q->{starting_after} ? 1 + ( grep { $all[$_]{id} eq $q->{starting_after} } 0 .. $#all )[0] : 0;
        my @page  = splice @{ [ @all[ $from .. $#all ] ] }, 0, $PAGE;
        Mojo::Promise->resolve( { data => \@page, has_more => $from + @page < @all ? 1 : 0 } ) };
    local *Registry::Service::Stripe::create_customer_async = sub ( $self, $p ) {
        push @calls, 'create customer'; push @accounts, $self->stripe_account // 'platform';
        push @customers, {%$p}; Mojo::Promise->resolve( { id => 'cus_' . ++$c } ) };
    # Stripe keeps an idempotency key 24 hours and answers a repeat of it with the first response, creating nothing.
    my %replayed;
    local *Registry::Service::Stripe::create_subscription_async = sub ( $self, $p ) {
        return Mojo::Promise->resolve( $replayed{ $p->{_idempotency_key} } ) if defined $p->{_idempotency_key} && $replayed{ $p->{_idempotency_key} };
        push @calls, 'create subscription'; push @accounts, $self->stripe_account // 'platform';
        push @subs, {%$p}; $sub_items{ 'sub_' . ( $sn + 1 ) } = [ map { $p->{$_} } grep { /^items/ } sort keys %$p ];
        Mojo::Promise->resolve( $replayed{ $p->{_idempotency_key} // '' } = { id => 'sub_' . ++$sn, status => 'active' } ) };
    # What Stripe holds on a subscription: its prices, as the creates and item adds left them.
    local *Registry::Service::Stripe::retrieve_subscription_async = sub ( $self, $id, $q = {} ) {
        push @retrieves, $id;
        Mojo::Promise->resolve( { id => $id, items => { data => [ map { { price => { id => $_ } } } ( $sub_items{$id} // [] )->@* ] } } ) };
    local *Registry::Service::Stripe::create_subscription_item_async = sub ( $self, $p ) {
        return Mojo::Promise->resolve( $replayed{ $p->{_idempotency_key} } ) if $replayed{ $p->{_idempotency_key} };
        push @calls, 'create item'; push @item_calls, {%$p}; push @{ $sub_items{ $p->{subscription} } }, $p->{price};
        Mojo::Promise->resolve( $replayed{ $p->{_idempotency_key} } = { id => 'si_' . @item_calls } ) };
    local *Registry::Service::Stripe::cancel_subscription_async = sub ( $self, $id, $p = {} ) {
        return Mojo::Promise->resolve( $replayed{ $p->{_idempotency_key} } ) if defined $p->{_idempotency_key} && $replayed{ $p->{_idempotency_key} };
        push @calls, "cancel $id"; push @accounts, $self->stripe_account // 'platform';
        push @cancels, { id => $id, %$p };
        Mojo::Promise->resolve( $replayed{ $p->{_idempotency_key} // '' } = { id => $id, status => 'canceled', canceled_at => 1_800_000_000 } ) };

    subtest 'solo v5 meters get a stripe meter and a $0 metered price, once' => sub {
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'the sweep finished' or diag explain $info;
        is_deeply [ sort map { $_->{event_name} } @meters ], [qw( email_sends workflow_runs )], 'one meter per key';
        is $meters[0]{'customer_mapping[event_payload_key]'}, 'stripe_customer_id', 'meter fields';
        is $prices[0]{unit_amount}, 0, 'priced at $0';
        is $prices[0]{'recurring[usage_type]'}, 'metered', 'a metered price';
        is $prices[0]{'recurring[meter]'}, 'mtr_' . $meters[0]{event_name}, 'tied to its meter';
        ok !grep( { $_->{unit_amount} != 0 } @prices ), 'every price is $0';
        my @rows = grep { $_->{stripe_price_id} } v5_meters()->@*;
        is scalar @rows, 2, 'both meter rows linked';
        like $_->{stripe_meter_id}, qr/^mtr_/, 'meter id stored' for @rows;
        # Each Solo version from v5 on carries the two meters, the superseded ones too.
        my $linked = 2 * ( Registry::DAO::OfferVersion->find( $db, { id => solo_current_id($db) } )->version - 4 );
        is $info->{result}{meters_linked}, $linked, 'reported';
        run_task('meter_billing_setup');
        is scalar @meters, 2, 'a second run creates no meter';
        is scalar @prices, $linked, 'and no price';
    };

    subtest 'prices are found or made by lookup key; no idempotency key goes to Stripe for a meter or price' => sub {
        fresh_version();
        run_task('meter_billing_setup');
        my $version = v5_meters()->[0]{offer_version_id};
        is_deeply [ sort map { $_->{lookup_key} } @prices ],
            [ map { "registry-meter:$version:$_" } qw( email_sends workflow_runs ) ], 'the lookup key is sent on create';
        is_deeply [ sort map { $_->{'lookup_keys[]'} } @listed ], [ sort map { $_->{lookup_key} } @prices ], 'each was looked for first';
        ok !grep( { $_->{active} ne 'true' || $_->{limit} != 1 } @listed ), 'active prices only, one is enough';
        ok !grep( { exists $_->{_idempotency_key} } @meters, @prices ), 'no idempotency key on a meter or price create';
        is_deeply [ map { $_->{transfer_lookup_key} } @prices ], [ 'true', 'true' ], 'an archived price\'s key is taken over, not stalled on';
    };

    subtest 'an existing $0 price on the lookup key for the meter is reused, with no create' => sub {
        fresh_version();
        my $version = v5_meters()->[0]{offer_version_id};
        %existing = map { ( "registry-meter:$version:$_" => { id => "price_old_$_", unit_amount => 0, recurring => { meter => "mtr_$_" } } ) }
            qw( email_sends workflow_runs );
        my $info = run_task('meter_billing_setup');
        is scalar @prices, 0, 'no price is created';
        is $info->{result}{meters_linked}, 2, 'both linked' or diag explain $info;
        is_deeply [ map { $_->{stripe_price_id} } v5_meters()->@* ], [ qw( price_old_email_sends price_old_workflow_runs ) ], 'to the existing prices';
        %existing = ();
    };

    subtest 'an existing price that is priced, or on another meter, is refused and its row not linked' => sub {
        fresh_version();
        my $version = v5_meters()->[0]{offer_version_id};
        %existing = (
            "registry-meter:$version:email_sends"    => { id => 'price_paid',  unit_amount => 5, recurring => { meter => 'mtr_email_sends' } },
            "registry-meter:$version:workflow_runs" => { id => 'price_other', unit_amount => 0, recurring => { meter => 'mtr_elsewhere' } },
        );
        my $info = run_task('meter_billing_setup');
        is scalar @prices, 0, 'nothing is created over them';
        is $info->{result}{meters_linked}, 0, 'neither is linked';
        ok !grep( { $_->{stripe_price_id} } v5_meters()->@* ), 'no row holds a price id';
        my $err = join ' ', map { $_->{error} } $info->{result}{tenants_skipped}->@*;
        like $err, qr/registry-meter:\Q$version\E:email_sends/, 'the priced one is named by its lookup key';
        like $err, qr/registry-meter:\Q$version\E:workflow_runs/, 'so is the one on another meter';
        %existing = ();
    };

    subtest 'a found price with no amount, or no recurring, is refused' => sub {
        fresh_version();
        my $version = v5_meters()->[0]{offer_version_id};
        %existing = (
            "registry-meter:$version:email_sends"    => { id => 'price_noamt', unit_amount => undef, recurring => { meter => 'mtr_email_sends' } },
            "registry-meter:$version:workflow_runs" => { id => 'price_norec', unit_amount => 0 },
        );
        my $info = run_task('meter_billing_setup');
        is scalar @prices, 0, 'nothing is created over them';
        is $info->{result}{meters_linked}, 0, 'neither is linked';
        my $err = join ' ', map { $_->{error} } $info->{result}{tenants_skipped}->@*;
        like $err, qr/price_noamt/, 'the one with no amount is refused';
        like $err, qr/price_norec/, 'the one with no recurring is refused';
        %existing = ();
    };

    subtest 'a failed create that the second look does not explain surfaces its own error' => sub {
        fresh_version();
        local *Registry::Service::Stripe::create_price_async = sub { Mojo::Promise->reject('Stripe api_error: price create down') };
        my $info = run_task('meter_billing_setup');
        is $info->{result}{meters_linked}, 0, 'nothing linked';
        like join( ' ', map { $_->{error} } $info->{result}{tenants_skipped}->@* ), qr/price create down/, 'the create\'s error is the skip reason';
        ok !grep( { $_->{stripe_price_id} } v5_meters()->@* ), 'no row linked';
        # And when the second look itself throws, both errors are kept.
        local *Registry::Service::Stripe::list_prices_async = sub ( $self, $q ) {
            state $n = 0;
            $n++ % 2 ? Mojo::Promise->reject('Stripe api_error: list down') : Mojo::Promise->resolve( { data => [] } ) };
        $info = run_task('meter_billing_setup');
        my $err = join ' ', map { $_->{error} } $info->{result}{tenants_skipped}->@*;
        like $err, qr/price create down/, 'the create error survives a failed second look';
        like $err, qr/list down/, 'and the listing error is named too';
    };

    subtest 'a create that loses the lookup-key race links the price found on the second look' => sub {
        fresh_version();
        my %made;
        local *Registry::Service::Stripe::list_prices_async = sub ( $self, $q ) {
            push @listed, {%$q};
            my $k = $q->{'lookup_keys[]'};
            Mojo::Promise->resolve( { data => $made{$k} ? [ { id => 'price_raced', unit_amount => 0,
                recurring => { meter => 'mtr_' . ( $k =~ s/.*://r ) } } ] : [] } ) };
        local *Registry::Service::Stripe::create_price_async = sub ( $self, $p ) {
            $made{ $p->{lookup_key} } = 1;
            Mojo::Promise->reject('Stripe invalid_request_error: A price with lookup_key already exists') };
        my $info = run_task('meter_billing_setup');
        is $info->{result}{meters_linked}, 2, 'both linked' or diag explain $info;
        is_deeply [ map { $_->{stripe_price_id} } v5_meters()->@* ], [ 'price_raced', 'price_raced' ], 'to the price that won';
        is scalar @listed, 4, 'listed once before and once after the failed create, each';
    };

    subtest 'an existing meter is reused' => sub {
        fresh_version();
        local *Registry::Service::Stripe::list_billing_meters_async = sub {
            Mojo::Promise->resolve( { data => [
                { id => 'mtr_old', event_name => 'email_sends', status => 'inactive' },
                { id => 'mtr_live', event_name => 'email_sends', status => 'active' } ] } ) };
        run_task('meter_billing_setup');
        is_deeply [ map { $_->{event_name} } @meters ], ['workflow_runs'], 'only the missing meter is created';
        is_deeply [ map { $_->{stripe_meter_id} } grep { $_->{meter_key} eq 'email_sends' } v5_meters()->@* ],
            ['mtr_live'], 'the active meter is linked';
        ok( ( grep { $_->{'recurring[meter]'} eq 'mtr_live' } @prices ), 'its price uses it' );
    };

    subtest 'an existing meter on a later page is found, and only active ones are asked for' => sub {
        fresh_version();
        my @asked;
        local *Registry::Service::Stripe::list_billing_meters_async = sub ( $self, $q ) {
            push @asked, {%$q};
            return Mojo::Promise->resolve( $q->{starting_after}
                ? { has_more => 0, data => [ { id => 'mtr_p2', event_name => 'email_sends', status => 'active' } ] }
                : { has_more => 1, data => [ { id => 'mtr_p1', event_name => 'other', status => 'active' } ] } ) };
        run_task('meter_billing_setup');
        is_deeply [ map { $_->{event_name} } @meters ], ['workflow_runs'], 'email_sends is not made again';
        is_deeply [ map { $_->{stripe_meter_id} } grep { $_->{meter_key} eq 'email_sends' } v5_meters()->@* ], ['mtr_p2'], 'the page-2 meter is linked';
        ok( ( grep { ( $_->{starting_after} // '' ) eq 'mtr_p1' } @asked ), 'page 2 starts after the last of page 1' );
        ok !grep( { ( $_->{status} // '' ) ne 'active' } @asked ), 'only active meters are listed';
    };

    subtest 'a stripe failure leaves the row unlinked and is reported, not thrown' => sub {
        fresh_version();
        local *Registry::Service::Stripe::create_billing_meter_async = sub { Mojo::Promise->reject('Stripe api_error: down') };
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'the sweep did not throw';
        is $info->{result}{meters_linked}, 0, 'nothing linked';
        is $info->{result}{tenants_skipped}[0]{slug}, 'registry', 'the failure is reported by tenant';
        like $info->{result}{tenants_skipped}[0]{error}, qr/api_error/, 'with the error';
        ok !grep( { $_->{stripe_price_id} } v5_meters()->@* ), 'no row linked';
    };

    subtest 'draft versions are left alone' => sub {
        fresh_version();
        my $current = Registry::DAO::Offer->find( $db, { id => $SOLO } )->current_version($db);
        Registry::DAO::OfferVersion->draft( $db, $SOLO, {
            resource_ids => $db->query( 'SELECT array_agg(resource_id) FROM registry.offer_version_resources
                                          WHERE offer_version_id = ?', $current->id )->array->[0],
            ( map { $_ => $current->$_ } qw( price_cents currency units_per_acceptance per_booking_cap ) ),
            payment_plans => [ { id => 'revenue_share', kind => 'percentage_of_sales', fraction => 0.05 } ],
            meters => [ { meter_key => 'tenant_signups', unit_price_cents => 0 } ] } );
        @meters = @prices = ();
        run_task('meter_billing_setup');
        ok !grep( { $_->{event_name} eq 'tenant_signups' } @meters ), 'a draft version gets no meter';
        is scalar @meters, 2, 'the published ones do';
    };
    my $holder = new_holder('metered');

    subtest 'a stripe failure on a customer is reported, and nothing is subscribed' => sub {
        local *Registry::Service::Stripe::create_customer_async = sub { Mojo::Promise->reject('Stripe api_error: down') };
        @calls = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'the sweep did not throw';
        like $info->{result}{tenants_skipped}[0]{error}, qr/api_error/, 'the failure is reported';
        is tenant_row('metered')->stripe_customer_id, undef, 'no customer stored';
        ok !grep( { /subscription/ } @calls ), 'no subscription without a customer';
    };

    subtest 'a solo v5 holder gets a customer and a $0 subscription with no payment method' => sub {
        @calls = @accounts = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'the sweep finished' or diag explain $info;
        is scalar @customers, 1, 'one customer';
        is $customers[0]{'metadata[tenant_id]'}, $holder->id, 'for the holder';
        is $customers[0]{'metadata[slug]'}, 'metered', 'named by slug';
        is $customers[0]{_idempotency_key}, 'registry-meter-customer:' . $holder->id, 'keyed by tenant';
        is tenant_row('metered')->stripe_customer_id, 'cus_1', 'the id Stripe returned is stored';
        is scalar @subs, 1, 'one subscription';
        is $subs[0]{customer}, 'cus_1', 'for that customer';
        is_deeply [ sort grep { /^items/ } keys $subs[0]->%* ], [ 'items[0][price]', 'items[1][price]' ], 'one item per meter';
        ok !grep( { /payment/ } keys $subs[0]->%* ), 'no payment method named';
        my ($e) = entitlements_of($holder);
        is $subs[0]{'metadata[entitlement_id]'}, $e->id, 'tagged with the entitlement';
        is $subs[0]{_idempotency_key}, 'registry-meter-subscription:' . $e->id, 'keyed by entitlement';
        is $e->stripe_subscription_id, 'sub_1', 'the id Stripe returned is stored';
        is_deeply [ sort @{$subs[0]}{ 'items[0][price]', 'items[1][price]' } ],
            [ sort map { $_->{stripe_price_id} } $e->offer_version($db)->meters($db)->@* ], 'the version\'s own $0 prices';
        is_deeply \@accounts, [ 'platform', 'platform' ], 'registry\'s own: the platform client, no account header';
        run_task('meter_billing_setup');
        is_deeply [ scalar @customers, scalar @subs ], [ 1, 1 ], 'a second run makes no more';
        my $reg = Registry::DAO::Tenant->find( $db, { slug => 'registry' } );
        is $reg->stripe_customer_id, undef, 'registry, whose own entitlements have no meters, is no customer';
    };

    subtest 'moving to a new version cancels the old subscription before creating the new' => sub {
        my ($old) = entitlements_of($holder);
        $old->end( $db, 'expired', 'moved to a newer version' );
        publish_solo_version( $db, 0.04 );
        accept_solo( $db, $holder );
        @calls = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'finished' or diag explain $info;
        is_deeply \@calls, [ 'cancel sub_1', 'create subscription' ], 'cancelled first';
        is $cancels[0]{_idempotency_key}, 'registry-meter-subscription-cancel:' . $cancels[0]{id}, 'the cancel is keyed by the subscription';
        my ( $was, $now ) = entitlements_of($holder);
        ok $db->query( 'SELECT stripe_subscription_ended_at IS NOT NULL FROM registry.entitlements WHERE id = ?', $was->id )->array->[0],
            'the end is stored';
        is $now->stripe_subscription_id, 'sub_2', 'the new one is stored';
        run_task('meter_billing_setup');
        is_deeply [ scalar @cancels, scalar @subs ], [ 1, 2 ], 'nothing is cancelled or made twice';
    };

    subtest 'a cancel that fails holds back the new subscription, so no customer has two on a meter' => sub {
        my ( undef, $old ) = entitlements_of($holder);
        $old->end( $db, 'expired', 'moved again' );
        publish_solo_version( $db, 0.03 );
        accept_solo( $db, $holder );
        @calls = ();
        {
            local *Registry::Service::Stripe::cancel_subscription_async = sub { Mojo::Promise->reject('Stripe api_error: down') };
            my $info = run_task('meter_billing_setup');
            is $info->{state}, 'finished', 'the sweep did not throw';
            like $info->{result}{tenants_skipped}[0]{error}, qr/api_error/, 'reported';
            ok !grep( { $_ eq 'create subscription' } @calls ), 'no new subscription while the old one lives';
        }
        @calls = ();
        run_task('meter_billing_setup');
        is_deeply \@calls, [ 'cancel sub_2', 'create subscription' ], 'the next run cancels, then creates';
    };

    subtest 'a tenant account is the connected account\'s, and never the platform\'s' => sub {
        my $tenant = new_holder('connected');
        $db->query( q{UPDATE registry.tenants SET stripe_connect_account_id = 'acct_conn1' WHERE slug = 'connected'} );
        @calls = @accounts = ();
        run_task('meter_billing_setup');
        # Customers are registry's, whoever holds; the holder's own entitlement is registry's too.
        is tenant_row('connected')->stripe_customer_id, 'cus_2', 'a customer is made';
        is_deeply [ sort { $a cmp $b } @accounts ], [ 'platform', 'platform' ], 'on the platform account, as registry\'s entitlement is';
    };


    # Stripe is the source of truth: what it already holds under our metadata is found, not made again.
    subtest 'a customer Stripe already holds for the tenant is reused, with no create' => sub {
        my $h = new_holder('foundcus');
        local $found_customers{ $h->id } = [ { id => 'cus_found' } ];
        @customers = @subs = @searches = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'finished' or diag explain $info;
        is_deeply [ map { $_->{query} } @searches ], [ "metadata['tenant_id']:'" . $h->id . "'" ], 'searched by tenant id' if @searches == 1;
        ok !grep( { $_->{'metadata[tenant_id]'} eq $h->id } @customers ), 'no customer is created';
        is tenant_row('foundcus')->stripe_customer_id, 'cus_found', 'the found id is stored';
        ok( ( grep { $_->{customer} eq 'cus_found' } @subs ), 'and its subscription is made on it' );
    };

    subtest 'a subscription Stripe already holds for the entitlement is reused, with no create' => sub {
        my $h = new_holder('foundsub');
        my ($e) = entitlements_of($h);
        local $found_customers{ $h->id } = [ { id => 'cus_fs' } ];
        local $found_subs{cus_fs} = [
            { id => 'sub_other', status => 'active', metadata => { entitlement_id => 'someone-else' } },
            { id => 'sub_found', status => 'active', metadata => { entitlement_id => $e->id } },
        ];
        @subs = @sublists = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'finished' or diag explain $info;
        is_deeply [ @sublists ], [ { customer => 'cus_fs', status => 'all', limit => 100 } ], 'listed the customer\'s subscriptions, all statuses';
        ok !grep( { $_->{customer} eq 'cus_fs' } @subs ), 'no subscription is created';
        is +( entitlements_of($h) )[0]->stripe_subscription_id, 'sub_found', 'the found id is stored';
    };

    subtest 'two customers for one tenant are refused, the row stays unlinked, and the others go on' => sub {
        my $dup = new_holder('dupcus');
        my $ok  = new_holder('afterdup');
        local $found_customers{ $dup->id } = [ { id => 'cus_a' }, { id => 'cus_b' } ];
        local $found_customers{ $ok->id }  = [ { id => 'cus_ad' } ];
        @customers = @subs = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'the sweep did not throw';
        my ($skip) = grep { $_->{step} eq 'customers' } $info->{result}{tenants_skipped}->@*;
        like $skip->{error}, qr/\bdupcus\b.*cus_a.*cus_b/, 'reported, naming the tenant and the ids' or diag explain $info;
        is tenant_row('dupcus')->stripe_customer_id, undef, 'no customer is stored';
        ok !grep( { $_->{'metadata[tenant_id]'} eq $dup->id } @customers ), 'none is created';
        is tenant_row('afterdup')->stripe_customer_id, 'cus_ad', 'another tenant still gets its customer';
        $_->end( $db, 'expired', 'test over' ) for entitlements_of($dup);    # so later sweeps leave it be
    };

    subtest 'two subscriptions for one entitlement are refused, the row stays unlinked, and the others go on' => sub {
        my $dup = new_holder('dupsub');
        my $ok  = new_holder('afterdupsub');
        local $found_customers{ $ok->id } = [ { id => 'cus_ads' } ];
        my ($e) = entitlements_of($dup);
        local $found_customers{ $dup->id } = [ { id => 'cus_ds' } ];
        local $found_subs{cus_ds} = [ map { { id => $_, status => 'active', metadata => { entitlement_id => $e->id } } } qw( sub_x sub_y ) ];
        @subs = ();
        my $info = run_task('meter_billing_setup');
        my ($skip) = grep { $_->{step} eq 'subscriptions' } $info->{result}{tenants_skipped}->@*;
        like $skip->{error}, qr/\Q@{[ ( entitlements_of($dup) )[0]->id ]}\E.*sub_x.*sub_y/, 'reported, naming the entitlement and the ids' or diag explain $info;
        is +( entitlements_of($dup) )[0]->stripe_subscription_id, undef, 'no subscription is stored';
        ok !grep( { $_->{customer} eq 'cus_ds' } @subs ), 'none is created';
        like +( entitlements_of($ok) )[0]->stripe_subscription_id, qr/^sub_/, 'another entitlement still gets its subscription';
        $_->end( $db, 'expired', 'test over' ) for entitlements_of($dup);    # so later sweeps leave it be
    };

    subtest 'a canceled or incomplete_expired match is ignored and a new subscription is created' => sub {
        my $h = new_holder('deadsub');
        my ($e) = entitlements_of($h);
        local $found_customers{ $h->id } = [ { id => 'cus_dead' } ];
        local $found_subs{cus_dead} = [ map { { id => "sub_$_", status => $_, metadata => { entitlement_id => $e->id } } } qw( canceled incomplete_expired ) ];
        @subs = ();
        run_task('meter_billing_setup');
        is scalar( grep { $_->{customer} eq 'cus_dead' } @subs ), 1, 'one is created';
        like +( entitlements_of($h) )[0]->stripe_subscription_id, qr/^sub_\d+$/, 'and stored, not a dead one';
    };

    subtest 'subscriptions are listed page by page until the match is found' => sub {
        my $h = new_holder('pagedsub');
        my ($e) = entitlements_of($h);
        local $found_customers{ $h->id } = [ { id => 'cus_pg' } ];
        local $found_subs{cus_pg} = [
            ( map { { id => "sub_n$_", status => 'active', metadata => { entitlement_id => "other$_" } } } 1 .. 3 ),
            { id => 'sub_late', status => 'active', metadata => { entitlement_id => $e->id } },
        ];
        $PAGE = 2;
        @subs = @sublists = ();
        run_task('meter_billing_setup');
        $PAGE = 100;
        is_deeply [ map { $_->{starting_after} } @sublists ], [ undef, 'sub_n2' ], 'the second page follows the first\'s last id';
        ok !grep( { $_->{customer} eq 'cus_pg' } @subs ), 'no subscription is created';
        is +( entitlements_of($h) )[0]->stripe_subscription_id, 'sub_late', 'the match on page two is stored';
    };

    # A subscription cancelled in Stripe's dashboard reaches us as customer.subscription.deleted, which the
    # webhook records as the end (t/controller/webhook-meter-subscription-deleted.t); here, from that record on.
    subtest 'a subscription cancelled outside is replaced on the next sweep, while the entitlement is in effect' => sub {
        my $h = new_holder('extcancel');
        my ($e) = entitlements_of($h);
        local $found_customers{ $h->id } = [ { id => 'cus_ext' } ];
        run_task('meter_billing_setup');
        my $first = ( entitlements_of($h) )[0]->stripe_subscription_id;
        like $first, qr/^sub_/, 'a subscription is made';
        Registry::DAO::Entitlement->record_meter_subscription_deleted( $db, { id => $first, canceled_at => 1_800_000_000, metadata => { entitlement_id => $e->id } } );
        @subs = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'finished' or diag explain $info;
        is scalar( grep { $_->{customer} eq 'cus_ext' } @subs ), 1, 'a new one is made';
        my $now = ( entitlements_of($h) )[0];
        isnt $now->stripe_subscription_id, $first, 'and stored in place of the ended one';
        is $now->stripe_subscription_ended_at, undef, 'live, with no end';
        run_task('meter_billing_setup');
        is scalar( grep { $_->{customer} eq 'cus_ext' } @subs ), 1, 'and only the one';
        # Stripe kept the first create's key, so a repeat of it would have answered with the cancelled one.
        $e->end( $db, 'expired', 'over' );
        @cancels = ();
        run_task('meter_billing_setup');
        is_deeply [ map { $_->{id} } @cancels ], [ $now->stripe_subscription_id ], 'the replacement is itself cancelled, not the first again';
        ok( ( entitlements_of($h) )[0]->stripe_subscription_ended_at, 'and its end is recorded' );
    };

    subtest 'a subscription cancelled outside for an entitlement no longer in effect gets no new one' => sub {
        my $h = new_holder('extgone');
        my ($e) = entitlements_of($h);
        local $found_customers{ $h->id } = [ { id => 'cus_gone' } ];
        run_task('meter_billing_setup');
        my $first = ( entitlements_of($h) )[0]->stripe_subscription_id;
        Registry::DAO::Entitlement->record_meter_subscription_deleted( $db, { id => $first, canceled_at => 1_800_000_000, metadata => { entitlement_id => $e->id } } );
        $e->end( $db, 'expired', 'over' );
        @subs = @calls = ();
        run_task('meter_billing_setup');
        ok !grep( { $_->{customer} eq 'cus_gone' } @subs ), 'none is made';
        ok !grep( { /^cancel/ } @calls ), 'and nothing is cancelled again';
        is( ( entitlements_of($h) )[0]->stripe_subscription_id, $first, 'the ended one stays as it was' );
    };

    # One subscription item per meter key per holder, on its oldest in-effect entitlement with that meter.
    my $n_extra = 0;
    sub extra_version (@keys) {
        return Registry::DAO::Offer->create( $db, { name => 'Extra ' . ++$n_extra } )->draft( $db, offer_terms(
            '00000000-0000-0000-0001-000000000002', payment_plans => [ { id => 'revenue_share', kind => 'percentage_of_sales', fraction => 0.05 } ], meters => [ map { +{ meter_key => $_, unit_price_cents => 0 } } @keys ] ) )->publish($db);
    }
    sub accept_extra ( $holder, $version ) {
        return Registry::DAO::Entitlement->accept( $db,
            { offer_version_id => $version->id, payment_plan_id => 'revenue_share', holder_tenant_id => $holder->id } );
    }
    sub extra_entitlement ( $holder, @keys ) { accept_extra( $holder, extra_version(@keys) ) }
    sub meter_key_of ($price) { $db->query( 'SELECT meter_key FROM registry.offer_version_meters WHERE stripe_price_id = ?', $price )->array->[0] }
    # The meter keys of every item held on $holder's customer's subscriptions, per Stripe's stand-in.
    sub live_items ( @sub_ids ) { sort map { meter_key_of($_) } map { ( $sub_items{$_} // [] )->@* } @sub_ids }
    sub sub_of ($e) { Registry::DAO::Entitlement->find( $db, { id => $e->id } )->stripe_subscription_id }

    my ( $shared, $other, $e1, $e2, $e3, $o1 );
    subtest 'entitlements sharing a meter key give one item for it, and a holder with nothing left gets no subscription' => sub {
        my $admin = Test::Registry::Fixtures::create_user( $test_db->db,
            { username => 'shared_admin', name => 'shared Admin', email => 'shared@meter.test', user_type => 'admin' } );
        $shared = Registry::DAO::Tenant->provision( $db, { name => 'Studio shared', slug => 'shared', users => [$admin] } );
        $other  = new_holder('sharedother');
        local $found_customers{ $shared->id } = [ { id => 'cus_sh' } ];
        local $found_customers{ $other->id }  = [ { id => 'cus_sho' } ];
        $e1 = extra_entitlement( $shared, qw( email_sends ) );
        $e2 = extra_entitlement( $shared, qw( email_sends workflow_runs ) );
        $e3 = extra_entitlement( $shared, qw( workflow_runs ) );
        ($o1) = entitlements_of($other);
        @subs = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'finished' or diag explain $info;
        is_deeply [ live_items( sub_of($e1) ) ], ['email_sends'], 'the oldest has its meter';
        is_deeply [ live_items( sub_of($e2) ) ], ['workflow_runs'], 'the next has only the meter the oldest lacks';
        is sub_of($e3), undef, 'one whose meters are all covered has no subscription';
        ok !grep( { !grep { /^items/ } keys %$_ } @subs ), 'no subscription is made without items';
        is_deeply [ live_items( sub_of($o1) ) ], [qw( email_sends workflow_runs )], 'another holder\'s items are its own';
    };

    subtest 'when the oldest ends, the item moves to the next-oldest in effect' => sub {
        my $s2 = sub_of($e2);
        $e1->end( $db, 'expired', 'moved on' );
        @calls = @item_calls = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'finished' or diag explain $info;
        like $calls[0], qr/^cancel /, 'the old subscription is cancelled first';
        is_deeply [ map { meter_key_of( $_->{price} ) } @item_calls ], ['email_sends'], 'one item added';
        is $item_calls[0]{subscription}, $s2, 'to the next-oldest\'s subscription';
        is_deeply [ live_items($s2) ], [qw( email_sends workflow_runs )], 'which now has both its meters';
        is sub_of($e3), undef, 'the third still has none, its meters being covered';
        @item_calls = ();
        run_task('meter_billing_setup');
        is scalar @item_calls, 0, 'a second run adds nothing';
        is_deeply [ live_items( sub_of($o1) ) ], [qw( email_sends workflow_runs )], 'the other holder is untouched';
    };

    subtest 'a failed cancel holds the next back, so no meter has two live items' => sub {
        $e2->end( $db, 'expired', 'moved on again' );
        @item_calls = @subs = ();
        {
            local *Registry::Service::Stripe::cancel_subscription_async = sub { Mojo::Promise->reject('Stripe api_error: down') };
            run_task('meter_billing_setup');
            is scalar @subs, 0, 'nothing new is made while the old subscription lives';
        }
        run_task('meter_billing_setup');
        like sub_of($e3), qr/^sub_/, 'once cancelled, the last entitlement gets a subscription';
        is_deeply [ live_items( sub_of($e3) ) ], ['workflow_runs'], 'carrying the meter it now owns';
    };

    subtest 'an entitlement that lapses by period alone is cancelled first, then its item moves; one still in effect is never cancelled' => sub {
        my $admin = Test::Registry::Fixtures::create_user( $test_db->db,
            { username => 'lapse_admin', name => 'lapse Admin', email => 'lapse@meter.test', user_type => 'admin' } );
        my $lapse = Registry::DAO::Tenant->provision( $db, { name => 'Studio lapse', slug => 'lapse', users => [$admin] } );
        local $found_customers{ $lapse->id } = [ { id => 'cus_lapse' } ];
        my $old = extra_entitlement( $lapse, qw( email_sends ) );
        my $new = extra_entitlement( $lapse, qw( email_sends workflow_runs ) );
        run_task('meter_billing_setup');
        my ( $s_old, $s_new ) = ( sub_of($old), sub_of($new) );
        is_deeply [ live_items($s_old) ], ['email_sends'], 'the oldest holds the shared meter';
        # The period ends; the state is still 'active', so only the period says it is over.
        move_period( $db, $old->id, q{tstzrange(now() - interval '2 days', now() - interval '1 day')} );
        is +( Registry::DAO::Entitlement->find( $db, { id => $old->id } ) )->state, 'active', 'still active by state';
        @calls = @item_calls = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'finished' or diag explain $info;
        is_deeply \@calls, [ "cancel $s_old", 'create item' ], 'the lapsed subscription is cancelled, then the item moves';
        is $item_calls[0]{subscription}, $s_new, 'to the next entitlement';
        @calls = ();
        run_task('meter_billing_setup');
        ok !grep( { /^cancel/ } @calls ), 'the one still in effect is not cancelled';
        is_deeply [ live_items($s_new) ], [qw( email_sends workflow_runs )], 'and keeps both items';
    };

    my $n_bare = 0;
    sub bare_holder () {
        my $slug  = 'bare' . ++$n_bare;
        my $admin = Test::Registry::Fixtures::create_user( $test_db->db,
            { username => "${slug}_admin", name => "$slug Admin", email => "$slug\@meter.test", user_type => 'admin' } );
        my $tenant = Registry::DAO::Tenant->provision( $db, { name => "Studio $slug", slug => $slug, users => [$admin] } );
        $found_customers{ $tenant->id } = [ { id => "cus_$slug" } ];
        return $tenant;
    }

    subtest 'an older entitlement that never had a subscription passes its meter on when it ends' => sub {
        my $h  = bare_holder();
        my $v2 = extra_version(qw( email_sends workflow_runs ));
        run_task('meter_billing_setup');    # its meters are priced before anything holds it
        my $v1 = extra_version(qw( email_sends ));
        my $e1 = accept_extra( $h, $v1 );
        my $e2 = accept_extra( $h, $v2 );
        {
            # The oldest's meter has no price yet at this sweep (Stripe refuses it), so it is never subscribed.
            my $make = \&Registry::Service::Stripe::create_price_async;
            no warnings 'redefine';
            local *Registry::Service::Stripe::create_price_async = sub ( $self, $p ) {
                return Mojo::Promise->reject('Stripe api_error: price create down') if $p->{lookup_key} =~ /\Q@{[ $v1->id ]}\E/;
                return $make->( $self, $p );
            };
            run_task('meter_billing_setup');
        }
        is sub_of($e1), undef, 'the oldest has no subscription';
        is_deeply [ live_items( sub_of($e2) ) ], ['workflow_runs'], 'the next has the meter the oldest lacks, the shared one being the oldest\'s';
        $e1->end( $db, 'expired', 'over' );
        run_task('meter_billing_setup');
        is_deeply [ live_items( sub_of($e2) ) ], [qw( email_sends workflow_runs )], 'the item moves to it all the same';
    };

    subtest 'a meter the owner of which lost nothing is not added to another subscription' => sub {
        my $h  = bare_holder();
        my $e1 = extra_entitlement( $h, qw( email_sends ) );
        my $e2 = extra_entitlement( $h, qw( email_sends ) );
        my $e3 = extra_entitlement( $h, qw( email_sends workflow_runs ) );
        run_task('meter_billing_setup');
        is_deeply [ live_items( sub_of($e3) ) ], ['workflow_runs'], 'the third has only what is not covered';
        $e1->end( $db, 'expired', 'over' );
        @item_calls = ();
        run_task('meter_billing_setup');
        is_deeply [ live_items( sub_of($e2) ) ], ['email_sends'], 'the next-oldest now has the meter';
        is_deeply [ live_items( sub_of($e3) ) ], ['workflow_runs'], 'and the third, younger, does not gain it';
        ok !grep( { $_->{subscription} eq sub_of($e3) } @item_calls ), 'no item was added to it';
        ok !grep( { $_->{entitlement_id} eq $e3->id } Registry::DAO::Entitlement->meter_items_possibly_missing($db)->@* ),
            'nor is it a candidate for one';
    };

    subtest 'an older entitlement that comes back into effect takes no meter a live subscription carries' => sub {
        my $h   = bare_holder();
        my $old = extra_entitlement( $h, qw( email_sends ) );
        my $new = extra_entitlement( $h, qw( email_sends workflow_runs ) );
        run_task('meter_billing_setup');
        my $away = q{tstzrange(now() + interval '1 day', now() + interval '2 days')};
        move_period( $db, $old->id, $away );
        run_task('meter_billing_setup');
        is_deeply [ live_items( sub_of($new) ) ], [qw( email_sends workflow_runs )], 'while it was away the meter moved to the newer';
        move_period( $db, $old->id, q{tstzrange(now() - interval '1 day', NULL)} );
        @subs = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'finished' or diag explain $info;
        ok !grep( { $_->{customer} eq 'cus_' . ( $h->slug ) } @subs ), 'no subscription is made for it, its only meter being carried';
        is_deeply [ live_items( sub_of($new) ) ], [qw( email_sends workflow_runs )], 'the item stays where it is';
    };

    subtest 'a meter skipped as carried comes back when the younger subscription carrying it ends' => sub {
        my $h   = bare_holder();
        my $old = extra_entitlement( $h, qw( email_sends workflow_runs ) );
        my $new = extra_entitlement( $h, qw( email_sends ) );
        run_task('meter_billing_setup');
        move_period( $db, $old->id, q{tstzrange(now() + interval '1 day', now() + interval '2 days')} );
        run_task('meter_billing_setup');
        is_deeply [ live_items( sub_of($new) ) ], ['email_sends'], 'while the older is away the younger carries the meter';
        move_period( $db, $old->id, q{tstzrange(now() - interval '1 day', NULL)} );
        run_task('meter_billing_setup');
        is_deeply [ live_items( sub_of($old) ) ], ['workflow_runs'], 'back in effect, the older takes only the meter nobody carries';
        $new->end( $db, 'expired', 'over' );
        run_task('meter_billing_setup');
        run_task('meter_billing_setup');
        is_deeply [ live_items( sub_of($old) ) ], [qw( email_sends workflow_runs )], 'and the meter returns to it once the younger has ended';
    };

    subtest 'an item put back on a replaced subscription is added under that subscription\'s own key' => sub {
        my $h  = bare_holder();
        my $e1 = extra_entitlement( $h, qw( email_sends ) );
        my $e2 = extra_entitlement( $h, qw( email_sends workflow_runs ) );
        run_task('meter_billing_setup');
        $e1->end( $db, 'expired', 'over' );
        run_task('meter_billing_setup');
        my $first = sub_of($e2);
        is_deeply [ live_items($first) ], [qw( email_sends workflow_runs )], 'the item moved onto the first subscription';
        Registry::DAO::Entitlement->record_meter_subscription_deleted( $db, { id => $first, canceled_at => 1_800_000_000, metadata => { entitlement_id => $e2->id } } );
        run_task('meter_billing_setup');
        my $second = sub_of($e2);
        isnt $second, $first, 'a replacement was made';
        # The item is taken off in Stripe's dashboard; the sweep puts it back. Stripe still has the first add's key,
        # so a key shared with it would answer with that and add nothing.
        $sub_items{$second} = [ grep { meter_key_of($_) ne 'email_sends' } $sub_items{$second}->@* ];
        @item_calls = ();
        run_task('meter_billing_setup');
        is scalar @item_calls, 1, 'one item is added';
        is $item_calls[0]{_idempotency_key}, "registry-meter-item:$second:$item_calls[0]{price}", 'keyed by the new subscription and the price';
        is_deeply [ live_items($second) ], [qw( email_sends workflow_runs )], 'and it is added';
    };

    subtest 'the job knows the Minion it was registered with' => sub {
        is( Registry::Job::MeterBillingSetup->minion, $app->minion, 'minion accessor' );
    };

    subtest 'a priced row is refused and reported, with no price call, and holds up no other row, customer or subscription' => sub {
        fresh_version();
        my $late = new_holder('late');
        my $current = Registry::DAO::Offer->find( $db, { id => $SOLO } )->current_version($db);
        Registry::DAO::OfferVersion->draft( $db, $SOLO, {
            resource_ids => $db->query( 'SELECT array_agg(resource_id) FROM registry.offer_version_resources
                                          WHERE offer_version_id = ?', $current->id )->array->[0],
            ( map { $_ => $current->$_ } qw( price_cents currency units_per_acceptance per_booking_cap policies ) ),
            payment_plans => [ { id => 'revenue_share', kind => 'percentage_of_sales', fraction => 0.05 } ],
            meters => [ { meter_key => 'tenant_signups', unit_price_cents => 1 } ] } )->publish($db);
        my $stuck = new_holder('stuck');
        my ($zero_rows) = $db->query( q{SELECT count(*) FROM registry.offer_version_meters m
                                          JOIN registry.offer_versions v ON v.id = m.offer_version_id
                                         WHERE v.published_at IS NOT NULL AND m.unit_price_cents = 0
                                           AND m.stripe_price_id IS NULL} )->array->@*;
        @meters = @prices = @subs = @customers = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'the sweep finished' or diag explain $info;
        ok !grep( { $_->{event_name} eq 'tenant_signups' } @meters ), 'no meter for the priced row';
        is scalar @prices, $zero_rows, 'only the $0 rows got a price';
        ok !grep( { $_->{unit_amount} != 0 } @prices ), 'no price call carries an amount';
        is $info->{result}{meters_linked}, $zero_rows, 'the other rows were linked';
        like $info->{result}{tenants_skipped}[0]{error},
            qr/meter tenant_signups of version \S+ is priced at 1: metered prices are \$0/, 'the refusal is reported, in words';
        is tenant_row('late')->stripe_customer_id, 'cus_3', 'a holder of a $0 version still gets its customer';
        ok( ( grep { $_->{customer} eq 'cus_3' } @subs ), 'and its subscription' );
        is tenant_row('stuck')->stripe_customer_id, undef, 'a holder of the priced version is no customer';
        is scalar( grep { ( $_->{customer} // '' ) ne 'cus_3' } @subs ), 0, 'and nothing else is subscribed: nothing charges';
    };

}

done_testing;
