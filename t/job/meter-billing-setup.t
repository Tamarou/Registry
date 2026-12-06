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
use Registry::DAO::OfferVersion;
use Registry::PriceOps::PlatformTerms;
use Registry::Service::Stripe;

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
sub v5_meters () {
    return $db->query( q{SELECT m.* FROM registry.offer_version_meters m
                           JOIN registry.offer_versions v ON v.id = m.offer_version_id
                          WHERE v.published_at IS NOT NULL ORDER BY m.meter_key} )->hashes->to_array;
}

# Test-only: the guard lets Stripe's ids be set once, so clearing them lifts it.
sub unlink_meters () {
    $db->query( q{ALTER TABLE registry.offer_version_meters DISABLE TRIGGER offer_version_meters_guard} );
    $db->query( q{UPDATE registry.offer_version_meters SET stripe_meter_id = NULL, stripe_price_id = NULL} );
    $db->query( q{ALTER TABLE registry.offer_version_meters ENABLE TRIGGER offer_version_meters_guard} );
}

my ( @meters, @prices );
{
    no warnings 'redefine';
    my $n = 0;
    local *Registry::Service::Stripe::list_billing_meters_async  = sub { Mojo::Promise->resolve( { data => [] } ) };
    local *Registry::Service::Stripe::create_billing_meter_async = sub ( $self, $p ) {
        push @meters, {%$p}; Mojo::Promise->resolve( { id => 'mtr_' . $p->{event_name}, status => 'active' } ) };
    local *Registry::Service::Stripe::create_price_async         = sub ( $self, $p ) {
        push @prices, {%$p}; Mojo::Promise->resolve( { id => 'price_' . ++$n } ) };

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
        is $info->{result}{meters_linked}, 2, 'reported';
        run_task('meter_billing_setup');
        is scalar @meters, 2, 'a second run creates no meter';
        is scalar @prices, 2, 'and no price';
    };

    subtest 'an existing meter is reused' => sub {
        unlink_meters();
        @meters = @prices = ();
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

    subtest 'a stripe failure leaves the row unlinked and is reported, not thrown' => sub {
        unlink_meters();
        local *Registry::Service::Stripe::create_billing_meter_async = sub { Mojo::Promise->reject('Stripe api_error: down') };
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'the sweep did not throw';
        is $info->{result}{meters_linked}, 0, 'nothing linked';
        is $info->{result}{tenants_skipped}[0]{slug}, 'registry', 'the failure is reported by tenant';
        like $info->{result}{tenants_skipped}[0]{error}, qr/api_error/, 'with the error';
        ok !grep( { $_->{stripe_price_id} } v5_meters()->@* ), 'no row linked';
    };

    subtest 'draft versions are left alone' => sub {
        unlink_meters();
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
    subtest 'the job knows the Minion it was registered with' => sub {
        is( Registry::Job::MeterBillingSetup->minion, $app->minion, 'minion accessor' );
    };

    subtest 'a priced row is refused and reported, with no price call, and does not hold up the others' => sub {
        unlink_meters();
        my $current = Registry::DAO::Offer->find( $db, { id => $SOLO } )->current_version($db);
        Registry::DAO::OfferVersion->draft( $db, $SOLO, {
            resource_ids => $db->query( 'SELECT array_agg(resource_id) FROM registry.offer_version_resources
                                          WHERE offer_version_id = ?', $current->id )->array->[0],
            ( map { $_ => $current->$_ } qw( price_cents currency units_per_acceptance per_booking_cap policies ) ),
            payment_plans => [ { id => 'revenue_share', kind => 'percentage_of_sales', fraction => 0.05 } ],
            meters => [ { meter_key => 'tenant_signups', unit_price_cents => 1 } ] } )->publish($db);
        @meters = @prices = ();
        my $info = run_task('meter_billing_setup');
        is $info->{state}, 'finished', 'the sweep finished' or diag explain $info;
        ok !grep( { $_->{event_name} eq 'tenant_signups' } @meters ), 'no meter for the priced row';
        is scalar @prices, 2, 'only the $0 rows got a price';
        ok !grep( { $_->{unit_amount} != 0 } @prices ), 'no price call carries an amount';
        is $info->{result}{meters_linked}, 2, 'the other rows were linked';
        like $info->{result}{tenants_skipped}[0]{error},
            qr/meter tenant_signups of version \S+ is priced at 1: metered prices are \$0/, 'the refusal is reported, in words';
    };
}

done_testing;
