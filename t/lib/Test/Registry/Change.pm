# ABOUTME: Test helpers for the entitlement-change steps: name the destination a run chose, and the payment a booking was bought with.
# ABOUTME: destined runs the real decide step, so a test can drive hold-target on its own without walking choose-destination first.
use 5.42.0;
use warnings;

package Test::Registry::Change;

use Exporter 'import';
our @EXPORT_OK = qw( destined paid_for );

use Registry::DAO::Payment;
use Registry::DAO::WorkflowSteps::DecideChange;

# destined($run, $db, $resource_id): $run, with $resource_id written as its change_destination_id,
# and the outcome decide wrote for it, as the walk's choose-destination and decide steps leave it.
# A move decide refuses leaves no outcome, as in the walk, and hold-target then refuses too.
sub destined ( $run, $db, $resource_id ) {
    $run->update_data( $db, { change_destination_id => $resource_id } );
    my $decided = Registry::DAO::WorkflowSteps::DecideChange->decide( $db, $run );
    $run->update_data( $db, $decided ) unless $decided->{errors};
    return $run;
}

# paid_for($db, $slug, $user_id, $cents): the payment_id and payment_share_cents of a settled
# $cents charge of $user_id on tenant $slug's account, to grant an entitlement bought with it.
sub paid_for ( $db, $slug, $user_id, $cents ) {
    state $n = 0;
    my $payment = Registry::DAO::Payment->create( $db, {
        user_id => $user_id, amount_cents => $cents, status => 'completed',
        stripe_payment_intent_id => 'pi_paid_for_' . $$ . '_' . ++$n,
        metadata => { tenant_slug => $slug },
    } );
    return ( payment_id => $payment->id, payment_share_cents => $cents );
}

1;
