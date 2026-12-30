# ABOUTME: entitlement-change step: decides what moving to the chosen place costs or returns, by the change policy's price_difference.
# ABOUTME: Writes the run's change_outcome from the stamped policy, what was paid so far and the target's price, never the form.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::DecideChange :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use List::Util ();
    use Registry::DAO::Entitlement;
    use Registry::DAO::EntitlementRequest;
    use Registry::DAO::OfferVersion;
    use Registry::DAO::Payment;
    use Registry::PriceOps::Instalments ();
    use Registry::DAO::WorkflowSteps::ChooseChangeTarget;

    method process ( $db, $form_data, $run = undef ) {
        return Registry::DAO::WorkflowSteps::ChooseChangeTarget->another_place( $db, $run ) if $form_data->{choose_again};
        my $decided = __PACKAGE__->decide( $db, $run );
        return { stay => 1, errors => $decided->{errors} } if $decided->{errors};

        my $entitlement = Registry::DAO::Entitlement->find( $db, { id => $run->data->{change_entitlement_id} } );
        my $policy      = $entitlement->offer_version($db)->policies->{change} // {};
        return { %$decided, change_approved => 1 } unless Registry::DAO::OfferVersion->approval_for($policy) eq 'required';

        # Asked twice (a double submit), the run keeps the request it has; the place it asked about
        # stays the place an admin approves.
        if ( my $asked = Registry::DAO::EntitlementRequest->for_run( $db, $run->id ) ) {
            return { stay => 1, errors => ['A request for another place is already with the tenant'] }
                if ( $asked->outcome->{target_occurrence_id} // '' ) ne $decided->{change_outcome}{target_occurrence_id};
            return $decided;
        }
        try {
            Registry::DAO::EntitlementRequest->open( $db, {
                entitlement_id => $entitlement->id, kind => 'change', workflow_run_id => $run->id,
                outcome => $decided->{change_outcome}, requested_by => $run->data->{user}{id} } );
        }
        catch ($e) {
            die $e unless ref $e && $e isa Registry::DAO::Entitlement::Refused;
            return { stay => 1, errors => [ $e->message =~ s/\s+\z//r ] };
        }
        return $decided;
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
        my $outcome = $class->outcome( $db, $entitlement, $listed->{version}, $want );
        return $outcome->{errors} ? $outcome : { change_outcome => { %$outcome, target_occurrence_id => $want } };
    }

    # The version a move of $entitlement to a place sold at $to, in resource $resource_id, is stamped
    # with: its own when it buys that place (a move in place), otherwise $to (a transfer).
    sub stamped ( $class, $db, $entitlement, $to, $resource_id ) {
        my $own = $entitlement->offer_version($db);
        return $to->offer_id eq $own->offer_id && $own->buys( $db, $resource_id ) ? $own : $to;
    }

    # { difference_cents, fee_cents, charge_cents, refund_cents, offer_version_id } for moving
    # $entitlement to the place $resource_id sold at version $to, or { errors }. The price is the
    # stamped version's. hold-target asks it again and holds only a place whose outcome is the one
    # decided. A move under its own version has no difference, however its price was refunded or
    # discounted since, so a goodwill refund neither blocks nor recharges a reschedule.
    sub outcome ( $class, $db, $entitlement, $to, $resource_id ) {
        $to = $class->stamped( $db, $entitlement, $to, $resource_id );
        my $policy = $entitlement->offer_version($db)->policies->{change} // {};
        my $fee    = $policy->{fee_cents} // 0;
        # A move to another version's place on instalments is settled against the instalments still to
        # come, not charged now: only the fee is. What it owes is the target's total on the plan it
        # would be paid by, less what the chain has paid and still owes of its own.
        my $instalments = ( ( $entitlement->payment_plan($db) // {} )->{kind} // '' ) eq 'instalments';
        my $moving      = $to->id ne $entitlement->offer_version_id;
        my $difference  = !$moving ? 0
            : $instalments ? $class->_instalment_difference( $db, $entitlement, $to )
            : $entitlement->acceptances($db) * $to->price_cents - $entitlement->paid_cents($db);
        my $mode = Registry::DAO::OfferVersion->price_difference_for($policy);
        return { errors => ['This booking can move only to the same price'] } if $mode eq 'same_price_only' && $difference;
        my $settle = $instalments && $moving ? Registry::DAO::Payment->instalment_settlement( $db, $entitlement->id, $difference ) : undef;
        return { errors => ['This booking has no instalments left to settle a dearer price against. Ask the tenant.'] }
            if $settle && $difference > 0 && !@{ $settle->{rows} };
        my $refund = $mode ne 'charge_and_refund' || $difference >= 0 ? 0 : $settle ? $settle->{excess_cents} : -$difference;
        # Refused before any charge, not after the move: Stripe is asked only for what the card can give back.
        return { errors => ['This booking cannot move to a cheaper price: what it paid cannot be refunded the difference. Ask the tenant.'] }
            if $refund && List::Util::sum0( map { $_->{cents} } $entitlement->refund_sources( $db, $refund )->@* ) < $refund;
        return {
            difference_cents => $difference,
            fee_cents        => $fee,
            charge_cents     => $fee + ( $difference > 0 && !$instalments ? $difference : 0 ),
            refund_cents     => $refund,
            offer_version_id => $to->id,
            $instalments ? ( schedule_delta_cents => $difference ) : (),
        };
    }

    # What moving $entitlement, on instalments, to $to costs more than it agreed to pay: the target's
    # total for the acceptances held, on the plan that pays as the entitlement's does (a surcharge
    # is part of it), less what the chain has paid and still owes.
    sub _instalment_difference ( $class, $db, $entitlement, $to ) {
        my $plan  = $to->plan_like( $db, $entitlement->payment_plan($db) );
        my $total = List::Util::sum0( map { $_->{amount_cents} }
            Registry::PriceOps::Instalments::parts( $entitlement->acceptances($db) * $to->price_cents, $plan,
                $db->query(q{SELECT (now() AT TIME ZONE 'UTC')::date::text})->array->[0] )->@* );
        return $total - $entitlement->paid_cents($db) - Registry::DAO::Payment->owed_instalment_cents( $db, $entitlement->id );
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
