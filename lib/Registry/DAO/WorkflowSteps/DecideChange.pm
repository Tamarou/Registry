# ABOUTME: entitlement-change step: decides what moving to the chosen place costs or returns, by the change policy's price_difference.
# ABOUTME: Writes the run's change_outcome from the stamped policy, what was paid so far and the target's price, never the form.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::DecideChange :isa(Registry::DAO::WorkflowStep) {
    use Registry::DAO::Entitlement;
    use Registry::DAO::OfferVersion;
    use Registry::DAO::WorkflowSteps::ChooseChangeTarget;

    method process ( $db, $form_data, $run = undef ) {
        my $decided = __PACKAGE__->decide( $db, $run );
        return $decided->{errors} ? { stay => 1, errors => $decided->{errors} } : $decided;
    }

    # What the run's move owes or returns, { change_outcome => ... }, or { errors => [...] }:
    # the chosen place must still be listed. difference_cents is the target's price for the
    # acceptances held less what the entitlement has paid so far; the fee is the one its
    # version stamped. A dearer target charges the difference; a cheaper one refunds it only
    # under charge_and_refund; same_price_only moves nowhere that costs a different price.
    sub decide ( $class, $db, $run ) {
        my $choose = 'Registry::DAO::WorkflowSteps::ChooseChangeTarget';
        my $id     = $run->data->{change_entitlement_id};
        my $entitlement = defined $id && !ref $id && Registry::DAO::Entitlement->find( $db, { id => $id } );
        return { errors => ['Choose a booking to change'] } unless $entitlement;
        if ( my $refusal = $choose->stranger( $entitlement, $run->data->{user} ) // $choose->refusal( $db, $entitlement ) ) {
            return { errors => [$refusal] };
        }
        my $want = $run->data->{change_destination_id};
        my ($listed) = grep { $_->{resource}->id eq ( $want // '' ) } $choose->targets( $db, $entitlement )->@*;
        return { errors => ['Choose one of the listed occurrences'] } unless $listed;
        my $outcome = $class->outcome( $db, $entitlement, $listed->{version} );
        return $outcome->{errors} ? $outcome : { change_outcome => { %$outcome, target_occurrence_id => $want } };
    }

    # { difference_cents, fee_cents, charge_cents, refund_cents, offer_version_id } for moving
    # $entitlement to a place sold at version $to, or { errors }. hold-target asks it again
    # and holds only a place whose outcome is the one decided.
    sub outcome ( $class, $db, $entitlement, $to ) {
        my $policy = $entitlement->offer_version($db)->policies->{change} // {};
        my $fee    = $policy->{fee_cents} // 0;
        # shortcut: an instalment entitlement is charged the fee alone and its difference is not
        # settled yet (Task 29 spreads it over the payments still to come); until then it moves at
        # whatever price. Upgrade when Task 29 lands.
        my $instalments = ( ( $entitlement->payment_plan($db) // {} )->{kind} // '' ) eq 'instalments';
        my $difference  = $instalments ? 0
            : $entitlement->acceptances($db) * $to->price_cents - $entitlement->paid_cents($db);
        my $mode = Registry::DAO::OfferVersion->price_difference_for($policy);
        return { errors => ['This booking can move only to the same price'] } if $mode eq 'same_price_only' && $difference;
        my $refund = $mode eq 'charge_and_refund' && $difference < 0 ? -$difference : 0;
        return {
            difference_cents => $difference,
            fee_cents        => $fee,
            charge_cents     => $fee + ( $difference > 0 ? $difference : 0 ),
            refund_cents     => $refund,
            offer_version_id => $to->id,
        };
    }

    # What the page shows: the outcome if the move can be made, otherwise why not.
    method prepare_template_data ( $db, $run, $params = {} ) {
        my $decided = __PACKAGE__->decide( $db, $run );
        my %data    = %{ $run->data || {} };
        delete $data{change_outcome};
        return { %data, $decided->%* };
    }
}

1;
