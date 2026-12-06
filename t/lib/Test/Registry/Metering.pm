# ABOUTME: Test helpers for the metering ledger: reading recorded events back with their resource name.
# ABOUTME: Test-only, so nothing here reaches lib/.
use 5.42.0;
use warnings;

package Test::Registry::Metering;

use Exporter 'import';
our @EXPORT_OK = qw( events_for );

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

1;
