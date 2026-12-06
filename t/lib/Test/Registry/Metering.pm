# ABOUTME: Test helpers for the metering ledger: reading recorded events back with their resource name.
# ABOUTME: Test-only, so nothing here reaches lib/.
use 5.42.0;
use warnings;

package Test::Registry::Metering;

use Exporter 'import';
our @EXPORT_OK = qw( events_for signups_at );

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

1;
