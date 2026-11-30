# ABOUTME: entitlement-refund step: the run waits here while its request is pending, and goes on once an admin has decided.
# ABOUTME: Approved writes refund_approved; declined writes refund_declined with the note. Only a request for this run's booking counts.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::AwaitApproval :isa(Registry::DAO::WorkflowStep) {
    use Registry::DAO::Entitlement;
    use Registry::DAO::EntitlementRequest;

    # Asked (and the page shown) only while a request is pending.
    method nothing_to_ask ( $db, $run ) {
        my $request = Registry::DAO::EntitlementRequest->for_run( $db, $run->id );
        return !( $request && $request->state eq 'pending' );
    }

    method prepare_template_data ( $db, $run, $params = {} ) {
        return { request => scalar Registry::DAO::EntitlementRequest->for_run( $db, $run->id ) };
    }

    method process ( $db, $form_data, $run = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        my $data = $run->data;
        # Refused or approved by the policy itself: no request was made.
        return {} if $data->{refund_refused} || $data->{refund_approved};

        my $request = Registry::DAO::EntitlementRequest->for_run( $db, $run->id );
        return { stay => 1, errors => ['This refund has no request awaiting approval'] } unless $request;
        # open accepts any run with any entitlement: the run is resumed only by
        # a request about the booking it asked for, or it would carry another child's outcome on.
        return { stay => 1, errors => ["This request is not for this run's booking"] }
            unless $request->kind eq 'refund' && ( $data->{refund_entitlement_id} // '' ) eq $request->entitlement_id;

        if ( $request->state eq 'pending' ) {
            # A booking that ended while the request waited has nothing left to decide.
            my $booking = Registry::DAO::Entitlement->find( $db, { id => $request->entitlement_id } );
            $request->moot($db) if !$booking || $booking->state ne 'active';
        }
        return { stay => 1 } if $request->state eq 'pending';
        return { refund_refused => 'This booking ended before the studio decided, so nothing was refunded.' }
            if $request->state eq 'moot';
        return { refund_declined => $request->note // '' } if $request->state eq 'declined';
        return { refund_approved => 1 };
    }
}

1;
