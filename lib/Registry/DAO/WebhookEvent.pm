# ABOUTME: The registry.webhook_events row: one Stripe event, claimed once, then stored or marked processed.
# ABOUTME: The webhook endpoints (Controller::Webhooks) record what they did with an event through these methods.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WebhookEvent :isa(Registry::DAO::Object) {
    sub table { 'registry.webhook_events' }

    # Event $event_id is processed, now.
    sub mark_processed ( $class, $db, $event_id ) {
        $db->query(
            q{UPDATE registry.webhook_events SET processed_at = now()
              WHERE stripe_event_id = ?}, $event_id
        );
    }

    # What of Stripe move $event is stored: the fields the code that applies it
    # reads (ApplyStripeRefund and ApplyStripeDispute, the held-refund settling
    # and the job that finds held refunds) and nothing else. A customer event is
    # kept as its id alone, and a charge's billing details, a dispute's evidence
    # and a customer's address never reach the table. Nothing is purged later:
    # what is not read is not stored.
    sub stripped ( $class, $event ) {
        my $keep = sub ( $from, @keys ) {
            return { map { $_ => $from->{$_} } grep { defined $from->{$_} && !ref $from->{$_} } @keys };
        };
        my $refund = sub ($r) {
            my $meta = ref $r->{metadata} eq 'HASH' ? $keep->( $r->{metadata}, 'entitlement_id' ) : {};
            return { %{ $keep->( $r, qw( id status amount payment_intent failure_reason ) ) },
                     %$meta ? ( metadata => $meta ) : () };
        };
        my $object = ref $event->{data} eq 'HASH' && ref $event->{data}{object} eq 'HASH' ? $event->{data}{object} : {};
        my $type   = $event->{type} // '';
        my $data   =
            $type =~ /\A(?:charge\.)?refund\.\w+\z/    ? $refund->($object)
          : $type eq 'charge.refunded'
            ? { %{ $keep->( $object, 'payment_intent' ) },
                refunds => { data => [ map { $refund->($_) } grep { ref eq 'HASH' }
                    @{ ref $object->{refunds} eq 'HASH' && ref $object->{refunds}{data} eq 'ARRAY'
                        ? $object->{refunds}{data} : [] } ] } }
          : $type =~ /\Acharge\.dispute\.\w+\z/        ? $keep->( $object, qw( id payment_intent status amount ) )
          :                                              $keep->( $object, 'id' );
        return { %{ $keep->( $event, qw( id type account ) ) }, data => { object => $data } };
    }

    # Stores Stripe move $event, stripped, with its account and tenant id, left
    # unprocessed for whatever applies it.
    sub store_move ( $class, $db, $event, $account, $tenant_id ) {
        $db->query(
            q{UPDATE registry.webhook_events
                 SET account = ?, tenant_id = ?, payload = ?::jsonb
               WHERE stripe_event_id = ?},
            $account, $tenant_id, { json => $class->stripped($event) }, $event->{id}
        );
    }

    # The refunds named by stored refund.updated and charge.refund.updated events
    # of tenant $slug received in the last $days days, oldest first.
    sub stored_refunds ( $class, $db, $slug, $days ) {
        return [ grep { ref eq 'HASH' && defined $_->{id} && !ref $_->{id} }
            map { $_->{refund} } $db->query( q{
                SELECT e.payload->'data'->'object' AS refund
                  FROM registry.webhook_events e JOIN registry.tenants t ON t.id = e.tenant_id
                 WHERE t.slug = ? AND e.event_type IN ('refund.updated', 'charge.refund.updated')
                   AND e.received_at > now() - make_interval(days => ?::int)
                 ORDER BY e.received_at
            }, $slug, $days )->expand->hashes->each ];
    }

    # Stores $event as store_move does, naming its tenant by slug.
    sub store_move_for_slug ( $class, $db, $event, $account, $slug ) {
        $db->query(
            q{UPDATE registry.webhook_events
                 SET account = ?, payload = ?::jsonb,
                     tenant_id = (SELECT id FROM registry.tenants WHERE slug = ?)
               WHERE stripe_event_id = ?}, $account, { json => $class->stripped($event) }, $slug, $event->{id}
        );
    }
}

1;
