# ABOUTME: Test helper for the entitlement-change steps: names the destination a run chose, as choose-destination does.
# ABOUTME: Lets a test drive hold-target on its own, without walking choose-destination first.
use 5.42.0;
use warnings;

package Test::Registry::Change;

use Exporter 'import';
our @EXPORT_OK = qw( destined );

# destined($run, $db, $resource_id): $run, with $resource_id written as its change_destination_id.
sub destined ( $run, $db, $resource_id ) {
    $run->update_data( $db, { change_destination_id => $resource_id } );
    return $run;
}

1;
