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
        return { stay => 1, errors => ['Choose one of the listed occurrences'] } unless defined $want && !ref $want;
        my $listed = $choose->listed( $db, $entitlement );
        # The page after this one names the place from the list.
        return { change_destination_id => $want, change_again => undef, change_targets => $listed } if grep { $_->{id} eq $want } @$listed;

        # Listed when the page was opened, or a place that this booking may move to when there is room.
        my ($name)  = map { $_->{name} } grep { $_->{id} eq $want } ( $run->data->{change_targets} // [] )->@*;
        my ($place) = grep { $_->id eq $want } map { $_->{resource} } $entitlement->change_targets($db)->@*;
        $name //= $place && $place->name;
        return { stay => 1, errors => ['Choose one of the listed occurrences'] } unless defined $name;
        my $why = $place && $place->on_sale($db) ? "$name has no room now." : "$name can no longer be chosen.";
        return { stay => 1, errors => [ @$listed ? "$why Choose another place." : $why ] };
    }

    # The places as they are now, also on a page that is opened again.
    method prepare_template_data ( $db, $run, $params = {} ) {
        my $id = $run->data->{change_entitlement_id};
        my $entitlement = defined $id && !ref $id && Registry::DAO::Entitlement->find( $db, { id => $id } ) or return $run->data;
        return { $run->data->%*, change_targets => Registry::DAO::WorkflowSteps::ChooseChangeTarget->listed( $db, $entitlement ) };
    }
}

1;
