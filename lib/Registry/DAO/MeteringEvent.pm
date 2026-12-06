# ABOUTME: The metering ledger: one append-only row per use, recorded once per source against the entitlement that grants it.
# ABOUTME: record joins the caller's transaction and never throws for a missing grant or resource; the use is kept with a reason.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::MeteringEvent :isa(Registry::DAO::Object) {
    use Registry::DAO::Entitlement;
    use Carp qw( croak );
    use Mojo::JSON qw( to_json );
    use Registry::DAO::Notification;

    field $id :param :reader;
    field $entitlement_id :param :reader = undef;
    field $holder_tenant_id :param :reader;
    field $resource_id :param :reader = undef;
    field $reason :param :reader = undef;              # no_entitlement or no_resource, set exactly when entitlement_id is not
    field $meter_key :param :reader;
    field $quantity :param :reader;
    field $labels :param :reader;
    field $occurred_at :param :reader;
    field $source_kind :param :reader;
    field $source_id :param :reader;
    field $backfilled :param :reader;
    field $stripe_reported_at :param :reader = undef;
    field $stripe_report_error :param :reader = undef;
    field $stripe_first_attempt_at :param :reader = undef;
    field $stripe_ambiguous :param :reader;
    field $stripe_alerted_at :param :reader = undef;
    field $created_at :param :reader;

    # The ledger is the provider's: registry's, whichever schema $db is in.
    sub table { 'registry.metering_events' }

    # Records one use of registry resource $args->{resource}, by the tenant
    # whose slug is the current schema (registry's own uses are the platform
    # tenant's), once per ($args->{source_kind}, $args->{source_id}): a repeat
    # returns the stored row and writes nothing. It joins the caller's
    # transaction. A use nothing grants, or of a resource that does not exist,
    # is still recorded, with the reason, so recording never stops a send or a run.
    sub record ( $class, $db, $args ) {
        $db = $db->db if $db isa Registry::DAO;
        my %a = ( labels => {}, quantity => 1, %$args );
        defined $a{$_} && length $a{$_} or croak "record needs $_" for qw( meter_key resource source_kind source_id );
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;

        my $holder = $db->query('SELECT id FROM registry.tenants WHERE slug = current_schema()')->array
            // croak 'no tenant has the current schema as its slug';
        my $resource = $db->query( 'SELECT id FROM registry.resources WHERE name = ?', $a{resource} )->array;
        my $granted  = $resource && $class->entitlement_for( $db, $holder->[0], $a{resource}, $a{meter_key} );

        # Fixed now, so a domain that lapses later does not respend what it lifted.
        my $counts = $granted && $class->allowance( $db, $granted, $a{resource}, $a{labels}, pending => 0 );
        my $row = $db->insert( $class->table, {
            holder_tenant_id => $holder->[0],
            resource_id      => $resource ? $resource->[0] : undef,
            entitlement_id   => $granted  ? $granted->id   : undef,
            reason           => $granted ? undef : $resource ? 'no_entitlement' : 'no_resource',
            labels           => { -json => { %{ $a{labels} }, counts_toward_allowance => $counts ? JSON::PP::true : JSON::PP::false } },
            ( map { $_ => $a{$_} } qw( meter_key quantity source_kind source_id ) ),
            ( defined $a{occurred_at} ? ( occurred_at => $a{occurred_at} ) : () ),
        }, { on_conflict => \'(source_kind, source_id) do nothing', returning => '*' } )->expand->hash;

        # A concurrent record of this source waits on the unique key, then does nothing.
        $row //= $db->select( $class->table, '*',
            { source_kind => $a{source_kind}, source_id => $a{source_id} } )->expand->hash
            // croak "metering event $a{source_kind}/$a{source_id} was neither inserted nor found";
        $tx->commit if $tx;
        return $class->new( $row->%* );
    }

    # The in-effect registry entitlement of tenant $holder_tenant_id whose
    # version grants resource $resource_name, or undef. With several, those
    # whose version carries $meter_key first, then the earliest in effect, then
    # by id.
    sub entitlement_for ( $class, $db, $holder_tenant_id, $resource_name, $meter_key = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        my $in_effect = Registry::DAO::Entitlement->in_effect_sql( 'e', q{tstzrange(now(), now(), '[]')} );
        my $row = $db->query( <<~"SQL", $holder_tenant_id, $resource_name, $meter_key )->expand->hash;
            SELECT e.* FROM registry.entitlements e
              JOIN registry.offer_versions v ON v.id = e.offer_version_id
              JOIN registry.resources r      ON r.id = v.resource_id
                  OR r.id IN (SELECT s.resource_id FROM registry.offer_version_resources s
                               WHERE s.offer_version_id = v.id)
             WHERE e.holder_tenant_id = ? AND r.name = ? AND $in_effect
             ORDER BY EXISTS (SELECT 1 FROM registry.offer_version_meters m
                               WHERE m.offer_version_id = v.id AND m.meter_key = ?) DESC,
                      lower(e.in_effect), e.id
             LIMIT 1
            SQL
        return $row ? Registry::DAO::Entitlement->new( $row->%* ) : undef;
    }

    # The allowance of $entitlement's version on resource $resource_name that
    # events labelled \%labels fall under, as { units, used }; undef when it has
    # none or a lifting condition holds for the holder at $opt{at} (default now).
    # used counts the holder's counting events across versions, and unless
    # pending => 0 the bulk mail still queued or scheduled. With an undef
    # $entitlement it is the resource's first limit.
    sub allowance ( $class, $db, $entitlement, $resource_name, $labels, %opt ) {
        $db = $db->db if $db isa Registry::DAO;
        my $at = $opt{at} // 'now';
        return $class->_limit( $db, $resource_name, $at ) unless $entitlement;

        require Registry::DAO::OfferVersion;
        my $holder = $entitlement->holder_tenant_id // return undef;
        # Read from registry, whichever schema $db is in: a tenant's cloned copy is its own to write.
        # The allowance is chosen and its labels used in SQL, from the stored jsonb, so a
        # Perl that decodes JSON true as a plain 1 cannot change what they match.
        my $found = $db->query( <<~'SQL', $entitlement->offer_version_id, $resource_name, to_json($labels) )->expand->hash
            SELECT n - 1 AS idx, a->'units' AS units, coalesce(a->'lifted_by', '[]'::jsonb) AS lifted_by
              FROM registry.offer_versions v,
                   jsonb_array_elements(coalesce(v.policies->'allowances', '[]'::jsonb)) WITH ORDINALITY AS t(a, n)
             WHERE v.id = ? AND a->>'resource' = ? AND ?::jsonb @> coalesce(a->'labels', '{}'::jsonb)
             ORDER BY n LIMIT 1
            SQL
            or return undef;
        return undef if grep { Registry::DAO::OfferVersion->condition_met( $db, $_, { holder_tenant_id => $holder }, $at ) }
            $found->{lifted_by}->@*;

        my @allowance = ( $found->{idx}, $entitlement->offer_version_id );
        my $used = $db->query( <<~'SQL', $holder, $resource_name, @allowance )->array->[0];
            SELECT coalesce(sum(e.quantity), 0) FROM registry.metering_events e
              JOIN registry.resources r ON r.id = e.resource_id
             WHERE e.holder_tenant_id = ? AND r.name = ?
               AND e.labels @> coalesce((SELECT v.policies->'allowances'->(?::int)->'labels' FROM registry.offer_versions v WHERE v.id = ?), '{}'::jsonb)
               AND e.labels @> '{"counts_toward_allowance": true}'
            SQL
        $used += $class->_pending( $db, $holder, @allowance ) if ( $opt{pending} // 1 ) && $resource_name eq 'email sending';
        return { units => $found->{units}, used => $used };
    }

    # Bulk mail the holder has queued or scheduled but not sent, if the allowance
    # counts bulk mail: notifications SendNotifications still tries (unsent, under
    # 3 days old), and recipients of scheduled messages not yet sent.
    sub _pending ( $class, $db, $holder, $idx, $version_id ) {
        return 0 unless $db->query( q{SELECT '{"bulk": true}'::jsonb @> coalesce((SELECT policies->'allowances'->(?::int)->'labels'
            FROM registry.offer_versions WHERE id = ?), '{}'::jsonb)}, $idx, $version_id )->array->[0];
        my $slug   = $db->query( 'SELECT slug FROM registry.tenants WHERE id = ?', $holder )->array->[0] // return 0;
        my $schema = $db->dbh->quote_identifier($slug);
        my @types  = Registry::DAO::Notification::BULK_TYPES;
        my $marks  = join ',', ('?') x @types;
        # Task 10 adds AND cancelled_at IS NULL to the messages count.
        return $db->query( <<~"SQL", @types )->array->[0];
            SELECT (SELECT count(*) FROM $schema.notifications
                     WHERE channel = 'email' AND type::text IN ($marks) AND sent_at IS NULL
                       AND created_at > now() - interval '3 days')
                 + (SELECT count(*) FROM $schema.message_recipients mr JOIN $schema.messages m ON m.id = mr.message_id
                     WHERE m.message_type IN ('announcement', 'update')
                       AND m.scheduled_for IS NOT NULL AND m.sent_at IS NULL)
            SQL
    }

    # The resource's first everyone-limit, judged at $at. None of its periods
    # are built yet (Task 14), so one that exists croaks.
    sub _limit ( $class, $db, $resource_name, $at ) {
        my $limits = $db->query( 'SELECT limits FROM registry.resources WHERE name = ?', $resource_name )->expand->array;
        my $limit  = $limits && $limits->[0][0] or return undef;
        croak sprintf 'no limit period %s', $limit->{period} ? to_json( $limit->{period} ) : 'all time';
    }

    # undef: no limit (none on the version, or lifted). Otherwise what is left, never below 0.
    sub remaining ( $class, $db, $entitlement, $resource_name, $labels, %opt ) {
        my $a = $class->allowance( $db, $entitlement, $resource_name, $labels, %opt ) // return undef;
        my $left = $a->{units} - $a->{used};
        return $left > 0 ? $left : 0;
    }

    # Uses Stripe should be told of, oldest first: [ { id, meter_key, quantity, occurred_at_epoch,
    # stripe_customer_id } ]. Never a backfilled use (history is not billed), a reported one, one past
    # Stripe's 35 days, one whose version has no priced meter for it, or one whose holder has no
    # customer or subscription yet. An ambiguous failure is retried only for 20 hours after its first
    # attempt, inside Stripe's dedupe window, so it can never be counted twice.
    sub due_for_stripe ( $class, $db, $limit = 500 ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( <<~'SQL', $limit )->hashes->to_array;
            SELECT e.id, e.meter_key, e.quantity, extract(epoch FROM e.occurred_at)::bigint AS occurred_at_epoch,
                   t.stripe_customer_id
              FROM registry.metering_events e
              JOIN registry.entitlements en ON en.id = e.entitlement_id
              JOIN registry.tenants t       ON t.id = en.holder_tenant_id
             WHERE NOT e.backfilled AND e.stripe_reported_at IS NULL
               AND en.stripe_subscription_id IS NOT NULL AND t.stripe_customer_id IS NOT NULL
               AND EXISTS (SELECT 1 FROM registry.offer_version_meters m
                            WHERE m.offer_version_id = en.offer_version_id AND m.meter_key = e.meter_key
                              AND e.labels @> m.labels AND m.stripe_price_id IS NOT NULL)
               AND (NOT e.stripe_ambiguous OR e.stripe_first_attempt_at > now() - interval '20 hours')
               AND e.occurred_at > now() - interval '35 days'
             ORDER BY e.occurred_at, e.id
             LIMIT ?
            SQL
    }

    # Claims a use for one post, right before it: false when it is reported already, or an earlier attempt
    # may have landed and is past 20 hours (Stripe's dedupe window). Otherwise the use is marked ambiguous
    # until Stripe answers, so a post whose outcome is never stamped (a crash) stays capped too, and
    # its first attempt is stamped once. Returns { was_ambiguous, token }: what the use was before, and a token
    # for this claim (the row's xmin, which every later claim changes), which a clear refusal hands back.
    sub mark_attempted ( $class, $db, $id ) {
        $db = $db->db if $db isa Registry::DAO;
        my $row = $db->query( <<~'SQL', $id )->hash or return undef;
            WITH o AS (SELECT id, stripe_ambiguous AS was FROM registry.metering_events WHERE id = ? FOR UPDATE)
            UPDATE registry.metering_events e
               SET stripe_ambiguous = true, stripe_first_attempt_at = coalesce(e.stripe_first_attempt_at, now())
              FROM o
             WHERE e.id = o.id AND e.stripe_reported_at IS NULL
               AND (NOT e.stripe_ambiguous OR e.stripe_first_attempt_at > now() - interval '20 hours')
            RETURNING o.was, e.xmin::text AS token
            SQL
        return { was_ambiguous => $row->{was} ? 1 : 0, token => $row->{token} };
    }

    sub mark_reported ( $class, $db, $id ) {
        $db = $db->db if $db isa Registry::DAO;
        $db->update( $class->table, { stripe_reported_at => \'now()', stripe_report_error => undef },
            { id => $id, stripe_reported_at => undef } );
    }

    # A clear refusal means this attempt did not land, so the claim's ambiguity is lifted (back to what the
    # claim found) and the use is retried without the 20-hour cap. Only while $claim is still the latest
    # claim: if another has been made since, its post may have landed, and the ambiguity stays.
    sub mark_refused ( $class, $db, $id, $error, $claim = { was_ambiguous => 0, token => '' } ) {
        $db = $db->db if $db isa Registry::DAO;
        $db->query( <<~'SQL', $error, $claim->{token}, $claim->{was_ambiguous} ? 1 : 0, $id );
            UPDATE registry.metering_events
               SET stripe_report_error = ?,
                   stripe_ambiguous = CASE WHEN xmin::text = ?::text THEN ?::boolean ELSE stripe_ambiguous END
             WHERE id = ? AND stripe_reported_at IS NULL
            SQL
    }

    sub mark_ambiguous ( $class, $db, $id, $error ) {
        $db = $db->db if $db isa Registry::DAO;
        $db->update( $class->table, { stripe_ambiguous => 1, stripe_report_error => $error },
            { id => $id, stripe_reported_at => undef } );
    }

    # Uses nobody has been told about that Stripe will not now hear of, or soon will not: parked after an
    # ambiguous failure, or billable but unreported for 30 days (Stripe takes none past 35).
    # [ { id, holder_slug, meter_key, occurred_at, why } ], oldest first. Backfilled history is never one.
    sub needing_alert ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( <<~'SQL' )->hashes->to_array;
            SELECT a.id, a.holder_slug, a.meter_key, a.occurred_at::text AS occurred_at, a.why FROM (
              SELECT e.id, t.slug AS holder_slug, e.meter_key, e.occurred_at,
                     CASE WHEN e.stripe_ambiguous AND e.stripe_first_attempt_at <= now() - interval '20 hours'
                          THEN 'parked after an ambiguous failure' ELSE 'unreported for 30 days' END AS why
                FROM registry.metering_events e
                JOIN registry.tenants t ON t.id = e.holder_tenant_id
               WHERE NOT e.backfilled AND e.stripe_reported_at IS NULL AND e.stripe_alerted_at IS NULL
            ) a
             WHERE a.why = 'parked after an ambiguous failure' OR (
                   a.occurred_at <= now() - interval '30 days' AND EXISTS (
                     SELECT 1 FROM registry.metering_events e
                       JOIN registry.entitlements en ON en.id = e.entitlement_id
                       JOIN registry.offer_version_meters m ON m.offer_version_id = en.offer_version_id
                        AND m.meter_key = e.meter_key AND e.labels @> m.labels
                      WHERE e.id = a.id))
             ORDER BY a.occurred_at, a.id
            SQL
    }

    sub mark_alerted ( $class, $db, $ids ) {
        $db = $db->db if $db isa Registry::DAO;
        $db->update( $class->table, { stripe_alerted_at => \'now()' }, { id => { -in => $ids }, stripe_alerted_at => undef } ) if @$ids;
    }

    # Serialises checks and writes against one key until the transaction ends.
    sub lock_for ( $class, $db, $key ) {
        $db = $db->db if $db isa Registry::DAO;
        $db->query( q{SELECT pg_advisory_xact_lock(hashtextextended('metering:' || ?, 0))}, $key );
    }
}

1;
