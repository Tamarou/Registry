# ABOUTME: entitlement-stripe-move step: applies a refund Stripe reported to the entitlements its payment bought.
# ABOUTME: Follows Stripe, never the offer's refund policy: a full refund ends one, a partial one is recorded.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::ApplyStripeRefund :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'money';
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
        elsif ( $run && $self->_dispute_unapplied( $db, $run, $event_id ) ) {
            # A tenant's workflow copy made before apply-dispute existed would drop the dispute silently.
            Registry::DAO::Notification->alert_admins( $db, 'A Stripe dispute was not applied: its workflow is out of date',
                "Stripe event $event_id is a dispute, and this tenant's entitlement-stripe-move workflow has no apply-dispute step, so nothing ended the booking. Re-import the workflows, then apply the event by hand.",
                { stripe_event_id => $event_id } );
        }
        $tx->commit if $tx;
        return {};
    }

    method _dispute_unapplied ( $db, $run, $event_id ) {
        return $db->query( q{
            SELECT 1 FROM registry.webhook_events e JOIN registry.tenants t ON t.id = e.tenant_id
             WHERE e.stripe_event_id = ? AND t.slug = current_schema() AND e.processed_at IS NULL
               AND e.event_type LIKE 'charge.dispute.%'
               AND NOT EXISTS ( SELECT 1 FROM workflow_steps s WHERE s.workflow_id = ? AND s.slug = 'apply-dispute' )
        }, $event_id, $run->workflow_id )->rows;
    }

    # A succeeded refund of a payment Registry made here, matched by the intent
    # stored on that payment, is applied by Entitlement->take_back, which a
    # lost dispute shares.
    method _apply ( $db, $refund ) {
        # One that failed or was canceled gave nothing back, whatever was recorded of it when it was asked for.
        if ( ( $refund->{status} // '' ) =~ /\A(?:failed|canceled)\z/ ) {
            Registry::DAO::Payment->record_failed_refund( $db, $refund );
            Registry::DAO::Payment->note_failed_recorded_refund( $db, $refund );
            my $undone = Registry::DAO::Entitlement->reverse_refund( $db, $refund->{id} );
            Registry::DAO::Entitlement->restore_after_failed_refund( $db, $refund->{id}, $undone );
            Registry::DAO::Notification->alert_admins( $db, 'A refund Registry counted as made has failed',
                sprintf( 'Stripe says refund %s of %d cents is %s, so it is no longer counted as paid back to the %d booking(s) it was recorded against. '
                    . 'Check the charge in the tenant\'s Stripe dashboard.', $refund->{id}, $refund->{amount} // 0, $refund->{status}, scalar @$undone ),
                { refund_id => $refund->{id} } ) if @$undone;
            return;
        }
        return unless ( $refund->{status} // '' ) eq 'succeeded';
        my ($amount) = grep { /\A[1-9][0-9]{0,11}\z/ } $refund->{amount} // '';
        return unless $amount;
        my $ended = Registry::DAO::Entitlement->take_back( $db, {
            id => $refund->{id}, amount => $amount, payment_intent => $refund->{payment_intent},
            ended_as => 'refunded', noun => 'refund', asked => ( $refund->{metadata} // {} )->{entitlement_id} } );
        # Refunded however it came about, its schedule must not keep billing.
        Registry::DAO::WorkflowSteps::ApplyRefundPolicy->stop_instalments( $db, $_ ) for @$ended;
    }
}

1;
