#!/usr/bin/env perl
# ABOUTME: Tests the metering ledger: a use is recorded once per source, against the entitlement that grants it, in the caller's transaction.
# ABOUTME: Also pins the ledger's refusals: no loss for a missing grant or resource, append-only rows, and its two CHECKs.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Metering qw( events_for );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
import_all_workflows($dao);
my $db = $dao->db;

my $REGISTRY = '00000000-0000-0000-0000-000000000000';
my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'meter_admin', name => 'Meter Admin', email => 'admin@meter.test', user_type => 'admin' } );
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Meter Studio', slug => 'meterstudio', users => [$admin] } );
my $solo   = accept_solo( $dao, $tenant );
my $tdb    = $dao->connect_schema('meterstudio')->db;

my $slug = 'session-checkout';
my $uuid = sub { $db->query('SELECT gen_random_uuid()')->array->[0] };
my $use  = sub (%o) {
    +{ meter_key => 'workflow_runs', resource => "run:$slug", source_kind => 'workflow_run',
       source_id => $uuid->(), labels => { workflow => $slug }, %o };
};

subtest 'a use is recorded once against the entitlement that grants it' => sub {
    my $args = $use->();
    my $e1   = Registry::DAO::MeteringEvent->record( $tdb, $args );
    is $e1->holder_tenant_id, $tenant->id, 'the holder is the studio the use happened in';
    like $e1->entitlement_id, qr/\A[0-9a-f-]{36}\z/, 'it has an entitlement';
    is $e1->entitlement_id, $solo->{entitlement}->id, 'the Solo entitlement the studio accepted';
    is $e1->reason, undef, 'so there is no reason';
    is $e1->quantity, 1, 'quantity defaults to 1';
    is_deeply $e1->labels, { workflow => $slug, counts_toward_allowance => JSON::PP::false }, 'labels are kept';
    my $e2 = Registry::DAO::MeteringEvent->record( $tdb, $args );
    is $e2->id, $e1->id, 'a replayed source returns the stored row';
    is scalar events_for( $db, source_id => $args->{source_id} )->@*, 1, 'and writes nothing';
};

subtest 'no grant: recorded with reason no_entitlement' => sub {
    my $e = Registry::DAO::MeteringEvent->record( $tdb, $use->( resource => 'new studio signup' ) );
    is $e->entitlement_id, undef, 'no entitlement';
    is $e->reason, 'no_entitlement', 'and why';
    ok defined $e->resource_id, 'the resource is known';
};

subtest 'no such resource: recorded with reason no_resource' => sub {
    my $e;
    lives_ok { $e = Registry::DAO::MeteringEvent->record( $tdb, $use->( resource => 'run:no-such-workflow' ) ) } 'does not throw';
    is $e->resource_id, undef, 'no resource';
    is $e->entitlement_id, undef, 'no entitlement';
    is $e->reason, 'no_resource', 'and why';
};

subtest 'in registry the holder is registry' => sub {
    my $e = Registry::DAO::MeteringEvent->record( $db, $use->( resource => 'email sending', meter_key => 'email_sends',
        source_kind => 'notification' ) );
    is $e->holder_tenant_id, $REGISTRY, 'the platform tenant';
    is $e->entitlement_id, '00000000-0000-0000-0004-000000000003', 'against Platform email sending';
};

subtest 'rows are append-only' => sub {
    Registry::DAO::MeteringEvent->record( $db, $use->() );
    throws_ok { $db->query('DELETE FROM registry.metering_events') } qr/append-only/, 'no delete';
    throws_ok { $db->query('UPDATE registry.metering_events SET quantity = 2') } qr/append-only/, 'no change of quantity';
    lives_ok  { $db->query( 'UPDATE registry.metering_events SET stripe_report_error = ?', 'x' ) } 'a stripe stamp may change';
    throws_ok { $db->query('TRUNCATE registry.metering_events') } qr/append-only/, 'no truncate';
    my $id = $uuid->();
    $db->insert( 'registry.metering_events', { holder_tenant_id => $REGISTRY, meter_key => 'tenant_signups',
        source_kind => 'tenant', source_id => $id, reason => 'no_resource', quantity => 1,
        stripe_reported_at => '2026-01-01 00:00:00+00' } );
    throws_ok { $db->query( 'UPDATE registry.metering_events SET stripe_reported_at = now() WHERE source_id = ?', $id ) }
        qr/stripe_reported_at/, 'a stripe report cannot change once set';
    throws_ok { $db->query( 'UPDATE registry.metering_events SET stripe_reported_at = NULL WHERE source_id = ?', $id ) }
        qr/stripe_reported_at/, 'nor be cleared';
    lives_ok { $db->query( 'UPDATE registry.metering_events SET stripe_reported_at = stripe_reported_at, stripe_report_error = ? WHERE source_id = ?', 'y', $id ) }
        'other stamps may still change beside it';
};

subtest 'record joins the caller transaction' => sub {
    my $count = sub { $db->query('SELECT count(*) FROM registry.metering_events')->array->[0] };
    my $before = $count->();
    my $tx = $tdb->begin;
    Registry::DAO::MeteringEvent->record( $tdb, $use->() );
    is $count->(), $before, 'not visible outside the open transaction';
    undef $tx;    # rolled back
    is $count->(), $before, 'a rollback leaves no row';
};

subtest 'registry holds new studio signup to itself' => sub {
    ok Registry::DAO::Tenant->holds( $db, $REGISTRY, 'new studio signup' ), 'holds it';
    ok !Registry::DAO::Tenant->holds( $db, $tenant->id, 'new studio signup' ), 'a studio does not';
};

subtest 'a quantity of zero is refused' => sub {
    throws_ok { Registry::DAO::MeteringEvent->record( $db, $use->( quantity => 0 ) ) } qr/metering_events_quantity_check/, 'refused';
};

subtest 'a backfilled row cannot carry a stripe report' => sub {
    my %row = ( holder_tenant_id => $REGISTRY, meter_key => 'tenant_signups', source_kind => 'tenant',
                reason => 'no_resource', backfilled => 1, quantity => 1 );
    throws_ok { $db->insert( 'registry.metering_events', { %row, source_id => $uuid->(), stripe_reported_at => \'now()' } ) }
        qr/metering_events_backfilled_unreported/, 'refused';
    lives_ok { $db->insert( 'registry.metering_events', { %row, source_id => $uuid->() } ) } 'backfilled and unreported is fine';
};

done_testing;
