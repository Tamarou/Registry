# ABOUTME: entitlement-change step: re-checks the change and holds the target's seats for the run before any charge.
# ABOUTME: Writes the run's change, with the hold, from the stamped policy and the placed hold only, never the form.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::HoldChangeTarget :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use Registry::DAO::Entitlement;
    use Registry::DAO::EntitlementRequest;
    use Registry::DAO::Resource;
    use Registry::DAO::WorkflowSteps::ChooseChangeTarget;
    use Registry::DAO::WorkflowSteps::DecideChange;
    use Registry::PriceOps::Hold;

    # Long enough to pay the fee; the step's metadata may say otherwise.
    my $HOLD_MINUTES = 15;

    # Nothing to ask a run an admin declined or refused: it only passes through.
    method nothing_to_ask ( $db, $run ) { Registry::DAO::WorkflowSteps::ChooseChangeTarget->called_off( $run->data ) }

    method process ( $db, $form_data, $run = undef ) {
        return Registry::DAO::WorkflowSteps::ChooseChangeTarget->another_place( $db, $run ) if $form_data->{choose_again};
        return $self->_hold( $db, $run, 0 );
    }

    # What is true of the place chosen as its page is shown: is_held for this run, or can_hold.
    method prepare_template_data ( $db, $run, $params = {} ) {
        my ( $id, $target_id ) = $run->data->@{qw( change_entitlement_id change_destination_id )};
        my $entitlement = defined $id && !ref $id && Registry::DAO::Entitlement->find( $db, { id => $id } ) or return $run->data;
        my $live = Registry::PriceOps::Hold->live_sql('holds');
        return {
            $run->data->%*,
            is_held  => $db->query( "SELECT EXISTS (SELECT 1 FROM holds WHERE workflow_run_id = ? AND resource_id::text = ? AND $live)", $run->id, $target_id )->array->[0],
            can_hold => !!grep( { $_->{resource}->id eq ( $target_id // '' ) } Registry::DAO::WorkflowSteps::ChooseChangeTarget->targets( $db, $entitlement )->@* ),
        };
    }

    # A fresh hold for a run whose own has lapsed before its payer came to pay (an approved change's
    # email is read at leisure): everything hold-target asks again, the charge not yet taken.
    method rehold ( $db, $run ) { $self->_hold( $db, $run, 1 ) }

    method _hold ( $db, $run, $rehold ) {
        my $choose = 'Registry::DAO::WorkflowSteps::ChooseChangeTarget';
        return {} if $choose->called_off( $run->data );
        my $tx     = $db->dbh->{AutoCommit} ? $db->begin : undef;
        # One change hold per run: a second submit waits on the run's row,
        # then gives back the first one's hold before taking its own. Every
        # refusal below returns before $tx commits, so nothing is left behind.
        my $data = $db->query( 'SELECT data FROM workflow_runs WHERE id = ? FOR UPDATE', $run->id )
            ->expand->hash->{data} // {};
        # Once a fee charge started against the hold, whatever became of it,
        # the hold stays: a charge never ends up pointing at a released one.
        return { stay => 1, errors => ['The change fee is already being paid for this occurrence'] }
            if defined $data->{owed_payment_id} && !$rehold;
        my $entitlement_id = $data->{change_entitlement_id};
        my $entitlement    = $entitlement_id && Registry::DAO::Entitlement->find( $db, { id => $entitlement_id } );
        return { stay => 1, errors => ['Choose a booking to change'] } unless $entitlement;
        # The window may have closed while the page was open; the poster may not be the run's person.
        # A change an admin approved is judged at the window when it was asked, not when they got to it.
        my $asked    = Registry::DAO::EntitlementRequest->for_run( $db, $run->id );
        my $approved = $asked && $asked->state eq 'approved';
        my $at       = $approved ? $asked->created_at : undef;
        # What can no longer be had, told to an approved change's person by ending the run: it has no
        # step left where they could choose again, and its done page offers a new change.
        my sub gone ($why) { return $approved ? { change_refused => $why } : { stay => 1, errors => [$why] } }
        if ( my $refusal = $choose->stranger( $entitlement, $data->{user} ) // $choose->refusal( $db, $entitlement, $at ) ) {
            return gone($refusal);
        }
        my $live = Registry::PriceOps::Hold->live_sql('holds');
        $db->query( "UPDATE holds SET state = 'released' WHERE workflow_run_id = ? AND $live", $run->id );

        # Chosen at choose-destination, and listed again now: it may have filled or closed since.
        my $target_id = $data->{change_destination_id};
        my ($listed) = grep { $_->{resource}->id eq ( $target_id // '' ) } $choose->targets( $db, $entitlement )->@*;
        unless ($listed) {
            # Listed only with room: one that has filled since it was chosen (while an admin decided) is
            # told so, not mistaken for a place the person never saw.
            my $chosen = defined $target_id && !ref $target_id && $target_id =~ /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i
                && Registry::DAO::Resource->find( $db, { id => $target_id } );
            return gone('That session has no room now; choose another')
                if $chosen && $chosen->on_sale($db) && $chosen->free_for_public($db) < $choose->seats( $db, $entitlement );
            return gone('Choose one of the listed occurrences');
        }
        my ( $target, $to ) = $listed->@{qw( resource version )};

        # What the change costs was decided at the step before; the place listed now
        # must still cost that, or the person is asked again.
        my $decided = $data->{change_outcome};
        return { stay => 1, errors => ['Choose where to move this booking'] } unless ref $decided eq 'HASH';
        my $outcome = Registry::DAO::WorkflowSteps::DecideChange->outcome( $db, $entitlement, $to, $target->id );
        return gone( $outcome->{errors}[0] ) if $outcome->{errors};
        return gone('The price of that place has changed: choose where to move this booking again')
            if ( $decided->{target_occurrence_id} // '' ) ne $target_id
            || grep { ( $decided->{$_} // '' ) ne $outcome->{$_} } keys %$outcome;
        return gone('This booking has no family to bill for the change')
            if $outcome->{charge_cents} && !$choose->payer_id($entitlement);

        my $version = $entitlement->offer_version($db);
        # A target its own stamped version does not buy is a transfer: it is
        # granted the version the holder chose it at, on the plan that pays as
        # theirs did. One it buys is a move in place, keeping the stamp.
        my $stamp    = Registry::DAO::WorkflowSteps::DecideChange->stamped( $db, $entitlement, $to, $target->id );
        my $transfer = $stamp->id ne $version->id
            ? { offer_version_id => $stamp->id, payment_plan_id => $stamp->plan_like( $db, $entitlement->payment_plan($db) )->{id} }
            : undef;
        my $minutes = $self->metadata->{hold_minutes} // $HOLD_MINUTES;
        my $seats   = $choose->seats( $db, $entitlement );
        # The listing read the target's room unlocked; place re-checks it under
        # the target's lock, and another hold may have taken it meanwhile.
        # Under the target's lock: a child may have joined its line since it was listed.
        Registry::DAO::Resource->locked( $db, $target->id );
        my ( $hold, $err );
        if ( $target->free_for_public($db) >= $seats ) {
            $hold = eval {
                Registry::PriceOps::Hold->place( $db, {
                    resource_id     => $target->id,
                    units           => $seats,
                    workflow_run_id => $run->id,
                    expires_at      => \[ "clock_timestamp() + make_interval(mins => ?)", $minutes ],
                } );
            };
            $err = $@;
        }
        unless ($hold) {
            die $err if $err && $err !~ /units free/;
            return gone('That session has no room now; choose another');
        }
        # Written with the hold, under the run's lock: written after commit, an
        # earlier submit's change_hold could land over a later one's. Not `change`:
        # offer-publishing's change-policy form posts a field of that name.
        my $fee = $version->policies->{change}{fee_cents};
        $run->update_data( $db, {
            change_hold => {
                entitlement_id       => $entitlement->id,
                target_occurrence_id => $target->id,
                hold_id              => $hold->id,
                fee_cents            => $fee,
                charge_cents         => $outcome->{charge_cents},
                offer_version_id     => $version->id,
                $transfer ? ( transfer => $transfer ) : (),
            },
            # What the pay step charges, against this hold; a zero charge owes nothing.
            owed_payment => $outcome->{charge_cents} ? {
                offer_version_id => $version->id,
                payment_plan     => $entitlement->payment_plan_id,
                amount_cents     => $outcome->{charge_cents},
                description      => $outcome->{charge_cents} == $fee ? 'Change fee' : 'Change fee and price difference',
                purpose          => 'change',
                hold_id          => $hold->id,
            } : undef,
        } );
        $tx->commit if $tx;
        return {};
    }
}

1;
