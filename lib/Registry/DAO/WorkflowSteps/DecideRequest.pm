# ABOUTME: entitlement-decision step: an admin approves or declines one pending refund or change request, once.
# ABOUTME: The winner tells the payer and the admins and names the parked run to continue; a loser is told who decided.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::DecideRequest :isa(Registry::DAO::WorkflowStep) {
    use Registry::DAO::Entitlement;
    use Registry::DAO::EntitlementRequest;
    use Registry::DAO::Notification;
    use Registry::DAO::User;
    use Registry::DAO::WorkflowRun;

    # The run key naming the booking each kind of request is about; a parked run is
    # resumed only for a request about the booking it asked for.
    my %BOOKING_KEY = ( refund => 'refund_entitlement_id', change => 'change_entitlement_id' );
    my $UUID = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;

    sub _request ( $db, $id ) {
        return undef unless defined $id && !ref $id && $id =~ $UUID;
        return Registry::DAO::EntitlementRequest->described( $db, $id );
    }

    # Why $request cannot be decided now, or nothing: decided already (and by whom),
    # its booking ended, or the run it would resume is not waiting any more.
    sub refusal ( $class, $db, $request ) {
        if ( $request->{state} ne 'pending' ) {
            my $by = $request->{decided_by} && Registry::DAO::User->find( $db, { id => $request->{decided_by} } );
            return 'This request was already decided by ' . ( $by ? $by->name || $by->username : 'another admin' );
        }
        my $entitlement = Registry::DAO::Entitlement->find( $db, { id => $request->{entitlement_id} } );
        return 'This booking has ended; nothing to decide' unless $entitlement && $entitlement->state eq 'active';
        my $parked = Registry::DAO::WorkflowRun->find( $db, { id => $request->{workflow_run_id} } );
        my $key    = $BOOKING_KEY{ $request->{kind} } // '';
        return 'The run waiting on this request has finished; nothing to decide'
            unless $parked && !$parked->completed($db) && ( $parked->data->{$key} // '' ) eq $request->{entitlement_id};
        return undef;
    }

    # The request named by the link (or the run's own, once chosen), with what an admin reads
    # to decide it; with none named, the queue of pending requests.
    method prepare_template_data ( $db, $run, $params = {} ) {
        $db = $db->db if $db isa Registry::DAO;
        my $request = _request( $db, $params->{request_id} // $run->data->{decision_request_id} )
            or return { request => undef, queue => Registry::DAO::EntitlementRequest->pending($db) };
        my $entitlement = Registry::DAO::Entitlement->find( $db, { id => $request->{entitlement_id} } );
        my $version = $entitlement && $entitlement->offer_version($db);
        return {
            request => $request,
            refusal => $self->refusal( $db, $request ),
            policy  => $version ? ( $version->policies->{ $request->{kind} } // {} ) : {},
        };
    }

    method process ( $db, $form_data, $run = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        my $request = _request( $db, $form_data->{request_id} // $run->data->{decision_request_id} );
        my $decision = $form_data->{decision};
        return { stay => 1 } unless $request || defined $decision;
        return { stay => 1, errors => ['Choose a request to decide'] } unless $request;
        # Kept so the page after a refusal still shows this request.
        my %stay = ( stay => 1, decision_request_id => $request->{id} );
        return \%stay unless defined $decision;

        return { stay => 1, errors => ['Choose approve or decline'] }
            unless !ref $decision && $decision =~ /\A(?:approve|decline)\z/;
        my $note = $form_data->{note};
        $note = defined $note && !ref $note ? $note =~ s/\A\s+|\s+\z//gr : '';
        return { stay => 1, errors => ['Say why you decline, so the family can be told'] }
            if $decision eq 'decline' && !length $note;
        my $admin = ( $run->data->{user} // {} )->{id}
            or return { stay => 1, errors => ['Sign in to decide a request'] };

        # Checked before the decision, so a request nothing can resume is left as it was.
        return \%stay if $self->refusal( $db, $request );

        my $to = $decision eq 'approve' ? 'approved' : 'declined';
        my $taken = Registry::DAO::EntitlementRequest->find( $db, { id => $request->{id} } )
            ->decide( $db, $to, $admin, length $note ? $note : undef );
        return \%stay unless $taken;

        $self->_notify( $db, $request, $to, $note, $admin );
        return { decision_request_id => $request->{id}, decision_state => $to, decision_run_id => $request->{workflow_run_id} };
    }

    # The run to continue now the request is decided; the controller queues it once the step has settled.
    method parked_run ($result) { $result->{decision_run_id} }

    # The payer and the admins hear the outcome, once: only the decision that was taken gets here.
    method _notify ( $db, $request, $to, $note, $admin ) {
        my $entitlement = Registry::DAO::Entitlement->find( $db, { id => $request->{entitlement_id} } );
        my $child = $request->{child_name} // 'the child';
        my $what  = "a $request->{kind} for $child in $request->{offer_name}";
        my $by    = Registry::DAO::User->find( $db, { id => $admin } );
        my $says  = length $note ? ": $note" : '';
        my $meta  = { entitlement_request_id => $request->{id}, entitlement_id => $request->{entitlement_id} };

        if ( my $payer = $entitlement->payer_user_id // $entitlement->holder_user_id ) {
            Registry::DAO::Notification->create( $db, {
                user_id => $payer, type => 'general', channel => 'email',
                subject => "Your request for $what was " . ( $to eq 'approved' ? 'approved' : "declined$says" ),
                message => $to eq 'approved'
                    ? "The studio approved your request for $what." . ( length $note ? " They wrote: $note" : '' )
                    : "The studio declined your request for $what$says",
                metadata => $meta } );
        }
        Registry::DAO::Notification->alert_admins( $db,
            "The request for $what was $to",
            ( $by ? $by->name || $by->username : 'An admin' ) . " $to the request for $what$says", $meta );
    }
}

1;
