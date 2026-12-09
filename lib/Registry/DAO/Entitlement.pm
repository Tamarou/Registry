# ABOUTME: A PriceOps entitlement: what a holder has after accepting an offer version under one of its plans.
# ABOUTME: The stamp (offer version and payment plan) is fixed at creation and enforced by the database.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::Entitlement :isa(Registry::DAO::Object) {
    use Registry::DAO::OfferVersion;
    use Registry::DAO::Resource;
    use Registry::DAO::FamilyMember;
    use Carp qw( croak );
    use List::Util qw( sum0 );

    field $id :param :reader;
    field $holder_user_id :param :reader = undef;             # a person
    field $holder_family_member_id :param :reader = undef;    # a child, held for by a payer
    field $holder_tenant_id :param :reader = undef;           # a tenant, in registry
    field $payer_user_id :param :reader = undef;              # set only when not the holder
    field $offer_version_id :param :reader;
    field $payment_plan_id :param :reader;    # the plan's id within its offer version
    field $in_effect :param :reader;          # tstzrange, half-open [start, end)
    field $created_at :param :reader;
    field $state :param :reader;                 # see LIFECYCLE
    field $ended_at :param :reader = undef;      # set once, by end()
    field $ended_reason :param :reader = undef;  # the Stripe refund or dispute id where there is one
    field $payment_id :param :reader = undef;           # the payment that created it, set at insert
    field $payment_share_cents :param :reader = undef;  # its share of that payment
    field $terms_version :param :reader = undef;        # the /terms version its booker agreed to, set at insert
    field $past_due_since :param :reader = undef;       # its earliest unpaid failed invoice's failure
    field $transferred_from_entitlement_id :param :reader = undef;  # its predecessor, set at insert
    field $stripe_subscription_id :param :reader = undef;           # its $0 metered subscription, as Stripe returned it
    field $stripe_subscription_ended_at :param :reader = undef;     # when Stripe cancelled that subscription

    sub table { 'entitlements' }

=head1 LIFECYCLE

C<state> is C<active> until end() moves it, once, to one ended state:
C<expired> (its occurrence ended; a full refund or lost dispute after that
still moves it to C<refunded> or C<dispute_lost>, keeping its period), C<refunded> (a full refund reported by
Stripe), C<dispute_lost> (a lost dispute), C<unpaid> (ended for a missed
payment) or C<transferred> (moved to another offer, as a new entitlement
naming it in C<transferred_from_entitlement_id>). Ending records C<ended_at>
and C<ended_reason> and closes the period at C<ended_at>. In effect at T
means active and the period covers T (in_effect_sql).

Past due is not a state, because an ended state is final: it is a flag on an
active entitlement: each failed Stripe invoice it owes is a row of
C<entitlement_past_due_invoices>, and C<past_due_since> is the earliest of
their failures. It keeps its units and stays in effect while past due.

=cut

    # $data names the holder, payer, stamp, and starts_at with an optional
    # ends_at; the period is stored half-open. A paid entitlement also names
    # payment_id and payment_share_cents, which nothing changes afterwards.
    sub create ( $class, $db, $data ) {
        my %row = %$data;
        my ( $starts_at, $ends_at ) = delete @row{qw( starts_at ends_at )};
        $class->require_offset( sub { croak @_ }, starts_at => $starts_at, ends_at => $ends_at );
        $row{in_effect} = \[ "tstzrange(?, ?, '[)')", $starts_at, $ends_at ];
        return $class->SUPER::create( $db, \%row );
    }

    # A time reads the same in every session only with a UTC offset: calls
    # $refuse with a message for the first of %times that has none. starts_at
    # is required; 'now' and an open end (undef) stand for themselves.
    sub require_offset ( $class, $refuse, %times ) {
        for my $name ( sort keys %times ) {
            my $t = $times{$name};
            next if !defined $t && $name ne 'starts_at';
            next if defined $t && !ref $t && $t =~ /\A(?:now|-?infinity)\z|\d[T ]\d\d:\d\d.*(?:Z|[+-]\d\d(?::?\d\d)?)\z/i;
            $refuse->( sprintf "%s %s has no UTC offset: give a time like 2026-12-01T09:00:00Z.\n", $name, $t // '(none)' );
        }
    }

    # Accepts offer version $data->{offer_version_id} under its payment plan
    # $data->{payment_plan_id} for the one holder $data names, in effect from
    # starts_at (default now): the one way a schedule-type offer is accepted.
    # Throws Registry::DAO::Entitlement::Refused, creating nothing, when the
    # version is not published and current at this moment, does not offer the
    # plan, the plan is one-time or instalments (an entitlement follows its
    # payment, not an accept), the holder already has this offer in effect, or a tenant
    # holder already has platform terms for payment processing. Joins the
    # caller's transaction.
    sub accept ( $class, $db, $data ) {
        $db = $db->db if $db isa Registry::DAO;
        my %row = ( starts_at => 'now', %$data );
        my ( $version_id, $plan_id ) = @row{qw( offer_version_id payment_plan_id )};
        my $refuse = sub ($why) { Registry::DAO::Entitlement::Refused->throw("$why\n") };
        $class->require_offset( $refuse, starts_at => $row{starts_at}, ends_at => $row{ends_at} );
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;

        # Locked: a supersede waits for this accept to commit, or this accept
        # waits for the supersede and then reads the version as retired.
        my ($offer_id) = @{ $db->query( q{
            SELECT offer_id FROM offer_versions
             WHERE id::text = ? AND published_at IS NOT NULL AND superseded_at IS NULL FOR SHARE
        }, $version_id // '' )->array // [] };
        $refuse->("Offer version $version_id is not on offer: it is unpublished or has been replaced.")
            unless $offer_id;

        my $kind = $db->select( 'offer_version_payment_plans', 'kind',
            { offer_version_id => $version_id, id => $plan_id // '' } )->array;
        $refuse->( sprintf "Offer version %s does not offer payment plan '%s'.", $version_id, $plan_id // '' )
            unless $kind;
        my %paid_for = ( one_time => 'one-time', instalments => 'instalments' );
        $refuse->("Payment plan '$plan_id' is $paid_for{ $kind->[0] }: it is accepted by paying for it.")
            if $paid_for{ $kind->[0] };

        # One phase of a schedule offer per holder at a time, as the exclusion
        # constraint has it; two accepts for one holder and offer take turns,
        # so the second reads the first and is refused here, not by it.
        my $holder = $row{holder_user_id} // $row{holder_family_member_id} // $row{holder_tenant_id};
        $db->query( 'SELECT pg_advisory_xact_lock(hashtextextended(?, 0))', "accept:$holder:$offer_id" );
        $refuse->('This holder already holds this offer in effect.')
            if $db->query( q{
                SELECT EXISTS (SELECT 1 FROM entitlements
                    WHERE coalesce(holder_user_id, holder_family_member_id, holder_tenant_id) = ?
                      AND offer_id = ? AND plan_kind NOT IN ('one_time', 'instalments')
                      AND in_effect && tstzrange(?::timestamptz, ?::timestamptz, '[)'))
            }, $holder, $offer_id, @row{qw( starts_at ends_at )} )->array->[0];

        # A tenant's platform terms for payment processing, one at a time across
        # offers: platform-entitlement-one-in-effect's rule, asked under its lock
        # so the refusal is this message rather than its trigger's error.
        if ( my $tenant = $row{holder_tenant_id} ) {
            $db->query( 'SELECT pg_advisory_xact_lock(hashtextextended(?, 0))', "platform_entitlement:$tenant" );
            $refuse->('This tenant already holds platform terms in effect: they must end before it accepts another platform offer.')
                if $db->query( q{
                    SELECT EXISTS (SELECT 1 FROM offer_versions v
                                     JOIN resources r ON r.id = v.resource_id
                                         OR r.id IN (SELECT s.resource_id FROM offer_version_resources s
                                                     WHERE s.offer_version_id = v.id)
                                    WHERE v.id = ? AND r.name = 'payment processing')
                       AND EXISTS (SELECT 1 FROM entitlements e
                                     JOIN offer_versions v ON v.id = e.offer_version_id
                                     JOIN resources r ON r.id = v.resource_id
                                         OR r.id IN (SELECT s.resource_id FROM offer_version_resources s
                                                     WHERE s.offer_version_id = v.id)
                                    WHERE e.holder_tenant_id = ? AND e.state = 'active'
                                      AND r.name = 'payment processing'
                                      AND e.in_effect && tstzrange(?::timestamptz, ?::timestamptz, '[)'))
                }, $version_id, $tenant, @row{qw( starts_at ends_at )} )->array->[0];
        }

        my $entitlement = $class->create( $db, \%row );
        $tx->commit if $tx;
        return $entitlement;
    }

    # Grants $data's entitlement holding units of $data->{resource_id}: either
    # `units` (a count, lowest free numbers first) or `unit_numbers` (named).
    # All or nothing, under the resource's lock.
    sub grant ( $class, $db, $data ) {
        $db = $db->db if $db isa Registry::DAO;
        my %row = %$data;
        my ( $resource_id, $count, $numbers ) = delete @row{qw( resource_id units unit_numbers )};

        my $tx       = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my $resource = Registry::DAO::Resource->locked( $db, $resource_id );
        my $version  = Registry::DAO::OfferVersion->find( $db, { id => $row{offer_version_id} } );
        croak "offer version $row{offer_version_id} does not buy resource $resource_id"
            unless $version && $version->buys( $db, $resource_id );
        $resource->claim( $db, $numbers ? scalar @$numbers : $count );

        my %held = map { $_ => 1 } $resource->held_units($db)->@*;
        $numbers //= [ ( grep { !$held{$_} } 1 .. $resource->capacity )[ 0 .. $count - 1 ] ];
        for my $n (@$numbers) {
            croak sprintf 'unit %s of %s (%s) is not free', $n, $resource->name, $resource_id
                if $n !~ /\A[1-9][0-9]*\z/ || $n > $resource->capacity || $held{$n}++;
        }

        my $entitlement = $class->create( $db, \%row );
        $db->insert( 'entitlement_units',
            { entitlement_id => $entitlement->id, resource_id => $resource_id, unit => $_ } )
            for @$numbers;
        $tx->commit if $tx;
        return $entitlement;
    }

    # The unit numbers this entitlement holds of $resource_id.
    method units ( $db, $resource_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->select( 'entitlement_units', 'unit',
            { entitlement_id => $id, resource_id => $resource_id }, 'unit' )->arrays->flatten->to_array;
    }

    # Entitlement $id, its row locked until the caller's transaction ends:
    # whether it is in effect now or later.
    sub lock_current ( $class, $db, $id ) {
        my $current = $class->in_effect_sql( 'e', 'tstzrange(now(), NULL)' );
        return $db->query( "SELECT $current FROM entitlements e WHERE e.id = ? FOR UPDATE", $id )->array->[0];
    }

    # How many units it holds, of every resource.
    method unit_count ($db) {
        return $db->select( 'entitlement_units', 'count(*)', { entitlement_id => $id } )->array->[0];
    }

    # The resources it holds units of, as a list of ids.
    method unit_resource_ids ($db) {
        return $db->select( 'entitlement_units', 'DISTINCT resource_id', { entitlement_id => $id } )
            ->arrays->flatten->each;
    }

    # Gives up every unit it holds.
    method release_units ($db) {
        $db->delete( 'entitlement_units', { entitlement_id => $id } );
    }

    # Takes units @units of $resource_id.
    method take_units ( $db, $resource_id, @units ) {
        $db->insert( 'entitlement_units', { entitlement_id => $id, resource_id => $resource_id, unit => $_ } )
            for @units;
    }

    # Moves the end of its period to $ends, keeping its start.
    # An in-place change, the one way besides end() an active period shortens:
    # entitlement_stamp is told so for this transaction.
    method end_period_at ( $db, $ends ) {
        __PACKAGE__->require_offset( sub { croak @_ }, ends_at => $ends );
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        $db->query( q{SELECT set_config('priceops.period_change', 'on', true)} );
        $db->query( q{UPDATE entitlements SET in_effect = tstzrange(lower(in_effect), ?, '[)') WHERE id = ?},
            $ends, $id );
        # Off again at once: a caller's own transaction goes on after this.
        $db->query( q{SELECT set_config('priceops.period_change', 'off', true)} );
        $tx->commit if $tx;
    }

    # Pillar 4: does $holder_id hold a unit of $resource_id in effect now?
    sub holds_unit_of ( $class, $db, $holder_id, $resource_id ) {
        $db = $db->db if $db isa Registry::DAO;
        my $in_effect = $class->in_effect_sql( 'e', q{tstzrange(now(), now(), '[]')} );
        return $db->query( qq{
            SELECT EXISTS (
                SELECT 1 FROM entitlement_units u JOIN entitlements e ON e.id = u.entitlement_id
                 WHERE u.resource_id = ? AND $in_effect
                   AND ? IN (e.holder_user_id, e.holder_family_member_id, e.holder_tenant_id))
        }, $resource_id, $holder_id )->array->[0];
    }

    # May tenant $tenant_id run workflow $slug? Only when it holds, in effect
    # now, the run:$slug resource from the platform tenant registry, by a
    # single-resource or a set version. Exact name match, live rows; through
    # Tenant->holds, the one seam, so a right recorded in a tenant's own schema
    # grants nothing.
    sub may_run ( $class, $db, $tenant_id, $slug ) {
        return 0 unless defined $slug && !ref $slug && length $slug;
        require Registry::DAO::Tenant;
        return Registry::DAO::Tenant->holds( $db, $tenant_id, "run:$slug" );
    }

    # The workflow gate's question: may the tenant whose schema is
    # $tenant_slug run $slug? may_run, or, for a slug registry does not have
    # (the platform offers no right to it, so the tenant wrote it), the right
    # to create workflows: ADR 004 (b). False for a slug that names no tenant.
    sub tenant_may_run ( $class, $db, $tenant_slug, $slug ) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Tenant;
        my $tenant = Registry::DAO::Tenant->find( $db, { slug => $tenant_slug } ) or return 0;
        return 1 if $class->may_run( $db, $tenant->id, $slug );
        return 0 if $class->registry_has_workflow( $db, $slug );
        return $class->may_run( $db, $tenant->id, 'workflow-creation' );
    }

    # Does registry have a workflow called $slug? Trimmed and case-folded, so
    # `Program-Creation` is registry's program-creation, never the tenant's own.
    sub registry_has_workflow ( $class, $db, $slug ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT 1 FROM registry.workflows
             WHERE lower(regexp_replace(slug, '^\s+|\s+$', '', 'g')) = lower(regexp_replace(?, '^\s+|\s+$', '', 'g'))
        }, $slug // '' )->rows ? 1 : 0;
    }

    # The one boundary comparison (ADR 005 8b), shared by a refund's cutoff and
    # a change's window: is $at (default the clock) at or before $boundary?
    # Inclusive: at exactly the boundary the action is still allowed.
    sub within_boundary ( $class, $db, $at, $boundary ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( 'SELECT coalesce(?::timestamptz, clock_timestamp()) <= ?::timestamptz', $at, $boundary )->array->[0];
    }

    # The one in-effect rule, as SQL over entitlement row $e (an alias or table
    # name): it is active and its period meets $when, a tstzrange expression.
    # A point T is tstzrange(T, T, '[]').
    sub in_effect_sql ( $class, $e, $when ) {
        return "($e.state = 'active' AND $e.in_effect && $when)";
    }

    # The one rule for whose place a day is, as SQL over entitlement row $e
    # and event row $ev: it was in effect when the event started, and is
    # active or ended by natural expiry (not refunded, lost to a dispute,
    # transferred or otherwise ended: that money went back). Roster, count
    # and mark_day share it; mark_day also refuses an absence for a day that
    # has not started, since only an absence earns a credit.
    sub held_at_start_sql ( $class, $e, $ev ) {
        return "($e.state IN ('active', 'expired') AND $e.in_effect @> $ev.time)";
    }

    # Entitlement $id, its row locked until the caller's transaction ends,
    # whatever its state: marking an expired booking's last day takes this.
    sub lock_row ( $class, $db, $id ) {
        return $db->query( 'SELECT 1 FROM entitlements WHERE id = ? FOR UPDATE', $id )->rows;
    }

    # Whether a refund or lost dispute still has something to end here: it
    # is active, or it expired naturally and nothing ended it since.
    method money_went_back { return $state eq 'active' || $state eq 'expired' }

    # Is it in effect at $t (default now)?
    method is_in_effect ( $db, $t = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        __PACKAGE__->require_offset( sub { croak @_ }, at => $t ) if defined $t;
        my $sql = __PACKAGE__->in_effect_sql( 'e',
            q{tstzrange(coalesce(?::timestamptz, now()), coalesce(?::timestamptz, now()), '[]')} );
        return $db->query( "SELECT $sql FROM entitlements e WHERE e.id = ?", $t, $t, $id )->array->[0];
    }

    # The one lifecycle move: ends it as $to_state for $reason at $at (default
    # now), closing its period there in the same UPDATE. The database refuses
    # any move out of an ended state but one: an expired booking whose money
    # then went back becomes refunded or dispute_lost, keeping the period it
    # expired with (see money_went_back).
    # An $at in the future is clamped to now: Stripe's clock may run ahead of
    # ours, and a period closed in the future would be out of effect at once yet
    # hold its place (the database refuses a raw ended_at like that).
    method end ( $db, $to_state, $reason, $at = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        __PACKAGE__->require_offset( sub { croak @_ }, ended_at => $at ) if defined $at;
        my $row = $db->query( q{
            UPDATE entitlements
               SET state = ?, ended_reason = ?,
                   ended_at  = CASE WHEN state = 'expired' THEN ended_at ELSE least(coalesce(?::timestamptz, now()), now()) END,
                   in_effect = CASE WHEN state = 'expired' THEN in_effect
                                    ELSE in_effect * tstzrange(NULL, least(coalesce(?::timestamptz, now()), now())) END
             WHERE id = ? RETURNING *
        }, $to_state, $reason, $at, $at, $id )->expand->hash;
        my $ended = __PACKAGE__->new(%$row);
        $ended->_end_unused_makeup_credits( $db, $to_state eq 'refunded' ? 'booking refunded' : 'dispute lost' )
            if $to_state eq 'refunded' || $to_state eq 'dispute_lost';
        return $ended;
    }

    # A booking whose money went back (refunded, or a lost dispute) ends the
    # make-up credits that hold no units, over its whole chain: each earlier
    # entitlement under its own stamped use policy, unless that says on_refund
    # keep. The payer is told. Each credit is locked before its units are
    # counted (the session entitlement, then the credit, as mark_day does); a
    # booked credit is left alone.
    method _end_unused_makeup_credits ( $db, $why ) {
        # Only a transferred booking has a chain to walk.
        for my $member ( defined $transferred_from_entitlement_id ? $self->chain($db)->@* : $self ) {
            my $use = $member->offer_version($db)->policies->{use} // {};
            next if ( $use->{kind} // '' ) ne 'makeup' || ( $use->{on_refund} // 'end' ) eq 'keep';
            for my $credit ( $member->makeup_credits($db)->@* ) {
                __PACKAGE__->lock_current( $db, $credit->id );
                $credit = __PACKAGE__->find( $db, { id => $credit->id } );
                next if $credit->state ne 'active' || $credit->unit_count($db);
                $credit->end( $db, 'expired', $why );
                $member->_tell_payer( $db, 'Your make-up class credit has ended',
                    $why eq 'dispute lost'
                        ? 'The payment was disputed and the dispute was lost, so its make-up class credit has ended.'
                        : 'The booking was refunded, so its make-up class credit has ended.',
                    $credit->id );
            }
        }
    }

    # [start, end] of each occurrence or session it holds units of, read
    # through Resource->occurrence_window.
    method occurrence_windows ($db) {
        $db = $db->db if $db isa Registry::DAO;
        return [ map { [ $_->occurrence_window($db) ] } grep { $_->event_id || $_->is_session($db) }
                map { scalar Registry::DAO::Resource->find( $db, { id => $_ } ) }
                $db->select( 'entitlement_units', 'DISTINCT resource_id', { entitlement_id => $id } )
                ->arrays->flatten->each ];
    }

    # Records that it owes failed Stripe invoice $invoice_id, which failed at
    # $failed_at (default now): past due until every invoice it owes is paid.
    # Once per invoice. Croaks, recording nothing, unless it is active.
    method mark_past_due ( $db, $invoice_id, $failed_at = undef ) {
        $self->_past_due( $db, sub ($db) {
            croak "entitlement $id is not active: an ended entitlement is not marked past due"
                unless $db->select( 'entitlements', 1, { id => $id, state => 'active' } )->rows;
            $db->query( q{
                INSERT INTO entitlement_past_due_invoices (entitlement_id, invoice_id, failed_at)
                VALUES (?, ?, coalesce(?::timestamptz, now())) ON CONFLICT DO NOTHING
            }, $id, $invoice_id, $failed_at );
        } );
    }

    # Records that invoice $invoice_id is paid: no longer past due once no
    # invoice it owes remains. Another invoice clears nothing.
    method clear_past_due ( $db, $invoice_id ) {
        $self->_past_due( $db, sub ($db) {
            $db->delete( 'entitlement_past_due_invoices', { entitlement_id => $id, invoice_id => $invoice_id } );
        } );
    }

    # Runs $change to its owed invoices under its row lock, so concurrent
    # marks and clears take turns, then sets past_due_since from what remains.
    method _past_due ( $db, $change ) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        $db->query( 'SELECT 1 FROM entitlements WHERE id = ? FOR UPDATE', $id );
        $change->($db);
        $past_due_since = $db->query( q{
            UPDATE entitlements SET past_due_since =
                (SELECT min(failed_at) FROM entitlement_past_due_invoices WHERE entitlement_id = ?)
             WHERE id = ? RETURNING past_due_since
        }, $id, $id )->array->[0];
        $tx->commit if $tx;
        return $self;
    }

    # Stripe's final failed retry of instalment row $row_id, which $invoice
    # reports: applies the missed_payment policy of the version the row's
    # entitlement was sold under. 'kept' (keep_and_owe: past due, admins
    # alerted, payer sent the pay link), 'grace' (the same, with a deadline)
    # or 'ended' (unpaid, its seat freed; the caller queues the schedule
    # cancel). undef, changing nothing, when Stripe is still retrying
    # (next_payment_attempt is set), no longer reports the invoice open (paid,
    # voided), the row is not a failed one, the entitlement is gone or ended,
    # or this invoice was applied already. Locked on the entitlement, so two
    # deliveries take turns and the second finds the first's mark. $created is
    # the Stripe event's time, which dates the past-due mark.
    sub apply_missed_payment ( $class, $db, $row_id, $invoice, $created = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        return undef if $invoice->{next_payment_attempt} || ( $invoice->{status} // '' ) ne 'open';
        my $invoice_id = $invoice->{id};
        return undef unless defined $invoice_id && !ref $invoice_id;

        my ($eid) = @{ $db->select( 'payments', 'entitlement_id', { id => $row_id, status => 'failed' } )->array // [] };
        return undef unless $eid;
        $db->query( 'SELECT 1 FROM entitlements WHERE id = ? FOR UPDATE', $eid );
        my $self = $class->find( $db, { id => $eid } );
        return undef unless $self && $self->state eq 'active';

        my $policy = $self->offer_version($db)->policies->{missed_payment} or return undef;
        my $kind   = $policy->{kind} // '';

        my ( $what, $child ) = $self->_instalment_text( $db, $invoice );

        my $tell = sub ( $why, $subject, $message ) { $class->_tell_once( $db, $eid, $invoice_id, $why, $subject, $message ) };

        my $days = $policy->{days};
        unless ( $kind =~ /\A(?:keep_and_owe|end|grace)\z/ && ( $kind ne 'grace' || ( defined $days && $days =~ /\A[1-9]\d*\z/ ) ) ) {
            $tell->( 'policy', 'A missed instalment has no usable policy',
                "Stripe could not collect the $what, but its offer's missed_payment policy is not one Registry can apply, so nothing was changed." );
            return undef;
        }

        # Stripe stopped after one attempt. Under Stripe's Automations
        # next_payment_attempt is never set on this event, so a first failure
        # looks final: ending a place on it would be a guess.
        if ( $kind eq 'end' && ( $invoice->{attempt_count} // 0 ) <= 1 ) {
            $tell->( 'first_attempt', 'A missed instalment was not ended',
                "Stripe stopped after one attempt at the $what, so Registry did not end the place: "
                . 'check the studio Stripe retry settings (not Automations), then end it by hand if it is owed.' );
            return undef;
        }

        if ( $kind eq 'end' ) {
            $self->_end_unpaid( $db, $invoice_id, $what,
                "after Stripe's last retry", "Stripe could not collect the $what after its last retry" );
            return 'ended';
        }

        return undef if $db->select( 'entitlement_past_due_invoices', 1,
            { entitlement_id => $eid, invoice_id => $invoice_id } )->rows;

        # Past due from when Stripe says the failure happened ($created, the
        # event's epoch seconds), not from when it was delivered here.
        my $failed_at;
        ($failed_at) = $db->query( 'SELECT to_timestamp(?)::text', $created )->array->@*
            if defined $created && !ref $created && $created =~ /\A\d{1,11}\z/;
        $self->mark_past_due( $db, $invoice_id, $failed_at );

        my $url      = $invoice->{hosted_invoice_url} // '';
        my $deadline = '';
        if ( $kind eq 'grace' ) {
            my ( undef, $by ) = $self->grace_deadline($db);
            $deadline = " If it is not paid before $by, ${child}'s place ends.";
        }

        $tell->( 'missed', 'An instalment was missed',
            "Stripe could not collect the $what after its last retry. The family has been sent the pay link; "
            . ( $kind eq 'grace' ? 'the place ends if it is not paid in time.' : 'the place is kept.' ) );
        $self->_mail_payer( $db, $invoice_id, $what, 'Your instalment could not be collected',
            "Your $what could not be collected." . ( length $url ? " Pay it here: $url." : '' ) . $deadline, $url );
        return $kind eq 'grace' ? 'grace' : 'kept';
    }

    # What an instalment invoice is, in words, for the family and the admins:
    # ( "$33.33 instalment for Ana in Chess", the child's name ).
    method _instalment_text ( $db, $invoice ) {
        my ($child) = map { $_->child_name } grep {defined}
            Registry::DAO::FamilyMember->find( $db, { id => $self->holder_family_member_id // '' } );
        $child //= 'the child';
        my ($place) = map { $_->name } map { Registry::DAO::Resource->find( $db, { id => $_ } ) } $self->unit_resource_ids($db);
        $place //= 'the booking';
        return ( sprintf( '$%.2f instalment for %s in %s', ( $invoice->{amount_due} // 0 ) / 100, $child, $place ), $child, $place );
    }

    # Emails whoever pays for it; with nobody to email, tells the admins so.
    method _mail_payer ( $db, $invoice_id, $what, $subject, $message, $pay_link = undef ) {
        require Registry::DAO::Notification;
        my $payer = $payer_user_id // $holder_user_id;
        return Registry::DAO::Notification->create( $db, {
            user_id => $payer, type => 'general', channel => 'email', subject => $subject, message => $message,
            metadata => { entitlement_id => $id, invoice_id => $invoice_id, pay_link => $pay_link // '' },
        } ) if $payer;
        __PACKAGE__->_tell_once( $db, $id, $invoice_id, 'no_payer', 'A missed instalment could not be emailed',
            "Nobody holds or pays for this place, so the family was not told about the $what." );
    }

    # Ends it unpaid on missed invoice $invoice_id: the payer is told (no pay
    # link: the invoice is voided with the schedule), the admins alerted. The
    # caller queues the schedule cancel, which also voids the invoice.
    method _end_unpaid ( $db, $invoice_id, $what, $payer_why, $admin_why ) {
        $self->end( $db, 'unpaid', $invoice_id );
        $self->_mail_payer( $db, $invoice_id, $what, 'Your place has ended',
            "Your $what could not be collected $payer_why, so the place has ended." );
        __PACKAGE__->_tell_once( $db, $id, $invoice_id, 'ended', 'An instalment was missed and the place ended',
            "$admin_why, so the place ended." );
    }

    # Every invoice it still owes, earliest failure first.
    method owed_invoice_ids ($db) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->select( 'entitlement_past_due_invoices', 'invoice_id',
            { entitlement_id => $id }, { -asc => [ 'failed_at', 'invoice_id' ] } )->arrays->flatten->to_array;
    }

    # Ends every active place whose grace has run out with its invoices still
    # unpaid, and returns their ids. $ended->($id) is called as each one's end
    # commits, for the caller to queue its schedule cancel then, not after
    # the whole sweep.
    # Stripe is the record: each owed invoice is read from $stripe (a client
    # for the studio's account) under the entitlement's lock, so a payment
    # landing meanwhile finds it ended and alerts the admins. A place Stripe
    # reports paid is kept (the paid event or the reconcile settles it); any
    # invoice no longer open (voided, uncollectible) is the studio's to
    # decide, so the admins are told once and it is kept. A place whose
    # invoices cannot be read is left for the next run: $failed->($id, $error).
    sub end_lapsed_grace ( $class, $db, $stripe, $failed = sub { }, $ended = sub { } ) {
        $db = $db->db if $db isa Registry::DAO;
        my @ended;
        my $past_due = $db->select( 'entitlements', 'id', { state => 'active', past_due_since => { '!=' => undef } },
            { -asc => 'past_due_since' } )->arrays->flatten->to_array;
        for my $eid (@$past_due) {
            try {
                if ( $class->_end_if_grace_lapsed( $db, $stripe, $eid ) ) {
                    push @ended, $eid;
                    $ended->($eid);
                }
            }
            catch ($e) { $failed->( $eid, $e ) }
        }
        return \@ended;
    }

    # Places ended unpaid whose Stripe schedule is not recorded as cancelled:
    # a cancel that was never queued or whose queueing was lost. Ids.
    sub unpaid_with_live_schedule ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT e.id FROM entitlements e JOIN payments p ON p.id = e.payment_id
             WHERE e.state = 'unpaid'
               AND EXISTS ( SELECT 1 FROM payments r WHERE r.entitlement_id = e.id AND r.stripe_schedule_id IS NOT NULL )
               AND NOT COALESCE(p.metadata->'cancelled_schedules', '[]') @> to_jsonb(e.id::text)
        } )->arrays->flatten->to_array;
    }

    sub _end_if_grace_lapsed ( $class, $db, $stripe, $eid ) {
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        $db->query( 'SELECT 1 FROM entitlements WHERE id = ? FOR UPDATE', $eid );
        my $self = $class->find( $db, { id => $eid } );
        return unless $self && $self->state eq 'active' && $self->is_past_due;
        my ($by) = $self->grace_deadline($db) or return;
        return unless $db->query( 'SELECT ?::timestamptz <= now()', $by )->array->[0];

        my %at = map { $_ => $stripe->retrieve_invoice($_) } @{ $self->owed_invoice_ids($db) };
        return if grep { ( $_->{status} // '' ) eq 'paid' } values %at;
        if ( my ($closed) = grep { ( $at{$_}{status} // '' ) ne 'open' } sort keys %at ) {
            $class->_tell_once( $db, $eid, $closed, 'grace_unconfirmed', 'A place whose grace ran out was kept',
                "Stripe reports invoice $closed as $at{$closed}{status}, not open, so Registry did not end the place "
                . 'whose grace ran out: end it by hand if it is owed.' );
            $tx->commit if $tx;
            return;
        }

        my ($first) = @{ $self->owed_invoice_ids($db) } or return;
        my ($what)  = $self->_instalment_text( $db, $at{$first} );
        my ( undef, $date ) = $self->grace_deadline($db);
        $self->_end_unpaid( $db, $first, $what, "before its grace ended on $date",
            "Stripe has not collected the $what, and its grace ended on $date" );
        $tx->commit if $tx;
        return 1;
    }

    # When a grace policy ends the place, as ( the instant, the date shown to
    # the family ): the studio's local midnight that starts the day after
    # (days) days past its earliest unpaid failure, so the last local day to
    # pay is paid up to its last minute. The studio's zone is its session's
    # location, UTC when it has none. Empty when it is not past due or its
    # policy is not grace; the T22 sweep ends a place once the instant is past.
    method grace_deadline ($db) {
        $db = $db->db if $db isa Registry::DAO;
        my $policy = $self->offer_version($db)->policies->{missed_payment} // {};
        return () unless ( $policy->{kind} // '' ) eq 'grace' && $policy->{days};
        my ($tz) = @{ $db->query( q{
            SELECT l.time_zone FROM entitlement_units u
              JOIN events e ON e.session_resource_id = u.resource_id
              JOIN locations l ON l.id = e.location_id
             WHERE u.entitlement_id = ? ORDER BY e.time LIMIT 1
        }, $id )->array // [] };
        $tz //= 'UTC';
        return @{ $db->query( q{
            WITH d AS (SELECT (past_due_since AT TIME ZONE $1)::date + $2::int + 1 AS day FROM entitlements WHERE id = $3)
            SELECT (day::timestamp AT TIME ZONE $1)::text, to_char(day, 'FMMonth FMDD, YYYY') FROM d WHERE day IS NOT NULL
        }, $tz, $policy->{days}, $id )->array // [] };
    }

    # Tells the tenant's admins once per entitlement, invoice and reason: a
    # redelivery finds the first telling.
    sub _tell_once ( $class, $db, $eid, $invoice_id, $why, $subject, $message ) {
        require Registry::DAO::Notification;
        my $meta = { entitlement_id => $eid, invoice_id => $invoice_id, why => $why };
        return if $db->query( 'SELECT 1 FROM notifications WHERE metadata @> ?::jsonb', { json => $meta } )->rows;
        Registry::DAO::Notification->alert_admins( $db, $subject, "$message (Entitlement $eid.)", $meta );
    }

    # Row $row_id's invoice $invoice was paid. Under the entitlement's lock,
    # so it is read as the sweep that may be ending it left it: an active one
    # no longer owes that invoice (and is past due no more when it owes
    # nothing else); one ended unpaid on that invoice, or on any it owed, has
    # been paid for by a family whose place is gone, so the admins are told
    # once to refund it or reinstate the place by hand. An ended one keeps what
    # it owed as history. The entitlement, or undef.
    sub paid_owed ( $class, $db, $row_id, $invoice ) {
        $db = $db->db if $db isa Registry::DAO;
        my ($eid) = @{ $db->select( 'payments', 'entitlement_id', { id => $row_id } )->array // [] };
        return undef unless $eid;
        $db->query( 'SELECT 1 FROM entitlements WHERE id = ? FOR UPDATE', $eid );
        my $self = $class->find( $db, { id => $eid } ) or return undef;
        my $paid = $invoice->{id} // '';
        if ( $self->state eq 'active' ) { $self->clear_past_due( $db, $paid ) }
        elsif ( $self->state eq 'unpaid'
                && ( ( $self->ended_reason // '' ) eq $paid || grep { $_ eq $paid } @{ $self->owed_invoice_ids($db) } ) ) {
            $class->_tell_once( $db, $eid, $paid, 'paid_after_ended', 'An instalment was paid after its place ended',
                "Stripe collected instalment invoice $paid after the place had already ended for a missed payment. "
                . 'By hand, refund it or reinstate the place.' );
        }
        return $self;
    }

    # Invoice $invoice was paid on $schedule, but no row of it is open to take
    # it (a cancel settled them, or Stripe billed past the plan): the family
    # has paid and nothing records it, so the admins are told once per
    # invoice to refund it or reinstate the place by hand. True when told.
    sub paid_unmatched ( $class, $db, $schedule, $invoice ) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Payment;
        my $eid  = Registry::DAO::Payment->entitlement_for_schedule( $db, $schedule );
        my $self = $eid && $class->find( $db, { id => $eid } ) or return 0;
        my ($what) = $self->_instalment_text( $db, { amount_due => $invoice->{amount_paid} // $invoice->{amount_due} } );
        $class->_tell_once( $db, $eid, $invoice->{id}, 'paid_unmatched', 'An instalment was paid that no row records',
            "Stripe collected invoice $invoice->{id}, the $what, but no instalment is open to record it. "
            . 'By hand, refund it or reinstate the place.' );
        return 1;
    }

    # Stripe cancelled instalment schedule $schedule (or the subscription it
    # managed) on its own. Registry changes nothing -- an absent schedule is no
    # reason to end or keep a place -- but the admins are told, once per
    # schedule, when an active place still has instalments nothing will bill.
    # A cancel Registry asked for is recorded, by schedule id, on its checkout
    # payment before Stripe is, and is not news. True when told.
    sub schedule_cancelled_at_stripe ( $class, $db, $schedule ) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Payment;
        my $eid  = Registry::DAO::Payment->entitlement_for_schedule( $db, $schedule ) or return 0;
        # Stripe sends two events for one cancel, each in its own transaction:
        # the second waits here and finds the first's alert.
        $db->query( 'SELECT 1 FROM entitlements WHERE id = ? FOR UPDATE', $eid );
        my $self = $class->find( $db, { id => $eid } ) or return 0;
        return 0 unless $self->state eq 'active';
        return 0 if Registry::DAO::Payment->schedule_cancel_requested( $db, $eid, $schedule );
        my ( $count, $cents ) = Registry::DAO::Payment->unbilled_instalments( $db, $schedule );
        return 0 unless $count;
        my ( undef, $child, $place ) = $self->_instalment_text( $db, {} );
        $class->_tell_once( $db, $eid, $schedule, 'cancelled_at_stripe', 'Stripe cancelled a family\'s instalments',
            sprintf( 'Stripe cancelled the instalments for %s in %s; %d payments of $%.2f are no longer scheduled. '
                . 'Nothing in Registry changed. Registry will not bill them: if the family still owes them, '
                . 'collect them from the family some other way; if the place should end, end it in Registry.',
                $child, $place, $count, $cents / 100 ) );
        return 1;
    }

    # Only an active entitlement is past due; an ended one keeps its owed
    # invoices and past_due_since as history.
    method is_past_due { return defined $past_due_since && $state eq 'active' ? 1 : 0 }

    # It and the entitlements it was transferred from, oldest first.
    method chain ($db) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            WITH RECURSIVE chain AS (
                SELECT e.*, 0 AS depth FROM entitlements e WHERE e.id = ?
                UNION ALL
                SELECT p.*, c.depth + 1 FROM entitlements p JOIN chain c ON p.id = c.transferred_from_entitlement_id
            )
            SELECT * FROM chain ORDER BY depth DESC
        }, $id )->expand->hashes->map( sub { delete $_->{depth}; __PACKAGE__->new(%$_) } )->to_array;
    }

    # The entitlement it was transferred to, and it in turn, until the one
    # nothing took over from; itself when it was never transferred.
    method current ($db) {
        $db = $db->db if $db isa Registry::DAO;
        my $e = $self;
        while ( my $next = $db->query( 'SELECT id FROM entitlements WHERE transferred_from_entitlement_id = ?', $e->id )->array ) {
            $e = __PACKAGE__->find( $db, { id => $next->[0] } );
        }
        return $e;
    }

    # What has been paid for it so far, over its chain: each entitlement's
    # share of the payment that created it and its instalment and change
    # payments that took money (refunded or not), less what was refunded
    # against each. A change payment's fee (metadata change_fee_cents) is the
    # studio's charge for changing, not part of the place's price.
    method paid_cents ($db) { __PACKAGE__->paid_cents_for( $db, [ $self->id ] )->{ $self->id } }

    # paid_cents for many entitlements at once: { id => cents }, one query.
    sub paid_cents_for ( $class, $db, $ids ) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Payment;
        # A payment's part is floored at nothing: a change charge refused in full is refunded with its fee, which was
        # never part of the place, and must not take the fee from what the booking paid for it. Refunds that name no
        # settled payment of the chain (a share of the checkout charge) come off the total.
        return { map { $_->[0] => $_->[1] } $db->query( q{
            WITH RECURSIVE chain(root, id, prev) AS (
                SELECT e.id, e.id, e.transferred_from_entitlement_id FROM entitlements e WHERE e.id = ANY(?::uuid[])
                UNION ALL
                SELECT c.root, p.id, p.transferred_from_entitlement_id FROM entitlements p JOIN chain c ON p.id = c.prev ),
            shares AS (SELECT c.root, sum(e.payment_share_cents) AS cents FROM chain c JOIN entitlements e ON e.id = c.id GROUP BY c.root),
            took   AS (SELECT c.root, sum(greatest(p.amount_cents - coalesce((p.metadata->>'change_fee_cents')::int, 0)
                                                   - coalesce((SELECT sum(r.amount_cents) FROM entitlement_refunds r
                                                                WHERE r.payment_id = p.id
                                                                  AND r.entitlement_id IN (SELECT c2.id FROM chain c2 WHERE c2.root = c.root)), 0), 0)) AS cents
                         FROM chain c JOIN payments p ON p.entitlement_id = c.id AND p.status = ANY(?) GROUP BY c.root),
            back   AS (SELECT c.root, sum(r.amount_cents) AS cents
                         FROM chain c JOIN entitlement_refunds r ON r.entitlement_id = c.id
                        WHERE r.payment_id IS NULL
                           OR NOT EXISTS (SELECT 1 FROM chain c2 JOIN payments p ON p.entitlement_id = c2.id AND p.status = ANY(?)
                                           WHERE c2.root = c.root AND p.id = r.payment_id)
                        GROUP BY c.root)
            SELECT i.id, coalesce(shares.cents, 0) + coalesce(took.cents, 0) - coalesce(back.cents, 0)
              FROM unnest(?::uuid[]) AS i(id)
              LEFT JOIN shares ON shares.root = i.id LEFT JOIN took ON took.root = i.id LEFT JOIN back ON back.root = i.id
        }, $ids, Registry::DAO::Payment->_settled_statuses, Registry::DAO::Payment->_settled_statuses, $ids )->arrays->each };
    }

    # Where $cents of what it has paid is given back from, the latest payment
    # first: each { payment_id, entitlement_id, cents } is a payment of the
    # chain's (a change payment, then the checkout payments newest chain
    # member first) and the chain member it belongs to, limited to what that
    # member paid by it and has not had refunded, never past what its payment
    # has left, and money already owed back on it. Adds up to less than $cents when the chain has not paid so much.
    method refund_sources ( $db, $cents ) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Payment;
        my @chain = reverse $self->chain($db)->@*;
        my @from  = map { {
            payment_id => $_->{payment_id}, entitlement_id => $_->{entitlement_id},
            cents      => $_->{cents} - Registry::DAO::Payment->refunded_on_payment( $db, $_->{entitlement_id}, $_->{payment_id} ) - $_->{owed},
        } } $db->query( q{
            SELECT id AS payment_id, entitlement_id, refund_owed_cents AS owed,
                   amount_cents - coalesce((metadata->>'change_fee_cents')::int, 0) AS cents
              FROM payments
             WHERE entitlement_id = ANY(?::uuid[]) AND status = ANY(?) AND metadata->>'purpose' = 'change'
             ORDER BY coalesce(completed_at, created_at) DESC, id
        }, [ map { $_->id } @chain ], Registry::DAO::Payment->_settled_statuses )->hashes->each;
        for my $member ( grep { $_->payment_id } @chain ) {
            # What its payment has left to refund, with money already owed back on it not counted.
            my ($left) = $db->query( q{SELECT amount_cents - coalesce(refunded_cents, 0) - coalesce(refund_owed_cents, 0) FROM payments WHERE id = ?},
                $member->payment_id )->array->@*;
            my $own = $member->payment_share_cents - Registry::DAO::Payment->refunded_on_payment( $db, $member->id, $member->payment_id );
            push @from, { payment_id => $member->payment_id, entitlement_id => $member->id,
                cents => $own < $left ? $own : $left };
        }
        my @out;
        for my $source ( grep { $_->{cents} > 0 } @from ) {
            last unless $cents > 0;
            my $take = $source->{cents} < $cents ? $source->{cents} : $cents;
            push @out, { %$source, cents => $take };
            $cents -= $take;
        }
        return \@out;
    }

    # Ends as `expired` each active entitlement whose stamped expiry policy is
    # end_of_occurrence and whose units are on an occurrence or session that
    # has ended, at its end. Its units are read under its row lock, so a
    # change that moved it is followed and a concurrent sweep expires it once.
    # Returns the ids it expired.
    sub expire_ended_occurrences ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        # shortcut: every active end_of_occurrence entitlement is read each run;
        # prefilter on its events' times if this grows slow.
        my $candidates = $db->query( q{
            SELECT e.id FROM entitlements e JOIN offer_versions v ON v.id = e.offer_version_id
             WHERE e.state = 'active' AND v.policies->'expiry'->>'kind' = 'end_of_occurrence'
        } )->arrays->flatten;

        my @expired;
        for my $id (@$candidates) {
            my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
            next unless $db->query( q{SELECT 1 FROM entitlements WHERE id = ? AND state = 'active' FOR UPDATE},
                $id )->rows;
            my $entitlement = $class->find( $db, { id => $id } );
            my @ends = map { $_->[1] } $entitlement->occurrence_windows($db)->@*;
            my ( $over, $ended ) = $db->query(
                'SELECT max(e) <= now(), max(e) FROM unnest(?::timestamptz[]) e', \@ends )->array->@*;
            next unless $over;
            $entitlement->end( $db, 'expired', 'occurrence ended', $ended );
            $tx->commit if $tx;
            push @expired, $id;
        }
        return \@expired;
    }

    # The offer versions behind active entitlements that were stamped with no
    # expiry policy: what a missing expiry means is not guessed, so the sweep
    # leaves them as they are and reports them.
    sub versions_without_expiry ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT DISTINCT v.id FROM entitlements e JOIN offer_versions v ON v.id = e.offer_version_id
             WHERE e.state = 'active' AND coalesce(v.policies->'expiry'->>'kind', '') = ''
             ORDER BY v.id
        } )->arrays->flatten->to_array;
    }

    # Marks day $event_id $mark (present or absent), by $recorded_by: a day is
    # its occurrence's event or one of its session's days. Marking changes no
    # state, units, period or money of this entitlement; a second mark of the
    # day replaces the first. Throws Registry::DAO::Entitlement::Refused,
    # marking nothing, unless it held a place when that day began (held_at_start_sql), an absence is for a day that has started, its stamped use policy is
    # optional attendance or makeup, and it holds units of that day's
    # occurrence or session. Under makeup an absence earns a make-up credit
    # (_earn_makeup), and correcting it to present ends that credit, or is
    # refused when the credit is booked. All of it under the entitlement's
    # lock, so a refund cannot land between the check and the write, nor two
    # absences race past max_per_term.
    method mark_day ( $db, $event_id, $mark, $recorded_by = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        my $refuse = sub ($why) { Registry::DAO::Entitlement::Refused->throw("$why\n") };
        $refuse->('A day is marked present or absent.')
            unless defined $mark && !ref $mark && ( $mark eq 'present' || $mark eq 'absent' );
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        # Locked in any state, then judged by the one markable_sql rule under the lock, so a
        # refund committing first still refuses the mark.
        __PACKAGE__->lock_row( $db, $id );
        $refuse->('This booking cannot be marked for that day: it was not in effect when the day began, or it was refunded or ended.')
            unless $db->query( 'SELECT 1 FROM entitlements e JOIN events ev ON ev.id::text = ? WHERE e.id = ? AND '
                . __PACKAGE__->held_at_start_sql( 'e', 'ev' ), $event_id // '', $id )->rows;
        $refuse->('A day that has not started cannot be marked absent.')
            if $mark eq 'absent' && !$db->query( 'SELECT 1 FROM events WHERE id::text = ? AND time <= now()', $event_id // '' )->rows;
        my $use  = $self->offer_version($db)->policies->{use} // {};
        my $kind = $use->{kind} // '';
        $refuse->("This booking's offer does not record attendance.")
            unless $kind eq 'optional_attendance' || $kind eq 'makeup';
        my $held = $db->query( q{
            SELECT u.resource_id FROM entitlement_units u
              JOIN resources r ON r.id = u.resource_id
              JOIN events ev ON ev.id = r.event_id OR ev.session_resource_id = r.id
             WHERE u.entitlement_id = ? AND ev.id::text = ? LIMIT 1
        }, $id, $event_id // '' )->array;
        $refuse->('This booking holds no place in that occurrence or session.') unless $held;
        my $credit_id = ( $db->select( 'entitlement_uses', 'credit_entitlement_id',
            { entitlement_id => $id, event_id => $event_id } )->array // [] )->[0];
        if ( $mark eq 'present' && $credit_id ) {
            # Lock order is this entitlement, then the credit: Task 35's book_makeup must lock
            # the resource, then the credit, and never this session entitlement.
            __PACKAGE__->lock_current( $db, $credit_id );
            my $credit = __PACKAGE__->find( $db, { id => $credit_id } );
            $refuse->('This absence cannot be changed: its make-up credit is booked.') if $credit->unit_count($db);
            if ( $credit->state eq 'active' ) {
                $credit->end( $db, 'expired', 'absence corrected' );
                $self->_tell_payer( $db, 'Your make-up class credit has ended',
                    'The absence was corrected to present, so its make-up class credit has ended.', $credit_id );
            }
            $credit_id = undef;
        }
        elsif ( $mark eq 'absent' && !$credit_id && $kind eq 'makeup' ) {
            $credit_id = $self->_earn_makeup( $db, $use );
        }
        $db->query( q{
            INSERT INTO entitlement_uses (entitlement_id, occurrence_id, event_id, mark, recorded_by, credit_entitlement_id)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT (entitlement_id, event_id) DO UPDATE
               SET mark = EXCLUDED.mark, recorded_by = EXCLUDED.recorded_by, recorded_at = now(),
                   credit_entitlement_id = EXCLUDED.credit_entitlement_id
        }, $id, $held->[0], $event_id, $mark, $recorded_by, $credit_id );
        $tx->commit if $tx;
        return $self;
    }

    # Grants the make-up credit an absence earns under use policy $use: a $0
    # entitlement to the current version of its offer, under that version's
    # one-time plan, held and paid for as this one is, in effect from now for
    # credit_days, with no payment and no units. Its id, or undef when
    # max_per_term credits already exist, or the offer has no current version
    # or one-time plan (the admins are told). Call under this entitlement's lock.
    method _earn_makeup ( $db, $use ) {
        my $count = $db->select( 'entitlement_uses', 'count(credit_entitlement_id)', { entitlement_id => $id } )->array->[0];
        return undef if defined $use->{max_per_term} && $count >= $use->{max_per_term};

        require Registry::DAO::Offer;
        require Registry::DAO::Notification;
        my $offer   = Registry::DAO::Offer->find( $db, { id => $use->{offer_id} } );
        my $version = $offer && $offer->current_version($db);
        my ($plan)  = $version ? grep { $_->{kind} eq 'one_time' } $version->payment_plans($db)->@* : ();
        unless ($plan) {
            __PACKAGE__->_tell_once( $db, $id, undef, 'makeup_unavailable', 'A make-up credit could not be made',
                'An absence should have earned a make-up credit, but its offer has no current version with a one-time plan.' );
            return undef;
        }
        my ( $starts, $ends ) = $db->query( 'SELECT now(), now() + make_interval(days => ?)', $use->{credit_days} )->array->@*;
        my %held = (
            holder_user_id => $holder_user_id, holder_family_member_id => $holder_family_member_id,
            holder_tenant_id => $holder_tenant_id, payer_user_id => $payer_user_id,
        );
        my $credit = __PACKAGE__->create( $db, {
            ( map { $_ => $held{$_} } grep { defined $held{$_} } keys %held ),
            offer_version_id => $version->id, payment_plan_id => $plan->{id},
            starts_at => $starts, ends_at => $ends,
        } );
        my $who = $holder_family_member_id
            ? Registry::DAO::FamilyMember->find( $db, { id => $holder_family_member_id } )->child_name
            : 'You';
        $self->_tell_payer( $db, 'A make-up class credit',
            sprintf( '%s missed a class and has a make-up class credit, good for %d days. Call the studio to book it.',
                $who, $use->{credit_days} ), $credit->id );
        return $credit->id;
    }

    # Emails whoever pays for it (or holds it) about make-up credit $credit_id; nobody to tell, no email.
    method _tell_payer ( $db, $subject, $message, $credit_id, %more ) {
        require Registry::DAO::Notification;
        my $payer = $payer_user_id // $holder_user_id or return;
        Registry::DAO::Notification->create( $db, {
            user_id => $payer, type => 'general', channel => 'email', subject => $subject, message => $message,
            metadata => { entitlement_id => $id, credit_entitlement_id => $credit_id, %more },
        } );
    }

    # The make-up credits in effect now that hold no units, each { id, child_name, offer, ends }, soonest
    # to end first. %want may name `id` (just that credit) and `name` (a child's name, any part, any case).
    sub open_makeup_credits ( $class, $db, %want ) {
        $db = $db->db if $db isa Registry::DAO;
        my $in_effect = $class->in_effect_sql( 'c', 'tstzrange(now(), now(), \'[]\')' );
        return $db->query( qq{
            SELECT c.id, f.child_name, o.name AS offer, to_char(upper(c.in_effect), 'YYYY-MM-DD') AS ends
              FROM entitlements c
              JOIN family_members f ON f.id = c.holder_family_member_id
              JOIN offers o ON o.id = c.offer_id
             WHERE $in_effect
               AND EXISTS (SELECT 1 FROM entitlement_uses u WHERE u.credit_entitlement_id = c.id)
               AND NOT EXISTS (SELECT 1 FROM entitlement_units n WHERE n.entitlement_id = c.id)
               AND (?::text IS NULL OR c.id::text = ?::text)
               AND position(lower(?::text) in lower(f.child_name)) > 0
             ORDER BY upper(c.in_effect), f.child_name, c.id LIMIT 50
        }, ( $want{id} ) x 2, $want{name} // '' )->hashes->to_array;
    }

    # Why this make-up credit may not book occurrence $resource, or nothing: its stamped version must buy
    # it, it must be on sale and start before the credit ends, the child must not already be in it, and it
    # needs room for units_per_acceptance seats. Takes no lock: book_makeup asks it again under them.
    method makeup_refusal ( $db, $resource ) {
        $db = $db->db if $db isa Registry::DAO;
        my $version = $self->offer_version($db);
        return 'This make-up credit does not buy that class.'
            unless $resource->event_id && $version->buys( $db, $resource->id );
        return 'That class is not on sale: it has started or is not published.' unless $resource->on_sale($db);
        my ($start) = $resource->occurrence_window($db);
        return 'That class starts after this make-up credit ends.' unless $db->query(
            q{SELECT ?::timestamptz < coalesce(upper(in_effect), 'infinity') FROM entitlements WHERE id = ?},
            $start, $id )->array->[0];
        return 'The child already has a place in that class.' if $self->holder_has_place_in( $db, $resource->id );
        return 'That class has no room.' if $resource->free_for_public($db) < $version->units_per_acceptance;
        return undef;
    }

    # The occurrences this credit could book now, soonest first.
    method makeup_occurrences ($db) {
        return [ grep { !$self->makeup_refusal( $db, $_ ) } $self->offer_version($db)->covered_resources($db)->@* ];
    }

    # Books this make-up credit into occurrence $occurrence_id for staff member $by: it takes the version's
    # units_per_acceptance seats and, under end_of_occurrence, ends with the class. Throws
    # Registry::DAO::Entitlement::Refused, taking nothing, unless the credit is in effect and holds no
    # units and makeup_refusal finds nothing wrong. Lock order is the occurrence, then this credit, and never
    # the session entitlement the credit came from (mark_day locks that one before the credit). Everything
    # is read again under both locks, so two bookings of one credit cannot both succeed.
    method book_makeup ( $db, $occurrence_id, $by = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        my $refuse = sub ($why) { Registry::DAO::Entitlement::Refused->throw("$why\n") };
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my $found = defined $occurrence_id && !ref $occurrence_id && $occurrence_id =~ /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i
            && Registry::DAO::Resource->find( $db, { id => $occurrence_id } );
        $refuse->('Choose one of the listed classes') unless $found;
        my $occurrence = Registry::DAO::Resource->locked( $db, $occurrence_id );
        $refuse->('This make-up credit is not in effect: it has ended or is not a credit.')
            unless __PACKAGE__->lock_current( $db, $id ) && $self->is_in_effect($db)
                && $db->select( 'entitlement_uses', 'count(*)', { credit_entitlement_id => $id } )->array->[0];
        $refuse->('This make-up credit is booked already.') if $self->unit_count($db);
        my $why = $self->makeup_refusal( $db, $occurrence );
        $refuse->($why) if $why;

        my $version = $self->offer_version($db);
        my %held    = map { $_ => 1 } $occurrence->held_units($db)->@*;
        $self->take_units( $db, $occurrence->id,
            ( grep { !$held{$_} } 1 .. $occurrence->capacity )[ 0 .. $version->units_per_acceptance - 1 ] );
        $self->end_period_at( $db, ( $occurrence->occurrence_window($db) )[1] )
            if ( $version->policies->{expiry}{kind} // '' ) eq 'end_of_occurrence';

        require Registry::DAO::Event;
        my $event = Registry::DAO::Event->find( $db, { id => $occurrence->event_id } );
        my $local = $event->local_start($db);
        $self->_tell_payer( $db, 'Your make-up class is booked',
            sprintf( "Your child's make-up class is booked: %s on %s (%s).",
                $db->select( 'projects', 'name', { id => $event->project_id } )->array->[0], $local->{start}, $local->{time_zone} ),
            $id, booked_by => $by );
        $tx->commit if $tx;
        return $self;
    }

    # The make-up credits its absences earned and still name, oldest first.
    method makeup_credits ($db) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT c.* FROM entitlements c JOIN entitlement_uses u ON u.credit_entitlement_id = c.id
             WHERE u.entitlement_id = ? ORDER BY c.created_at, c.id
        }, $id )->expand->hashes->map( sub { __PACKAGE__->new(%$_) } )->to_array;
    }

    # Its marks so far, as { event_id => present or absent }.
    method day_marks ($db) {
        $db = $db->db if $db isa Registry::DAO;
        return { map { @$_ } $db->select( 'entitlement_uses', [qw( event_id mark )],
            { entitlement_id => $id } )->arrays->each };
    }

    # Marks it present at in-studio occurrence $occurrence_id (a resource):
    # mark_day on the occurrence's event.
    method record_use ( $db, $occurrence_id, $recorded_by = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        my $event = $db->query( 'SELECT event_id FROM resources WHERE id::text = ?', $occurrence_id // '' )->array;
        Registry::DAO::Entitlement::Refused->throw("This booking holds no place in that occurrence.\n")
            unless $event && $event->[0];
        return $self->mark_day( $db, $event->[0], 'present', $recorded_by );
    }

    # Entitlements $payment_id created: what its refunds and disputes match.
    sub created_by_payment ( $class, $db, $payment_id ) {
        return $class->find( $db, { payment_id => $payment_id } );
    }

    # The payment that created it (its share is payment_share_cents); undef
    # when none did.
    method payment ($db) {
        return undef unless $payment_id;
        require Registry::DAO::Payment;
        return scalar Registry::DAO::Payment->find( $db, { id => $payment_id } );
    }

    # Records its part of a refund Stripe reported: $refund names amount_cents
    # and stripe_refund_id. It changes no state. The same refund id records
    # once per entitlement; one refund may be shared among several.
    method record_refund ( $db, $refund ) {
        $db = $db->db if $db isa Registry::DAO;
        $db->insert( 'entitlement_refunds', { %$refund, entitlement_id => $id },
            { on_conflict => undef } );
        return $self;
    }

    # Takes back $what->{amount} cents of the payment bought through Stripe
    # intent $what->{payment_intent} that Stripe reports gone, under Stripe id
    # $what->{id}: a refund, or a lost dispute, which counts the same ($what->{noun}
    # says which, ended_as the state a booking left with nothing paid ends in).
    # A cart charge is shared among the entitlements it bought in proportion to what each has not yet had
    # taken back of its share, rounding down, the leftover cents one each to the largest
    # remainders (ties: the one created first); an instalment or change payment belongs
    # to its one entitlement. Each part is recorded against its payment. A
    # chain that has paid nothing so far ends its current entitlement, reason
    # the Stripe id. Returns the entitlements it ended. The same id applies once.
    sub take_back ( $class, $db, $what ) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Payment;
        require Registry::DAO::Notification;
        my ( $amount, $sid ) = @$what{qw( amount id )};
        my $payment = $db->query( q{SELECT id, entitlement_id, amount_cents - coalesce((metadata->>'change_fee_cents')::int, 0) AS amount_cents,
                   coalesce((metadata->>'change_fee_cents')::int, 0) AS fee_cents FROM payments WHERE stripe_payment_intent_id = ? FOR UPDATE},
            $what->{payment_intent} )->hash or return [];

        my @entitlements = $payment->{entitlement_id}
            ? ( scalar $class->find( $db, { id => $payment->{entitlement_id} } ) )
            : sort { $a->created_at cmp $b->created_at || $a->id cmp $b->id }
                grep { $_->payment_share_cents } $class->created_by_payment( $db, $payment->{id} );
        @entitlements = grep { defined } @entitlements;
        return [] unless @entitlements;
        # A refund Registry asked for names its entitlement (on the refund, or by the
        # key it was sent under): that entitlement's alone. Anything else, a
        # dashboard refund or a dispute, is shared among the payment's entitlements.
        my $key = Registry::DAO::Payment->refund_key_of( $db, $payment->{id}, $sid ) // '';
        my ($asked) = $what->{asked} // $key =~ /\Arefund:entitlement:([0-9a-f-]{36}):/;
        if ( defined $asked && !ref $asked and my ($own) = grep { $_->id eq $asked } @entitlements ) {
            @entitlements = ($own);
        }
        # One Stripe reported failed or canceled gave nothing back, however late a "succeeded" report of it comes.
        return [] if $db->query( q{SELECT 1 FROM payments WHERE id = ? AND metadata->'failed_refunds' \? ?::text}, $payment->{id}, $sid )->rows;
        # Another event reporting the same refund or dispute adds nothing.
        return [] if $db->query( 'SELECT 1 FROM entitlement_refunds WHERE stripe_refund_id = ? AND entitlement_id = ANY (?)',
            $sid, [ map { $_->id } @entitlements ] )->rows;

        my @left  = map {
            my $l = ( $payment->{entitlement_id} ? $payment->{amount_cents} : $_->payment_share_cents )
                - Registry::DAO::Payment->refunded_on_payment( $db, $_->id, $payment->{id} );
            $l > 0 ? $l : 0
        } @entitlements;
        my $total = sum0(@left);
        if ( $amount > $total ) {
            # A change payment's fee is non-refundable and never part of the place: Stripe
            # taking it back is recorded against nothing, and the admins are told once.
            my ( $fee, $first ) = $payment->{entitlement_id}
                ? Registry::DAO::Payment->absorb_change_fee( $db, $payment->{id}, $sid, $payment->{fee_cents}, $amount - $total )
                : ( 0, 0 );
            Registry::DAO::Notification->alert_admins( $db,
                "A non-refundable change fee was " . ( $what->{noun} eq 'refund' ? 'refunded' : 'lost to a dispute' ),
                "Stripe $what->{noun} $sid took back $fee cents of the change fee on payment $payment->{id}, which is non-refundable. "
                . "The booking is unchanged. Check the charge in the studio's Stripe dashboard.", { payment_id => $payment->{id} } )
                if $first;
            if ( $amount - $total - $fee > 0 ) {
                # Stripe holds the record: it stands there, and the admins hear that Registry's books differ.
                # The id is Stripe's text, printed to a log and sent in mail: control characters are spelled out.
                my $shown   = $sid =~ s/([^\x20-\x7e])/sprintf '\\x{%x}', ord $1/ger;
                my $message = "Stripe $what->{noun} $shown of $amount cents on payment $payment->{id} is more than its "
                   . "entitlements' remaining $total cents; $total applied";
                warn "$message\n";
                Registry::DAO::Notification->alert_admins( $db, "Stripe and Registry disagree on a $what->{noun}",
                    "$message. Check the charge in the studio's Stripe dashboard.", { payment_id => $payment->{id} } )
                    if Registry::DAO::Payment->claim_disagreement( $db, $payment->{id} );
            }
            $amount = $total;
        }
        return [] unless $total;
        # Whole-number arithmetic throughout: a share is at most 2^31 cents, so each product fits 64 bits exactly.
        my ( @part, @remainder );
        { use integer; @part = map { $amount * $_ / $total } @left; @remainder = map { $amount * $_ % $total } @left }
        my $rest = $amount - sum0(@part);
        $part[$_]++ for ( sort { $remainder[$b] <=> $remainder[$a] || $a <=> $b } 0 .. $#left )[ 0 .. $rest - 1 ];

        my @ended;
        for my $i ( 0 .. $#entitlements ) {
            next unless $part[$i];
            my $e = $entitlements[$i];
            # A lost dispute has no Stripe refund; its row is keyed by the dispute id.
            $e->record_refund( $db, { amount_cents => $part[$i], stripe_refund_id => $sid, payment_id => $payment->{id} } );
            my $head = $e->current($db);
            next unless $head->money_went_back && $head->paid_cents($db) <= 0;
            $head->end( $db, $what->{ended_as}, $sid );
            push @ended, $head;
        }
        return \@ended;
    }

    # Takes back what was recorded of Stripe refund $stripe_refund_id, which
    # failed or was canceled: the money did not go back. Returns the rows
    # removed, each { entitlement_id, amount_cents }.
    sub reverse_refund ( $class, $db, $stripe_refund_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{DELETE FROM entitlement_refunds WHERE stripe_refund_id = ? RETURNING entitlement_id, amount_cents},
            $stripe_refund_id )->hashes->to_array;
    }

    # Stripe refund $stripe_refund_id failed or was canceled after it ended a booking: reverse_refund took
    # its rows back ($undone, each { entitlement_id }), so the money is still the family's and the place is
    # owed again (ADR 005, 8c). Each booking that refund ended is restored as a successor, linked to it, for
    # the same holder and payer, if its seat is still free and its class not over; otherwise it stays ended
    # and the admins are told to pay the family by hand. Joins the caller's transaction. A replay finds the
    # rows gone and the booking no longer ended by that refund, so it restores nothing twice. Returns each
    # { entitlement_id, outcome => restored|resold|lapsed, successor_id }.
    sub restore_after_failed_refund ( $class, $db, $stripe_refund_id, $undone ) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Notification;
        require Registry::DAO::Payment;
        require Registry::DAO::Resource;
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my %seen;
        my @outcomes = map { $class->_restore_one( $db, $stripe_refund_id, $_ ) } sort grep { !$seen{$_}++ } map { $_->{entitlement_id} } @$undone;
        $tx->commit if $tx;
        return \@outcomes;
    }

    sub _restore_one ( $class, $db, $refund_id, $eid ) {
        my $head = $class->find( $db, { id => $eid } )->current($db);
        $class->lock_row( $db, $head->id );
        $head = $class->find( $db, { id => $head->id } );
        return unless $head->state eq 'refunded' && ( $head->ended_reason // '' ) eq $refund_id;

        my $about  = sub ($subject, $text) { Registry::DAO::Notification->alert_admins( $db, $subject, $text, { entitlement_id => $head->id, refund_id => $refund_id } ) };
        my $failed = "Stripe refund $refund_id failed after it ended booking " . $head->id . ', so no money went back to the family';
        my $outcome = sub ($what, $successor = undef) { return { entitlement_id => $head->id, outcome => $what, successor_id => $successor } };

        my $version = $head->offer_version($db);
        my $ends;
        if ( ( $version->policies->{expiry}{kind} // '' ) eq 'end_of_occurrence' ) {
            my @ends = map { $_->[1] } $head->occurrence_windows($db)->@*;
            ( $ends, my $over ) = $db->query( 'SELECT max(e), max(e) <= now() FROM unnest(?::timestamptz[]) e', \@ends )->array->@*;
            if ($over) {
                $about->( 'A failed refund could not be undone: the class is over',
                    "$failed, and its class is over, so there is no place to restore. Pay the family by hand." );
                return $outcome->('lapsed');
            }
        }

        # Every resource it held, locked in the one order, then asked for the seats it held.
        my %want = map { $_ => scalar $head->units( $db, $_ )->@* } $head->unit_resource_ids($db);
        my $resources = Registry::DAO::Resource->locked_in_order( $db, keys %want );
        if ( grep { $resources->{$_}->free_units($db) < $want{$_} } keys %want ) {
            $about->( 'A failed refund could not be undone: the seat was resold',
                "$failed, but its seat has since been taken by someone else, so the booking stays ended. Pay the family out by hand." );
            return $outcome->('resold');
        }

        my $new = $class->create( $db, {
            ( map { defined $head->$_ ? ( $_ => $head->$_ ) : () }
                qw( holder_user_id holder_family_member_id holder_tenant_id payer_user_id terms_version offer_version_id payment_plan_id ) ),
            starts_at => 'now', ends_at => $ends, transferred_from_entitlement_id => $head->id,
        } );
        for my $rid ( sort keys %want ) {
            my %held = map { $_ => 1 } $resources->{$rid}->held_units($db)->@*;
            my @free = grep { !$held{$_} } 1 .. $resources->{$rid}->capacity;
            $new->take_units( $db, $rid, @free[ 0 .. $want{$rid} - 1 ] );
        }
        my $family = Registry::DAO::Payment->entitlement_family( $db, $new->id );
        Registry::DAO::Payment->withdraw_refund_requests( $db, $family );
        require Registry::DAO::WorkflowSteps::ApplyRefundPolicy;
        # The refund cancelled the Stripe schedule that billed the rest; restoring does not start it again.
        my $on_instalments = grep { Registry::DAO::WorkflowSteps::ApplyRefundPolicy->_on_instalments( $db, $_ ) } $new->chain($db)->@*;
        my $owed = $on_instalments
            ? ' Its instalment schedule at Stripe was cancelled by the refund and is not restarted, so the remaining instalments ('
              . Registry::DAO::Payment->unbilled_instalment_cents( $db, $family ) . ' cents) must be collected from the family by hand.'
            : '';
        $about->( 'A failed refund was undone: the booking is restored',
            "$failed, so the booking was restored (now " . $new->id . ").$owed" );
        return $outcome->( 'restored', $new->id );
    }

    # Cents refunded against it so far by partial refunds.
    method refunded_cents ($db) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( 'SELECT coalesce(sum(amount_cents), 0) FROM entitlement_refunds
                             WHERE entitlement_id = ?', $id )->array->[0];
    }

    # The version it was sold under, superseded or not.
    method offer_version ($db) {
        return scalar Registry::DAO::OfferVersion->find( $db, { id => $offer_version_id } );
    }

    # Where a change may move it, each { resource, version }, by the `targets`
    # of the change policy it was sold under. same_offer: the occurrences its
    # stamped version covers, which it keeps (today's rule; 01a20416-6e27
    # filters these by time and room). A list of offers, or same_program: the
    # on-sale resources those offers' current versions cover, or whose days or
    # occurrence belong to the project it holds, each at the cheapest version
    # its holder may choose now (choosable_for) that offers its payment plan;
    # a resource no version qualifies is no target. Never one its holder
    # already has a place in, which includes the one it holds.
    method change_targets ($db) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Offer;
        my $own     = $self->offer_version($db);
        my $targets = ( $own->policies->{change} // {} )->{targets} // 'same_offer';
        my @held    = $self->unit_resource_ids($db);
        my $free    = sub ($r) { !$self->holder_has_place_in( $db, $r->id ) };

        return [ map { { resource => $_, version => $own } } grep { $free->($_) } $own->covered_resources($db)->@* ]
            if $targets eq 'same_offer';

        my %listed = ref $targets eq 'HASH' ? map { $_ => 1 } $targets->{offer_ids}->@* : ();
        my @resources = ref $targets eq 'HASH'
            ? map { $_->covered_resources($db)->@* } grep {defined}
              map { my $o = Registry::DAO::Offer->find( $db, { id => $_ } ); $o && $o->current_version($db) } sort keys %listed
            : map { Registry::DAO::Resource->in_program_of( $db, $_ )->@* } @held;
        my $plan = $self->payment_plan($db);
        my $ctx  = { holder_family_member_id => $holder_family_member_id, cart_lines => [],
            at => $db->query( q{SELECT to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')} )->array->[0] };
        my ( %seen, @out );
        for my $r ( grep { !$seen{ $_->id }++ && $free->($_) && $_->on_sale($db) } @resources ) {
            my ($pick) = grep { ( !%listed || $listed{ $_->offer_id } ) && $_->plan_like( $db, $plan ) && $self->seats_fit( $db, $own, $_ ) }
                map { $_->{version} } grep { !$_->{unmet}->@* }
                Registry::DAO::OfferVersion->choosable_for( $db, $r->id, $ctx )->@*;
            push @out, { resource => $r, version => $pick } if $pick;
        }
        return \@out;
    }

    # Has its holder a place in effect in resource $resource_id, in this or any other entitlement?
    method holder_has_place_in ( $db, $resource_id ) {
        $db = $db->db if $db isa Registry::DAO;
        my $holder = $holder_user_id // $holder_family_member_id // $holder_tenant_id or return 0;
        return $db->query( q{
            SELECT EXISTS (SELECT 1 FROM entitlement_units u JOIN entitlements e ON e.id = u.entitlement_id
                            WHERE u.resource_id = ? AND ? IN (e.holder_user_id, e.holder_family_member_id, e.holder_tenant_id)
                              AND } . __PACKAGE__->in_effect_sql( 'e', 'tstzrange(now(), NULL)' ) . ')',
            $resource_id, $holder )->array->[0];
    }

    # Its seats as acceptances of the version it holds.
    method acceptances ($db) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->select( 'entitlement_units', 'count(*)', { entitlement_id => $id } )->array->[0]
            / $self->offer_version($db)->units_per_acceptance;
    }

    # A transfer carries the seats it holds, so a target version takes them
    # only if it sells the same seats per acceptance and its per-booking cap
    # allows that many acceptances; a move under its own version always does.
    method seats_fit ( $db, $own, $target ) {
        return 1 if $target->id eq $own->id;
        return $target->units_per_acceptance == $own->units_per_acceptance
            && $self->acceptances($db) <= $target->per_booking_cap;
    }

    # Ends it as transferred to its successor $new_id (the reason), before
    # the successor is granted, so the two are never in effect together.
    method end_transferred ( $db, $new_id ) { return $self->end( $db, 'transferred', $new_id ) }

    # Gives its successor $new_id the instalment payments still pending against it.
    method move_pending_payments ( $db, $new_id ) {
        $db = $db->db if $db isa Registry::DAO;
        $db->query( q{UPDATE payments SET entitlement_id = ? WHERE entitlement_id = ? AND status = 'pending'},
            $new_id, $id );
    }

    # The payment plan it was sold under: its stamped version's plan of its id.
    method payment_plan ($db) {
        return ( grep { $_->{id} eq $payment_plan_id } $self->offer_version($db)->payment_plans($db)->@* )[0];
    }

    # A holder gets one subscription item per meter key, on its oldest in-effect entitlement with that meter
    # (Stripe totals a meter per customer, so two items on it would bill each use twice). SQL: the
    # meter row $m of entitlement $e is "owned" when no older in-effect entitlement of the holder has the key.
    my $owned = sub ( $e = 'e', $m = 'm' ) {
        my $in_effect = __PACKAGE__->in_effect_sql( 'o', q{tstzrange(now(), now(), '[]')} );
        return qq{NOT EXISTS (SELECT 1 FROM entitlements o
                                JOIN offer_version_meters om ON om.offer_version_id = o.offer_version_id AND om.meter_key = $m.meter_key
                               WHERE o.holder_tenant_id = $e.holder_tenant_id AND o.id <> $e.id
                                 AND (o.created_at, o.id) < ($e.created_at, $e.id) AND $in_effect)};
    };

    # SQL: the holder has an entitlement no longer in effect (ended, or its period lapsed) whose subscription
    # is not yet cancelled. Such a holder waits, so no customer has two live items on one meter.
    my $sibling_live = q{EXISTS (SELECT 1 FROM entitlements x
                                  WHERE x.holder_tenant_id = e.holder_tenant_id AND NOT } . __PACKAGE__->in_effect_sql( 'x', q{tstzrange(now(), now(), '[]')} ) . q{
                                    AND x.stripe_subscription_id IS NOT NULL AND x.stripe_subscription_ended_at IS NULL)};

    # In effect now, a tenant holder with a customer, no live subscription (none yet, or Stripe's end
    # recorded), every meter of its version priced, and at least one meter it owns:
    # [ { entitlement_id, stripe_customer_id, replaces (the ended subscription's id, if any), price_ids (the
    # owned meters' only) } ], oldest first.
    # Run on the schema $db is on; tenants are registry's.
    sub needing_meter_subscription ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        my $in_effect = $class->in_effect_sql( 'e', q{tstzrange(now(), now(), '[]')} );
        my $mine      = $owned->();
        return $db->query( qq{
            SELECT e.id AS entitlement_id, t.stripe_customer_id, e.stripe_subscription_id AS replaces,
                   array_agg(m.stripe_price_id ORDER BY m.meter_key) FILTER (WHERE $mine) AS price_ids
              FROM entitlements e
              JOIN registry.tenants t ON t.id = e.holder_tenant_id
              JOIN offer_version_meters m ON m.offer_version_id = e.offer_version_id
             WHERE $in_effect AND ( e.stripe_subscription_id IS NULL OR e.stripe_subscription_ended_at IS NOT NULL )
               AND t.stripe_customer_id IS NOT NULL AND NOT $sibling_live
             GROUP BY e.id, e.created_at, t.stripe_customer_id, e.stripe_subscription_id
            HAVING bool_and(m.stripe_price_id IS NOT NULL) AND count(*) FILTER (WHERE $mine) > 0
             ORDER BY e.created_at, e.id
        } )->hashes->to_array;
    }

    # In effect, with a live subscription, and owning a meter another entitlement of the holder has that
    # is no longer in effect (older, or a younger that held it while this one was away), whether or not it ever had a subscription: the item may be missing from it.
    # [ { entitlement_id, stripe_subscription_id, price_ids (those meters') } ], oldest first.
    sub meter_items_possibly_missing ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        my $in_effect = $class->in_effect_sql( 'e', q{tstzrange(now(), now(), '[]')} );
        my $mine      = $owned->();
        my $in_effect_o = $class->in_effect_sql( 'o', q{tstzrange(now(), now(), '[]')} );
        return $db->query( qq{
            SELECT e.id AS entitlement_id, e.stripe_subscription_id, array_agg(m.stripe_price_id ORDER BY m.meter_key) AS price_ids
              FROM entitlements e
              JOIN offer_version_meters m ON m.offer_version_id = e.offer_version_id
             WHERE $in_effect AND e.holder_tenant_id IS NOT NULL
               AND e.stripe_subscription_id IS NOT NULL AND e.stripe_subscription_ended_at IS NULL
               AND m.stripe_price_id IS NOT NULL AND NOT $sibling_live AND $mine
               AND EXISTS (SELECT 1 FROM entitlements o
                             JOIN offer_version_meters om ON om.offer_version_id = o.offer_version_id AND om.meter_key = m.meter_key
                            WHERE o.holder_tenant_id = e.holder_tenant_id AND o.id <> e.id
                              AND NOT $in_effect_o)
             GROUP BY e.id, e.created_at
             ORDER BY e.created_at, e.id
        } )->hashes->to_array;
    }

    # Records the subscription Stripe returned. A live id is never replaced: a second, different one dies,
    # and so does the id of the one already recorded as ended (Stripe replayed it; it is no new subscription).
    # One whose end is recorded (cancelled in Stripe, not by us) is replaced, and the end cleared.
    sub set_meter_subscription ( $class, $db, $id, $subscription_id ) {
        $db = $db->db if $db isa Registry::DAO;
        die "Stripe returned no subscription id for entitlement $id\n" unless length( $subscription_id // '' );
        return $subscription_id if $db->query( q{
            UPDATE entitlements SET stripe_subscription_id = ?, stripe_subscription_ended_at = NULL
             WHERE id = ? AND state = 'active' AND stripe_subscription_ended_at IS NOT NULL AND stripe_subscription_id <> ?
        }, $subscription_id, $id, $subscription_id )->rows;
        croak "entitlement $id already has a different Stripe subscription"
            unless $db->update( 'entitlements', { stripe_subscription_id => $subscription_id },
                { id => $id, -or => [ { stripe_subscription_id => undef },
                                      { stripe_subscription_id => $subscription_id, stripe_subscription_ended_at => undef } ] } )->rows;
        return $subscription_id;
    }

    # The ids of the live meter subscriptions the holder of entitlement $id has on its other entitlements.
    sub other_live_meter_subscriptions ( $class, $db, $id ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT x.stripe_subscription_id FROM entitlements x JOIN entitlements e ON e.holder_tenant_id = x.holder_tenant_id
             WHERE e.id = ? AND x.id <> e.id AND x.stripe_subscription_id IS NOT NULL AND x.stripe_subscription_ended_at IS NULL
        }, $id )->arrays->map( sub { $_->[0] } )->to_array;
    }

    # { stripe price id => meter key } for those of $prices that are a version's meter prices.
    sub meter_keys_by_price ( $class, $db, $prices ) {
        $db = $db->db if $db isa Registry::DAO;
        return {} unless @$prices;
        return { map { @$_ } $db->query( q{SELECT DISTINCT stripe_price_id, meter_key FROM offer_version_meters WHERE stripe_price_id = ANY(?)}, $prices )->arrays->each };
    }

    # Stripe says subscription $sub (its object) was deleted. If its metadata names an entitlement whose stored
    # subscription it is, the end Stripe reports is recorded; anything else is none of ours and is left alone.
    sub record_meter_subscription_deleted ( $class, $db, $sub ) {
        my $id = $sub->{metadata}{entitlement_id} // '';
        return 0 unless !ref $id && $id =~ /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/i && length( $sub->{id} // '' );
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            UPDATE entitlements SET stripe_subscription_ended_at = coalesce(to_timestamp(?::double precision), now())
             WHERE id = ? AND stripe_subscription_id = ? AND stripe_subscription_ended_at IS NULL
        }, $sub->{canceled_at} // $sub->{ended_at}, $id, $sub->{id} )->rows;
    }

    # Entitlements no longer in effect, by state or by a lapsed period (the one in_effect_sql the item
    # ownership uses, so the two agree), whose subscription Stripe may still hold live:
    # [ { entitlement_id, stripe_subscription_id } ], oldest ending first.
    sub ended_with_meter_subscription ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        my $in_effect = $class->in_effect_sql( 'entitlements', q{tstzrange(now(), now(), '[]')} );
        return $db->query( qq{
            SELECT id AS entitlement_id, stripe_subscription_id FROM entitlements
             WHERE NOT $in_effect AND holder_tenant_id IS NOT NULL
               AND stripe_subscription_id IS NOT NULL AND stripe_subscription_ended_at IS NULL
             ORDER BY coalesce(ended_at, upper(in_effect)), id
        } )->hashes->to_array;
    }

    # Stamps the end once, at the epoch second Stripe gave for the cancel (else now).
    sub mark_meter_subscription_ended ( $class, $db, $id, $canceled_at = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            UPDATE entitlements SET stripe_subscription_ended_at = coalesce(to_timestamp(?::double precision), now())
             WHERE id = ? AND stripe_subscription_id IS NOT NULL AND stripe_subscription_ended_at IS NULL
        }, $canceled_at, $id )->rows;
    }

    # Entitlements in effect at $t, narrowed by $filter.
    sub in_effect_at ( $class, $db, $t, $filter = {} ) {
        $class->require_offset( sub { croak @_ }, at => $t );
        my $in_effect = $class->in_effect_sql( 'entitlements',
            q{tstzrange(?::timestamptz, ?::timestamptz, '[]')} );
        return $class->find( $db, { %$filter, -and => [ \[ $in_effect, $t, $t ] ] } );
    }

    my @HOLDER = qw( holder_user_id holder_family_member_id holder_tenant_id );

    # Entitlements held by $holder_id, whichever kind of holder it is.
    sub held_by ( $class, $db, $holder_id ) {
        return $class->find( $db, { -or => [ map { { $_ => $holder_id } } @HOLDER ] } );
    }

    # Entitlements $user_id paid for: as the named payer, or as a holder who
    # paid for themselves.
    sub paid_by ( $class, $db, $user_id ) {
        return $class->find( $db, { -or => [
            { payer_user_id => $user_id },
            { payer_user_id => undef, holder_user_id => $user_id },
        ] } );
    }
}

# What accept refuses with: a message for the person accepting, never a database error.
package Registry::DAO::Entitlement::Refused { use Mojo::Base 'Mojo::Exception' }

1;
