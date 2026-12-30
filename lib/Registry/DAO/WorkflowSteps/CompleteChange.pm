# ABOUTME: entitlement-change step: once the change is paid, moves the entitlement onto the held target and refunds a cheaper price's difference.
# ABOUTME: Reads only the run's server-owned change_hold, change_outcome and owed_payment_id, never the form; moving twice moves once.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::CompleteChange :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use Registry::DAO::Entitlement;
    use Registry::DAO::EntitlementRequest;
    use Registry::DAO::Notification;
    use Registry::DAO::OfferVersion;
    use Registry::DAO::Resource;
    use Registry::DAO::Payment;
    use Registry::DAO::UnfinishedChange;
    use Registry::DAO::WorkflowSteps::ApplyRefundPolicy;
    use Registry::DAO::WorkflowSteps::ChooseChangeTarget;
    use Registry::DAO::WorkflowSteps::DecideChange;
    use Registry::PriceOps::Hold;
    use List::Util ();
    use Mojo::Promise;

    my $UUID = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;

    method nothing_to_ask ( $db, $run ) { Registry::DAO::WorkflowSteps::ChooseChangeTarget->called_off( $run->data ) }

    # What the page says of a change: moved, or not and why, and what is still to be done at Stripe. All of
    # it is read from the run, so the page is right whenever it is loaded.
    method prepare_template_data ( $db, $run, $params = {} ) {
        my $data   = $run->data;
        my $latest = $run->latest_step($db);
        my $is_over = $run->completed($db) || $latest && $latest->id eq $self->id;
        my $refund   = ref $data->{change_refund} eq 'HASH' ? $data->{change_refund} : undef;
        my $needs    = $data->{change_needs_admin};
        my $left     = Registry::DAO::UnfinishedChange->left($data);
        my $is_off   = Registry::DAO::WorkflowSteps::ChooseChangeTarget->called_off($data);
        my $is_moved = !$is_off && ( $is_over || ref $data->{change_resettle} eq 'HASH' || $refund && $refund->{made} );
        return { %$data,
            has_moved   => $is_moved,
            not_moved   => $is_off || $is_moved ? undef : $refund ? _told($refund) : ref $needs eq 'HASH' ? _with_the_admins( $needs->{reason} ) : undef,
            still_to_do => $left && !( $is_moved && $is_over ) ? {
                refund_cents => List::Util::sum0( map { $_->{amount_cents} } $left->{refunds}->@* ),
                instalments  => $left->{instalments},
                was_told     => Registry::DAO::UnfinishedChange->is_halted($data),
            } : undef,
        };
    }

    # What the admins are told when the job gives up: { subject, message }, or undef when nothing of a change is left.
    method stopped_alert ( $db, $run ) { return Registry::DAO::UnfinishedChange->alert( $db, $run ) }

    method process ( $db, $form_data, $run = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        # A change that did not happen takes no payment; one that completed anyway is refunded (and the run
        # stays here, to be driven again, until Stripe has the refund).
        if ( Registry::DAO::WorkflowSteps::ChooseChangeTarget->called_off( $run->data ) ) {
            return $self->settle_late_payment( $db, $run )->then( sub ($result) { $result->{retry} ? $result : {} } );
        }
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        # The person's return and the driver may both arrive: the second waits
        # here and finds the hold already converted.
        my $data = $db->query( 'SELECT data FROM workflow_runs WHERE id = ? FOR UPDATE', $run->id )
            ->expand->hash->{data} // {};
        my $change  = $data->{change_hold};
        my $hold_id = ref $change eq 'HASH' ? $change->{hold_id} : undef;
        my $entitlement = defined $hold_id && !ref $hold_id && $hold_id =~ $UUID
            && Registry::DAO::Entitlement->find( $db, { id => $change->{entitlement_id} } );
        return $self->_stay('Choose an occurrence to change to') unless $entitlement;
        my $hold = Registry::PriceOps::Hold->of_run( $db, $hold_id, $run->id, { resource_id => $change->{target_occurrence_id},
            units => Registry::DAO::WorkflowSteps::ChooseChangeTarget->seats( $db, $entitlement ) } );
        # Decided once, under the run's lock: the refund a made or refused change owes is asked
        # again on every return, under its keys, until Stripe has it.
        if ( ref $data->{change_refund} eq 'HASH' || ref $data->{change_resettle} eq 'HASH' ) {
            $tx->commit if $tx;
            # The job has given up and the admins were told: one of them says what happens now (UnfinishedChange),
            # and not a page that is loaded again.
            return $self->_stopped($data) if Registry::DAO::UnfinishedChange->is_halted($data);
            return $self->_after_move( $db, $run, $data, 1 );
        }
        # The admins settle this one, and may have done so in another way by now.
        return $self->_stay( _with_the_admins( $data->{change_needs_admin}{reason} ) ) if ref $data->{change_needs_admin} eq 'HASH';
        return {} if $hold->state eq 'converted';
        # What was priced is what is held: decide and hold agree on the place, and so must this.
        return $self->_stay('The place held is not the one that was priced')
            if ref $data->{change_outcome} eq 'HASH' && ( $data->{change_outcome}{target_occurrence_id} // '' ) ne $hold->resource_id;

        # Whoever completes it must be allowed to change this booking, as at
        # choose, hold and pay; the controller puts the requester on the run.
        my $refusal = Registry::DAO::WorkflowSteps::ChooseChangeTarget->stranger( $entitlement, $data->{user} );
        return $self->_stay($refusal) if $refusal;

        my $payment = $self->_paid( $db, $run, $data );
        return $self->_stay('The change fee has not been paid yet') unless $payment;

        # Locked before any hold, as convert locks it: a move or end waits.
        # One that ended meanwhile is not moved; its paid fee is kept.
        my $current = Registry::DAO::Entitlement->in_effect_sql( 'e', 'tstzrange(now(), NULL)' );
        unless ( $db->query( "SELECT $current FROM entitlements e WHERE e.id = ? FOR UPDATE",
                $change->{entitlement_id} )->array->[0] ) {
            return $self->_needs_admin( $db, $tx, $run, $data, $payment, 'the booking ended before it was moved' )
                if ref $payment;
            return $self->_stay('This booking has ended and cannot be changed');
        }

        # Under the lock: a payment may have failed, or an invoice been raised, since the hold.
        if ( my $owed = Registry::DAO::WorkflowSteps::ChooseChangeTarget->outstanding( $db, Registry::DAO::Entitlement->find( $db, { id => $change->{entitlement_id} } ) ) ) {
            return $self->_needs_admin( $db, $tx, $run, $data, $payment, 'a payment is outstanding' ) if ref $payment;
            return $self->_stay($owed);
        }

        my $live = Registry::PriceOps::Hold->live_sql('holds');
        unless ( ( $db->query( "SELECT $live FROM holds WHERE id = ?", $hold->id )->array // [] )->[0] ) {
            # Paid after the hold lapsed. Registry never refunds a change fee,
            # so the seats are taken again, under the target's lock, if free.
            # Where nothing was paid nothing was agreed for good either: another
            # price is granted only while it is on sale, and the person chooses again.
            my $to = $change->{transfer};
            return $self->_choose_again( $db, $tx, $run, $entitlement, 'The price of that place has changed: choose where to move this booking again' )
                if $to && !ref $payment && !Registry::DAO::OfferVersion->lock_on_sale( $db, $to->{offer_version_id} );
            $hold->release($db);
            my $again = eval {
                Registry::PriceOps::Hold->place( $db, {
                    resource_id     => $hold->resource_id,
                    units           => $hold->units,
                    workflow_run_id => $run->id,
                    expires_at      => \"clock_timestamp() + interval '1 minute'",    # converted below
                } );
            };
            unless ($again) {
                die $@ unless $@ =~ /units free/;
                return $self->_needs_admin( $db, $tx, $run, $data, $payment, 'the target occurrence is now full' )
                    if ref $payment;
                return $self->_choose_again( $db, $tx, $run, $entitlement, 'That occurrence no longer has room' );
            }
            $hold = $again;
            $run->update_data( $db, { change_hold => { %$change, hold_id => $hold->id } } );
        }

        # Under the target's lock, as a booking is: the place may have gone off sale, or the child
        # taken a place there some other way, while the person paid. Then nothing moves and
        # the charge is refunded in full.
        my $target = Registry::DAO::Resource->locked( $db, $hold->resource_id );
        my $unfit  = !$target->on_sale($db) ? 'the place you chose is no longer on sale'
            : $entitlement->holder_has_place_in( $db, $target->id ) ? 'the child already has a place there' : undef;
        return $self->_refuse( $db, $tx, $run, $data, $entitlement, $payment, $hold, $unfit ) if $unfit;

        # Read again now it is locked, so convert sees its current state.
        $entitlement = Registry::DAO::Entitlement->find( $db, { id => $change->{entitlement_id} } );
        my $owes  = $self->_refund_decided( $db, $run, $data, $entitlement, $change );
        # A dearer price on instalments is settled against the ones still to come; if none is left
        # to settle against (Stripe has invoiced them since it was decided), the move waits for the studio.
        my $delta = ref $data->{change_outcome} eq 'HASH' ? $data->{change_outcome}{schedule_delta_cents} // 0 : 0;
        if ( $change->{transfer} && $delta > 0
                && !@{ Registry::DAO::Payment->instalment_settlement( $db, $entitlement->id, $delta )->{rows} } ) {
            my $why = 'the instalments it was to be settled against have been billed';
            return $self->_needs_admin( $db, $tx, $run, $data, $payment, $why ) if ref $payment;
            return $self->_stay("This booking cannot move: $why. The tenant can sort it out with you.");
        }
        my $moved = $entitlement;
        if ( my $to = $change->{transfer} ) { $moved = $self->_transfer( $db, $hold, $entitlement, $to ) }
        else                                { $hold->convert( $db, $entitlement ) }
        Registry::DAO::Payment->attach_to_entitlement( $db, $payment->id, $moved->id ) if ref $payment;
        my $refund = $self->_refund_owed( $db, $run, $moved, $owes );
        # The schedule that bills the rest is the new entitlement's now: Stripe is told after the commit.
        # Settled here, under the lock, and kept: a retry sends exactly this, never a settlement made again.
        my $settled  = $change->{transfer} && Registry::DAO::Payment->instalment_schedule_of( $db, $moved->id )
            ? Registry::DAO::Payment->instalment_settlement( $db, $moved->id, $delta ) : undef;
        my $resettle = $settled ? { entitlement_id => $moved->id, delta_cents => $delta, rows => $settled->{rows},
            excess_cents => $settled->{excess_cents}, waived_cents => $settled->{waived_cents},
            refund_cents => List::Util::sum0( map { $_->{amount_cents} } @{ $refund ? $refund->{refunds} : [] } ) } : undef;
        $run->update_data( $db, { change_resettle => $resettle } ) if $resettle;
        $tx->commit if $tx;
        return $self->_after_move( $db, $run, { change_refund => $refund, change_resettle => $resettle } );
    }

    # A change that was refused or declined takes no payment; if one completes for it anyway (an old card form
    # confirmed after the run ended, or a charge that was already settling), it is refunded in full and the
    # admins told, once. Asked again on every drive until Stripe has the refund, under the same key.
    method settle_late_payment ( $db, $run ) {
        $db = $db->db if $db isa Registry::DAO;
        return Mojo::Promise->resolve( {} )
            unless Registry::DAO::WorkflowSteps::ChooseChangeTarget->called_off( $run->data );
        # Under the run's lock, the refund owed and its alert are written together or not at all, so
        # nothing is left recorded without the admins having been told.
        my $tx   = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my $data = $db->query( 'SELECT data FROM workflow_runs WHERE id = ? FOR UPDATE', $run->id )->expand->hash->{data} // {};
        my $id = $data->{owed_payment_id};
        my $payment = defined $id && !ref $id && $id =~ $UUID && Registry::DAO::Payment->find( $db, { id => $id } );
        return Mojo::Promise->resolve( {} )
            unless $payment && $payment->status eq 'completed' && ( $payment->metadata->{workflow_run_id} // '' ) eq $run->id;
        my $refund = $data->{change_refund};
        my $again  = ref $refund eq 'HASH';
        unless ($again) {
            $refund = { made => 0, decided_at => time, why => 'the change was not made', refunds => [ {
                payment_id      => $payment->id,
                entitlement_id  => $data->{change_entitlement_id},
                amount_cents    => $payment->amount_cents,
                idempotency_key => 'refund:change:' . $run->id . ':' . $payment->id,
            } ] };
            $run->update_data( $db, { change_refund => $refund } );
            Registry::DAO::Notification->alert_admins( $db, 'A payment was taken for a change that was not made',
                sprintf( 'Payment %s was completed for a change that was refused or declined, so the booking was not moved. '
                    . 'Registry is refunding it in full; the platform fee is kept.', $payment->id ),
                { workflow_run_id => $run->id, payment_id => $payment->id } );
        }
        $tx->commit if $tx;
        return Mojo::Promise->resolve( $self->_stopped($data) ) if $again && Registry::DAO::UnfinishedChange->is_halted($data);
        return $self->_refund( $db, $run, $refund, $again );
    }

    # What a change that waits for an admin answers: it stays, with nothing asked of Stripe or of the job.
    method _stopped ($data) {
        my $refund = $data->{change_refund};
        return ref $refund eq 'HASH' && !$refund->{made} ? $self->_stay( _told($refund) ) : { stay => 1 };
    }

    # What is asked of Stripe once the move is committed, under keys so each return asks it once: the
    # schedule that bills the rest of a transfer's instalments is re-pointed and re-priced, then
    # what the change refunds is refunded. A failure is handed to the driver to retry. $again says that it was asked before.
    method _after_move ( $db, $run, $data, $again = 0 ) {
        my $resettle = $data->{change_resettle};
        my $settled  = ref $resettle eq 'HASH' && !$resettle->{done}
            ? $self->_resettle( $db, $run, $resettle ) : Mojo::Promise->resolve( {} );
        return $settled->then( sub ($result) {
            return $result if $result->{retry};
            return ref $data->{change_refund} eq 'HASH' ? $self->_refund( $db, $run, $data->{change_refund}, $again ) : $result;
        } );
    }

    # Re-points the Stripe schedule of the moved entitlement's instalments to it and settles the
    # decided difference against the rows still to come; recorded as done in the transaction that
    # writes the rows, so a return after it settles nothing twice.
    method _resettle ( $db, $run, $resettle ) {
        my $entitlement = Registry::DAO::Entitlement->find( $db, { id => $resettle->{entitlement_id} } );
        return Registry::DAO::Payment->resettle_instalments( $db, $entitlement, $resettle->{delta_cents},
            key    => 'resettle:' . $run->id,
            rows   => $resettle->{rows}, excess_cents => $resettle->{excess_cents}, waived_cents => $resettle->{waived_cents}, refund_cents => $resettle->{refund_cents},
            plan   => $resettle->{plan},
            freeze => sub ($plan) { $run->update_data( $db, { change_resettle => { %$resettle, plan => $plan } } ) },
            record => sub ($tx_db) { $run->update_data( $tx_db, { change_resettle => { %$resettle, done => 1 } } ) },
        )->then(
            sub ($) { {} },
            sub ($error) { { retry => sprintf( "change resettle on run %s failed: %s\n", $run->id, "$error" =~ s/\s+\z//r ) } },
        );
    }

    # The refund the change owes, decided again now the entitlement is locked: what was paid so
    # far may have changed since decide (another change's refund confirmed meanwhile), and the
    # refund is never more than was decided. Nothing if the move no longer prices as decided.
    method _refund_decided ( $db, $run, $data, $entitlement, $change ) {
        my $stored = ref $data->{change_outcome} eq 'HASH' ? $data->{change_outcome}{refund_cents} // 0 : 0;
        return 0 unless $stored;
        my $to  = $change->{transfer}
            ? Registry::DAO::OfferVersion->find( $db, { id => $change->{transfer}{offer_version_id} } )
            : $entitlement->offer_version($db);
        my $now = Registry::DAO::WorkflowSteps::DecideChange->outcome( $db, $entitlement, $to, $change->{target_occurrence_id} );
        if ( $now->{errors} ) {
            Registry::DAO::Notification->alert_admins( $db, 'A change no longer prices as it was decided',
                sprintf( 'Booking %s changed on run %s, but now %s, so the %d cents it was owed back were not refunded.',
                    $entitlement->id, $run->id, lcfirst( $now->{errors}[0] ), $stored ),
                { workflow_run_id => $run->id } );
            return 0;
        }
        return $now->{refund_cents} < $stored ? $now->{refund_cents} : $stored;
    }

    # What the decided refund_cents gives back, from the latest payments of what was paid for
    # $moved, each limited to its own share; recorded on the run in the move's own transaction.
    # Short of what was decided is told to the admins: Stripe holds what was paid.
    method _refund_owed ( $db, $run, $moved, $owed ) {
        return undef unless $owed;
        my $sources = $moved->refund_sources( $db, $owed );
        my $short   = $owed - List::Util::sum0( map { $_->{cents} } @$sources );
        Registry::DAO::Notification->alert_admins( $db, 'A change owed more than was paid',
            sprintf( 'Booking %s changed on run %s and was owed %d cents back, but only %d cents of its payments can be '
                . 'refunded. The rest is not refunded; check the charges in the tenant\'s Stripe dashboard.',
                $moved->id, $run->id, $owed, $owed - $short ),
            { workflow_run_id => $run->id } ) if $short;
        return undef unless @$sources;
        my $refund = { refunds => [ map { {
            payment_id      => $_->{payment_id},
            entitlement_id  => $_->{entitlement_id},
            amount_cents    => $_->{cents},
            idempotency_key => 'refund:change:' . $run->id . ':' . $_->{payment_id},
        } } @$sources ], made => 1, decided_at => time };
        $run->update_data( $db, { change_refund => $refund } );
        return $refund;
    }

    # The place cannot be had any more ($why), and nothing was paid: the run goes back to where the person chooses one,
    # and the page there says why. Of a change that an admin approved, only this place was approved: it ends, and its
    # last page offers a new change.
    method _choose_again ( $db, $tx, $run, $entitlement, $why ) {
        my $is_approved = Registry::DAO::EntitlementRequest->for_run( $db, $run->id );
        unless ($is_approved) {
            $run->update_data( $db, { change_again => $why, ( map { $_ => undef } qw( change_hold change_outcome change_destination_id ) ),
                change_targets => Registry::DAO::WorkflowSteps::ChooseChangeTarget->listed( $db, $entitlement ) } );
            $run->go_back_to( $db, 'choose-destination' );
        }
        $tx->commit if $tx;
        return $is_approved ? { change_refused => $why }
            : { stay => 1, redirect => join '/', '', $self->workflow($db)->slug, $run->id, 'choose-destination' };
    }

    # The paid change cannot be made ($why): the hold is let go, nothing moves and the whole
    # charge is refunded, as a paid booking is when its class has gone (CompleteBooking). The
    # platform's fee is kept, as on every refund (ADR 003). Decided once, under the run's lock.
    method _refuse ( $db, $tx, $run, $data, $entitlement, $payment, $hold, $why ) {
        $hold->release($db);
        my $told = "Your change could not be made: $why, so your booking has not moved.";
        return $self->_choose_again( $db, $tx, $run, $entitlement, $told ) unless ref $payment;
        my $refund = { made => 0, decided_at => time, why => $why, refunds => [ {
            payment_id      => $payment->id,
            entitlement_id  => $entitlement->id,
            amount_cents    => $payment->amount_cents,
            idempotency_key => 'refund:change:' . $run->id . ':' . $payment->id,
        } ] };
        $run->update_data( $db, { change_refund => $refund } );
        Registry::DAO::Notification->alert_admins( $db,
            'A paid change could not be made: it is being refunded',
            sprintf( 'Payment %s was made for a change, but %s. The booking was not moved. Registry is refunding the '
                . 'payment in full; the platform fee is kept.', $payment->id, $why ),
            { workflow_run_id => $run->id, payment_id => $payment->id } );
        $tx->commit if $tx;
        return $self->_refund( $db, $run, $refund );
    }

    # Why the change was not made and what of its payment comes back, in the person's words.
    sub _told ($refund) {
        return $refund->{told} // sprintf 'Your change could not be made: %s, so your booking has not moved. Your payment of $%.2f is being refunded in full.',
            $refund->{why}, $refund->{refunds}[0]{amount_cents} / 100;
    }

    # Asks Stripe for each refund recorded on the run, one after another, under its key, so the
    # driver's retries and the person's return ask it once. A failure is recorded on its
    # payment and handed to the driver to retry; its last attempt puts the run before the admins.
    # Stripe forgets a key after a day, so one asked $again is first looked for among the refunds Stripe has. One that an admin seems to have made stops the run.
    method _refund ( $db, $run, $refund, $again = 0 ) {
        my $plan = $refund;
        my $done = $refund->{made} ? {} : $self->_stay( _told($refund) );
        my ( $current, $failed_key );
        my $chain = Mojo::Promise->resolve;
        for my $ask ( grep { !$_->{settled} } $refund->{refunds}->@* ) {
            $chain = $chain->then( sub {
                $current = Registry::DAO::Payment->find( $db, { id => $ask->{payment_id} } );
                $failed_key = $ask->{idempotency_key};
                my $e = Registry::DAO::Entitlement->find( $db, { id => $ask->{entitlement_id} } );
                my $made = $again && !$current->refund_sent( $db, $ask->{idempotency_key} )
                    ? $current->look_before_asking_again( $db, $ask->{idempotency_key}, $plan->{decided_at} // 0, $plan->{not_this} // [] ) : Mojo::Promise->resolve;
                # Cut to what Stripe still holds of the charge, as a refund policy refund is.
                return $made->then( sub (@) { Registry::DAO::WorkflowSteps::ApplyRefundPolicy->stripe_headroom( $db, $e,
                    { payment => $current, amount_cents => $ask->{amount_cents}, idempotency_key => $ask->{idempotency_key} } ) } )
                    ->then( sub ($cents) {
                        # Nothing left at Stripe: it was refunded some other way, so the charge is left unlinked, not counted as paid.
                        unless ($cents) {
                            Registry::DAO::UnfinishedChange->settle( $db, $run, $ask->{idempotency_key}, 'nothing_left' );
                            return undef;
                        }
                        return $current->refund_async( $db, {
                            amount_cents    => $cents,
                            idempotency_key => $ask->{idempotency_key},
                            metadata        => { entitlement_id => $ask->{entitlement_id}, payment_id => $current->id, asked_as => $ask->{idempotency_key} },
                        } )->then( sub ($refund) {
                            # Recorded as Stripe answers, not when its webhook arrives, so a change made before
                            # then counts what was paid so far net of it. One still pending counts too: if it
                            # fails, Stripe's report of that takes the row back (Entitlement->reverse_refund).
                            if ( ( $refund->{status} // '' ) =~ /\A(?:succeeded|pending|requires_action)\z/ ) {
                                my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
                                $e->record_refund( $db, { amount_cents => $cents, stripe_refund_id => $refund->{id},
                                    payment_id => $current->id } );
                                $self->_link( $db, $plan, $current, $ask );
                                Registry::DAO::UnfinishedChange->settle( $db, $run, $ask->{idempotency_key}, 'stripe' );
                                $tx->commit if $tx;
                            }
                            return $refund;
                        } );
                    } );
            } );
        }
        return $chain->then(
            sub (@) { $done },
            sub ($error) {
                # An admin may have made it already: asking later changes nothing, so they are asked now.
                if ( "$error" =~ Registry::DAO::Payment::MADE_BY_HAND ) {
                    Registry::DAO::UnfinishedChange->halt( $db, $run, $self->slug, "$error" );
                    return $self->_stopped( $run->data );
                }
                $current->record_refund_failure( $db, $error, $failed_key ) if $current;
                return { %$done, retry => sprintf( "change refund on run %s failed: %s\n", $run->id, "$error" =~ s/\s+\z//r ) };
            },
        );
    }

    # A change's charge becomes the booking's own payment with the refund recorded against it, never before: a
    # refund still in flight would count as paid. One whose refund keeps failing stays unlinked, which errs
    # toward under-counting, never toward refunding it twice. The move's own refunds are of other payments.
    method _link ( $db, $plan, $payment, $ask ) {
        Registry::DAO::Payment->attach_to_entitlement( $db, $payment->id, $ask->{entitlement_id} ) unless $plan->{made};
    }

    # Another offer: the hold becomes a new entitlement to the target under
    # the version and plan chosen, for the same holder and payer under the
    # terms they agreed to and with no payment of its own; the old ends
    # transferred first, and its pending instalment rows follow the new one.
    method _transfer ( $db, $hold, $old, $to ) {
        my $version  = Registry::DAO::OfferVersion->find( $db, { id => $to->{offer_version_id} } );
        my $resource = Registry::DAO::Resource->find( $db, { id => $hold->resource_id } );
        my ( undef, $ends ) = ( $version->policies->{expiry}{kind} // '' ) eq 'end_of_occurrence'
            ? $resource->occurrence_window($db) : ();
        # The old one ends first, naming the new id in advance, so a plan kind
        # the database keeps to one in effect per holder and offer never sees both.
        my ($new_id) = $db->query('SELECT gen_random_uuid()')->array->@*;
        $old->end_transferred( $db, $new_id );
        my $new = $hold->convert( $db, {
            id => $new_id,
            ( map { defined $old->$_ ? ( $_ => $old->$_ ) : () }
                qw( holder_user_id holder_family_member_id holder_tenant_id payer_user_id terms_version ) ),
            offer_version_id                => $version->id,
            payment_plan_id                 => $to->{payment_plan_id},
            starts_at                       => 'now',
            ends_at                         => $ends,
            transferred_from_entitlement_id => $old->id,
        } );
        $old->move_pending_payments( $db, $new->id );
        return $new;
    }

    # Paid: 1 for a zero fee, or this run's own payment when it completed for
    # exactly the stamped fee under the stamped version; otherwise 0.
    method _paid ( $db, $run, $data ) {
        my $change = $data->{change_hold};
        return 1 unless $change->{charge_cents};
        my $id = $data->{owed_payment_id};
        return 0 unless defined $id && !ref $id && $id =~ $UUID;
        my $payment = Registry::DAO::Payment->find( $db, { id => $id } ) or return 0;
        return $payment->status eq 'completed'
            && ( $payment->metadata->{workflow_run_id} // '' ) eq $run->id
            && $payment->amount_cents == $change->{charge_cents}
            && ( $payment->offer_version_id // '' ) eq ( $change->{offer_version_id} // "\0" )
            ? $payment : 0;
    }

    # A paid change that cannot be made ($why): the entitlement stays where it
    # was and the fee is kept, but the price difference charged with it is
    # refunded (the platform's fee is kept, as on every refund). Recorded on
    # the run and put before the admins, once. The person is told so. It is
    # never made after that: an admin may have settled it in another way.
    method _needs_admin ( $db, $tx, $run, $data, $payment, $why ) {
        my $change  = $data->{change_hold};
        my $back    = ref $payment ? ( $change->{charge_cents} // 0 ) - ( $change->{fee_cents} // 0 ) : 0;
        my $told    = _with_the_admins($why);
        my $refund;
        # The booking's own payment, as when the move is made: linked with the refund of the difference (see
        # _refund), or here when there is none.
        Registry::DAO::Payment->attach_to_entitlement( $db, $payment->id, $change->{entitlement_id} ) if ref $payment && $back <= 0;
        unless ( $data->{change_needs_admin} ) {
            $run->update_data( $db, { change_needs_admin => {
                payment_id           => $payment->id,
                entitlement_id       => $change->{entitlement_id},
                target_occurrence_id => $change->{target_occurrence_id},
                reason               => $why,
            } } );
            Registry::DAO::Notification->alert_admins( $db,
                'A paid change could not be made: it needs an admin',
                sprintf( 'The change on payment %s was paid, but %s. The booking was not moved. %s',
                    $payment->id, $why, $back > 0
                        ? sprintf( 'The price difference of %d cents is being refunded; the change fee of %d cents was not refunded.',
                            $back, $change->{fee_cents} // 0 )
                        : 'The change fee was not refunded.' ),
                { workflow_run_id => $run->id, payment_id => $payment->id } );
        }
        if ( $back > 0 ) {
            $told  = sprintf 'Your change could not be made: %s, so your booking has not moved. $%.2f of your payment is being refunded; '
                . 'the change fee is kept. The tenant has been told and will sort it out with you.', $why, $back / 100;
            $refund = { made => 0, decided_at => time, told => $told, refunds => [ {
                payment_id      => $payment->id,
                entitlement_id  => $change->{entitlement_id},
                amount_cents    => $back,
                idempotency_key => 'refund:change:' . $run->id . ':' . $payment->id,
            } ] };
            $run->update_data( $db, { change_refund => $refund } );
        }
        $tx->commit if $tx;
        return $self->_refund( $db, $run, $refund ) if $refund;
        return $self->_stay($told);
    }

    sub _with_the_admins ($why) { "Your change fee is paid, but $why, so your booking has not moved. The tenant has been told and will sort it out with you." }

    method _stay ($why) { return { stay => 1, errors => [$why] } }
}

1;
