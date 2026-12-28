# ABOUTME: entitlement-refund and entitlement-change step: the run waits here while its request is pending, and goes on once an admin has decided.
# ABOUTME: Approved writes <kind>_approved; declined writes <kind>_declined with the note. Only a request for this run's booking counts.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::AwaitApproval :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use Registry::DAO::Entitlement;
    use Registry::DAO::EntitlementRequest;
    use Registry::DAO::WorkflowSteps::ChooseChangeTarget;

    # Asked (and the page shown) only while a request is pending.
    method nothing_to_ask ( $db, $run ) {
        my $request = Registry::DAO::EntitlementRequest->for_run( $db, $run->id );
        return !( $request && $request->state eq 'pending' );
    }

    method prepare_template_data ( $db, $run, $params = {} ) {
        return { request => scalar Registry::DAO::EntitlementRequest->for_run( $db, $run->id ) };
    }

    # A change run names its booking as change_entitlement_id, a refund run as refund_entitlement_id.
    sub _kind ($data) { exists $data->{change_entitlement_id} ? 'change' : 'refund' }

    method process ( $db, $form_data, $run = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        my $data = $run->data;
        my $kind = _kind($data);
        # Refused or approved by the policy itself: no request was made.
        return {} if $data->{"${kind}_refused"} || $data->{"${kind}_approved"};

        my $request = Registry::DAO::EntitlementRequest->for_run( $db, $run->id );
        return { stay => 1, errors => ["This $kind has no request awaiting approval"] } unless $request;
        # open accepts any run with any entitlement: the run is resumed only by
        # a request about the booking it asked for, or it would carry another child's outcome on.
        return { stay => 1, errors => ["This request is not for this run's booking"] }
            unless $request->kind eq $kind && ( $data->{"${kind}_entitlement_id"} // '' ) eq $request->entitlement_id;
        # Nor by a request about another place than the one the run now asks to go to.
        return { stay => 1, errors => ["This request is not for the place this run asks for"] }
            if $kind eq 'change' && ( $request->outcome->{target_occurrence_id} // '' ) ne ( ( $data->{change_outcome} // {} )->{target_occurrence_id} // '' );

        my $booking = Registry::DAO::Entitlement->find( $db, { id => $request->entitlement_id } );
        if ( $request->state eq 'pending' ) {
            # A booking that ended while the request waited has nothing left to decide.
            $request->moot($db) if !$booking || $booking->state ne 'active';
        }
        return { stay => 1 } if $request->state eq 'pending';
        return { "${kind}_refused" => 'This booking ended before the tenant decided, so nothing was ' . ( $kind eq 'change' ? 'moved.' : 'refunded.' ) }
            if $request->state eq 'moot';
        return { "${kind}_declined" => $request->note // '' } if $request->state eq 'declined';
        # A payment that fell behind while it waited is refused as it would have been at the start; the
        # window is judged when it was asked, not when an admin got to it.
        return { change_refused => 'This booking has ended and cannot be changed' } if $kind eq 'change' && !$booking;
        if ( $kind eq 'change' && ( my $refusal = Registry::DAO::WorkflowSteps::ChooseChangeTarget->refusal( $db, $booking, $request->created_at ) ) ) {
            return { change_refused => $refusal };
        }
        return { "${kind}_approved" => 1 };
    }
}

1;
