# ABOUTME: entitlement-stripe-move step: applies a refund Stripe reported to the entitlements its payment bought.
# ABOUTME: Follows Stripe, never the offer's refund policy: a full refund ends one, a partial one is recorded.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::ApplyStripeRefund :isa(Registry::DAO::WorkflowStep) {
    use List::Util qw( sum0 );
    use Registry::DAO::Entitlement;
    use Registry::DAO::Notification;
    use Registry::DAO::Payment;
    use Registry::DAO::WorkflowSteps::ApplyRefundPolicy;

    # The refunds stored Connect event $event reports, each naming its
    # payment_intent: a refund.* event carries one; charge.refunded lists the
    # charge's when Stripe includes them.
    sub refunds ( $class, $event ) {
        my $object = ref $event eq 'HASH' && ref $event->{data} eq 'HASH' ? $event->{data}{object} : undef;
        return () unless ref $object eq 'HASH';
        my $type = $event->{type} // '';
        my @refunds = $type =~ /\A(?:charge\.)?refund\.\w+\z/ ? ($object)
            : $type eq 'charge.refunded' && ref $object->{refunds} eq 'HASH' ? @{ $object->{refunds}{data} // [] }
            : ();
        return grep { defined $_->{id} && !ref $_->{id} && defined $_->{payment_intent} && !ref $_->{payment_intent} }
            map { { payment_intent => $object->{payment_intent}, %$_ } } grep { ref eq 'HASH' } @refunds;
    }

    # Applies the stored event the run was created for (run data
    # stripe_event_id) once: it is locked, read only for this schema's tenant,
    # and marked applied in the same transaction as what it changes, so a
    # second run for it waits and then finds nothing to do. A dispute event is
    # left to the apply-dispute step.
    method process ( $db, $form_data, $run = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        my $event_id = $run ? $run->data->{stripe_event_id} : undef;
        return { stay => 1, errors => ['This run names no stored Stripe event'] }
            unless defined $event_id && !ref $event_id;

        my $tx     = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my $stored = $db->query( q{
            SELECT e.payload FROM registry.webhook_events e JOIN registry.tenants t ON t.id = e.tenant_id
             WHERE e.stripe_event_id = ? AND t.slug = current_schema() AND e.processed_at IS NULL
               AND e.event_type NOT LIKE 'charge.dispute.%'
               FOR UPDATE OF e
        }, $event_id )->expand->hash;
        if ($stored) {
            $self->_apply( $db, $_ ) for __PACKAGE__->refunds( $stored->{payload} );
            $db->query( 'UPDATE registry.webhook_events SET processed_at = now() WHERE stripe_event_id = ?',
                $event_id );
        }
        $tx->commit if $tx;
        return {};
    }

    # A succeeded refund of a payment Registry made here, matched by the intent
    # stored on that payment. A cart charge is shared among the entitlements it
    # bought in proportion to what each has not yet had refunded of its share,
    # rounding down, the leftover cents one each to the largest remainders
    # (ties: the one created first); an instalment or change payment belongs
    # to its one entitlement. Each part is recorded against its payment.
    # What the entitlement's chain has paid so far reaching nothing ends the
    # chain's current entitlement as refunded.
    method _apply ( $db, $refund ) {
        # One that failed or was canceled gave nothing back, whatever was recorded of it when it was asked for.
        if ( ( $refund->{status} // '' ) =~ /\A(?:failed|canceled)\z/ ) {
            my $undone = Registry::DAO::Entitlement->reverse_refund( $db, $refund->{id} );
            Registry::DAO::Notification->alert_admins( $db, 'A refund Registry counted as made has failed',
                sprintf( 'Stripe says refund %s of %d cents is %s, so it is no longer counted as paid back to the %d booking(s) it was recorded against. '
                    . 'Check the charge in the studio\'s Stripe dashboard.', $refund->{id}, $refund->{amount} // 0, $refund->{status}, scalar @$undone ),
                { refund_id => $refund->{id} } ) if @$undone;
            return;
        }
        return unless ( $refund->{status} // '' ) eq 'succeeded';
        my ($amount) = grep { /\A[1-9][0-9]{0,11}\z/ } $refund->{amount} // '';
        return unless $amount;
        my $payment = $db->query( 'SELECT id, amount_cents, entitlement_id FROM payments WHERE stripe_payment_intent_id = ? FOR UPDATE',
            $refund->{payment_intent} )->hash or return;

        my @entitlements = $payment->{entitlement_id}
            ? ( scalar Registry::DAO::Entitlement->find( $db, { id => $payment->{entitlement_id} } ) )
            : sort { $a->created_at cmp $b->created_at || $a->id cmp $b->id }
                grep { $_->payment_share_cents } Registry::DAO::Entitlement->created_by_payment( $db, $payment->{id} );
        @entitlements = grep { defined } @entitlements;
        return unless @entitlements;
        # A refund Registry asked for names its entitlement (on the refund, or by the
        # key it was sent under): that entitlement's alone. Anything else, a
        # dashboard refund, is shared among the payment's entitlements.
        my $key = Registry::DAO::Payment->refund_key_of( $db, $payment->{id}, $refund->{id} ) // '';
        my ($asked) = ( $refund->{metadata} // {} )->{entitlement_id} // $key =~ /\Arefund:entitlement:([0-9a-f-]{36}):/;
        if ( defined $asked && !ref $asked and my ($own) = grep { $_->id eq $asked } @entitlements ) {
            @entitlements = ($own);
        }
        # Another event reporting the same refund adds nothing.
        return if $db->query( 'SELECT 1 FROM entitlement_refunds WHERE stripe_refund_id = ? AND entitlement_id = ANY (?)',
            $refund->{id}, [ map { $_->id } @entitlements ] )->rows;

        my @left  = map {
            my $l = ( $payment->{entitlement_id} ? $payment->{amount_cents} : $_->payment_share_cents )
                - Registry::DAO::Payment->refunded_on_payment( $db, $_->id, $payment->{id} );
            $l > 0 ? $l : 0
        } @entitlements;
        my $total = sum0(@left) or return;
        if ( $amount > $total ) {
            # Stripe holds the record: the refund stands there, and the admins hear that Registry's books differ.
            my $message = "Stripe refund $refund->{id} of $amount cents on payment $payment->{id} is more than its "
               . "entitlements' unrefunded $total cents; $total applied";
            warn "$message\n";
            Registry::DAO::Notification->alert_admins( $db, 'Stripe and Registry disagree on a refund',
                "$message. Check the charge in the studio's Stripe dashboard.", { payment_id => $payment->{id} } )
                if Registry::DAO::Payment->claim_disagreement( $db, $payment->{id} );
            $amount = $total;
        }
        my @part = do { use integer; map { $amount * $_ / $total } @left };
        my $rest = $amount - sum0(@part);
        $part[$_]++ for ( sort { ( $amount * $left[$b] ) % $total <=> ( $amount * $left[$a] ) % $total || $a <=> $b }
            0 .. $#left )[ 0 .. $rest - 1 ];

        for my $i ( 0 .. $#entitlements ) {
            next unless $part[$i];
            my $e = $entitlements[$i];
            $e->record_refund( $db, { amount_cents => $part[$i], stripe_refund_id => $refund->{id}, payment_id => $payment->{id} } );
            my $head = $self->_current( $db, $e );
            next unless $head->state eq 'active' && $head->paid_cents($db) <= 0;
            $head->end( $db, 'refunded', $refund->{id} );
            # Refunded however it came about, its schedule must not keep billing.
            Registry::DAO::WorkflowSteps::ApplyRefundPolicy->stop_instalments( $db, $head );
        }
    }

    # The entitlement $e was transferred to, and it in turn, until the one
    # nothing took over from; $e itself when it was never transferred.
    method _current ( $db, $e ) {
        while ( my $next = $db->query( 'SELECT id FROM entitlements WHERE transferred_from_entitlement_id = ?', $e->id )->array ) {
            $e = Registry::DAO::Entitlement->find( $db, { id => $next->[0] } );
        }
        return $e;
    }
}

1;
