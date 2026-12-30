# ABOUTME: entitlement-change step: the person picks where the booking moves to, from the targets its change policy lists.
# ABOUTME: Writes the run's change_destination_id only if the choice is listed now; hold-target lists it again before any hold.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::ChooseChangeDestination :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use Registry::DAO::Entitlement;
    use Registry::DAO::WorkflowSteps::ChooseChangeTarget;

    method process ( $db, $form_data, $run = undef ) {
        my $choose = 'Registry::DAO::WorkflowSteps::ChooseChangeTarget';
        my $id     = $run->data->{change_entitlement_id};
        my $entitlement = defined $id && !ref $id && Registry::DAO::Entitlement->find( $db, { id => $id } );
        return { stay => 1, errors => ['Choose a booking to change'] } unless $entitlement;
        if ( my $refusal = $choose->stranger( $entitlement, $run->data->{user} ) // $choose->refusal( $db, $entitlement ) ) {
            return { stay => 1, errors => [$refusal] };
        }
        my $want = $form_data->{target_occurrence_id};
        return { stay => 1, errors => ['Choose one of the listed occurrences'] }
            unless defined $want && !ref $want
            && grep { $_->{resource}->id eq $want } $choose->targets( $db, $entitlement )->@*;
        return { change_destination_id => $want, change_again => undef };
    }
}

1;
