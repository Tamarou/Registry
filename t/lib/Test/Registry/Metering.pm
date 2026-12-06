# ABOUTME: Test helpers for the metering ledger: reading recorded events back with their resource name.
# ABOUTME: Test-only, so nothing here reaches lib/.
use 5.42.0;
use warnings;

package Test::Registry::Metering;

use Exporter 'import';
our @EXPORT_OK = qw( events_for signups_at backfilled_event next_day );

# events_for($db, %filter) -> [ hashref ]: metering_events rows whose columns
# equal %filter (all of them when empty), each with resource_name from
# registry.resources, oldest first.
sub events_for ( $db, %filter ) {
    $db = $db->db if $db isa Registry::DAO;
    my @cols = sort keys %filter;
    die "events_for: not a column name: $_" for grep { !/\A[a-z_]+\z/ } @cols;
    my $where = join ' AND ', map { "e.$_ = ?" } @cols;
    return $db->query( 'SELECT e.*, r.name AS resource_name FROM registry.metering_events e
                          LEFT JOIN registry.resources r ON r.id = e.resource_id'
        . ( $where ? " WHERE $where" : '' ) . ' ORDER BY e.occurred_at, e.id', @filter{@cols} )->expand->hashes->to_array;
}

# signups_at($db, $when, $n) -> [ source ids ]: $n studio signups recorded through
# record() as having happened at $when (any timestamptz text), registry's own use.
sub signups_at ( $db, $when, $n ) {
    $db = $db->db if $db isa Registry::DAO;
    require Registry::DAO::MeteringEvent;
    return [ map {
        my $id = $db->query('SELECT gen_random_uuid()::text')->array->[0];
        Registry::DAO::MeteringEvent->record( $db, { meter_key => 'tenant_signups', resource => 'new studio signup',
            source_kind => 'tenant', source_id => $id, occurred_at => $when } );
        $id } 1 .. $n ];
}

# backfilled_event($db, $slug, $meter_key, $resource_name) -> the id of a backfilled,
# ungranted event of tenant $slug, which record cannot make.
sub backfilled_event ( $db, $slug, $meter_key, $resource_name ) {
    $db = $db->db if $db isa Registry::DAO;
    return $db->query( q{
        INSERT INTO registry.metering_events
            (holder_tenant_id, resource_id, reason, meter_key, quantity, source_kind, source_id, backfilled)
        SELECT t.id, r.id, 'no_entitlement', ?, 1, 'notification', gen_random_uuid(), true
          FROM registry.tenants t, registry.resources r WHERE t.slug = ? AND r.name = ?
        RETURNING id }, $meter_key, $slug, $resource_name )->array->[0];
}

# next_day($db): it is tomorrow. Today's signups are yesterday's: one New York calendar day back (a day, not
# 24 hours, so a clock change cannot keep them on one date). The ledger is append-only, so the trigger that
# says so is lifted for this one test-only change, in one transaction so a failure puts it back.
sub next_day ($db) {
    $db = $db->db if $db isa Registry::DAO;
    my $tx = $db->begin;
    $db->query('ALTER TABLE registry.metering_events DISABLE TRIGGER metering_events_append_only');
    $db->query( q{UPDATE registry.metering_events
                     SET occurred_at = ((occurred_at AT TIME ZONE 'America/New_York') - interval '1 day') AT TIME ZONE 'America/New_York'
                   WHERE meter_key = 'tenant_signups'} );
    $db->query('ALTER TABLE registry.metering_events ENABLE TRIGGER metering_events_append_only');
    $tx->commit;
}

1;
