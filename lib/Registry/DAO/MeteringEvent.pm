# ABOUTME: The metering ledger: one append-only row per use, recorded once per source against the entitlement that grants it.
# ABOUTME: record joins the caller's transaction and never throws for a missing grant or resource; the use is kept with a reason.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::MeteringEvent :isa(Registry::DAO::Object) {
    use Registry::DAO::Entitlement;
    use Carp qw( croak );
    use Mojo::JSON qw( to_json );
    use JSON::PP ();    # JSON::PP::true below; Mojo::JSON may use Cpanel::JSON::XS instead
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

    # The quoted $opt{schema} (default registry): the PriceOps site a right is read from and a use is
    # written to. A workflow's author schema holds the right to run it.
    sub _site ( $class, $db, %opt ) { $db->dbh->quote_identifier( $opt{schema} // 'registry' ) }

    # Records one use of resource $args->{resource} of the site $opt{schema} (default
    # registry), by the tenant whose slug is the current schema (registry's own uses are
    # the platform tenant's), against $args->{entitlement_id} when given (a user's right
    # to run it, say) or else the tenant's own right, once per ($args->{source_kind}, $args->{source_id}): a repeat
    # returns the stored row and writes nothing. It joins the caller's
    # transaction. A use nothing grants, or of a resource that does not exist,
    # is still recorded, with the reason, so recording never stops a send or a run.
    sub record ( $class, $db, $args, %opt ) {
        $db = $db->db if $db isa Registry::DAO;
        my $site = $class->_site( $db, %opt );
        my %a = ( labels => {}, quantity => 1, %$args );
        defined $a{$_} && length $a{$_} or croak "record needs $_" for qw( meter_key resource source_kind source_id );
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;

        my $holder = $db->query('SELECT id FROM registry.tenants WHERE slug = current_schema()')->array
            // croak 'no tenant has the current schema as its slug';
        my $resource = $db->query( "SELECT id FROM $site.resources WHERE name = ?", $a{resource} )->array;
        # unattributed => 1: record against no right (reason no_entitlement) without looking one up. A resource
        # missing from the site still gives no_resource: metering_events_no_resource_reason ties the two.
        my $granted  = !$resource || $opt{unattributed} ? undef
            : $a{entitlement_id} ? $class->_entitlement( $db, $site, $a{entitlement_id}, $a{resource} )
            : $class->entitlement_for( $db, $holder->[0], $a{resource}, $a{meter_key}, %opt );

        # Fixed now, so a domain that lapses later does not respend what it lifted.
        my $counts = $granted && $class->allowance( $db, $granted, $a{resource}, $a{labels}, pending => 0, %opt );
        my $table  = ( $opt{schema} // 'registry' ) . '.metering_events';    # the abstract layer quotes each part
        my $row = $db->insert( $table, {
            holder_tenant_id => $holder->[0],
            resource_id      => $resource ? $resource->[0] : undef,
            entitlement_id   => $granted  ? $granted->id   : undef,
            reason           => $granted ? undef : $resource ? 'no_entitlement' : 'no_resource',
            labels           => { -json => { %{ $a{labels} }, counts_toward_allowance => $counts ? JSON::PP::true : JSON::PP::false } },
            ( map { $_ => $a{$_} } qw( meter_key quantity source_kind source_id ) ),
            ( defined $a{occurred_at} ? ( occurred_at => $a{occurred_at} ) : () ),
        }, { on_conflict => \'(source_kind, source_id) do nothing', returning => '*' } )->expand->hash;

        # A concurrent record of this source waits on the unique key, then does nothing.
        $row //= $db->select( $table, '*',
            { source_kind => $a{source_kind}, source_id => $a{source_id} } )->expand->hash
            // croak "metering event $a{source_kind}/$a{source_id} was neither inserted nor found";
        $tx->commit if $tx;
        return $class->new( $row->%* );
    }

    # The in-effect entitlement, in site $opt{schema} (default registry), of $holder
    # ({ tenant_id, user_id }, either may be absent; a plain id is a tenant) whose version
    # grants resource $resource_name, or undef. With several, the user's first, then those
    # whose version carries $meter_key, then the earliest in effect, then by id.
    sub entitlements_for ( $class, $db, $holder, $resource_name, $meter_key = undef, %opt ) {
        $holder = { tenant_id => $holder } unless ref $holder eq 'HASH';
        return map { $_->{entitlement} } $class->rights_to( $db, $holder, [$resource_name], $meter_key, %opt )->{$resource_name}->@*;
    }

    # What entitlements_for gives for each of @$resource_names, asked in one query: { name => [ { entitlement, audience,
    # has_allowance } ] }, with a list for each name. audience is what run_audience says, and without has_allowance
    # remaining has nothing to count.
    sub rights_to ( $class, $db, $holder, $resource_names, $meter_key = undef, %opt ) {
        $db = $db->db if $db isa Registry::DAO;
        my $site = $class->_site( $db, %opt );
        my $in_effect = Registry::DAO::Entitlement->in_effect_sql( 'e', q{tstzrange(now(), now(), '[]')} );
        my %rights    = map { $_ => [] } @$resource_names;
        for my $row ( $db->query( <<~"SQL", @$holder{qw( tenant_id user_id )}, $resource_names, $meter_key )->expand->hashes->each ) {
            SELECT e.*, r.name AS to_resource, v.policies->'run_audience' AS to_audience,
                   coalesce(v.policies->'allowances' @> jsonb_build_array(jsonb_build_object('resource', r.name)), false) AS to_allowance
              FROM $site.entitlements e
              JOIN $site.offer_versions v ON v.id = e.offer_version_id
              JOIN $site.resources r      ON r.id = v.resource_id
                  OR r.id IN (SELECT s.resource_id FROM $site.offer_version_resources s
                               WHERE s.offer_version_id = v.id)
             WHERE (e.holder_tenant_id = ?::uuid OR e.holder_user_id = ?::uuid) AND r.name = ANY(?::text[]) AND $in_effect
             ORDER BY (e.holder_user_id IS NOT NULL) DESC,
                      EXISTS (SELECT 1 FROM $site.offer_version_meters m
                               WHERE m.offer_version_id = v.id AND m.meter_key = ?) DESC,
                      lower(e.in_effect), e.id
            SQL
            my ( $name, $audience, $has_allowance ) = delete $row->@{qw( to_resource to_audience to_allowance )};
            push $rights{$name}->@*, { entitlement => Registry::DAO::Entitlement->new(%$row), audience => $audience, has_allowance => $has_allowance };
        }
        return \%rights;
    }

    # The first of entitlements_for, or undef.
    sub entitlement_for ( $class, $db, $holder, $resource_name, $meter_key = undef, %opt ) {
        my ($first) = $class->entitlements_for( $db, $holder, $resource_name, $meter_key, %opt );
        return $first;    # a bare (list)[0] is the empty list, not undef, when nothing is held
    }

    # The entitlement $id of site $site (already quoted) if it is in effect now and its version
    # grants resource $resource_name, else undef: a given id is checked as a search would.
    sub _entitlement ( $class, $db, $site, $id, $resource_name ) {
        my $in_effect = Registry::DAO::Entitlement->in_effect_sql( 'e', q{tstzrange(now(), now(), '[]')} );
        my $row = $db->query( <<~"SQL", $id, $resource_name )->expand->hash;
            SELECT e.* FROM $site.entitlements e
              JOIN $site.offer_versions v ON v.id = e.offer_version_id
              JOIN $site.resources r      ON r.id = v.resource_id
                  OR r.id IN (SELECT s.resource_id FROM $site.offer_version_resources s
                               WHERE s.offer_version_id = v.id)
             WHERE e.id = ? AND r.name = ? AND $in_effect
             LIMIT 1
            SQL
        return $row ? Registry::DAO::Entitlement->new( $row->%* ) : undef;
    }

    # The run_audience policy of $entitlement's version in site $opt{schema} (default registry): a list
    # of staff, parent and anonymous, or undef when it names none (everyone).
    sub run_audience ( $class, $db, $entitlement, %opt ) {
        $db = $db->db if $db isa Registry::DAO;
        my $site = $class->_site( $db, %opt );
        my $row = $db->query( "SELECT policies->'run_audience' FROM $site.offer_versions WHERE id = ?",
            $entitlement->offer_version_id )->expand->array;
        return $row ? $row->[0] : undef;
    }

    # The allowance of $entitlement's version on resource $resource_name that
    # events labelled \%labels fall under, as { units, used }; undef when it has
    # none or a lifting condition holds for the holder at $opt{at} (default now).
    # used counts the holder's counting events across versions (per holder, the
    # default: the email allowance), or with per => 'entitlement' only those
    # recorded against $entitlement, so each pack a holder buys is its own; and
    # for a per-holder allowance, unless pending => 0, the bulk mail still queued
    # or scheduled. With an undef $entitlement it is the resource's first limit.
    sub allowance ( $class, $db, $entitlement, $resource_name, $labels, %opt ) {
        $db = $db->db if $db isa Registry::DAO;
        my $at   = $opt{at} // 'now';
        my $site = $class->_site( $db, %opt );
        return $class->_limit( $db, $resource_name, $at ) unless $entitlement;

        require Registry::DAO::OfferVersion;
        my ( $holder, $user ) = ( $entitlement->holder_tenant_id, $entitlement->holder_user_id );
        $holder // $user // return undef;    # a child's right has no allowance
        # Read from site $opt{schema} (default registry), whichever schema $db is in: a tenant's cloned copy is its own to write.
        # The allowance is chosen and its labels used in SQL, from the stored jsonb, so a
        # Perl that decodes JSON true as a plain 1 cannot change what they match.
        my $found = $db->query( <<~"SQL", $entitlement->offer_version_id, $resource_name, to_json($labels) )->expand->hash
            SELECT n - 1 AS idx, a->'units' AS units, coalesce(a->'lifted_by', '[]'::jsonb) AS lifted_by,
                   coalesce(a->>'per', 'holder') = 'entitlement' AS per_entitlement
              FROM $site.offer_versions v,
                   jsonb_array_elements(coalesce(v.policies->'allowances', '[]'::jsonb)) WITH ORDINALITY AS t(a, n)
             WHERE v.id = ? AND a->>'resource' = ? AND ?::jsonb @> coalesce(a->'labels', '{}'::jsonb)
             ORDER BY n LIMIT 1
            SQL
            or return undef;
        # shortcut: condition_met is judged against $db, not the site schema; harmless for today's lifted_by
        # conditions (none reads an unqualified table), so fix this if one does.
        return undef if grep { Registry::DAO::OfferVersion->condition_met( $db, $_, { holder_tenant_id => $holder, holder_user_id => $user }, $at ) }
            $found->{lifted_by}->@*;

        # used and pending are one statement, so one snapshot: an email whose send commits
        # between two reads would be counted in neither.
        my @version = ( $found->{idx}, $entitlement->offer_version_id );
        my $per_entitlement = $found->{per_entitlement};
        my ( $pending, @pending_binds ) = $holder && !$per_entitlement && ( $opt{pending} // 1 ) && $resource_name eq 'email sending'
            ? $class->_pending_sql( $db, $holder, @version, $site )
            : '0';
        # A tenant's uses are its own events; a user's are those against the user's rights, whose
        # events carry the instance tenant as holder.
        # A right a person holds carries the instance as its events' holder too: those events are hers, not the tenant's.
        my $who = $per_entitlement ? 'e.entitlement_id = ?'
            : $holder ? "e.holder_tenant_id = ? AND NOT EXISTS (SELECT 1 FROM $site.entitlements ue WHERE ue.id = e.entitlement_id AND ue.holder_user_id IS NOT NULL)"
            : "e.entitlement_id IN (SELECT id FROM $site.entitlements WHERE holder_user_id = ?)";
        my @binds = ( @pending_binds, $per_entitlement ? $entitlement->id : $holder // $user, $resource_name, @version );
        my $used = $db->query( <<~"SQL", @binds )->array->[0];
            SELECT coalesce(sum(e.quantity), 0) + $pending FROM $site.metering_events e
              JOIN $site.resources r ON r.id = e.resource_id
             WHERE $who AND r.name = ?
               AND e.labels @> coalesce((SELECT v.policies->'allowances'->(?::int)->'labels' FROM $site.offer_versions v WHERE v.id = ?), '{}'::jsonb)
               AND e.labels @> '{"counts_toward_allowance": true}'
            SQL
        return { units => $found->{units}, used => $used };
    }

    # A scalar subquery for the bulk mail the holder has queued or scheduled but not sent, if the
    # allowance counts bulk mail: notifications SendNotifications still tries (unsent, under
    # 3 days old), and recipients of scheduled messages not yet sent. Returns ( $sql, @binds ),
    # for the caller to put the binds where the SQL sits; just '0' when the holder has no schema.
    sub _pending_sql ( $class, $db, $holder, $idx, $version_id, $site ) {
        my $slug   = $db->query( 'SELECT slug FROM registry.tenants WHERE id = ?', $holder )->array->[0] // return '0';
        my $schema = $db->dbh->quote_identifier($slug);
        my $marks  = join ',', ('?') x Registry::DAO::Notification::BULK_TYPES;
        return ( <<~"SQL", $idx, $version_id, Registry::DAO::Notification::BULK_TYPES );
            (SELECT CASE WHEN '{"bulk": true}'::jsonb @> coalesce((SELECT policies->'allowances'->(?::int)->'labels'
                                                                     FROM $site.offer_versions WHERE id = ?), '{}'::jsonb)
                    THEN (SELECT count(*) FROM $schema.notifications
                           WHERE channel = 'email' AND type::text IN ($marks) AND sent_at IS NULL
                             AND created_at > now() - interval '3 days')
                       + (SELECT count(*) FROM $schema.message_recipients mr JOIN $schema.messages m ON m.id = mr.message_id
                           WHERE m.message_type IN ('announcement', 'update')
                             AND m.scheduled_for IS NOT NULL AND m.sent_at IS NULL AND m.cancelled_at IS NULL)
                    ELSE 0 END)
            SQL
    }

    # The resource's first limit that counts everyone, as { units, used } for
    # its period at $at, or undef when it has none. Only the day period is
    # built, so any other croaks. A day is the date in the limit's zone: its
    # bounds, and the date of $at, are worked out in Postgres. used is the
    # places offered or accepted for that day, plus the day's signups made
    # without one of those places (an accepted place's own signup is the same
    # place).
    sub _limit ( $class, $db, $resource_name, $at ) {
        my $row   = $db->query( 'SELECT id, limits FROM registry.resources WHERE name = ?', $resource_name )->expand->hash;
        my $limit = $class->_pick_limit( $row ? $row->{limits} : [] ) or return undef;
        $class->_day_zone($limit)
            // croak sprintf( 'no limit period %s', $limit->{period} ? to_json( $limit->{period} ) : 'all time' );

        my $used = $class->_used( $db, $row->{id}, $limit, $at );
        return { units => $limit->{units}, used => $used };
    }

    # What $limit of resource $resource_id has used in its own window at $at: the limit's day (see
    # _limit) for a day period, every use ever for none. Only those two periods exist. Waitlist
    # places are studio-signup places, so only the signup resource's tenant_signups limit counts them.
    sub _used ( $class, $db, $resource_id, $limit, $at ) {
        my $zone = $class->_day_zone($limit)
            // return $db->query( 'SELECT coalesce(sum(quantity), 0) FROM registry.metering_events WHERE resource_id = ? AND meter_key = ?',
                $resource_id, $limit->{meter} )->array->[0];
        my $when = $at eq 'now' ? undef : $at;
        return $db->query( <<~'SQL', $when, $zone, $resource_id, $limit->{meter} )->array->[0];
            WITH d AS (
                SELECT (coalesce($1::timestamptz, now()) AT TIME ZONE $2)::date AS day
            ), bounds AS (
                SELECT (day::timestamp AT TIME ZONE $2) AS lo, ((day + 1)::timestamp AT TIME ZONE $2) AS hi, day FROM d
            )
            SELECT (SELECT count(*) FROM registry.waitlist_entries w, bounds
                     WHERE w.resource_id = $3 AND w.state IN ('offered', 'accepted') AND w.place_day = bounds.day
                       AND $4 = 'tenant_signups' AND (SELECT name FROM registry.resources WHERE id = $3) = 'new studio signup')
                 + (SELECT coalesce(sum(e.quantity), 0) FROM registry.metering_events e, bounds
                     WHERE e.resource_id = $3 AND e.meter_key = $4
                       AND e.occurred_at >= bounds.lo AND e.occurred_at < bounds.hi
                       AND NOT EXISTS (SELECT 1 FROM registry.waitlist_entries w
                                        WHERE w.resource_id = $3 AND w.state = 'accepted' AND w.tenant_id = e.source_id))
            SQL
    }

    # The first of $limits that counts everyone, or undef.
    sub _pick_limit ( $class, $limits ) {
        return ( grep { ( $_->{counts} // '' ) eq 'everyone' } @$limits )[0];
    }

    # The zone of a day-period limit, or undef.
    sub _day_zone ( $class, $limit ) {
        my $period = $limit->{period} // {};
        return ( $period->{kind} // '' ) eq 'day' ? $period->{zone} : undef;
    }

    # The date, 'YYYY-MM-DD', in the zone of the resource's daily limit at
    # $opt{at} (default now): the day a place offered then would hold.
    sub place_day ( $class, $db, $resource_name, %opt ) {
        $db = $db->db if $db isa Registry::DAO;
        my $limits = $db->query( 'SELECT limits FROM registry.resources WHERE name = ?', $resource_name )->expand->array;
        my ($zone) = grep {defined} map { $class->_day_zone($_) } grep { ( $_->{counts} // '' ) eq 'everyone' } ( $limits ? $limits->[0]->@* : () );
        $zone // croak "$resource_name has no daily limit";
        return $db->query( q{SELECT (coalesce(?::timestamptz, now()) AT TIME ZONE ?)::date::text}, $opt{at}, $zone )->array->[0];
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
        my $due = $class->_due_where;
        return $db->query( <<~"SQL", $limit )->hashes->to_array;
            SELECT e.id, e.meter_key, e.quantity, extract(epoch FROM e.occurred_at)::bigint AS occurred_at_epoch,
                   t.stripe_customer_id
              FROM registry.metering_events e
              JOIN registry.entitlements en ON en.id = e.entitlement_id
              JOIN registry.tenants t       ON t.id = en.holder_tenant_id
             WHERE $due
             ORDER BY e.occurred_at, e.id
             LIMIT ?
            SQL
    }

    # The condition for "Stripe should be told of this use now", over metering_events e, its
    # entitlements en and the holder's tenants t. due_for_stripe sends what it holds and
    # usage_by_tenant counts it as waiting, so the two cannot drift. A LEFT JOINed en with no
    # row fails it.
    sub _due_where ($class) {
        return <<~'SQL';
            (NOT e.backfilled AND e.stripe_reported_at IS NULL
               AND en.stripe_subscription_id IS NOT NULL AND t.stripe_customer_id IS NOT NULL
               AND EXISTS (SELECT 1 FROM registry.offer_version_meters m
                            WHERE m.offer_version_id = en.offer_version_id AND m.meter_key = e.meter_key
                              AND e.labels @> m.labels AND m.stripe_price_id IS NOT NULL)
               AND (NOT e.stripe_ambiguous OR e.stripe_first_attempt_at > now() - interval '20 hours')
               AND e.occurred_at > now() - interval '35 days')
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

    # Every resource limit, for the operator: [ { resource_id, resource, meter,
    # units, period, used } ]. `used` is the count in the limit's own window:
    # today in its zone for a day period, every use for none.
    sub resource_limits ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        my @rows;
        for my $r ( $db->query( 'SELECT id, name, limits FROM registry.resources WHERE jsonb_array_length(limits) > 0 ORDER BY name' )->expand->hashes->each ) {
            for my $l ( $r->{limits}->@* ) {
                push @rows, {
                    resource_id => $r->{id}, resource => $r->{name}, meter => $l->{meter}, units => $l->{units},
                    period => $l->{period} ? $l->{period}{kind} . ( $l->{period}{zone} ? " ($l->{period}{zone})" : '' ) : 'all time',
                    used   => $class->_used( $db, $r->{id}, $l, 'now' ),
                };
            }
        }
        return \@rows;
    }

    # Every tenant's uses per meter, for the operator: [ { slug, name, meter_key,
    # total, last_30_days, waiting, parked } ] by slug then meter key. The
    # ledger is registry's alone, so one query covers every tenant. waiting is
    # what due_for_stripe would send now; a use it never will (backfilled,
    # unpriced, no customer) is not waiting.
    sub usage_by_tenant ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        my $due = $class->_due_where;
        return $db->query( <<~"SQL" )->hashes->to_array;
            SELECT t.slug, t.name, e.meter_key,
                   count(*)::int AS total,
                   (count(*) FILTER (WHERE e.occurred_at > now() - interval '30 days'))::int AS last_30_days,
                   (count(*) FILTER (WHERE $due))::int AS waiting,
                   (count(*) FILTER (WHERE e.stripe_ambiguous AND e.stripe_reported_at IS NULL
                                        AND e.stripe_first_attempt_at <= now() - interval '20 hours'))::int AS parked
              FROM registry.metering_events e
              JOIN registry.tenants t ON t.id = e.holder_tenant_id
              LEFT JOIN registry.entitlements en ON en.id = e.entitlement_id
             GROUP BY t.slug, t.name, e.meter_key
             ORDER BY t.slug, e.meter_key
            SQL
    }
}

1;
