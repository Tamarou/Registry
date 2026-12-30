# ABOUTME: entitlement-refund step: decides a refund request by the refund policy stamped on the entitlement's offer version.
# ABOUTME: Never ends the entitlement: Stripe's report of the refund does, through entitlement-stripe-move.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::ApplyRefundPolicy :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use List::Util qw( sum0 );
    use Mojo::JSON qw( encode_json );
    use Mojo::Promise;
    use Registry::DAO::Entitlement;
    use Registry::DAO::EntitlementRequest;
    use Registry::DAO::Notification;
    use Registry::DAO::OfferVersion;
    use Registry::DAO::Payment;
    use Registry::Job::InstalmentSchedule;
    use Registry::DAO::WorkflowSteps::ChooseChangeTarget;

    # Why $entitlement gets no refund at $at (default the clock) under the
    # refund policy it was sold under (its stamped version, never the current
    # one), or nothing. The cutoff is inclusive (ADR 005 8b): asked at exactly
    # the cutoff, the refund is still given.
    sub refusal ( $class, $db, $entitlement, $at = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        return 'This booking has ended and cannot be refunded' unless $entitlement->state eq 'active';
        my $policy = $entitlement->offer_version($db)->policies->{refund} // {};
        my $kind   = $policy->{kind} // '';
        return "This booking's offer says all sales are final: it gives no refunds" if $kind eq 'none';
        return "This booking's offer keeps the platform fee on a refund: ask the tenant's admin, "
            . 'who can return it through the fee-refund exception'
            if $kind eq 'keep_fee_with_admin_exception';
        # Anything else is refused, never read as a full refund.
        return "This booking's offer has no refund policy this step applies ($kind): nothing is refunded"
            unless $kind eq 'full_until_cutoff' && ( defined $policy->{cutoff_at} xor defined $policy->{cutoff_hours} );
        my $parts = $class->parts( $db, $entitlement );
        return 'This booking was not paid for, so there is nothing to refund' unless @$parts;
        return 'This booking has already been refunded in full' unless grep { $_->{unrefunded_cents} > 0 } @$parts;

        # A drop already honoured (its refund requested, its schedule cancelled) is
        # finished on retry whatever the clock says, or the family is stranded half way.
        return if Registry::DAO::Payment->refund_requested( $db, $entitlement->id );

        my ( $cutoff, $until ) = defined $policy->{cutoff_at}
            ? ( $policy->{cutoff_at}, $policy->{cutoff_at} )
            : ( $db->query( 'SELECT min(s) - make_interval(hours => ?) FROM unnest(?::timestamptz[]) s',
                  $policy->{cutoff_hours}, [ map { $_->[0] } $entitlement->occurrence_windows($db)->@* ] )->array->[0],
                "$policy->{cutoff_hours} hours before it starts" );
        return "This booking's offer gives a full refund only until $until, which has passed"
            unless Registry::DAO::Entitlement->within_boundary( $db, $at, $cutoff );
        return;
    }

    # What it has paid so far, payment by payment, oldest first: each
    # entitlement of its chain's share of the payment that created it, then
    # that entitlement's instalment and change payments. Each is { payment_id,
    # unrefunded_cents, refunded_cents }, what Registry has recorded as paid
    # there less what has been refunded against it, and that refunded (a mirror
    # of what Stripe holds; process asks Stripe again before it sends).
    sub parts ( $class, $db, $entitlement ) {
        $db = $db->db if $db isa Registry::DAO;
        my @parts;
        for my $e ( $entitlement->chain($db)->@* ) {
            my @paid = $e->payment_id && $e->payment_share_cents
                ? ( { id => $e->payment_id, amount_cents => $e->payment_share_cents } ) : ();
            push @paid, Registry::DAO::Payment->paid_rows( $db, $e->id )->@*;
            for my $paid (@paid) {
                my $refunded = Registry::DAO::Payment->refunded_on_payment( $db, $e->id, $paid->{id} );
                push @parts, { payment_id => $paid->{id}, refunded_cents => $refunded, unrefunded_cents => $paid->{amount_cents} - $refunded };
            }
        }
        return \@parts;
    }

    # The Stripe idempotency key of $entitlement's refund of one of its $part
    # (see `parts`). Stripe keeps a key's answer for a day and refuses it with
    # other parameters, so the key counts what the ask depends on: the cents
    # already refunded there (a changed amount is a new key) and the refunds
    # of this entitlement on that payment that failed (a repeat of a failed
    # ask is a new refund, not a replay of the old answer). The same ask
    # again is the same key, so a retry or a double submit is one refund.
    sub idempotency_key ( $class, $db, $entitlement, $part ) {
        return join ':', 'refund:entitlement', $entitlement->id, $part->{payment_id}, $part->{refunded_cents},
            Registry::DAO::Payment->refund_failures( $db, $part->{payment_id}, $entitlement->id );
    }

    # What a refund would ask for, with nothing recorded or sent: the cents
    # in all and the request for each payment, as `request` would make them.
    sub outcome ( $class, $db, $entitlement ) {
        my @requests = map { {
            payment_id      => $_->{payment_id},
            amount_cents    => $_->{unrefunded_cents},
            idempotency_key => $class->idempotency_key( $db, $entitlement, $_ ),
        } } grep { $_->{unrefunded_cents} > 0 } $class->parts( $db, $entitlement )->@*;
        return { amount_cents => sum0( map { $_->{amount_cents} } @requests ), requests => \@requests };
    }

    # Records on each payment the refund to ask Stripe for: what is left of
    # this entitlement's part of it (its share of a cart charge, or the whole
    # of an instalment or change payment), under a key derived from the
    # entitlement and the payment, so a retry or a double submit is one
    # refund. Returns [ { payment, amount_cents, idempotency_key } ], the
    # checkout share first and the newest payment last.
    sub request ( $class, $db, $entitlement ) {
        $db = $db->db if $db isa Registry::DAO;
        my @requests;
        # Known as dropped even when no money is left to ask for.
        my ($paid) = grep { $_->payment_id } $entitlement->chain($db)->@*;
        Registry::DAO::Payment->record_drop( $db, $paid->payment_id, $entitlement->id ) if $paid;
        for my $part ( grep { $_->{unrefunded_cents} > 0 } $class->parts( $db, $entitlement )->@* ) {
            my %request = (
                amount_cents    => $part->{unrefunded_cents},
                idempotency_key => $class->idempotency_key( $db, $entitlement, $part ),
            );
            # The latest request is where a drop is looked up; every request is kept, once per key.
            $db->query( q{
                UPDATE payments
                   SET metadata = COALESCE(metadata, '{}'::jsonb)
                       || jsonb_build_object('entitlement_refund_requests',
                              COALESCE(metadata->'entitlement_refund_requests', '{}'::jsonb) || jsonb_build_object(?::text, ?::jsonb))
                       || jsonb_build_object('entitlement_refund_history',
                              COALESCE(metadata->'entitlement_refund_history', '{}'::jsonb)
                              || jsonb_build_object(?::text, COALESCE(metadata->'entitlement_refund_history'->?::text, '[]'::jsonb)
                                  || CASE WHEN COALESCE(metadata->'entitlement_refund_history'->?::text, '[]'::jsonb)
                                               @> jsonb_build_array(jsonb_build_object('idempotency_key', ?::text))
                                          THEN '[]'::jsonb
                                          ELSE jsonb_build_array(?::jsonb || jsonb_build_object('requested_at', now())) END))
                 WHERE id = ?
            }, $entitlement->id, encode_json( \%request ),
               $entitlement->id, $entitlement->id, $entitlement->id, $request{idempotency_key}, encode_json( \%request ),
               $part->{payment_id} );
            push @requests, { %request, payment => scalar Registry::DAO::Payment->find( $db, { id => $part->{payment_id} } ) };
        }
        return \@requests;
    }

    # The refund policy cancels the remaining instalments: a retried job
    # cancels the Stripe schedule of each instalment entitlement of the chain
    # (Payment->cancel_instalment_schedule), as a missed payment's does. The
    # admins are told when it cannot be queued, since Stripe would keep billing.
    sub stop_instalments ( $class, $db, $entitlement ) {
        for my $e ( grep { $_->payment_id && $class->_on_instalments( $db, $_ ) } $entitlement->chain($db)->@* ) {
            # At once, so an instalment paid before the job runs is known as paid after the drop.
            Registry::DAO::Payment->mark_schedule_cancelled( $db, $e->payment_id, $e->id );
            my $slug = $e->payment($db)->metadata->{tenant_slug};
            try { Registry::Job::InstalmentSchedule->enqueue( Registry::Job::InstalmentSchedule->minion,
                    cancel_instalment_schedule => $e->id, $slug ) }
            catch ($err) {
                Registry::DAO::Notification->alert_admins( $db, 'Instalments were not cancelled',
                    'Registry is refunding entitlement ' . $e->id . " (tenant $slug) but could not queue the cancel of its "
                    . "Stripe schedule, so Stripe may keep billing the family. Cancel it in the tenant's Stripe "
                    . "dashboard, or ask Registry support. ($err)", { entitlement_id => $e->id } );
            }
        }
    }

    # Asks Stripe for $request's refund, cut to its charge's headroom. Resolves
    # to { payment_id, amount_cents, refund_id, status }, or undef when Stripe
    # has nothing left to refund there.
    sub send_request ( $class, $db, $entitlement, $request ) {
        my $payment = $request->{payment};
        return $class->stripe_headroom( $db, $entitlement, $request )->then( sub ($cents) {
            return unless $cents;
            return $payment->refund_async( $db, {
                amount_cents    => $cents,
                reason          => 'requested_by_customer',
                idempotency_key => $request->{idempotency_key},
                metadata        => { entitlement_id => $entitlement->id, payment_id => $payment->id },
            } )->then( sub ($refund) {
                return { payment_id => $payment->id, amount_cents => $cents, refund_id => $refund->{id}, status => $refund->{status} };
            } );
        } );
    }

    # Instalment row $row_id took money after its entitlement's drop asked for a
    # refund and its schedule was cancelled: the entitlement, or undef.
    sub paid_after_drop ( $class, $db, $row_id ) {
        my ($eid) = @{ $db->select( 'payments', 'entitlement_id', { id => $row_id } )->array // [] };
        my $e = $eid && Registry::DAO::Entitlement->find( $db, { id => $eid } ) or return undef;
        # A place that changed offers has no payment of its own: its schedule
        # was made, and is cancelled, under the member of its chain that was paid for.
        return undef unless Registry::DAO::Payment->refund_requested( $db, $eid )
            && grep { $_->payment_id && Registry::DAO::Payment->schedule_cancelled( $db, $_->payment_id, $_->id ) }
                $e->chain($db)->@*;
        return $e;
    }

    # Refunds row $row_id, which took money after a drop, under the key a re-drop
    # would use. A promise of what was sent.
    sub refund_after_drop ( $class, $db, $row_id ) {
        return Mojo::Promise->resolve->then( sub {
            my $e = $class->paid_after_drop( $db, $row_id ) or return;
            my ($request) = grep { $_->{payment}->id eq $row_id } $class->request( $db, $e )->@*;
            return $request && $class->send_request( $db, $e, $request );
        } );
    }

    sub _on_instalments ( $class, $db, $e ) {
        my ($plan) = grep { $_->{id} eq $e->payment_plan_id } $e->offer_version($db)->payment_plans($db)->@*;
        return ( $plan->{kind} // '' ) eq 'instalments';
    }

    # What Stripe lets be refunded of $request's payment: its charge less what
    # it has refunded, the figure the refund is capped at. Stripe is the
    # source of truth, so a request above it is cut to it and the studio's
    # admins are told the two differ. A refund already sent under the request's
    # key is not looked up: its own refund is in that figure. Resolves to the
    # cents to send, 0 for none.
    sub stripe_headroom ( $class, $db, $entitlement, $request ) {
        my $payment = $request->{payment};
        my $cents   = $request->{amount_cents};
        return Mojo::Promise->resolve($cents) if $payment->refund_sent( $db, $request->{idempotency_key} );
        return Mojo::Promise->resolve->then( sub {
            $payment->stripe_client->retrieve_payment_intent_async( $payment->stripe_payment_intent_id,
                { 'expand[]' => 'latest_charge' } );
        } )->catch( sub ($error) {
            die Registry::DAO::Payment::REFUND_NOT_SENT . ": Stripe's record of payment " . $payment->id . " could not be read: $error";
        } )->then( sub ($intent) {
            my $charge = $intent->{latest_charge};
            die Registry::DAO::Payment::REFUND_NOT_SENT . ': Stripe shows no charge for payment ' . $payment->id . "\n"
                unless ref $charge eq 'HASH' && defined $charge->{amount} && defined $charge->{amount_refunded};
            my $left = $charge->{amount} - $charge->{amount_refunded};
            if ( $left < $cents && Registry::DAO::Payment->claim_disagreement( $db, $payment->id ) ) {
                Registry::DAO::Notification->alert_admins( $db, 'Stripe and Registry disagree on a refund',
                    'Registry asked to refund ' . sprintf( '%.2f', $cents / 100 ) . ' of payment ' . $payment->id
                    . " for entitlement " . $entitlement->id . ', but Stripe shows only ' . sprintf( '%.2f', $left / 100 )
                    . ' of its charge not yet refunded. ' . ( $left > 0 ? 'That much was refunded.' : 'Nothing was refunded.' )
                    . ' Check the charge in the tenant\'s Stripe dashboard.', { entitlement_id => $entitlement->id, payment_id => $payment->id } );
            }
            return $left < $cents ? ( $left > 0 ? $left : 0 ) : $cents;
        } );
    }

    # Nothing to ask when there is nothing to send: a refusal or a decline only passes through.
    method nothing_to_ask ( $db, $run ) { $run->data->{refund_refused} || defined $run->data->{refund_declined} }

    # The run names the entitlement (refund_entitlement_id). Only a run whose
    # refund was approved (by its policy, or by an admin) sends anything.
    method process ( $db, $form_data, $run = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        return {} if $run && ( $run->data->{refund_refused} || defined $run->data->{refund_declined} );
        my $id = $run ? $run->data->{refund_entitlement_id} : undef;
        my $entitlement = defined $id && !ref $id && Registry::DAO::Entitlement->find( $db, { id => $id } );
        return { stay => 1, errors => ['Choose a booking to refund'] } unless $entitlement;
        # Asked again here: another person posting to this run's URL gets no further.
        if ( my $stranger = Registry::DAO::WorkflowSteps::ChooseChangeTarget->stranger( $entitlement,
                $run->data->{user}, 'refund' ) ) {
            return { stay => 1, errors => [$stranger] };
        }

        return { stay => 1, errors => ['This refund has not been approved'] } unless $run->data->{refund_approved};

        # The flag alone is not trusted: a request, if the run has one, must be approved
        # and about this booking, and a policy that needs approval needs a request.
        my $asked = Registry::DAO::EntitlementRequest->for_run( $db, $run->id );
        my $needs = Registry::DAO::OfferVersion->approval_for( $entitlement->offer_version($db)->policies->{refund} // {} ) eq 'required';
        if ($asked) {
            return { stay => 1, errors => ["This request is not for this run's booking"] }
                unless $asked->kind eq 'refund' && $asked->entitlement_id eq $entitlement->id;
            return { stay => 1, errors => ['This refund was not approved'] } unless $asked->state eq 'approved';
        }
        elsif ($needs) {
            return { stay => 1, errors => ['This refund has no approved request'] };
        }
        # The cutoff is judged when it was asked, not when an admin got to it.
        if ( my $refusal = __PACKAGE__->refusal( $db, $entitlement, $asked && $asked->created_at ) ) {
            return { refund_refused => $refusal };
        }

        my $requests = __PACKAGE__->request( $db, $entitlement );
        # What was paid so far is what is refunded, so an instalment billed while the
        # request waited is refunded too; the admins who approved less are told.
        my $approved = ( $run->data->{refund_outcome} // {} )->{amount_cents};
        my $sending  = sum0( map { $_->{amount_cents} } @$requests );
        if ( defined $approved && $sending > $approved ) {
            Registry::DAO::Notification->alert_admins( $db, 'A refund is larger than the one approved',
                sprintf( 'The refund approved for entitlement %s was %.2f, but %.2f was paid by the time it was sent, '
                    . 'so %.2f is being refunded.', $entitlement->id, $approved / 100, $sending / 100, $sending / 100 ),
                { entitlement_id => $entitlement->id } );
        }
        __PACKAGE__->stop_instalments( $db, $entitlement );

        # One refund per payment, in turn, from a resolved promise, so a
        # guard's REFUND_NOT_SENT is a rejection the failure branch reports
        # rather than a 500. A retry finds the refunds already made by their keys.
        my ( @sent, $failed_on );
        my $chain = Mojo::Promise->resolve;
        for my $request (@$requests) {
            $chain = $chain->then( sub {
                $failed_on = $request->{payment};
                return __PACKAGE__->send_request( $db, $entitlement, $request );
            } )->then( sub ($sent = undef) { push @sent, $sent if $sent } );
        }
        return $chain->then(
            sub {
                return { refund_requested => {
                    entitlement_id => $entitlement->id,
                    amount_cents   => sum0( map { $_->{amount_cents} } @sent ),
                    refund_id      => ( $sent[0] // {} )->{refund_id},
                    status         => ( $sent[0] // {} )->{status},
                    refunds        => \@sent,
                } };
            },
            sub ($error) {
                $failed_on->record_refund_failure( $db, $error ) if $failed_on;
                my $message = "$error" =~ s/(?: at \S+ line [0-9]+\.?)?\s*\z//r;    # the admin needs the reason, not our file
                # Some refunds are made already, and asking again will not repeat them.
                return { stay => 1, errors => [ sprintf '%.2f of %.2f was refunded (%d of %d payments) and the rest was not: %s. '
                    . 'It is safe to ask again; refunds already made are not repeated.',
                    sum0( map { $_->{amount_cents} } @sent ) / 100, sum0( map { $_->{amount_cents} } @$requests ) / 100,
                    scalar @sent, scalar @$requests, $message =~ s{\.+\z}{}r ] } if @sent;
                my $sent    = Registry::DAO::Payment->classify_refund_failure($error) eq 'not_sent'
                    ? 'Nothing was sent to Stripe' : 'Stripe may or may not have it; asking again is safe';
                return { stay => 1, errors => ["Refund not requested ($sent): $message"] };
            },
        );
    }
}

1;
