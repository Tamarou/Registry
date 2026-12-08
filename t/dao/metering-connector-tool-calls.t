#!/usr/bin/env perl
# ABOUTME: Tests the unpriced connector_tool_calls meter: it exists in registry and every tenant schema, records once per call, and no offer version can price it.
# ABOUTME: Also proves the Stripe path never sees these uses: not due, never alerted, never posted, and listed with nothing waiting.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Mojo::Promise;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Fixtures;
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::Metering qw( events_for );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::Entitlement;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Offer;
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $admin   = Test::Registry::Fixtures::create_user( $dao,
    { username => 'tc_admin', name => 'TC Admin', email => 'tc@tc.test', user_type => 'admin' } );
my $tenant  = Registry::DAO::Tenant->provision( $db, { name => 'Calls Studio', slug => 'callsstudio', users => [$admin] } );
my $solo    = accept_solo( $db, $tenant );
my $tdb     = $dao->connect_schema('callsstudio')->db;

sub uuid () { $db->query('SELECT gen_random_uuid()')->array->[0] }
sub call_args (%o) {
    +{ meter_key => 'connector_tool_calls', resource => 'claude connector', source_kind => 'mcp_tool_call',
       source_id => uuid(), labels => { tool => 'tenant_overview' }, %o };
}
sub mine ($events) { [ grep { $_->{meter_key} eq 'connector_tool_calls' } @$events ] }

subtest 'the meter and its resource exist in registry and in every tenant schema' => sub {
    is +( $db->query( q{SELECT kind FROM registry.resources WHERE name = 'claude connector'} )->array // [] )->[0], 'unbounded', 'the resource is seeded';
    my $schemas = $db->query( q{SELECT table_schema FROM information_schema.tables WHERE table_name = 'metering_events'} )->arrays->map( sub { $_->[0] } )->to_array;
    ok @$schemas >= 2, 'registry and a tenant have a ledger';
    for my $s (@$schemas) {
        my $defs = join ' ', @{ $db->query( q{SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
                JOIN pg_class r ON r.oid = c.conrelid JOIN pg_namespace n ON n.oid = r.relnamespace
               WHERE n.nspname = ? AND r.relname = 'metering_events' AND c.contype = 'c'}, $s )->arrays->map( sub { $_->[0] } )->to_array };
        like $defs, qr/connector_tool_calls/, "$s accepts the meter";
        like $defs, qr/mcp_tool_call/,        "$s accepts the source kind";
    }
    my $e = Registry::DAO::MeteringEvent->record( $tdb, call_args() );
    is $e->holder_tenant_id, $tenant->id, 'a tenant provisioned after the change records it, held by that tenant';
    is $e->reason, 'no_entitlement', 'ungranted, so never billable';
    ok defined $e->resource_id, 'against the seeded resource';
};

subtest 'recording the same call twice keeps one use' => sub {
    my %call = call_args()->%*;
    Registry::DAO::MeteringEvent->record( $tdb, {%call} ) for 1, 2;
    is scalar events_for( $db, source_kind => 'mcp_tool_call', source_id => $call{source_id} )->@*, 1;
};

subtest 'no offer version can price the meter' => sub {
    my $email = '00000000-0000-0000-0001-000000000002';    # the seeded `email sending` resource
    my $offer = Registry::DAO::Offer->create( $db, { name => 'Priced calls' } );
    throws_ok {
        $offer->draft( $db, offer_terms( $email, policies => { refund => { kind => 'none' } },
            meters => [ { meter_key => 'connector_tool_calls', unit_price_cents => 1 } ] ) )
    } qr/check/, 'the meter_key CHECK refuses it';
};

# A holder with everything Stripe needs: a customer, a subscription and a priced workflow_runs meter beside it.
$tenant->set_stripe_customer_id( $db, 'cus_calls' );
Registry::DAO::Entitlement->set_meter_subscription( $db, $solo->{entitlement}->id, 'sub_calls' );
my $old   = Registry::DAO::MeteringEvent->record( $tdb, call_args( occurred_at => \q{now() - interval '31 days'} ) );
my $fresh = Registry::DAO::MeteringEvent->record( $tdb, call_args() );

subtest 'a tool-call use is never due for Stripe and never alerts' => sub {
    ok !grep( { $_->{meter_key} eq 'connector_tool_calls' } Registry::DAO::MeteringEvent->due_for_stripe($db)->@* ), 'not due';
    ok !grep( { $_->{id} eq $old->id || $_->{meter_key} eq 'connector_tool_calls' } Registry::DAO::MeteringEvent->needing_alert($db)->@* ), 'a 31-day-old one does not alert';
};

subtest 'the report job posts nothing for it' => sub {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->log->level('fatal');
    my @posted;
    no warnings 'redefine';
    local *Registry::Service::Stripe::create_meter_event_async = sub ( $self, $p ) { push @posted, {%$p}; Mojo::Promise->resolve( { identifier => $p->{identifier} } ) };
    my $id = $t->app->minion->enqueue('report_meter_events');
    $t->app->minion->perform_jobs_in_foreground( { id => $id } );
    is $t->app->minion->job($id)->info->{state}, 'finished', 'the sweep ran';
    ok !grep( { ( $_->{event_name} // '' ) eq 'connector_tool_calls' || $_->{identifier} eq $fresh->id || $_->{identifier} eq $old->id } @posted ), 'none names it';
    ok !$db->select( 'registry.metering_events', 'stripe_reported_at', { id => $fresh->id } )->hash->{stripe_reported_at}, 'and it is never stamped reported';
};

subtest 'usage_by_tenant lists it with nothing waiting' => sub {
    my ($row) = grep { $_->{slug} eq 'callsstudio' && $_->{meter_key} eq 'connector_tool_calls' } Registry::DAO::MeteringEvent->usage_by_tenant($db)->@*;
    ok $row, 'listed';
    ok $row->{total} >= 3, 'with its uses counted';
    is $row->{waiting}, 0, 'none waiting';
    is $row->{parked},  0, 'none parked';
};

done_testing;
