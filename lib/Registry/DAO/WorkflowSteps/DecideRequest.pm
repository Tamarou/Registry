# ABOUTME: entitlement-decision step: an admin approves or declines one pending refund or change request, once.
# ABOUTME: The winner tells the payer and the admins and names the parked run to continue; a loser is told who decided.
# ABOUTME: The same page finishes a change that Registry could not (UnfinishedChange): have it try again, or say that the refund was made by hand.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::DecideRequest :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use Registry::DAO::Entitlement;
    use Registry::DAO::EntitlementRequest;
    use Registry::DAO::Notification;
    use Registry::DAO::UnfinishedChange;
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

    # Why $request cannot be decided now, or nothing: decided already (and by whom), its booking
    # ended, or the run it would resume is not waiting any more.
    sub refusal ( $class, $db, $request ) {
        if ( $request->{state} =~ /\A(?:approved|declined)\z/ ) {
            my $by = $request->{decided_by} && Registry::DAO::User->find( $db, { id => $request->{decided_by} } );
            return 'This request was already decided by ' . ( $by ? $by->name || $by->username : 'another admin' );
        }
        my $entitlement = Registry::DAO::Entitlement->find( $db, { id => $request->{entitlement_id} } );
        return 'This booking has ended; nothing to decide' unless $entitlement && $entitlement->state eq 'active';
        return 'This request is no longer waiting on anything; nothing to decide' if $request->{state} eq 'moot';
        my $parked = Registry::DAO::WorkflowRun->find( $db, { id => $request->{workflow_run_id} } );
        my $key    = $BOOKING_KEY{ $request->{kind} } // '';
        return 'The run waiting on this request has finished; nothing to decide'
            unless $parked && !$parked->completed($db) && ( $parked->data->{$key} // '' ) eq $request->{entitlement_id};
        return undef;
    }

    # What the page shows for $request: the request, why it cannot be decided (if it cannot), and
    # the policy words. Handed back through the step's result, so no state of the run decides it.
    method _page ( $db, $request, @more ) {
        my $entitlement = Registry::DAO::Entitlement->find( $db, { id => $request->{entitlement_id} } );
        my $version = $entitlement && $entitlement->offer_version($db);
        return {
            request => $request,
            refusal => $self->refusal( $db, $request ),
            policy  => $version ? ( $version->policies->{ $request->{kind} } // {} ) : {},
            @more,
        };
    }

    # The request named by the link, with what an admin reads to decide it; with none named, the
    # queue of pending requests. Only the URL names it: nothing the run remembers does.
    method prepare_template_data ( $db, $run, $params = {} ) {
        $db = $db->db if $db isa Registry::DAO;
        return $self->_change_page( $db, $params->{change} ) if defined $params->{change};
        my $request = _request( $db, $params->{request_id} )
            or return {
                stopped => Registry::DAO::UnfinishedChange->halted($db),
                request => undef,
                # Requests whose booking has ended have nothing to decide: they leave the queue, and
                # the runs waiting on them are named for the controller to queue.
                resume_run_ids => Registry::DAO::EntitlementRequest->moot_ended($db),
                queue          => Registry::DAO::EntitlementRequest->pending($db),
            };
        return $self->_page( $db, $request );
    }

    # What the page shows of the change of run $id: that change, or that there is none.
    method _change_page ( $db, $id, @more ) {
        return { request => undef, change => Registry::DAO::UnfinishedChange->described( $db, $id ) // { state => 'unknown' }, @more };
    }

    # An admin's choice for a change that Registry could not finish. What stands in the way is said on the page.
    method _finish_change ( $db, $form ) {
        my $id     = $form->{change};
        my $choice = $form->{choice} // '';
        my $known  = Registry::DAO::UnfinishedChange->described( $db, $id );
        my $answer = sub ( $no, $as = '' ) {
            return { decision_state => $as, decision_run_id => $known->{id} } unless $no;
            return { stay => 1, step_outcome => 'refused', template_data => $self->_change_page( $db, $id,
                errors => [ $no->{wrong} ], tick => $no->{ask} // '', others => $no->{others} // [] ) };
        };
        return $answer->( { wrong => 'Choose a change to finish' } ) unless $known;
        my @not_this = grep { !ref && length } split /,/, ref $form->{not_this} ? '' : $form->{not_this} // '';
        return Registry::DAO::UnfinishedChange->try_again( $db, $id, \@not_this )->then( sub ($no) { $answer->( $no, 'trying' ) } ) if $choice eq 'again';
        return Registry::DAO::UnfinishedChange->given_back( $db, $id, { map { $_ => $form->{$_} ? 1 : 0 } qw( sure included ) } )
            ->then( sub ($no) { $answer->( $no, 'given_back' ) } ) if $choice eq 'given_back';
        return $answer->( { wrong => 'Choose what to do' } );
    }

    # Only a posted form gets here: opening the page (open) reads nothing from the request.
    method process ( $db, $form_data, $run = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        return $self->_finish_change( $db, $form_data ) if defined $form_data->{change};
        my $request = _request( $db, $form_data->{request_id} );
        # Handed back on the page, never flashed to a redirect: the redirect would lose which request this was.
        my sub again ( @errors ) {
            my $now = $request && _request( $db, $request->{id} );    # as it stands now, not as it was read
            return { stay => 1, step_outcome => 'refused', template_data => $now
                ? $self->_page( $db, $now, errors => \@errors )
                : { request => undef, queue => Registry::DAO::EntitlementRequest->pending($db), errors => \@errors } };
        }
        return again('Choose a request to decide') unless $request;

        my $decision = $form_data->{decision};
        return again('Choose approve or decline') unless defined $decision && !ref $decision && $decision =~ /\A(?:approve|decline)\z/;
        my $note = $form_data->{note};
        $note = defined $note && !ref $note ? trim($note) : '';
        return again('Say why you decline, so the family can be told') if $decision eq 'decline' && !length $note;
        my $admin = ( $run->data->{user} // {} )->{id} or return again('Sign in to decide a request');

        # Checked before the decision, so a request nothing can resume is left as it was.
        if ( my $refusal = $self->refusal( $db, $request ) ) {
            # Nothing can decide a pending request that is refused, so it stops holding the booking's slot;
            # a run still waiting on it is queued to find that out.
            my $pending = Registry::DAO::EntitlementRequest->find( $db, { id => $request->{id} } );
            my $moot    = $request->{state} eq 'pending' && $pending->moot($db);
            my $waiting = $moot && $refusal =~ /booking has ended/;
            return { stay => 1, step_outcome => 'refused', template_data => $self->_page( $db, _request( $db, $request->{id} ),
                ( $waiting ? ( resume_run_id => $request->{workflow_run_id} ) : () ) ) };
        }

        my $to = $decision eq 'approve' ? 'approved' : 'declined';
        # One transaction: a decision whose notice cannot be written is not taken, so a decided
        # request always has its run queued by the controller and its family told.
        my $tx = $db->begin;
        my $taken = Registry::DAO::EntitlementRequest->find( $db, { id => $request->{id} } )
            ->decide( $db, $to, $admin, length $note ? $note : undef );
        return again() unless $taken;

        $self->_notify( $db, $request, $to, $note, $admin );
        $tx->commit;
        return { decision_state => $to, decision_run_id => $request->{workflow_run_id} };
    }

    # The run to continue now the request is decided; the controller queues it once the step has settled.
    method parked_run ($result) { $result->{decision_run_id} // ( $result->{template_data} // {} )->{resume_run_id} }

    # Where the payer finishes an approved change: the run's own pay step.
    method _pay_link ( $db, $run_id ) {
        my $run = Registry::DAO::WorkflowRun->find( $db, { id => $run_id } ) or return undef;
        return ( $ENV{BASE_URL} // '' ) . '/' . $run->workflow($db)->slug . "/$run_id/pay";
    }

    # The payer and the admins hear the outcome, once: only the decision that was taken gets here.
    method _notify ( $db, $request, $to, $note, $admin ) {
        my $entitlement = Registry::DAO::Entitlement->find( $db, { id => $request->{entitlement_id} } );
        my $child = $request->{child_name} // 'the child';
        my $what  = "a $request->{kind} for $child in $request->{offer_name}";
        my $by    = Registry::DAO::User->find( $db, { id => $admin } );
        my $says  = length $note ? ": $note" : '';
        # An approved change that owes money waits for its payer at pay: the email links the run there.
        my $pay = $to eq 'approved' && $request->{kind} eq 'change' && ( $request->{outcome}{charge_cents} // 0 ) > 0
            ? $self->_pay_link( $db, $request->{workflow_run_id} ) : undef;
        my $meta  = { entitlement_request_id => $request->{id}, entitlement_id => $request->{entitlement_id} };
        my $mail  = { %$meta, pay_link => $pay // '' };
        # A subject is one line: a name's or the note's own line breaks would otherwise end it.
        my $line = sub ($text) { $text =~ s/\s+/ /gr };

        # A change belongs to whoever asked for it (the run's person, who can open its pay link); a refund is told
        # to the booking's payer.
        my $payer = $request->{kind} eq 'change' ? $request->{requested_by}
            : $entitlement->payer_user_id // $entitlement->holder_user_id;
        if ($payer) {
            Registry::DAO::Notification->create( $db, {
                user_id => $payer, type => 'general', channel => 'email',
                subject => $line->( "Your request for $what was " . ( $to eq 'approved' ? 'approved' : "declined$says" ) ),
                message => $to eq 'approved'
                    ? "The tenant approved your request for $what." . ( length $note ? " They wrote: $note" : '' )
                        . ( $pay ? " Pay what it costs to finish the change: $pay" : '' )
                    : "The tenant declined your request for $what$says",
                metadata => $mail } );
        }
        Registry::DAO::Notification->alert_admins( $db,
            $line->("The request for $what was $to"),
            ( $by ? $by->name || $by->username : 'An admin' ) . " $to the request for $what$says", $meta );
    }
}

1;
