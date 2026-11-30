# ABOUTME: entitlement-change step: charges what the change owes (its fee, and any dearer price's difference) as a one-time payment.
# ABOUTME: Re-checks the person may change the booking before any charge; a zero charge owes nothing and is passed through.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PayChangeDifference :isa(Registry::DAO::WorkflowSteps::OneTimePayment) {
    use Registry::DAO::Entitlement;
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
        # The booker-only fee rule (shortcut in ChooseChangeTarget::fee_refusal),
        # again here as a backstop to the hold step's check.
        if ( my $refusal = Registry::DAO::WorkflowSteps::ChooseChangeTarget->fee_refusal(
                $entitlement, $user, $change->{charge_cents} ) ) {
            return { stay => 1, errors => [$refusal] };
        }
        # Whoever pays is the one paying now: the booker (see fee_refusal).
        $run->update_data( $db, { user_id => $user->{id} } );
        return $self->SUPER::process( $db, $form_data, $run );
    }

    # The payment names how much of it is the change fee, which is not part of
    # what the place costs: Entitlement->paid_cents leaves it out.
    method open_or_create_payment ( $db, $run, $row ) {
        $row->{metadata}{change_fee_cents} = $run->data->{change_hold}{fee_cents} // 0;
        return $self->SUPER::open_or_create_payment( $db, $run, $row );
    }

    # Nothing to ask on a zero charge, so the controller passes this step through.
    method nothing_to_ask ( $db, $run ) {
        return 1 if Registry::DAO::WorkflowSteps::ChooseChangeTarget->called_off( $run->data );
        my $change = $run->data->{change_hold};
        return ref $change eq 'HASH' && !$change->{charge_cents};
    }
}

1;
