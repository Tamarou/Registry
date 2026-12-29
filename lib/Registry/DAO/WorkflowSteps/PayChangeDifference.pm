# ABOUTME: entitlement-change step: charges what the change owes (its fee, and any dearer price's difference) as a one-time payment.
# ABOUTME: Re-checks the person may change the booking before any charge; a zero charge owes nothing and is passed through.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PayChangeDifference :isa(Registry::DAO::WorkflowSteps::OneTimePayment) {
    use Registry::DAO::Entitlement;
    use Registry::DAO::EntitlementRequest;
    use Registry::PriceOps::Hold;
    use Registry::DAO::WorkflowSteps::ChooseChangeTarget;

    method process ( $db, $form_data, $run = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        return {} if Registry::DAO::WorkflowSteps::ChooseChangeTarget->called_off( $run->data );
        # Before the checks below, so a return after the driver moved on is sent on.
        if ( my $moved = $self->moved_on( $db, $run ) ) { return $moved }
        my $change = $run->data->{change_hold};
        my $entitlement = ref $change eq 'HASH' && !ref $change->{entitlement_id}
            && Registry::DAO::Entitlement->find( $db, { id => $change->{entitlement_id} } );
        return { stay => 1, errors => ['Choose an occurrence to change to'] } unless $entitlement;
        my $user = $run->data->{user};
        if ( my $refusal = Registry::DAO::WorkflowSteps::ChooseChangeTarget->stranger( $entitlement, $user ) ) {
            return { stay => 1, errors => [$refusal] };
        }
        return {} unless $change->{charge_cents};
        my $payer = Registry::DAO::WorkflowSteps::ChooseChangeTarget->payer_id($entitlement)
            or return { stay => 1, errors => ['This booking has no family to bill for the change'] };
        # An approved change's payer comes when the email is read, which may be after the hold the
        # driver placed ran out: a fresh one is taken, checked as hold-target checks it, at the price quoted.
        if ( !defined $form_data->{payment_intent_id} && $self->_hold_lapsed( $db, $run ) ) {
            my $hold = $self->workflow($db)->get_step( $db, { slug => 'hold-target' } )->rehold( $db, $run );
            return $self->_refuse_after_retiring( $db, $run, $hold ) if $hold->{change_refused};
            return $hold if %$hold;
        }
        # The booking's family pays, even when staff or an admin run the change for them.
        $run->update_data( $db, { payment_user_id => $payer } );
        return $self->SUPER::process( $db, $form_data, $run );
    }

    # The run is to end refused, but its charge may be open at Stripe, where the old card form could still
    # pay it (nobody would then move the booking or be told). Its intent is cancelled first; one that
    # succeeded meanwhile is settled and the run goes on through complete-change's late-payment path,
    # and one still settling is waited for.
    method _refuse_after_retiring ( $db, $run, $refusal ) {
        my $payment = $self->_run_payment( $db, $run );
        return $refusal unless $payment && defined $payment->stripe_payment_intent_id
            && ( $payment->status eq 'pending' || $payment->status eq 'processing' );
        return $self->_retire_intent( $db, $run, $payment, 1 )->then(
            sub ($paid) { $paid ? {} : $refusal },
            sub ($why)  { $self->_stay( errors => [ $self->_in_plain_words( $run, $why,
                'Your earlier payment could not be checked just now. Nothing more has been charged. Wait a moment, then press Pay again.' ) ] ) },
        );
    }

    # An approved change run whose payment is not made and whose hold is no longer live.
    method _hold_lapsed ( $db, $run ) {
        my $owed = $run->data->{owed_payment};
        my $id   = ref $owed eq 'HASH' ? $owed->{hold_id} : undef;
        return 0 unless defined $id && !ref $id && !$self->_paid( $db, $run );
        # A payment still settling is waited for, never refused over: it may yet be paid.
        my $open = $self->_run_payment( $db, $run );
        return 0 if $open && $open->status eq 'processing';
        my $asked = Registry::DAO::EntitlementRequest->for_run( $db, $run->id );
        return 0 unless $asked && $asked->state eq 'approved';
        my $live = Registry::PriceOps::Hold->live_sql('holds');
        return !$db->query( "SELECT $live FROM holds WHERE id = ? AND workflow_run_id = ?", $id, $run->id )->array->[0];
    }

    # The payment names how much of it is the change fee, which is not part of
    # what the place costs: Entitlement->paid_cents leaves it out.
    method open_or_create_payment ( $db, $run, $row ) {
        $row->{metadata}{change_fee_cents} = $run->data->{change_hold}{fee_cents} // 0;
        return $self->SUPER::open_or_create_payment( $db, $run, $row );
    }

    # A change that was refused or declined is finished at done; a card form's late return to pay must not
    # take it back (see WorkflowRun::process).
    method keeps_finished_run ($run) { Registry::DAO::WorkflowSteps::ChooseChangeTarget->called_off( $run->data ) }

    # Nothing to ask on a zero charge, so the controller passes this step through.
    method nothing_to_ask ( $db, $run ) {
        return 1 if Registry::DAO::WorkflowSteps::ChooseChangeTarget->called_off( $run->data );
        my $change = $run->data->{change_hold};
        return ref $change eq 'HASH' && !$change->{charge_cents};
    }
}

1;
