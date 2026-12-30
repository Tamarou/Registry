use 5.42.0;
use warnings;


use Object::Pad;
class Registry::DAO::Payment :isa(Registry::DAO::Object) {

use Registry::Service::Stripe;
use Registry::Service::Stripe::Error;
use Registry::PriceOps::RevenueShare;
use Registry::PriceOps::PlatformTerms ();
use Registry::PriceOps::Instalments ();
use Mojo::JSON qw(encode_json from_json);
use Mojo::Date;
use Mojo::Promise ();
use experimental 'keyword_any';

field $id :param :reader = undef;
field $user_id :param :reader = undef;
field $amount_cents :param :reader = 0;
field $currency :param :reader = 'USD';
field $status :param :reader = 'pending';
field $stripe_payment_intent_id :param :reader = undef;
field $stripe_payment_method_id :param :reader = undef;
field $metadata :param :reader = {};
field $completed_at :param :reader = undef;
field $error_message :param :reader = undef;

# The obligation, as typed columns rather than jsonb. Readers so callers and
# tests stop reaching into metadata for money -- that blob is where the debt
# used to live, and an operator could put a quoted string in it.
field $refund_owed_cents :param :reader = 0;
field $refunded_cents    :param :reader = 0;
field $refund_seq        :param :reader = 0;
field $refund_increments :param :reader = undef;

# What the platform took on this charge, and the platform offer version and
# payment plan it took it under. NULL means NOT RECORDED -- every charge made
# before these columns existed, and any charge with no seller account. Zero
# would claim the platform took nothing, which is a different and sometimes
# false statement.
field $platform_fee_cents        :param :reader = undef;
field $platform_offer_version_id :param :reader = undef;
field $platform_payment_plan_id  :param :reader = undef;

# The seller's offer version this charge was sold under, in the payment's own
# schema. NULL for after-school cart payments; fixed once set (by the database).
field $offer_version_id :param :reader = undef;
field $platform_fee_refunded_cents :param :reader = undef;
field $created_at :param :reader = undef;
field $updated_at :param :reader = undef;

# An instalment of a set, or NULL throughout for an ordinary single charge --
# which is what every row was before #425. The obligation is a row from the
# moment of enrolment, so what a family still owes is a query here rather than a
# call to Stripe per family.
field $instalment_seq     :param :reader = undef;
field $instalment_count   :param :reader = undef;
field $due_date           :param :reader = undef;
field $stripe_schedule_id :param :reader = undef;

# The entitlement an instalment (2..N) or change payment was paid towards;
# NULL on the charge that created entitlements, which they name instead.
field $entitlement_id :param :reader = undef;

# True when this row is one of several. Asked rather than derived at each call
# site, so nothing has to remember that the pair is all-or-nothing.
method is_instalment { return defined $instalment_seq ? 1 : 0 }

# True when the card is kept for later off-session charges: an instalment row,
# or a session cart's charge with any child paying in instalments.
method saves_card {
    return 1 if $self->is_instalment;
    my $lines = ref $metadata eq 'HASH' ? $metadata->{lines} : undef;
    return ( ref $lines eq 'ARRAY' && grep { ref $_ eq 'HASH' && ( $_->{kind} // '' ) eq 'instalments' } @$lines ) ? 1 : 0;
}

# True when the amount was quoted under offer versions: one version's
# (offer_version_id), or a session cart's, whose lines each name theirs.
method is_quoted {
    return 1 if defined $offer_version_id;
    return ref $metadata eq 'HASH' && ref $metadata->{lines} eq 'ARRAY' ? 1 : 0;
}

field $_stripe_client = undef;
    
    ADJUST {
        # Decode JSON metadata if it's a string
        if (defined $metadata && !ref $metadata) {
            try {
                $metadata = from_json($metadata);
            } catch ($e) {
                $metadata = {};
            }
        }
    }
    
    sub table { 'payments' }

    # Platform revenue share, collected at charge time as a Stripe application
    # fee on the direct charge. The fraction is resolved from the tenant's
    # plan by the caller. Integer cents, rounded half to even (ruling 7c).
    # Not for instalment schedules: Stripe computes and rounds those fees
    # itself, half up, and Registry records what each invoice reports (ADR 005).
    # Computed in integers: the rate as whole basis points (plans are saved to
    # at most 4 decimals), so a half cent is exactly a half cent.
    sub application_fee_cents ($amount_cents, $fraction) {
        my $bp = sprintf '%.0f', $fraction * 10_000;
        die "revenue share $fraction is finer than a basis point\n"
            if abs( $fraction * 10_000 - $bp ) > 1e-6;
        my $n = $amount_cents * $bp;
        my ( $q, $r ) = ( int( $n / 10_000 ), $n % 10_000 );
        $q++ if $r > 5_000 || ( $r == 5_000 && $q % 2 );
        return $q;
    }

    # --- Instalments -------------------------------------------------------
    #
    # An offer's payment plan declares its instalment offer and
    # resolves it to amounts and due dates (instalment_schedule). These two turn
    # that list into what Stripe needs. Deliberately pure functions: the shape
    # that decides where a family's money lands should be assertable without a
    # database or a network.

    # Group consecutive equal instalments into subscription-schedule phases.
    #
    # Stripe bills a phase for `iterations` periods at one `unit_amount`, so
    # three equal charges are one phase of three -- not three phases of one,
    # which would create three price objects for the same money.
    #
    # Unequal amounts are the normal case rather than the exception: $100 in
    # three is 33.33 / 33.33 / 33.34, and the odd cent has to be on one of them.
    # That is why this groups instead of assuming a single phase.
    sub instalment_phases ( $instalments, $currency, $description ) {
        my @phases;
        for my $part (@$instalments) {
            if ( @phases && $phases[-1]{unit_amount} == $part->{amount_cents} ) {
                $phases[-1]{iterations}++;
                next;
            }
            push @phases, {
                unit_amount => $part->{amount_cents},
                iterations  => 1,
                currency    => $currency,
                description => $description,
            };
        }
        return \@phases;
    }

    # Stripe's recurring interval for a plan's cadence: [ interval, count ].
    my %RECURRING = ( weekly => [ week => 1 ], monthly => [ month => 1 ], quarterly => [ month => 3 ] );

    # The subscription-schedule request for one child's instalments still to
    # come, on $args->{cadence}, naming $args->{entitlement_id}.
    #
    # Instalment one is taken on-session at checkout, where the parent is
    # present to satisfy a card challenge and the card is saved; this covers
    # what is left, charged automatically against that card.
    #
    # The schedule starts on part two's due date, so Stripe's billing anchor
    # is that day and it charges Instalments::due_dates from there, in at most
    # three phases however many parts. No $0 opening phase (adding a paid price
    # to an all-zero subscription resets the anchor) and no proration.
    sub instalment_schedule_params ( $args ) {
        my $recurring = $RECURRING{ $args->{cadence} // '' }
            or die "no Stripe interval for cadence '" . ( $args->{cadence} // '' ) . "'\n";
        my $instalments = $args->{instalments} // [];
        my $currency    = lc( $args->{currency} // 'usd' );
        my $product     = $args->{product};

        my $phases = instalment_phases(
            $instalments, $currency, $args->{description} // 'Registration' );

        my %params = (
            customer   => $args->{customer},
            start_date => _epoch_for_date( $instalments->[0]{due_date} ),

            # It ends. An instalment plan is a fixed number of charges, and a
            # schedule that renewed would bill a family for a camp that finished
            # in August, every August.
            end_behavior => 'cancel',

            'default_settings[collection_method]'     => 'charge_automatically',
            'default_settings[default_payment_method]' => $args->{payment_method},

            # No transfer_data: the schedule is made on the seller's own account
            # (a direct charge, as the one-off path is), so the money is
            # already theirs and our share is the application fee.

            # So an invoice that beats the rows' COMMIT is retried, not ignored
            # (Webhooks::_schedule_not_recorded).
            'metadata[entitlement_id]' => $args->{entitlement_id},
        );

        # Omitted rather than sent as zero. A tenant on a 0% platform offer owes no
        # revenue share, and an explicit 0 is a value Stripe has no reason to
        # accept on a schedule that takes no fee.
        # Fixed to two places and trimmed: Stripe refuses a third decimal here
        # (t/stripe-live/schedule-fee-precision.t), and plans are saved to at
        # most 2, so this only trims float noise; and
        # Perl would write a small rate as 1e-02 and float noise in full.
        ( my $pct = sprintf '%.2f', $args->{revenue_share_pct} // 0 ) =~ s/\.?0+\z//;
        $params{'default_settings[application_fee_percent]'} = $pct if $pct > 0;

        for my $i ( 0 .. $#$phases ) {
            my $p = $phases->[$i];
            $params{"phases[$i][iterations]"} = $p->{iterations};
            $params{"phases[$i][proration_behavior]"} = 'none';
            $params{"phases[$i][items][0][price_data][currency]"}    = $p->{currency};
            $params{"phases[$i][items][0][price_data][unit_amount]"} = $p->{unit_amount};
            # A product id, not product_data. Stripe refuses inline product
            # data inside a schedule phase's price_data -- "Received unknown
            # parameter: product_data. Did you mean product?" -- so the caller
            # creates the product and passes its id.
            $params{"phases[$i][items][0][price_data][product]"} = $product;
            $params{"phases[$i][items][0][price_data][recurring][interval]"}       = $recurring->[0];
            $params{"phases[$i][items][0][price_data][recurring][interval_count]"} = $recurring->[1];
        }

        return \%params;
    }

    # The dates Stripe will charge a schedule's instalments, from the phases it
    # returns (each has a start_date and an end_date, no iterations): every
    # interval from the first phase's start, anchored on it, while before the
    # last phase's end, each phase's start being one of them. Undef when that
    # is not $count dates, or Stripe returned no readable phases.
    sub schedule_charge_dates ( $cadence, $schedule, $count ) {
        my @phases = @{ $schedule->{phases} // [] } or return undef;
        for my $p (@phases) {
            return undef unless !grep { !defined $p->{$_} || $p->{$_} !~ /\A[0-9]+\z/a } qw( start_date end_date );
        }
        my $ymd = sub ($epoch) { my @t = gmtime $epoch; sprintf '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3] };
        my $dates = Registry::PriceOps::Instalments::cadence_dates(
            $cadence, $ymd->( $phases[0]{start_date} ), $ymd->( $phases[-1]{end_date} ) );
        my %on = map { $_ => 1 } @$dates;
        my @off = grep { !$on{ $ymd->( $_->{start_date} ) } } @phases;
        return ( !defined $count || @$dates == $count ) && !@off ? $dates : undef;
    }

    # YYYY-MM-DD to an epoch second, which is what Stripe takes. Noon UTC rather
    # than midnight, so a timezone offset cannot move a due date onto the
    # previous day and charge a family a month early.
    sub _epoch_for_date ( $date ) {
        return time() unless defined $date && $date =~ /^(\d{4})-(\d{2})-(\d{2})$/;
        require Time::Local;
        return Time::Local::timegm_posix( 0, 0, 12, $3, $2 - 1, $1 - 1900 );
    }

    # Create the Stripe schedule for $entitlement's instalments after the
    # first, and record each of them as a payments row naming it. $self is
    # the cart charge that made $entitlement and took its part one: its
    # metadata.lines hold the parts, and its customer and saved card pay the
    # rest. Each child on instalments has a schedule of its own, so a missed
    # payment, drop or transfer acts on that child alone. The schedule id, or
    # undef when its line is not paid in instalments.
    #
    # Called from a job rather than at checkout, for two reasons. The card
    # only exists once the cart charge has succeeded; and a blocking Stripe
    # call inside a transaction is the shape of #284 -- the work belongs
    # after the COMMIT, where a failure can be retried without holding a lock.
    #
    # Idempotent three ways, because a second schedule bills the family twice.
    # A run that finds rows recorded for the entitlement returns their
    # schedule. Runs for one entitlement are serialised by an advisory lock,
    # and the check is made under it, so a second job waits for the first and
    # then finds its schedule. And the product and schedule creates carry
    # Idempotency-Keys named for the entitlement, so a retry after Stripe made
    # the schedule but before our COMMIT gets that same schedule back.
    # And Stripe is asked for a schedule an earlier run made before another is
    # created, as a key does not always answer that: Stripe replays a stored
    # 500 under it for 24 hours, and forgets it after.
    method schedule_instalments_for ( $db, $entitlement ) {
        my $raw = ($db isa Registry::DAO) ? $db->db : $db;
        my $eid = $entitlement->id;
        die "entitlement $eid was not made by payment $id\n"
            unless ( $entitlement->payment_id // '' ) eq $id;

        my $line = $self->_line_for( $raw, $entitlement );
        return undef unless $line && ( $line->{kind} // '' ) eq 'instalments';
        my @parts     = @{ $line->{parts} // [] };
        my @remaining = @parts[ 1 .. $#parts ];
        return undef unless @remaining;

        my $meta = $metadata // {};
        my $slug = $meta->{tenant_slug}
            or die "cannot schedule instalments without a tenant slug\n";

        # The plan stamped on the entitlement, not the line's copy.
        my ($plan) = grep { $_->{id} eq $entitlement->payment_plan_id }
            $entitlement->offer_version($raw)->payment_plans($raw)->@*;
        die "entitlement $eid has no instalments plan\n"
            unless $plan && $plan->{kind} eq 'instalments';

        # Our share -- the rate snapshotted on the charge at create, as
        # _connect_params reads it, so a retry under the keys below sends the
        # same fee even after the tenant changes plan.
        my $pct = ( $meta->{revenue_share_fraction}
            // Registry::PriceOps::RevenueShare::revenue_share_fraction_for_tenant(
                $raw, $slug ) ) * 100;

        # Bound to the account the charge was made on, where its customer and
        # card live; dies, before any Stripe call, when there is none.
        my $client = $self->stripe_client;

        # The name its product and schedule carry, stamped on the charge by the
        # first run and committed at once, so every retry under the keys below
        # sends the same params, however the offer is renamed meanwhile.
        my $description = __PACKAGE__->stamp_schedule_description( $raw, $id, $eid,
            $raw->select( 'offers', 'name',
                { id => $entitlement->offer_version($raw)->offer_id } )->array->[0] );

        # Open across the Stripe calls for the lock alone: it holds no row lock
        # until the writes at the end, so nothing waits on Stripe but another
        # run for this entitlement. Released by COMMIT, or by rollback on any death.
        my $txn = $raw->begin;
        $raw->query( 'SELECT pg_advisory_xact_lock(hashtextextended(?, 0))',
            "instalment_schedule:$eid" );
        if ( my $done = __PACKAGE__->instalment_schedule_of( $raw, $eid ) ) { return $done }

        require Registry::DAO::Entitlement;
        # A cancel (which takes this lock too) or an end that came first wins:
        # nothing is made to bill a child who has gone. A deleted one is gone.
        my $now  = Registry::DAO::Entitlement->find( $raw, { id => $eid } );
        my $gone = __PACKAGE__->schedule_cancelled( $raw, $id, $eid ) || !$now || $now->state ne 'active';

        # Part two already due: a schedule made now could bill the missed
        # period at once, so nothing is made and the studio arranges the rest
        # by hand. Dates are ISO, so they compare as strings.
        my @today = gmtime;
        my $late  = sprintf( '%04d-%02d-%02d', $today[5] + 1900, $today[4] + 1, $today[3] ) ge $remaining[0]{due_date};

        if ( $gone || $late ) {
            # An earlier attempt may have made one at Stripe and died before
            # recording it: cancelled, so nothing bills.
            my $stopped = @{ $self->_cancel_unrecorded( $client, $eid ) };
            $txn->commit;
            return undef if $gone;
            my ($child) = @{ $raw->select( 'family_members', 'child_name',
                { id => $entitlement->holder_family_member_id } )->array // [] };
            my ($session) = @{ $raw->select( 'resources', 'name', { id => $line->{resource_id} } )->array // [] };
            require Registry::DAO::Notification;
            Registry::DAO::Notification->alert_admins( $raw, 'Instalments need arranging by hand',
                sprintf( 'The instalments for %s in %s could not be scheduled at Stripe to charge on '
                       . 'their due dates (the next was due %s), so Registry has not scheduled them%s: arrange the remaining %d '
                       . 'payments with the family by hand. (Entitlement %s.)',
                    $child // 'a child', $session // 'a session', $remaining[0]{due_date},
                    ( $stopped ? ' and has cancelled the schedule an earlier attempt left at Stripe' : '' ),
                    scalar @remaining, $eid ),
                { entitlement_id => $eid } );
            return undef;
        }

        # The customer the charge was made against, and the card it saved.
        my $intent = $client->retrieve_payment_intent($stripe_payment_intent_id);
        my $customer = $intent->{customer}
            or die "payment $id has no customer to bill\n";
        my $card = $intent->{payment_method}
            or die "payment $id saved no card\n";

        my $schedule = $self->_schedule_at_stripe( $client, $customer, $pct, $eid,
            instalment_phases( \@remaining, lc $currency, $description ),
            $remaining[0]{due_date} );
        $schedule ||= $client->create_subscription_schedule( {
            %{ instalment_schedule_params( {
                customer          => $customer,
                payment_method    => $card,
                revenue_share_pct => $pct,
                currency          => lc $currency,
                description       => $description,
                cadence           => $plan->{cadence},
                entitlement_id    => $eid,
                product           => $client->create_product({
                    name                       => $description,
                    'metadata[entitlement_id]' => $eid,
                    _idempotency_key           => "instalment_schedule:$eid:product",
                })->{id},
                instalments       => \@remaining,
            } ) },
            _idempotency_key => "instalment_schedule:$eid:schedule",
        } );

        # Stripe is the source of truth for when a family is charged: our dates
        # were an estimate, and where Stripe's differ its are stored, logged and
        # told to the studio (below, once the rows are committed).
        my $charged = schedule_charge_dates( $plan->{cadence}, $schedule, scalar @remaining );
        warn "Stripe's schedule for entitlement $eid has no dates Registry can read: its estimate stands\n"
            unless $charged;
        my @estimate = map { $_->{due_date} } @remaining;
        my @changed;
        for my $i ( 0 .. $#remaining ) {
            next unless $charged && $charged->[$i] ne $remaining[$i]{due_date};
            push @changed, $i;
            $remaining[$i]{due_date} = $charged->[$i];
        }
        if (@changed) {
            my ($at) = grep { $metadata->{lines}[$_] == $line } 0 .. $#{ $metadata->{lines} };
            $raw->query( q{UPDATE payments SET metadata = jsonb_set(metadata, ?::text[], to_jsonb(?::text)) WHERE id = ?},
                "{lines,$at,parts," . ( $_ + 1 ) . ",due_date}", $remaining[$_]{due_date}, $id ) for @changed;
        }

        # Recorded in one transaction. A crash before the COMMIT leaves a
        # schedule at Stripe with no record here; the retry's Idempotency-Key
        # gets that same schedule back, so it is recorded once.
        my $seq = 1;
        for my $part (@remaining) {
            $raw->insert( 'payments', {
                user_id            => $user_id,
                amount_cents       => $part->{amount_cents},
                currency           => $currency,
                status             => 'pending',
                instalment_seq     => ++$seq,
                instalment_count   => scalar @parts,
                due_date           => $part->{due_date},
                stripe_schedule_id => $schedule->{id},
                entitlement_id     => $eid,
                metadata           => { -json => {
                    instalment_of     => $id,
                    tenant_slug       => $slug,
                    # The account this set is charged on, so a refund of this
                    # row goes where its money went.
                    stripe_account_id => $meta->{stripe_account_id},
                    # The platform terms that priced this schedule's fee,
                    # for record_platform_fee when this row's invoice is paid.
                    platform_offer_version_id => $meta->{platform_offer_version_id},
                    platform_payment_plan_id  => $meta->{platform_payment_plan_id},
                    description   => $description,
                } },
            } );
        }

        # Told in the transaction that records the rows, so neither can happen
        # without the other: a failure here retries both.
        if (@changed) {
            warn sprintf "Stripe will charge entitlement %s's instalments on %s, not %s\n",
                $eid, join( ', ', @$charged ), join( ', ', @estimate );
            my ($child) = @{ $raw->select( 'family_members', 'child_name',
                { id => $entitlement->holder_family_member_id } )->array // [] };
            my ($session) = @{ $raw->select( 'resources', 'name', { id => $line->{resource_id} } )->array // [] };
            require Registry::DAO::Notification;
            Registry::DAO::Notification->alert_admins( $raw, 'Instalment dates changed',
                sprintf( 'The instalments for %s in %s will be charged by Stripe on %s, not on the dates '
                       . 'shown to the family when they enrolled (%s). The family\'s dates now follow Stripe\'s. (Entitlement %s.)',
                    $child // 'a child', $session // 'a session', join( ', ', @$charged ), join( ', ', @estimate ), $eid ),
                { entitlement_id => $eid } );
        }
        $txn->commit;
        return $schedule->{id};
    }

    # Cancel $entitlement's instalment schedule, made from this cart charge.
    # The entitlement is appended to metadata.cancelled_schedules first, so a
    # cancel Stripe then reports is known as Registry's own; a schedule
    # already over is not asked again. Safe to repeat: the job retries it.
    # The schedule id, or undef when none was made.
    method cancel_instalment_schedule ( $db, $entitlement ) {
        my $raw = ($db isa Registry::DAO) ? $db->db : $db;
        my $eid = $entitlement->id;
        die "entitlement $eid was not made by payment $id\n"
            unless ( $entitlement->payment_id // '' ) eq $id;

        # Under schedule_instalments_for's lock, and committed before Stripe
        # is asked: a schedule run in flight finishes first and is cancelled
        # below, and one that runs later sees the record and makes nothing.
        my $txn = $raw->begin;
        $raw->query( 'SELECT pg_advisory_xact_lock(hashtextextended(?, 0))',
            "instalment_schedule:$eid" );
        $raw->query( q{
            UPDATE payments
               SET metadata = jsonb_set( COALESCE(metadata, '{}'), '{cancelled_schedules}',
                       COALESCE(metadata->'cancelled_schedules', '[]') || to_jsonb(?::text) )
             WHERE id = ?
               AND NOT COALESCE(metadata->'cancelled_schedules', '[]') @> jsonb_build_array(?::text)
        }, $eid, $id, $eid );
        my $schedule = __PACKAGE__->instalment_schedule_of( $raw, $eid );
        # The schedule itself too, so a cancel Stripe reports is known as ours
        # by its id: a later schedule for the entitlement is not covered.
        __PACKAGE__->mark_schedule_cancel_requested( $raw, $id, $schedule ) if $schedule;
        $txn->commit;

        # None recorded: an attempt may still have made one at Stripe before
        # it died, which the schedule job will no longer record.
        # Only a charge on a Stripe account with an instalments line for this
        # child can have had one made: anything else asks Stripe nothing.
        unless ($schedule) {
            my $line = $self->_line_for( $raw, $entitlement );
            $self->_cancel_unrecorded( $self->stripe_client, $eid )
                if $line && ( $line->{kind} // '' ) eq 'instalments' && ( $metadata // {} )->{stripe_account_id};
            return undef;
        }

        my $client = $self->stripe_client;
        my $at     = $client->retrieve_subscription_schedule($schedule);
        my $status = $at->{status} // '';
        # A completed schedule has billed every part: its rows are what happened.
        return $schedule if $status eq 'completed';
        if ( $status eq 'released' ) {
            $self->_cancel_released( $raw, $client, $eid, $schedule, $at->{released_subscription} );
        }
        elsif ( $status ne 'canceled' ) {
            $client->cancel_subscription_schedule( $schedule, instalment_cancel_params( $eid, $schedule ) );
        }
        __PACKAGE__->cancel_unbilled_instalments( $raw, $schedule );
        return $schedule;
    }

    # Nothing will bill the rows of a cancelled schedule that no invoice has
    # taken: cancelled, so they are owed by no one. A row Stripe invoiced
    # stays as it is, for that invoice to settle. The number of rows changed.
    sub cancel_unbilled_instalments ( $class, $db, $schedule ) {
        return $db->query( q{
            UPDATE payments SET status = 'cancelled'
             WHERE stripe_schedule_id = ? AND status = 'pending' AND metadata->>'stripe_invoice_id' IS NULL
        }, $schedule )->rows;
    }

    # An entitlement ended unpaid left its missed invoice open and payable on
    # the family's pay link; a payment then would be money for a place that is
    # gone. Voids that invoice at Stripe. Left alone when it is no longer open (paid, void, uncollectible),
    # including when it was paid between the look and the void; a void that
    # fails with the invoice still open dies, so the job retries. The invoice
    # id, or undef when nothing was voided.
    method void_missed_invoice ( $db, $entitlement ) {
        my $raw    = ($db isa Registry::DAO) ? $db->db : $db;
        # Ended for a missed payment, or refunded in a drop: a place that is gone
        # (or going) must not leave an invoice a family can still pay.
        my $unpaid = $entitlement->state eq 'unpaid';
        return undef unless $unpaid || __PACKAGE__->refund_requested( $raw, $entitlement->id );
        my $invoice_id = $unpaid ? $entitlement->ended_reason // '' : '';
        return undef if $unpaid && $invoice_id !~ /\Ain_\w+\z/;
        # It ended on the first invoice it owed; it may owe later ones, and Stripe
        # may have finalized its next month's: each is as payable.
        my $client = $self->stripe_client;
        my %seen;
        my @voided = grep {defined} map { $self->_void_if_open( $raw, $client, $_ ) }
            grep { length && !$seen{$_}++ } $invoice_id, @{ $entitlement->owed_invoice_ids($raw) },
            @{ __PACKAGE__->bound_invoice_ids( $raw, $entitlement->id ) };
        return $voided[0];
    }

    # Records, at once, that payment $payment_id's schedule for entitlement
    # $eid is cancelled, as cancel_instalment_schedule does before it asks Stripe.
    sub mark_schedule_cancelled ( $class, $db, $payment_id, $eid ) {
        $db->query( q{
            UPDATE payments
               SET metadata = jsonb_set( COALESCE(metadata, '{}'), '{cancelled_schedules}',
                       COALESCE(metadata->'cancelled_schedules', '[]') || to_jsonb(?::text) )
             WHERE id = ?
               AND NOT COALESCE(metadata->'cancelled_schedules', '[]') @> jsonb_build_array(?::text)
        }, $eid, $payment_id, $eid );
    }

    # Entitlement $eid and every one it was transferred from or to: a place
    # that changed offers is one place to its payer and to Stripe's schedule.
    sub entitlement_family ( $class, $db, $eid ) {
        return $db->query( q{
            WITH RECURSIVE up AS (
                SELECT id, transferred_from_entitlement_id AS prev FROM entitlements WHERE id = ?
                UNION ALL
                SELECT e.id, e.transferred_from_entitlement_id FROM entitlements e JOIN up ON e.id = up.prev
            ), down AS (
                SELECT id FROM entitlements WHERE id = ?
                UNION ALL
                SELECT e.id FROM entitlements e JOIN down d ON e.transferred_from_entitlement_id = d.id
            )
            SELECT id FROM up UNION SELECT id FROM down
        }, $eid, $eid )->arrays->flatten->to_array;
    }

    # Has a refund of entitlement $eid (or of its place before or after a
    # transfer) been requested, on any payment?
    sub refund_requested ( $class, $db, $eid ) {
        return $db->query( q{
            SELECT 1 FROM payments p, unnest(?::text[]) f
             WHERE p.metadata->'entitlement_refund_requests'->>f IS NOT NULL LIMIT 1
        }, $class->entitlement_family( $db, $eid ) )->rows;
    }

    # Cents of instalments of entitlements @$eids not billed: their rows still pending or cancelled.
    sub unbilled_instalment_cents ( $class, $db, $eids ) {
        return $db->query( q{SELECT coalesce(sum(amount_cents), 0) FROM payments
             WHERE entitlement_id = ANY(?::uuid[]) AND instalment_seq IS NOT NULL AND status IN ('pending', 'cancelled')}, $eids )->array->[0];
    }

    # The refund of each of entitlements @$eids was asked for no longer stands (it failed and the place is
    # back), so it is no longer a drop. What was asked stays in entitlement_refund_history.
    sub withdraw_refund_requests ( $class, $db, $eids ) {
        $db->query( q{
            UPDATE payments
               SET metadata = jsonb_set( metadata, '{entitlement_refund_requests}',
                       (metadata->'entitlement_refund_requests') - ?::text[] )
             WHERE metadata->'entitlement_refund_requests' \?| ?::text[]
        }, $eids, $eids );
    }

    # Records that a refund of entitlement $eid was asked for on payment
    # $payment_id even when it asks for no money (nothing was left unrefunded),
    # so the drop is known to the schedule's cancel and to a later-paid invoice.
    # A real request on the payment replaces it.
    sub record_drop ( $class, $db, $payment_id, $eid ) {
        $db->query( q{
            UPDATE payments
               SET metadata = COALESCE(metadata, '{}'::jsonb) || jsonb_build_object('entitlement_refund_requests',
                       COALESCE(metadata->'entitlement_refund_requests', '{}'::jsonb)
                       || jsonb_build_object(?::text, COALESCE(metadata->'entitlement_refund_requests'->?::text, '{"amount_cents":0}'::jsonb)))
             WHERE id = ?
        }, $eid, $eid, $payment_id );
    }

    # The invoices Stripe has made for entitlement $eid's rows still waiting on one.
    sub bound_invoice_ids ( $class, $db, $eid ) {
        return $db->query( q{
            SELECT DISTINCT metadata->>'stripe_invoice_id' FROM payments
             WHERE entitlement_id = ANY(?::uuid[]) AND status = 'pending' AND metadata->>'stripe_invoice_id' IS NOT NULL
        }, $class->entitlement_family( $db, $eid ) )->arrays->flatten->to_array;
    }

    # Voids $invoice_id when it is open. An invoice voided, or found void, will
    # never be paid, so the row bound to it is cancelled: owed by no one.
    method _void_if_open ( $db, $client, $invoice_id ) {
        my $at = $client->retrieve_invoice($invoice_id)->{status} // '';
        if ( $at eq 'void' ) { __PACKAGE__->_cancel_row_of( $db, $invoice_id ); return undef }
        return undef unless $at eq 'open';
        # No idempotency key: Stripe stores an idempotent request's result even when
        # it failed, so a refusal (a bank payment still processing) would be replayed
        # on every retry. The status re-read above makes a repeat harmless.
        try { $client->void_invoice($invoice_id) }
        catch ($e) {
            return undef if ( $client->retrieve_invoice($invoice_id)->{status} // '' ) =~ /\A(?:paid|void|uncollectible)\z/;
            die $e;
        }
        __PACKAGE__->_cancel_row_of( $db, $invoice_id );
        return $invoice_id;
    }

    sub _cancel_row_of ( $class, $db, $invoice_id ) {
        return $db->query( q{
            UPDATE payments SET status = 'cancelled'
             WHERE metadata->>'stripe_invoice_id' = ? AND status IN ('pending', 'failed')
        }, $invoice_id )->rows;
    }

    # Cancels every live schedule at Stripe naming $entitlement that no row
    # records: ones an attempt made and died before recording. The ids it
    # cancelled; dies naming any it could not. For the schedule job's last
    # failed attempt, so a schedule nobody records cannot bill on.
    method cancel_unrecorded_schedules ( $db, $entitlement ) {
        my $raw = ($db isa Registry::DAO) ? $db->db : $db;
        return [] if __PACKAGE__->instalment_schedule_of( $raw, $entitlement->id );
        return $self->_cancel_unrecorded( $self->stripe_client, $entitlement->id );
    }

    # Cancels every live schedule at Stripe naming entitlement $eid on this
    # charge's customer. The ids it cancelled; dies naming any it could not.
    method _cancel_unrecorded ( $client, $eid ) {
        my $customer = $client->retrieve_payment_intent($stripe_payment_intent_id)->{customer}
            or return [];
        my @live = map { $_->{id} } grep {
            ( $_->{metadata}{entitlement_id} // '' ) eq $eid && ( $_->{status} // '' ) =~ /\A(?:not_started|active)\z/
        } @{ $client->list_all_subscription_schedules( { customer => $customer } ) };
        for my $schedule (@live) {
            try { $client->cancel_subscription_schedule( $schedule, instalment_cancel_params( $eid, $schedule ) ) }
            catch ($e) { die "could not cancel Stripe schedule $schedule: $e" }
        }
        return \@live;
    }

    # A released schedule no longer bills, but the subscription it let go of
    # does, on its own: cancelled (Stripe's default: no proration, no final
    # invoice) and the admins told, since the studio's release was not ours.
    method _cancel_released ( $db, $client, $eid, $schedule, $sub ) {
        $sub = $sub->{id} if ref $sub eq 'HASH';
        return unless defined $sub && !ref $sub;
        return if ( $client->retrieve_subscription($sub)->{status} // '' ) =~ /\A(?:canceled|incomplete_expired)\z/;

        # Told first, and recorded with the telling, so a cancel that fails
        # and is retried, or anything after it, neither skips nor repeats it.
        my $tx = $db->begin;
        my $first = $db->query( q{
            UPDATE payments
               SET metadata = jsonb_set( COALESCE(metadata, '{}'), '{released_alerted}',
                       COALESCE(metadata->'released_alerted', '[]') || to_jsonb(?::text) )
             WHERE id = ?
               AND NOT COALESCE(metadata->'released_alerted', '[]') @> jsonb_build_array(?::text)
        }, $eid, $id, $eid )->rows;
        if ($first) {
            require Registry::DAO::Notification;
            Registry::DAO::Notification->alert_admins( $db, 'A released instalment schedule is being cancelled',
                "The instalment schedule $schedule for entitlement $eid had been released in Stripe, so its "
              . "subscription $sub went on billing by itself. Registry is cancelling that subscription; "
              . 'check what the family was charged since the release.',
                { entitlement_id => $eid } );
        }
        $tx->commit;

        $client->cancel_subscription( $sub, { _idempotency_key => "cancel_subscription:$eid" } );
    }

    # The cancel request for entitlement $eid's schedule. No proration and no
    # final invoice: what a family is owed back is the refund policy's call
    # on what it paid, not a credit Stripe works out.
    sub instalment_cancel_params ( $eid, $schedule ) {
        return { prorate => 'false', invoice_now => 'false', _idempotency_key => "cancel_schedule:$eid:$schedule" };
    }

    # Entitlement $eid's schedule name as payment $payment_id first stamped
    # it, stamping $name when none is.
    sub stamp_schedule_description ( $class, $db, $payment_id, $eid, $name ) {
        return $db->query( q{
            UPDATE payments
               SET metadata = COALESCE(metadata, '{}') || jsonb_build_object( 'schedule_descriptions',
                       COALESCE(metadata->'schedule_descriptions', '{}')
                       || jsonb_build_object( ?::text, COALESCE(metadata->'schedule_descriptions'->>?::text, ?::text) ) )
             WHERE id = ?
         RETURNING metadata->'schedule_descriptions'->>?::text
        }, $eid, $eid, $name, $payment_id, $eid )->array->[0];
    }

    # Has payment $payment_id recorded entitlement $eid's schedule as cancelled?
    sub schedule_cancelled ( $class, $db, $payment_id, $eid ) {
        return $db->query( q{
            SELECT 1 FROM payments
             WHERE id = ? AND COALESCE(metadata->'cancelled_schedules', '[]') @> jsonb_build_array(?::text)
        }, $payment_id, $eid )->rows;
    }

    # Did a checkout payment of entitlement $eid's chain ask Stripe to cancel schedule
    # $schedule? A transferred place has no payment of its own: its schedule was made, and
    # is cancelled, under the member of the chain that was paid for.
    sub schedule_cancel_requested ( $class, $db, $eid, $schedule ) {
        return $db->query( q{
            SELECT 1 FROM payments p JOIN entitlements e ON e.payment_id = p.id
             WHERE e.id = ANY(?::uuid[]) AND COALESCE(p.metadata->'cancelled_schedule_ids', '[]') @> jsonb_build_array(?::text)
        }, $class->entitlement_family( $db, $eid ), $schedule )->rows;
    }

    # The Stripe schedule billing entitlement $eid's instalments, or undef.
    sub instalment_schedule_of ( $class, $db, $eid ) {
        my $row = $db->query( q{
            SELECT stripe_schedule_id FROM payments
             WHERE entitlement_id = ANY(?::uuid[]) AND stripe_schedule_id IS NOT NULL LIMIT 1
        }, $class->entitlement_family( $db, $eid ) )->array;
        return $row && $row->[0];
    }

    # --- A transfer's price difference, settled against the instalments still to come ---

    # What entitlement $eid's chain still owes on its instalments: rows pending or failed.
    sub owed_instalment_cents ( $class, $db, $eid ) {
        return $db->query( q{
            SELECT coalesce(sum(amount_cents), 0) FROM payments
             WHERE entitlement_id = ANY(?::uuid[]) AND instalment_seq IS NOT NULL AND status IN ('pending', 'failed')
        }, $class->entitlement_family( $db, $eid ) )->array->[0];
    }

    # Does $eid's chain have an instalment Stripe has failed or invoiced and not had paid? A debt
    # that a change would leave on an entitlement that ended, where nothing chases it.
    sub payment_outstanding ( $class, $db, $eid ) {
        return $db->query( q{
            SELECT EXISTS (SELECT 1 FROM payments
                            WHERE entitlement_id = ANY(?::uuid[]) AND instalment_seq IS NOT NULL
                              AND (status = 'failed' OR (status = 'pending' AND metadata->>'stripe_invoice_id' IS NOT NULL)))
        }, $class->entitlement_family( $db, $eid ) )->array->[0];
    }

    # The instalments still to come on the places @eids: { rows => [ { amount_cents, due_date } ], the next one first,
    # is_known => whether each will be taken as it says }. Before Stripe has a schedule they are what this payment's cart says.
    method instalments_to_come ( $db, @eids ) {
        require Registry::DAO::Entitlement;
        my ( @rows, $is_doubtful );
        for my $eid (@eids) {
            if ( __PACKAGE__->schedule_not_made( $db, $eid ) ) {
                my $entitlement = Registry::DAO::Entitlement->find( $db, { id => $eid } );
                my $line = ( $entitlement->payment_id // '' ) eq $id ? $self->_line_for( $db, $entitlement ) : undef;
                my @parts = ( ( $line // {} )->{parts} // [] )->@*;
                $is_doubtful = 1 unless @parts;
                push @rows, @parts[ 1 .. $#parts ];
                next;
            }
            my $of = $db->query( q{
                SELECT amount_cents, due_date::text AS due_date,
                       status = 'failed' OR due_date < (now() AT TIME ZONE 'UTC')::date AS is_late
                  FROM payments
                 WHERE entitlement_id = ANY(?::uuid[]) AND instalment_seq IS NOT NULL AND status IN ('pending', 'failed') AND amount_cents > 0
            }, __PACKAGE__->entitlement_family( $db, $eid ) )->hashes;
            $is_doubtful = 1 if grep { $_->{is_late} } @$of;
            push @rows, @$of;
        }
        return { rows => [ sort { $a->{due_date} cmp $b->{due_date} } @rows ], is_known => $is_doubtful ? 0 : 1 };
    }

    # Is $eid awaiting its schedule (instalment_awaiting_schedule) with no instalment rows at all, in
    # its chain? Changing it now would leave the schedule job to run for an entitlement that ended.
    sub schedule_not_made ( $class, $db, $eid ) {
        return $class->instalment_awaiting_schedule( $db, $eid ) && !$db->query( q{
            SELECT 1 FROM payments WHERE entitlement_id = ANY(?::uuid[]) AND instalment_seq IS NOT NULL
        }, $class->entitlement_family( $db, $eid ) )->rows ? 1 : 0;
    }

    # The rows of $eid's schedule a change may still re-price, earliest first: owed, not yet
    # invoiced by Stripe, and due after today (UTC), since Stripe raises a part's invoice on its
    # date and a row it may already have invoiced is left as Stripe holds it.
    sub settleable_instalments ( $class, $db, $eid ) {
        my $schedule = $class->instalment_schedule_of( $db, $eid ) or return [];
        return $db->query( q{
            SELECT id, amount_cents, instalment_seq, due_date::text AS due_date, metadata->>'description' AS description,
                   currency, metadata->>'stripe_account_id' AS stripe_account_id
              FROM payments
             WHERE stripe_schedule_id = ? AND status = 'pending' AND metadata->>'stripe_invoice_id' IS NULL
               AND due_date > (now() AT TIME ZONE 'UTC')::date
             ORDER BY instalment_seq
        }, $schedule )->hashes->to_array;
    }

    # $delta cents (dearer positive, cheaper negative) spread evenly over @amounts, the remainder
    # on the last. A part cannot go below nothing: what it cannot give, the others do.
    sub _spread ( $delta, @amounts ) {
        return @amounts unless @amounts;
        if ( $delta >= 0 ) {
            my $each = int( $delta / @amounts );
            @amounts = map { $_ + $each } @amounts;
            $amounts[-1] += $delta - $each * @amounts;
            return @amounts;
        }
        my $left = -$delta;
        while ( $left > 0 ) {
            my @open = grep { $amounts[$_] > 0 } 0 .. $#amounts or last;
            my $each = int( $left / @open );
            if ($each) { for my $i (@open) { my $take = $each < $amounts[$i] ? $each : $amounts[$i]; $amounts[$i] -= $take; $left -= $take } }
            else       { my $i = $open[-1]; my $take = $left < $amounts[$i] ? $left : $amounts[$i]; $amounts[$i] -= $take; $left -= $take }
        }
        return @amounts;
    }

    # The least Stripe will charge in a currency, in minor units (docs.stripe.com/currencies, "Minimum
    # charge amount by currency"); a subscription may charge nothing, but any other amount must reach it.
    my %MIN_CHARGE = (
        usd => 50, aed => 200, ars => 50, aud => 50, brl => 50, cad => 50, chf => 50, cop => 50, czk => 1500,
        dkk => 250, eur => 50, gbp => 30, hkd => 400, huf => 17500, idr => 50, ils => 50, inr => 50, mxn => 1000,
        myr => 200, nok => 300, nzd => 50, php => 50, pln => 200, ron => 200, rub => 50, sek => 300, sgd => 50,
        thb => 1000, zar => 50,
    );
    sub min_charge_cents ($currency) { $MIN_CHARGE{ lc( $currency // 'usd' ) } // 50 }

    # How $delta settles against $eid's schedule: { rows => [ { id, was, amount_cents, due_date, ... } ],
    # excess_cents }. A dearer price is added to the rows still to come and a cheaper one taken off
    # them; what a cheaper price takes off beyond what they hold is the excess. A part is never left
    # between nothing and Stripe's minimum, nor nothing before a part that bills: what is left is
    # spread over as many leading parts as reach the minimum and the trailing ones are nothing, so
    # the schedule ends earlier. Less than one minimum part left is not billed at all.
    sub instalment_settlement ( $class, $db, $eid, $delta ) {
        my @rows  = $class->settleable_instalments( $db, $eid )->@*;
        my $total = 0;
        $total += $_->{amount_cents} for @rows;
        my @new = _spread( $delta, map { $_->{amount_cents} } @rows );
        my $waived = 0;    # what is left under one minimum part, which is not billed
        if ( $delta < 0 && @rows ) {
            my $min = min_charge_cents( $rows[0]{currency} );
            my $gap = grep { $new[$_] == 0 && grep { $new[$_] > 0 } $_ .. $#new } 0 .. $#new;
            if ( $gap || grep { $_ > 0 && $_ < $min } @new ) {
                my $left = 0;
                $left += $_ for @new;
                my $k = int( $left / $min );
                $k = @new if $k > @new;
                @new = (0) x @new;
                $waived = $left unless $k;
                if ($k) {
                    my $each = int( $left / $k );
                    @new[ 0 .. $k - 1 ] = ($each) x $k;
                    $new[ $k - 1 ] += $left - $each * $k;
                }
            }
        }
        return {
            rows => [ map { { %{ $rows[$_] }, was => $rows[$_]{amount_cents}, amount_cents => $new[$_] } } 0 .. $#rows ],
            excess_cents => $delta < 0 && -$delta > $total ? -$delta - $total : 0,
            waived_cents => $waived,
        };
    }

    # The request that re-points $args->{schedule} (as Stripe returned it) to $args->{entitlement_id}
    # and re-prices $args->{rows}, the parts still to come with their new amounts and due dates.
    # Phases that began before the first of them are kept, the one running ending where it starts,
    # so nothing already billed is touched and nothing is backdated; the parts that bill follow in
    # new phases (a part of nothing is not sent: the schedule ends before it). No proration, for the
    # update and for every phase.
    sub resettle_params ( $args ) {
        my ( $schedule, $rows ) = @$args{qw( schedule rows )};
        my %p = ( proration_behavior => 'none', 'metadata[entitlement_id]' => $args->{entitlement_id},
            _idempotency_key => $args->{key} );
        return \%p unless @{ $rows // [] };
        my $status = $schedule->{status} // '';
        die "Stripe schedule $schedule->{id} is $status: its instalments cannot be re-priced\n"
            unless $status =~ /\A(?:not_started|active)\z/;

        my $from = _epoch_for_date( $rows->[0]{due_date} );
        # Phases that ended before the running one began are past, and may be left out; a phase that
        # began before the first part to re-price is kept, so what is billed already is not touched.
        my $running = ( $schedule->{current_phase} // {} )->{start_date} // 0;
        my @kept = grep { $_->{start_date} < $from && $_->{end_date} > $running } @{ $schedule->{phases} // [] };
        my $at   = 0;
        for my $phase (@kept) {
            my $price = $phase->{items}[0]{price};
            $price = $price->{id} if ref $price eq 'HASH';
            $p{"phases[$at][start_date]"}            = $phase->{start_date};
            $p{"phases[$at][end_date]"}              = $phase->{end_date} < $from ? $phase->{end_date} : $from;
            $p{"phases[$at][proration_behavior]"}    = 'none';
            $p{"phases[$at][items][0][price]"}       = $price;
            $at++;
        }
        my @bill = grep { $_->{amount_cents} > 0 } @$rows or return \%p;
        my $recurring = $RECURRING{ $args->{cadence} // '' } or die "no Stripe interval for cadence '" . ( $args->{cadence} // '' ) . "'\n";
        $p{"phases[$at][start_date]"} = @kept ? $from : $schedule->{phases}[0]{start_date};
        for my $phase ( @{ instalment_phases( [ map { { amount_cents => $_->{amount_cents} } } @bill ], $args->{currency}, $args->{description} ) } ) {
            $p{"phases[$at][iterations]"}                                           = $phase->{iterations};
            $p{"phases[$at][proration_behavior]"}                                   = 'none';
            $p{"phases[$at][items][0][price_data][currency]"}                       = $phase->{currency};
            $p{"phases[$at][items][0][price_data][unit_amount]"}                    = $phase->{unit_amount};
            $p{"phases[$at][items][0][price_data][product]"}                        = $args->{product};
            $p{"phases[$at][items][0][price_data][recurring][interval]"}            = $recurring->[0];
            $p{"phases[$at][items][0][price_data][recurring][interval_count]"}      = $recurring->[1];
            $at++;
        }
        return \%p;
    }

    # Settles $difference (the price of the place moved to less what the chain agreed to pay) against
    # $entitlement's instalments still to come, and re-points the Stripe schedule that bills them to
    # $entitlement, in one update of it. Stripe is asked first and the rows are written from what it
    # answers, so Registry never holds amounts or dates Stripe does not. Resolves to { schedule,
    # excess_cents }: the cents a cheaper price took off beyond what the instalments held, which the
    # change policy's price_difference then refunds (charge_and_refund) or keeps (any other).
    #
    # A retry sends what the first attempt did, not what is true now: $opt{rows} are the rows as settled
    # when the change was made, and $opt{plan} is the request first worked out, which $opt{freeze} was
    # given to keep before it was sent. Stripe refuses a key reused with other parameters, and settling
    # again would count a re-priced row twice. $opt{key} (resettle:<run>) names the request; $opt{record}
    # runs in the transaction that writes the rows; $opt{refund_cents} is what was decided to refund.
    # A schedule Stripe has ended is not touched and the rows stay as Stripe has them, and anything
    # the admins must settle by hand is put to them, once.
    sub resettle_instalments ( $class, $db, $entitlement, $difference, %opt ) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Entitlement;
        require Registry::DAO::OfferVersion;
        require Registry::DAO::Notification;
        my $eid      = $entitlement->id;
        my $schedule = $class->instalment_schedule_of( $db, $eid );
        my $settle   = $opt{rows} ? { rows => $opt{rows}, excess_cents => $opt{excess_cents} // 0, waived_cents => $opt{waived_cents} // 0 }
                                  : $class->instalment_settlement( $db, $eid, $difference );
        my $from     = $entitlement->transferred_from_entitlement_id;
        my $moved_from = $from && Registry::DAO::Entitlement->find( $db, { id => $from } );
        my $mode     = Registry::DAO::OfferVersion->price_difference_for(
            ( $moved_from // $entitlement )->offer_version($db)->policies->{change} // {} );
        my @rows     = $settle->{rows}->@*;
        my $result   = { schedule => $schedule, excess_cents => $mode eq 'charge_and_refund' ? $settle->{excess_cents} : 0 };

        # What nothing here can settle is told, in the transaction that records it, so once.
        my $tell = sub ( $subject, $why ) {
            Registry::DAO::Notification->alert_admins( $db, $subject,
                "A change of place moved entitlement $eid, which was to settle $difference cents against its instalments, but $why. "
              . 'Check the schedule in the tenant\'s Stripe dashboard and settle the difference with the family by hand.',
                { entitlement_id => $eid } );
        };
        # Only for a schedule that was settled: on one Stripe has ended nothing was forgiven.
        my $forgave = sub {
            return unless $settle->{waived_cents};
            my ($child) = $entitlement->holder_family_member_id
                ? $db->select( 'family_members', 'child_name', { id => $entitlement->holder_family_member_id } )->array->@* : ();
            Registry::DAO::Notification->alert_admins( $db, 'A change forgave a small remainder',
                sprintf( 'A cheaper place for %s left %d cents of instalments to pay, less than the %d cents Stripe will charge, '
                       . 'so they were forgiven. (Entitlement %s.)', $child // 'a child', $settle->{waived_cents},
                    min_charge_cents( $rows[0]{currency} ), $eid ), { entitlement_id => $eid } );
        };
        my $told = sub {
            $tell->( 'A change left instalments unsettled', 'there were no instalments left to settle against' ) if !@rows && $difference;
            $tell->( 'A change left instalments unsettled',
                "it took $result->{excess_cents} cents more off than the refund decided ($opt{refund_cents} cents)" )
                if defined $opt{refund_cents} && $result->{excess_cents} > $opt{refund_cents};
        };
        unless ($schedule) {
            my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
            $told->();
            $opt{record}->($db) if $opt{record};
            $tx->commit if $tx;
            return Mojo::Promise->resolve($result);
        }

        my ($any)  = $db->query( 'SELECT id FROM payments WHERE stripe_schedule_id = ? ORDER BY instalment_seq LIMIT 1', $schedule )->array->@*;
        my $first  = $rows[0] // {};    # not $rows[0]{...}, which would make one of an empty list
        my $client = $class->find( $db, { id => $first->{id} // $any } )->stripe_client;
        my $plan   = $entitlement->payment_plan($db);
        my $key    = $opt{key} // "resettle:$eid";
        my $changed = grep { $_->{amount_cents} != $_->{was} } @rows;
        my $live    = grep { $_->{amount_cents} > 0 } @rows;

        my $worked_out = sub ($at) {
            my $status  = $at->{status} // '';
            my $pointed = ( $at->{metadata}{entitlement_id} // '' ) eq $eid;
            return { kind => $changed ? 'ended' : 'none', status => $status } if $status =~ /\A(?:completed|canceled|released)\z/;
            return { kind => 'none' } if $pointed && !$changed;
            # Nothing is left to bill and nothing has been: the schedule is cancelled, as Registry's own -- but
            # only when no part the rows do not cover (one due today, which Stripe may be about to invoice) is
            # still owed, or it would never be billed. Otherwise the update ends the schedule before the zeroes.
            my ($unbilled) = $class->unbilled_instalments( $db, $schedule );
            if ( $changed && !$live && $status eq 'not_started' && $unbilled == @rows ) {
                my $owner = $class->schedule_owner( $db, $entitlement );
                $class->mark_schedule_cancel_requested( $db, $owner->payment_id, $schedule );
                return { kind => 'cancel', params => instalment_cancel_params( $owner->id, $schedule ) };
            }
            my $product = $changed && $live
                ? $client->create_product_async( {
                    name => $first->{description} // 'Registration', 'metadata[entitlement_id]' => $eid,
                    _idempotency_key => "$key:product" } )->then( sub ($made) { $made->{id} } )
                : Mojo::Promise->resolve(undef);
            return $product->then( sub ($product_id) { +{ kind => 'update', $changed ? ( due_epoch => _epoch_for_date( $first->{due_date} ) ) : (),
                params => resettle_params( {
                schedule => $at, rows => $changed ? \@rows : [], entitlement_id => $eid, key => $key,
                cadence => $plan->{cadence}, currency => lc( $first->{currency} // 'usd' ),
                description => $first->{description} // 'Registration', product => $product_id } ) } } );
        };

        my $sent;
        my $planned = $opt{plan} ? Mojo::Promise->resolve( $opt{plan} )
            : $client->retrieve_subscription_schedule_async($schedule)->then( sub ($at) { $worked_out->($at) } )->then( sub ($p) {
                $opt{freeze}->($p) if $opt{freeze};
                return $p;
            } );
        return $planned->then( sub ($p) {
            $sent = $p;
            return $client->update_subscription_schedule_async( $schedule, $p->{params} ) if $p->{kind} eq 'update';
            return $client->cancel_subscription_schedule_async( $schedule, $p->{params} ) if $p->{kind} eq 'cancel';
            return undef;
        } )->then( sub ($now) {
            my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
            if ( $sent->{kind} eq 'ended' ) {
                $tell->( 'A change could not re-price instalments', "Stripe's schedule is $sent->{status}, so the rows were left as Stripe holds them" );
            }
            else {
                # A part of nothing is owed by no one.
                $db->query( q{
                    UPDATE payments SET amount_cents = ?, status = CASE WHEN ? = 0 THEN 'cancelled' ELSE status END
                     WHERE id = ? AND status = 'pending' AND metadata->>'stripe_invoice_id' IS NULL
                }, $_->{amount_cents}, $_->{amount_cents}, $_->{id} ) for grep { $_->{amount_cents} != $_->{was} } @rows;
                $class->_follow_stripe_dates( $db, $entitlement, $plan, $schedule, $now ) if $sent->{kind} eq 'update';
                $forgave->();
            }
            $told->();
            $opt{record}->($db) if $opt{record};
            $tx->commit if $tx;
            return $result;
        }, sub ($error) {
            # A refused update is tried again until the day its first part falls due: a request that starts
            # a phase in the past is refused for ever, and the rows are as Stripe holds them. Only Stripe's
            # refusal says so; anything else (a timeout) may have reached Stripe, whose answer the same key
            # gets back, so it is retried.
            die $error unless $sent && $sent->{due_epoch} && $sent->{due_epoch} <= time
                && "$error" =~ /\AStripe invalid_request_error:/;
            my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
            ( my $why = "$error" ) =~ s/\s+\z//;
            $tell->( 'A change could not re-price instalments',
                "Stripe refused the update ($why) and the date of the first part to re-price has passed, so it is not tried again; "
              . 'the rows were left as Stripe holds them' );
            $opt{record}->($db) if $opt{record};
            $tx->commit if $tx;
            return $result;
        } );
    }

    # Records, at once, that Registry asked Stripe to cancel $schedule, for the checkout payment
    # $payment_id: a cancel Stripe then reports is known as Registry's own.
    sub mark_schedule_cancel_requested ( $class, $db, $payment_id, $schedule ) {
        $db->query( q{
            UPDATE payments
               SET metadata = jsonb_set( COALESCE(metadata, '{}'), '{cancelled_schedule_ids}',
                       COALESCE(metadata->'cancelled_schedule_ids', '[]') || to_jsonb(?::text) )
             WHERE id = ?
               AND NOT COALESCE(metadata->'cancelled_schedule_ids', '[]') @> jsonb_build_array(?::text)
        }, $schedule, $payment_id, $schedule );
    }

    # Brings the due dates of $schedule's rows to those Stripe reports in $now, its schedule, and tells
    # the studio's admins where they differed: Stripe charges on its dates, which Registry only estimated.
    # The dates are read from the phases Stripe returns, and the last of them is the last part that
    # bills, so a schedule whose early phases were left out, or that ends sooner, still lines up.
    # shortcut: dates are anchored on the first phase Stripe returns, and nothing re-checks them. When
    # its past phases were left out, a month-end plan anchors on a later month and its dates can come
    # out up to three days early (Jan 31 to Feb 28 is the clamp); that is the safe direction, since a
    # part is then refused for re-pricing sooner and never re-priced after Stripe has invoiced it.
    # Upgrade by reading the original anchor from the first part's stored date if it ever shows.
    sub _follow_stripe_dates ( $class, $db, $entitlement, $plan, $schedule, $now ) {
        my $rows = $db->query( q{
            SELECT id, instalment_seq, due_date::text AS due_date FROM payments
             WHERE stripe_schedule_id = ? AND status = 'pending' AND metadata->>'stripe_invoice_id' IS NULL
             ORDER BY instalment_seq }, $schedule )->hashes->to_array;
        my ($last) = $db->query( q{SELECT max(instalment_seq) FROM payments WHERE stripe_schedule_id = ? AND status <> 'cancelled'}, $schedule )->array->@*;
        my $charged = schedule_charge_dates( $plan->{cadence}, $now, undef );
        unless ( $charged && $last ) {
            warn "Stripe's schedule $schedule has no dates Registry can read: its estimate stands\n";
            return;
        }
        my $date = sub ($row) { my $at = @$charged - 1 - ( $last - $row->{instalment_seq} ); $at >= 0 ? $charged->[$at] : undef };
        my @differ = grep { defined $date->($_) && $date->($_) ne $_->{due_date} } @$rows or return;
        $db->query( 'UPDATE payments SET due_date = ? WHERE id = ?', $date->($_), $_->{id} ) for @differ;
        warn sprintf "Stripe will charge schedule %s's instalments on %s\n", $schedule, join ', ', @$charged;
        require Registry::DAO::Notification;
        Registry::DAO::Notification->alert_admins( $db, 'Instalment dates changed',
            sprintf( 'After a change of place, Stripe will charge the instalments of entitlement %s on %s. '
                   . 'The family\'s dates now follow Stripe\'s.', $entitlement->id, join ', ', @$charged ),
            { entitlement_id => $entitlement->id } );
    }

    # This cart charge's line for $entitlement: its child in the session it
    # holds (a child is in a session at most once per cart).
    method _line_for ( $db, $entitlement ) {
        my %held = map { $_ => 1 } $entitlement->unit_resource_ids($db);
        my $child = $entitlement->holder_family_member_id // return undef;
        my ($line) = grep { ( $_->{family_member_id} // '' ) eq $child && $held{ $_->{resource_id} // '' } }
            @{ ( $metadata // {} )->{lines} // [] };
        return $line;
    }

    # A live schedule at Stripe made for entitlement $eid, or undef. Each
    # carries metadata[entitlement_id] (schedule_instalments_for) -- but it is
    # on the seller's own account, where the seller can write that too, so it
    # is adopted only if it is the schedule we would send: our fee, and in each
    # phase our amount, starting on our first part's day when Stripe reports a start.
    # $phases are those of instalment_phases, $first_due the first part's due date.
    # Later dates are Stripe's to set and may differ from ours (month-end anchors, how
    # a phase's end is reckoned); refusing the schedule for that would make a second one
    # and bill the family twice. After adoption, dates off the cadence read as undef in
    # schedule_charge_dates and the estimate stands, said in a warning (schedule_instalments_for);
    # _follow_stripe_dates takes Stripe's dates only on the resettle path.
    # All of the customer's schedules are read (paged), prices expanded to amounts.
    method _schedule_at_stripe ($client, $customer, $pct, $eid, $phases, $first_due) {
        my $ours = sprintf '%.2f', $pct;
        my $all  = $client->list_all_subscription_schedules(
            { customer => $customer, 'expand[]' => 'data.phases.items.price' } );
        for my $s (@$all) {
            next unless ( $s->{metadata}{entitlement_id} // '' ) eq $eid
                && ( $s->{status} // '' ) !~ /\A(?:canceled|released)\z/;
            my @theirs = @{ $s->{phases} // [] };
            my @amounts = map { ref $_->{items}[0]{price} eq 'HASH' ? $_->{items}[0]{price}{unit_amount} : undef } @theirs;
            # The start we sent (noon UTC), compared by its UTC day.
            my $start = $theirs[0]{start_date} // '';
            my $starts = $start !~ /\A[0-9]+\z/a || do { my @t = gmtime $start; sprintf( '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3] ) eq $first_due };
            return $s
                if sprintf( '%.2f', $s->{default_settings}{application_fee_percent} // 0 ) eq $ours
                && @theirs == @$phases
                && !( grep { ( $amounts[$_] // -1 ) != $phases->[$_]{unit_amount} } 0 .. $#$phases )
                && $starts;
            warn "not adopting Stripe schedule "
                . ( ( $s->{id} // "" ) =~ s/([^\x20-\x7e])/sprintf '\\x{%x}', ord $1/ger )
                . " for entitlement $eid: its fee, phases or start are not ours\n";
        }
        return undef;
    }

    # The instalments of this set that are still owed, earliest first. Morgan's
    # outstanding balance, and the row an arriving invoice belongs to.
    sub owed_instalments ( $class, $db, $schedule_id ) {
        my $raw = ($db isa Registry::DAO) ? $db->db : $db;
        return $raw->query( q{
            SELECT * FROM payments
             WHERE stripe_schedule_id = ?
               AND status IN ('pending', 'failed')
             ORDER BY instalment_seq
        }, $schedule_id )->expand->hashes
          ->map( sub { $class->new( %$_ ) } )->to_array;
    }

    # What families still owe on instalment plans, for Morgan's dashboard.
    #
    # A query over her own schema rather than a call to Stripe per family, which
    # is why every instalment is a row from the moment of enrolment rather than
    # something derived when asked.
    #
    # Failures first, then by due date: a card that was declined needs her
    # attention now, where an instalment due in August does not.
    sub outstanding_instalments ( $class, $db, %opt ) {
        my $raw = ($db isa Registry::DAO) ? $db->db : $db;
        my $limit = $opt{limit} // 50;

        return $raw->query( q{
            SELECT p.id, p.amount_cents, p.currency, p.status, p.due_date,
                   p.instalment_seq, p.instalment_count, p.error_message,
                   p.user_id, up.name AS payer_name, up.email AS payer_email
              FROM payments p
              LEFT JOIN user_profiles up ON up.user_id = p.user_id
             WHERE p.instalment_seq IS NOT NULL
               AND p.status IN ('pending', 'failed')
             ORDER BY (p.status = 'failed') DESC, p.due_date, p.instalment_seq
             LIMIT ?
        }, $limit )->hashes->to_array;
    }

    # --- Settling Stripe's reports (Controller::Webhooks) ------------------
    # Each status write carries its legality in the WHERE, as the writers
    # below do: a completed or refunded row is history to every invoice.

    # The instalment set billed by $schedule, locked in seq order until the
    # caller's transaction ends: one invoice at a time per schedule.
    sub lock_instalment_set ( $class, $db, $schedule ) {
        # The bookings first, as a change locks its booking before it moves a row, so a failure
        # Stripe reports waits for the change and one that commits first is seen by it.
        # shortcut: the bookings are those the rows name when the statement starts; a transfer that commits
        # during the wait leaves its new booking unlocked, which at worst deadlocks and Stripe redelivers.
        # Upgrade by reading them again after the locks are taken.
        $db->query( q{
            SELECT 1 FROM entitlements
             WHERE id IN (SELECT entitlement_id FROM payments WHERE stripe_schedule_id = ?)
             ORDER BY id FOR UPDATE
        }, $schedule );
        $db->query( q{
            SELECT 1 FROM payments WHERE stripe_schedule_id = ?
             ORDER BY instalment_seq FOR UPDATE
        }, $schedule );
    }

    # { id, status } of the instalment of $schedule that invoice $invoice_id
    # already bound, locked; else undef.
    sub instalment_for_invoice ( $class, $db, $schedule, $invoice_id ) {
        return $db->query( q{
            SELECT id, status, completed_at FROM payments
             WHERE stripe_schedule_id = ?
               AND metadata->>'stripe_invoice_id' = ?
             FOR UPDATE
        }, $schedule, $invoice_id )->hash;
    }

    # { id, status } of the earliest pending instalment of $schedule no
    # invoice has bound, locked; else undef.
    sub next_unbound_instalment ( $class, $db, $schedule ) {
        return $db->query( q{
            SELECT id, status, completed_at FROM payments
             WHERE stripe_schedule_id = ?
               AND status = 'pending'
               AND metadata->>'stripe_invoice_id' IS NULL
             ORDER BY instalment_seq
             LIMIT 1
             FOR UPDATE
        }, $schedule )->hash;
    }

    # Instalment $id failed for $why, where that move is legal: its invoice
    # was closed, so Stripe will not charge it.
    sub close_instalment ( $class, $db, $id, $why ) {
        $db->query( q{UPDATE payments SET status = 'failed', error_message = ? WHERE id = ? AND status = ANY(?)},
            $why, $id, $class->_legal_predecessors('failed') );
    }

    # Instalment $id completed by $intent on invoice $invoice_id, where that
    # move is legal. The number of rows changed, 0 or 1.
    sub complete_instalment ( $class, $db, $id, $intent, $invoice_id ) {
        return $db->query( q{
            UPDATE payments
               SET status = 'completed', completed_at = now(),
                   stripe_payment_intent_id = ?, error_message = NULL,
                   metadata = COALESCE(metadata, '{}')
                       || jsonb_build_object('stripe_invoice_id', ?::text)
             WHERE id = ? AND status = ANY(?)
        }, $intent, $invoice_id, $id, $class->_legal_predecessors('completed') )->rows;
    }

    # Locks the booking instalment $id is owed on, which a change holds while it checks that nothing is owed.
    sub _lock_booking_of ( $class, $db, $id ) {
        $db->query( q{SELECT 1 FROM entitlements WHERE id = (SELECT entitlement_id FROM payments WHERE id = ?) FOR UPDATE}, $id );
    }

    # Binds instalment $id to invoice $invoice_id, its status untouched.
    sub bind_instalment_invoice ( $class, $db, $id, $invoice_id ) {
        $class->_lock_booking_of( $db, $id );
        $db->query( q{
            UPDATE payments
               SET metadata = COALESCE(metadata, '{}')
                   || jsonb_build_object('stripe_invoice_id', ?::text)
             WHERE id = ?
        }, $invoice_id, $id );
    }

    # Instalment $id failed for $why on invoice $invoice_id, charged as
    # $intent when given, where that move is legal.
    sub fail_instalment ( $class, $db, $id, $why, $intent, $invoice_id ) {
        $class->_lock_booking_of( $db, $id );
        $db->query( q{
            UPDATE payments
               SET status = 'failed', error_message = ?,
                   stripe_payment_intent_id = COALESCE(?, stripe_payment_intent_id),
                   metadata = COALESCE(metadata, '{}')
                       || jsonb_build_object('stripe_invoice_id', ?::text)
             WHERE id = ? AND status = ANY(?)
        }, $why, $intent, $invoice_id, $id, $class->_legal_predecessors('failed') );
    }

    # Is $entitlement_id (compared as text: it need not be a uuid) an
    # instalments entitlement whose cart charge is paid, still awaiting its
    # schedule?
    sub instalment_awaiting_schedule ( $class, $db, $entitlement_id ) {
        return $db->query( q{
            SELECT 1 FROM entitlements e JOIN payments p ON p.id = e.payment_id
             WHERE e.id::text = ? AND e.plan_kind = 'instalments' AND p.status = 'completed'
               AND NOT EXISTS ( SELECT 1 FROM payments o
                                 WHERE o.entitlement_id = e.id AND o.stripe_schedule_id IS NOT NULL )
        }, $entitlement_id )->rows;
    }

    # The entitlement the instalment schedule $schedule bills, or undef: the head
    # of the chain its rows belong to. A transfer leaves a schedule's paid rows on
    # the entitlement it ended and moves the rest to its successor, so the rows
    # alone do not name one; the one nothing was transferred from is the place now.
    sub entitlement_for_schedule ( $class, $db, $schedule ) {
        return ( $db->query( q{
            WITH RECURSIVE down AS (
                SELECT id FROM entitlements
                 WHERE id IN (SELECT entitlement_id FROM payments WHERE stripe_schedule_id = ?)
                UNION
                SELECT e.id FROM entitlements e JOIN down d ON e.transferred_from_entitlement_id = d.id
            )
            SELECT d.id FROM down d
             WHERE NOT EXISTS (SELECT 1 FROM entitlements s WHERE s.transferred_from_entitlement_id = d.id)
             ORDER BY d.id LIMIT 1
        }, $schedule )->array // [] )->[0];
    }

    # The member of $entitlement's chain that the schedule's checkout payment made, as the
    # entitlement that payment records the schedule against; undef when none did.
    sub schedule_owner ( $class, $db, $entitlement ) {
        return ( grep { $_->payment_id } $entitlement->chain($db)->@* )[0];
    }

    # The rows of $schedule no invoice has taken and nothing has settled, as
    # ( how many, their cents ): what a cancelled schedule no longer bills.
    sub unbilled_instalments ( $class, $db, $schedule ) {
        return @{ $db->query( q{
            SELECT count(*), coalesce(sum(amount_cents), 0) FROM payments
             WHERE stripe_schedule_id = ? AND status = 'pending' AND metadata->>'stripe_invoice_id' IS NULL
        }, $schedule )->array };
    }

    # Gives payment $payment_id to entitlement $entitlement_id: what it paid
    # for the change that made or moved it.
    sub attach_to_entitlement ( $class, $db, $payment_id, $entitlement_id ) {
        $db->query( q{UPDATE payments SET entitlement_id = ? WHERE id = ?}, $entitlement_id, $payment_id );
    }

    # The schedules whose instalment set still has a row owed.
    # The payments of entitlement $entitlement_id that took money besides the
    # one that created it (instalment and change payments), oldest first. A
    # change payment's amount is what it paid for the place: its fee (metadata
    # change_fee_cents) is the studio's charge for changing and is never refunded.
    sub paid_rows ( $class, $db, $entitlement_id ) {
        return $db->query( q{
            SELECT id, amount_cents - coalesce((metadata->>'change_fee_cents')::int, 0) AS amount_cents FROM payments
             WHERE entitlement_id = ? AND status = ANY(?)
             ORDER BY coalesce(completed_at, created_at), instalment_seq NULLS LAST, id
        }, $entitlement_id, $class->_settled_statuses )->hashes->to_array;
    }

    # Cents of payment $payment_id refunded against entitlement $entitlement_id.
    # A refund recorded before refunds named their payment was of the
    # entitlement's own checkout payment.
    sub refunded_on_payment ( $class, $db, $entitlement_id, $payment_id ) {
        return $db->query( q{
            SELECT coalesce(sum(r.amount_cents), 0)
              FROM entitlement_refunds r JOIN entitlements e ON e.id = r.entitlement_id
             WHERE r.entitlement_id = ? AND coalesce(r.payment_id, e.payment_id) = ?
        }, $entitlement_id, $payment_id )->array->[0];
    }

    # Notes that refund $refund_id, asked under idempotency $key, failed or was canceled, once per
    # refund: the key names the entitlement it was asked for, whose next ask is then under a new key.
    sub note_refund_failure ( $class, $db, $payment_id, $refund_id, $key ) {
        my ($eid) = ( $key // '' ) =~ /\Arefund:entitlement:([0-9a-f-]{36}):/ or return;
        $db->query( q{
            UPDATE payments SET metadata = COALESCE(metadata, '{}'::jsonb) || jsonb_build_object('refund_failures',
                COALESCE(metadata->'refund_failures', '{}'::jsonb) || jsonb_build_object(?::text, ?::text))
             WHERE id = ?
        }, $refund_id, $eid, $payment_id );
    }

    # Stripe reports failed or canceled a refund of the payment bought through intent $refund->{payment_intent}
    # that Registry sent and counted as made: noted as note_refund_failure notes one, under the key it was sent under.
    sub note_failed_recorded_refund ( $class, $db, $refund ) {
        my $row = $db->query( q{
            SELECT id, metadata->'recorded_refunds'->>?::text AS key FROM payments
             WHERE stripe_payment_intent_id = ? AND metadata->'recorded_refunds'->>?::text IS NOT NULL LIMIT 1
        }, $refund->{id}, $refund->{payment_intent}, $refund->{id} )->hash or return;
        $class->note_refund_failure( $db, $row->{id}, $refund->{id}, $row->{key} );
    }

    # Remembers that Stripe refund $refund->{id} of the payment bought through $refund->{payment_intent}
    # failed or was canceled, whoever sent it, so a late "succeeded" report of it is never applied.
    sub record_failed_refund ( $class, $db, $refund ) {
        $db->query( q{UPDATE payments SET metadata = COALESCE(metadata, '{}'::jsonb) || jsonb_build_object('failed_refunds',
                COALESCE(metadata->'failed_refunds', '{}'::jsonb) || jsonb_build_object(?::text, ?::text))
             WHERE stripe_payment_intent_id = ?}, $refund->{id}, $refund->{status} // 'unknown', $refund->{payment_intent} );
    }

    # How many refunds of entitlement $eid on payment $payment_id failed or were canceled.
    sub refund_failures ( $class, $db, $payment_id, $eid ) {
        return $db->query( q{
            SELECT count(*) FROM payments, jsonb_each_text(COALESCE(metadata->'refund_failures', '{}'::jsonb)) f
             WHERE payments.id = ? AND f.value = ?
        }, $payment_id, $eid )->array->[0];
    }

    # Claims, once, that the admins have been told Stripe and Registry disagree
    # on payment $payment_id (or, with $flag, that told-flag of it). True for the first claim only.
    sub claim_disagreement ( $class, $db, $payment_id, $flag = 'stripe_disagreement_told' ) {
        return $db->query( q{
            UPDATE payments SET metadata = COALESCE(metadata, '{}') || jsonb_build_object(?::text, true)
             WHERE id = ? AND metadata->>?::text IS NULL
        }, $flag, $payment_id, $flag )->rows;
    }

    # Absorbs up to $excess cents of Stripe take-back $stripe_id into payment
    # $payment_id's non-refundable change fee (of $fee cents), counting each
    # Stripe id once, so a re-reported event adds nothing. The payment row must be
    # locked. Returns ( cents absorbed, whether this is the first fee taken back ).
    sub absorb_change_fee ( $class, $db, $payment_id, $stripe_id, $fee, $excess ) {
        my $taken = $db->query( q{SELECT coalesce(metadata->'change_fee_taken', '{}') FROM payments WHERE id = ?},
            $payment_id )->expand->array->[0];
        my $others = 0;
        $others += $taken->{$_} for grep { $_ ne $stripe_id } keys %$taken;
        my $room = $fee - $others;
        my $part = $excess < $room ? $excess : $room;
        return ( 0, 0 ) if $part <= 0;
        $db->query( q{UPDATE payments SET metadata = COALESCE(metadata, '{}')
                          || jsonb_build_object('change_fee_taken', coalesce(metadata->'change_fee_taken', '{}') || jsonb_build_object(?::text, ?::int))
                       WHERE id = ?}, $stripe_id, $part, $payment_id );
        return ( $part, !%$taken ? 1 : 0 );
    }

    # The idempotency key refund $refund_id of payment $payment_id was sent under, or undef.
    sub refund_key_of ( $class, $db, $payment_id, $refund_id ) {
        return $db->query( q{SELECT metadata->'recorded_refunds'->>?::text FROM payments WHERE id = ?},
            $refund_id, $payment_id )->array->[0];
    }

    # Has a refund under idempotency $key been sent for this payment, done or pending?
    method refund_sent ( $db, $key ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT EXISTS (SELECT 1 FROM payments, jsonb_each_text(COALESCE(metadata->'recorded_refunds', '{}')) r
                            WHERE payments.id = ? AND r.value = ?)
                OR EXISTS (SELECT 1 FROM payments, jsonb_each(COALESCE(metadata->'pending_refunds', '{}')) p
                            WHERE payments.id = ? AND p.value->>'key' = ?)
        }, $id, $key, $id, $key )->array->[0];
    }

    sub schedules_with_owed_instalments ( $class, $db ) {
        return $db->query( q{
            SELECT DISTINCT stripe_schedule_id FROM payments
             WHERE stripe_schedule_id IS NOT NULL AND status IN ('pending', 'failed')
        } )->arrays->flatten;
    }

    # The instalment schedules of this tenant for the reconcile job to look at: every one with an
    # instalment still owed, and a settled one until $days (60) after its rows were last touched.
    # Stripe retries an unpaid invoice for at most 60 days, so a settled set untouched for longer
    # can receive nothing new; younger ones may still show a surplus paid invoice.
    sub schedules_with_instalments ( $class, $db, $days = 60 ) {
        return $db->query( q{
            SELECT stripe_schedule_id FROM payments WHERE stripe_schedule_id IS NOT NULL
             GROUP BY stripe_schedule_id
            HAVING bool_or(status IN ('pending', 'failed'))
                OR COALESCE(max(updated_at), now()) >= now() - make_interval(days => ?::int)
        }, $days )->arrays->flatten;
    }

    # Mark one instalment of this set paid, or failed.
    #
    # Keyed on the invoice id, which is stored on the row it first marked:
    # Stripe retries an invoice on the same invoice and payment intent, so a
    # retry or a redelivery finds that row again. An invoice not seen before
    # takes the earliest row no invoice has marked -- by position, not amount,
    # since only the last instalment's amount differs. A failed row is never
    # taken by a later invoice: it is its own month, still owed.
    # $log is the caller's Mojo::Log.
    sub settle_instalment_invoice ($class, $db, $event, $schedule, $log) {
        my $invoice  = $event->{data}{object} // {};
        my $paid     = $event->{type} eq 'invoice.paid';

        my $intent     = $invoice->{payment_intent};
        my $invoice_id = $invoice->{id};
        unless ( defined $invoice_id && !ref $invoice_id ) {
            $log->warn("instalment invoice for schedule $schedule has no id");
            return;
        }

        # One invoice at a time per schedule. Two deliveries of one invoice
        # (failed and paid) would otherwise both miss its tag and both take the
        # earliest owed row; waiting here, the second sees the first's tag.
        $class->lock_instalment_set( $db, $schedule );

        my $row = $class->instalment_for_invoice( $db, $schedule, $invoice_id );

        # The status writes below (Payment->close_instalment, complete_instalment
        # and fail_instalment) each carry their legality in the WHERE, from
        # Payment->_legal_predecessors: a completed or refunded row is history
        # to every invoice.

        # Stripe will not charge a voided or uncollectible invoice, so its
        # month stays owed: flagged, where a quiet pending row would hide it.
        # Only the row this invoice already bound; a paid one is history.
        # shortcut: an invoice voided before any event bound it flags nothing
        # (its row stays pending, still on the dashboard); bind on
        # invoice.finalized if that gap shows up in the reconciliation.
        if ( my ($closed) = $event->{type} =~ /^invoice\.(voided|marked_uncollectible)$/ ) {
            return unless $row;
            $class->close_instalment( $db, $row->{id},
                $closed eq 'voided' ? 'The invoice was voided.' : 'The invoice was marked uncollectible.' );
            return;
        }

        $row //= $class->next_unbound_instalment( $db, $schedule ) or do {
            $log->info(
                "instalment invoice for schedule $schedule matched no owed row");
            # Stripe took the money: a row nothing can record it on is news.
            if ($paid) { require Registry::DAO::Entitlement; Registry::DAO::Entitlement->paid_unmatched( $db, $schedule, $invoice ) }
            return;
        };

        if ($paid) {
            # Zero rows: a redelivery (a completed row), or a row the money is
            # already on its way back from (refunded, refund_pending: it was completed
            # first, so completed_at is set). A row never recorded as paid that Stripe
            # says is paid has its money unrecorded, and the log says so.
            unless ( $class->complete_instalment( $db, $row->{id}, $intent, $invoice_id ) ) {
                $log->warn( "instalment invoice $invoice_id was paid but payment $row->{id} is $row->{status}, "
                      . 'so it was not completed' ) unless $row->{status} eq 'completed' || $row->{completed_at};
                return;
            }

            # The fee Stripe took on this instalment, which the invoice reports
            # as an intent does; recorded once, by the delivery that completed it.
            $class->find( $db, { id => $row->{id} } )
                ->record_platform_fee( $db, $invoice );

            # No longer owed; or paid for a place that ended meanwhile, which the admins are told of.
            require Registry::DAO::Entitlement;
            Registry::DAO::Entitlement->paid_owed( $db, $row->{id}, $invoice );

            # The family dropped and is being refunded, but Stripe charged this
            # before the schedule was cancelled: it is refunded too, and the admins told.
            require Registry::DAO::WorkflowSteps::ApplyRefundPolicy;
            require Registry::DAO::Notification;
            if ( Registry::DAO::WorkflowSteps::ApplyRefundPolicy->paid_after_drop( $db, $row->{id} ) ) {
                Registry::DAO::Notification->alert_admins( $db, 'An instalment was paid after a drop',
                    "Stripe collected invoice $invoice_id after the booking was dropped and its refund requested. "
                    . 'Registry is refunding it too.', { payment_id => $row->{id} } );
                return ( undef, $row->{id} );
            }
            return;
        }

        # A failure reported after its retry paid: history, not news. A repeat
        # failure is Stripe's next attempt, so its reason replaces the last.
        return if $row->{status} eq 'completed';

        # With no payment intent no charge was attempted, so nothing failed and
        # the row stays owed -- but it is this invoice's month, so bind it.
        unless ($intent) {
            $class->bind_instalment_invoice( $db, $row->{id}, $invoice_id );
            return;
        }

        # Failed. The enrolment is NOT touched: a child who has been attending
        # for six weeks does not lose their place over an expired card. The debt
        # stands on the row and surfaces on Morgan's dashboard, and she decides --
        # she knows her families. That is the keep_and_flag policy, and it is the
        # default rather than the only option (#425).
        my $why = $invoice->{last_finalization_error}{message}
            // 'The card was declined.';
        $class->fail_instalment( $db, $row->{id}, $why, $intent, $invoice_id );

        # Stripe's last retry (no next attempt): the version's missed_payment
        # policy applies. The entitlement of an ended one, for its cancel job.
        require Registry::DAO::Entitlement;
        my $applied = Registry::DAO::Entitlement->apply_missed_payment( $db, $row->{id}, $invoice, $event->{created} ) // '';
        return $applied eq 'ended' ? $class->find( $db, { id => $row->{id} } )->entitlement_id : undef;
    }

    # How many instalments of $schedule invoice $invoice_id has bound.
    sub instalment_invoice_bound ( $class, $db, $schedule, $invoice_id ) {
        return $db->query( q{
            SELECT 1 FROM payments
             WHERE stripe_schedule_id = ? AND metadata->>'stripe_invoice_id' = ?
        }, $schedule, $invoice_id )->rows;
    }

    # How many payments were made by one of the intents in @$intents.
    sub count_with_intents ( $class, $db, $intents ) {
        return $db->select( 'payments', 'id', { stripe_payment_intent_id => { -in => $intents } } )->rows;
    }

    # How many payments in schema $slug hold refund $refund_id as pending.
    sub count_holding_pending_refund_in ( $class, $db, $slug, $refund_id ) {
        return $db->query(
            sprintf( q{SELECT 1 FROM %s.payments WHERE (metadata->'pending_refunds') \? ?::text},
                $db->dbh->quote_identifier($slug) ), $refund_id )->rows;
    }

    # { id } of the payment holding refund $refund_id as pending, or undef.
    sub holding_pending_refund ( $class, $db, $refund_id ) {
        return $db->query(
            q{SELECT id FROM payments WHERE (metadata->'pending_refunds') \? ?::text},
            $refund_id )->hash;
    }

    # The refunds held as pending for longer than $hours, as { payment_id,
    # refund_id, account }; account is the seller account the payment was
    # charged on. A hold from before held_at was recorded counts as old.
    sub held_refunds_older_than ( $class, $db, $hours ) {
        return $db->query( q{
            SELECT p.id AS payment_id, h.key AS refund_id, p.metadata->>'stripe_account_id' AS account
              FROM payments p, jsonb_each(p.metadata->'pending_refunds') h
             WHERE COALESCE((h.value->>'held_at')::bigint, 0) < extract(epoch FROM now()) - ?::int * 3600
             ORDER BY p.created_at, h.key
        }, $hours )->hashes->to_array;
    }

    # Settles Stripe's refund object $refund if a payment here holds it as pending,
    # in the caller's transaction. The status it settled to, or nothing when it
    # is not held or still pending. One that failed or was canceled alerts staff.
    sub settle_held_refund ( $class, $db, $refund ) {
        my $row     = $class->holding_pending_refund( $db, $refund->{id} ) or return;
        my $payment = $class->find( $db, { id => $row->{id} } );
        my $outcome = $payment->settle_pending_refund( $db, $refund ) // return;
        $class->alert_refund_failed( $db, $row->{id}, $refund ) unless $outcome eq 'succeeded';
        $class->_apply_settled_refund( $db, $payment, $refund ) if $outcome eq 'succeeded';
        return $outcome;
    }

    # What a refund the webhook path applies does (ApplyStripeRefund): the
    # entitlements the payment bought take the refund back, once per refund id,
    # and a refunded one stops billing its instalments.
    sub _apply_settled_refund ( $class, $db, $payment, $refund ) {
        require Registry::DAO::Entitlement;
        require Registry::DAO::WorkflowSteps::ApplyRefundPolicy;
        my ($amount) = grep { /\A[1-9][0-9]{0,11}\z/ } $refund->{amount} // '';
        return unless $amount;
        my $ended = Registry::DAO::Entitlement->take_back( $db, {
            id => $refund->{id}, amount => $amount,
            payment_intent => $refund->{payment_intent} // $payment->stripe_payment_intent_id,
            ended_as => 'refunded', noun => 'refund', asked => ( $refund->{metadata} // {} )->{entitlement_id} } );
        Registry::DAO::WorkflowSteps::ApplyRefundPolicy->stop_instalments( $db, $_ ) for @$ended;
    }

    sub alert_refund_failed ( $class, $db, $payment_id, $refund ) {
        require Registry::DAO::Notification;
        Registry::DAO::Notification->alert_admins( $db,
            'A refund did not go through',
            "Stripe refund $refund->{id} for payment $payment_id was "
          . "$refund->{status}, so no money went back. The refund is still "
          . 'owed; issue it again or settle it with the family.',
            { payment_id => $payment_id, refund_id => $refund->{id} } );
    }

    # Records that $amount of the platform fee on intent $intent has gone
    # back; the highest amount reported wins. The number of rows changed.
    # stripe_payment_intent_id is not unique, so a match of several rows dies
    # for the caller's transaction to roll back: a fee is never written to all.
    sub record_platform_fee_refunded ( $class, $db, $intent, $amount ) {
        my $rows = $db->query(
            q{UPDATE payments
                 SET platform_fee_refunded_cents =
                     GREATEST(COALESCE(platform_fee_refunded_cents, 0), ?)
               WHERE stripe_payment_intent_id = ?},
            $amount, $intent )->rows;
        die "payment intent $intent matches $rows payments; fee refund not recorded\n" if $rows > 1;
        return $rows;
    }

    # Flatten canonical + caller metadata into Stripe bracket-notation pairs.
    # Stripe metadata values must be plain strings, so refs are dropped; the DB
    # metadata column keeps the full structure. Sorted for deterministic param
    # order (no API significance; keeps tests and request logs stable).
    sub _stripe_metadata_params ($user_id, $payment_id, $metadata) {
        my %m = (
            user_id    => $user_id,
            payment_id => $payment_id,
            ( ref $metadata eq 'HASH'
                ? ( map { $_ => $metadata->{$_} }
                    grep { defined $metadata->{$_} && !ref $metadata->{$_} }
                    keys %$metadata )
                : () ),
        );
        return map { ( "metadata[$_]" => $m{$_} ) } sort keys %m;
    }

    # The platform's share of a direct charge. The charge is made on the
    # seller's own account (stripe_client is bound to it), so the tenant is the
    # merchant of record without transfer_data or on_behalf_of; all that is
    # left to send is the application fee. Read from the payment's own
    # metadata -- the account snapshotted by create -- so every intent for this
    # payment, retries included, routes the same way. tenants has no jsonb
    # columns; plain ->hash is sufficient.
    sub _connect_params ($db, $metadata, $amount_cents) {
        $db = $db->db if $db isa Registry::DAO;
        my $meta = ref $metadata eq 'HASH' ? $metadata : {};
        return () unless $meta->{stripe_account_id};

        # The fraction create snapshotted; the tenant's live terms only for a
        # row made before the snapshot existed. $db is already a Mojo::Pg handle here
        # (coerced at the top of this sub).
        my $fraction = $meta->{revenue_share_fraction}
            // Registry::PriceOps::RevenueShare::revenue_share_fraction_for_tenant(
                $db, $meta->{tenant_slug} );
        my $fee = application_fee_cents($amount_cents, $fraction);

        # Stripe's rule: a zero application fee is omitted, never sent as 0.
        return $fee ? ( application_fee_amount => $fee ) : ();
    }

    sub create ($class, $db, $data) {
        my $raw_db = ($db isa Registry::DAO) ? $db->db : $db;

        # Ensure metadata is always a hashref with a stable idempotency token.
        # Token is set BEFORE the -json wrapping so it survives the ADJUST
        # decode round-trip on reload (Payment->find). UUID comes from the DB's
        # gen_random_uuid() to stay consistent with the schema idiom.
        $data->{metadata} = {} unless ref $data->{metadata} eq 'HASH';
        $data->{metadata}{idempotency_token} //= $raw_db->query(
            'SELECT gen_random_uuid()::text AS uuid'
        )->hash->{uuid};

        # The seller's Stripe account, resolved once from the seller row and
        # kept with the payment: every intent, retry, retrieve and cancel for
        # this payment goes to the account it was first charged on, even if the
        # tenant's account changes later. Server-owned, so a caller's value is
        # never trusted. The platform tenant sells like any other seller.
        #
        # The revenue share is fixed here too, at quote time (ruling 7c): every
        # intent for this payment shares one Idempotency-Key, and Stripe refuses
        # a retry under it that carries a different application_fee_amount.
        # So are the platform offer version and payment plan that rate came
        # from, recorded with the fee. A tenant with no platform entitlement in
        # effect dies here, before any row is written or Stripe is called.
        delete $data->{metadata}->@{qw( stripe_account_id revenue_share_fraction
                                        platform_offer_version_id platform_payment_plan_id )};
        if ( my $slug = $data->{metadata}{tenant_slug} ) {
            my $row = $raw_db->query(
                'SELECT stripe_connect_account_id FROM registry.tenants WHERE slug = ?',
                $slug )->hash;
            if ( $row && $row->{stripe_connect_account_id} ) {
                $data->{metadata}{stripe_account_id} = $row->{stripe_connect_account_id};
                my $terms = Registry::PriceOps::PlatformTerms::platform_terms_for_tenant(
                    $raw_db, $slug );
                $data->{metadata}->@{qw( revenue_share_fraction platform_offer_version_id
                                         platform_payment_plan_id )} = $terms->@{qw( fraction id plan_id )};
            }
        }
        $data->{metadata} = { -json => $data->{metadata} };

        return $class->SUPER::create($db, $data);
    }
    
    # The env-reading and the live-key guard live on the service now, so the
    # Connect-onboarding controller enforces the same rule rather than growing a
    # second copy of it. This keeps the per-payment cache. The client is bound
    # to the seller account create snapshotted, so every call it makes for this
    # payment carries that Stripe-Account.
    method stripe_client {
        return $_stripe_client if $_stripe_client;

        # No fallback to an unbound client: that would charge the platform's
        # own account for a sale that belongs to the seller.
        my $acct = ref $metadata eq 'HASH' ? $metadata->{stripe_account_id} : undef;
        die "payment $id has no seller Stripe account to charge on\n" unless $acct;

        # Handle SSL requirement gracefully in test environments
        eval { $_stripe_client = Registry::Service::Stripe->from_env->for_account($acct) };

        if ($@) {
            # If SSL or other requirements fail, re-throw with a clear message
            die "Stripe client initialization failed: $@";
        }

        return $_stripe_client;
    }
    
    # The Stripe idempotency key for creating this payment's intent. Fails
    # loudly if the token is missing: a payment without one would send the
    # same bare "pi-create:" key as every other tokenless payment, and Stripe
    # would silently replay another payment's intent. Payment->create always
    # seeds the token, so this only fires for rows built outside it.
    method _charge_idempotency_key {
        die "Payment $id has no idempotency_token in metadata - "
          . "was it created outside Payment->create?"
            unless ref $metadata eq 'HASH' && defined $metadata->{idempotency_token};
        return 'pi-create:' . $metadata->{idempotency_token};
    }

    # Request body for a PaymentIntent create call.
    #
    # Stripe's API is form-encoded; nested hashes must be flattened to bracket
    # notation (metadata[key]=value). Mojo's form generator would otherwise turn
    # a nested hashref into a bogus multipart upload and the metadata would
    # never reach Stripe. Metadata values must be strings, so refs (e.g.
    # enrollment_items) are snapshotted only in the DB metadata column, not sent
    # to Stripe.
    #
    # Shared by the sync and async wrappers so the Connect routing, application
    # fee, and idempotency key are derived in exactly one place.
    # Pure: builds the params and makes no call. The customer is passed IN
    # rather than fetched here, which is the whole point -- this runs
    # synchronously inside create_payment_intent_async, before any promise
    # exists, so a network call from here happens in the live IOLoop where a
    # blocking ->wait can never settle (#284).
    method _intent_params ($db, $args, $customer_id = undef) {
        die "an instalment intent needs a Stripe customer; resolve one before "
          . "building the params\n"
          if $self->saves_card && !$customer_id;

        return {
            amount            => $amount_cents,
            currency          => $currency,
            description       => $args->{description} // 'Registry program registration',
            receipt_email     => $args->{receipt_email},
            _idempotency_key  => $self->_charge_idempotency_key,

            # Instalment one is the only charge a parent is present for. The
            # card has to be kept, or instalments two and three have nothing to
            # bill -- and asked for HERE, on-session, because that is where the
            # cardholder can satisfy a challenge. A schedule created later
            # against a card that was never saved off-session fails on its first
            # invoice, weeks after anyone is watching.
            ( $self->saves_card
                ? ( setup_future_usage => 'off_session',
                    customer           => $customer_id )
                : () ),

            _stripe_metadata_params($user_id, $self->id, $metadata),
            _connect_params($db, $metadata, $amount_cents),
        };
    }

    # A Stripe customer for this payer, created on first need and remembered on
    # the payment's metadata. An instalment plan needs one: a saved card belongs
    # to a customer, and a bare PaymentIntent has nowhere to keep it.
    method _stripe_customer_for ($db) {
        my $raw = ($db isa Registry::DAO) ? $db->db : $db;

        return $metadata->{stripe_customer_id} if $metadata->{stripe_customer_id};

        my $customer = $self->stripe_client->create_customer(
            $self->_customer_params($raw) );

        return $self->_remember_customer( $raw, $customer->{id} );
    }

    # The async sibling, for the request path. Same early return, same recording
    # step; only the Stripe call differs, and it has to be the one that defers.
    method _stripe_customer_async ($db) {
        my $raw = ($db isa Registry::DAO) ? $db->db : $db;

        return Mojo::Promise->resolve( $metadata->{stripe_customer_id} )
          if $metadata->{stripe_customer_id};

        return $self->stripe_client
          ->create_customer_async( $self->_customer_params($raw) )
          ->then( sub ($customer) {
              $self->_remember_customer( $raw, $customer->{id} );
          } );
    }

    # The email and name are snapshotted on first use: a retry under the same
    # key must send the same body, or Stripe answers idempotency_error when the
    # parent edited their profile in between.
    method _customer_params ($raw) {
        my $details = $metadata->{stripe_customer_details};
        unless ( ref $details eq 'HASH' ) {
            require Registry::DAO::User;
            my $user = Registry::DAO::User->find( $raw, { id => $user_id } );
            $details = {
                ( $user && $user->email ? ( email => $user->email ) : () ),
                ( $user && $user->name  ? ( name  => $user->name )  : () ),
            };
            $raw->query( q{
                UPDATE payments
                   SET metadata = COALESCE(metadata, '{}'::jsonb)
                                  || jsonb_build_object('stripe_customer_details', ?::jsonb)
                 WHERE id = ?
            }, { json => $details }, $id );
            $metadata->{stripe_customer_details} = $details;
        }

        return {
            %$details,
            'metadata[registry_user_id]' => $user_id // '',
            # One customer per payment: a create whose response was lost is
            # retried under this key and Stripe returns the customer it made.
            _idempotency_key => "customer-create:$id",
        };
    }

    # Recorded before the intent is created, so a retry reuses this customer
    # rather than leaving a trail of them with one saved card each.
    # The snapshot of the payer's email and name (_customer_params) was kept only
    # so a retried create sends the same body; with the customer made it is no
    # longer read, so it is not kept.
    method _remember_customer ($raw, $customer_id) {
        $raw->query( q{
            UPDATE payments
               SET metadata = ( COALESCE(metadata, '{}'::jsonb) - 'stripe_customer_details' )
                              || jsonb_build_object('stripe_customer_id', ?::text)
             WHERE id = ?
        }, $customer_id, $id );
        $metadata->{stripe_customer_id} = $customer_id;
        delete $metadata->{stripe_customer_details};

        return $customer_id;
    }


    method _record_intent ($db, $intent) {
        # The refusal and the write are one statement now: no lock, no refresh,
        # and no window between deciding and doing.
        $self->_record_intent_id( $db, $intent->{id} );

        return {
            client_secret => $intent->{client_secret},
            payment_intent_id => $intent->{id},
        };
    }

    # Whether a failed create of an intent was refused by Stripe, which then made
    # nothing, or ended unknown: a lost response, a timeout or a server error
    # may still have made it. Unknown is the default -- a refusal is only what
    # Stripe says in one of the error types that mean it did not act.
    sub intent_create_outcome ( $class, $error ) {
        # A concurrent duplicate of the same key (HTTP 409) is an
        # invalid_request_error by type, but the first request is still running.
        return 'unknown' if ( $error // '' ) =~ /\(idempotency_key_in_use\)/;
        return ( $error // '' )
            =~ /\AStripe (?:card_error|invalid_request_error|authentication_error|permission_error|rate_limit_error):/
            ? 'refused' : 'unknown';
    }

    # save for the same reason as _record_intent: a failure that the database
    # never learned about must not be swallowed on the way to the die below.
    # $unsent: the error came from before any request was made, so Stripe made nothing.
    method _record_intent_failure ($db, $error, $unsent = 0) {
        # Only a refusal fails the row. After an unknown outcome the row stays
        # as it is, so the retry is the same row under the same idempotency key
        # and Stripe returns the intent it may have made rather than a second
        # one nobody cancels. (Stripe keeps a key for 24 hours; a parent who
        # never saw the first intent's client secret cannot confirm it later.)
        #
        # A row whose money has moved is not failed by a later decline: the
        # webhook that captured it wins over an in-flight retry.
        $self->_record_intent_failure_write( $db, $error )
            if $unsent || __CLASS__->intent_create_outcome($error) eq 'refused';

        # The same key was retried with other parameters: Stripe refuses every
        # retry until the key expires (24 hours), so staff are told rather than
        # left to a row that quietly cannot be paid.
        if ( !$unsent && ( $error // '' ) =~ /\AStripe idempotency_error:/ ) {
            warn "payment $id: Stripe refused the retried create as a changed request under the same key: "
              . Registry::Service::Stripe::Error->for_log($error) . "\n";
            require Registry::DAO::Notification;
            Registry::DAO::Notification->alert_admins( $db, 'A payment could not be started',
                "Stripe will not accept payment $id again for 24 hours: its request changed after "
              . 'it was first sent. The family can pay again from a new checkout.',
                { payment_id => $id } );
        }
        my $before = 'Failed to create payment intent: ';
        die ref $error && $error isa Registry::Service::Stripe::Error ? $error->after($before) : $before . $error;
    }

    method create_payment_intent ($db, $args = {}) {
        my ( $intent, $sent );
        try {
            # Blocking resolver here on purpose: this wrapper only runs where
            # no loop is running. The async path above uses the deferring one.
            my $customer_id =
              $self->saves_card ? $self->_stripe_customer_for($db) : undef;
            my $client = $self->stripe_client;
            my $params = $self->_intent_params( $db, $args, $customer_id );
            $sent = 1;
            $intent = $client->create_payment_intent($params);
        }
        catch ($e) {
            $self->_record_intent_failure( $db, $e, !$sent );
        }

        return $self->_record_intent($db, $intent);
    }
    
    # Has money already moved for this row?
    #
    # Before this leg the money path only ever held 'completed', so a
    # completed-only test was sufficient everywhere. The capacity gate added
    # refund_pending, and refunding adds refunded/partially_refunded -- three
    # states in which the charge has been made and, in two of them, given back.
    # Every place that used to ask "is this completed?" to mean "has this been
    # settled?" has to ask this instead, or a later delivery walks a refunded
    # row back to completed and settles it again.
    # The statuses in which money has moved, as a list the SQL can bind.
    # _money_has_moved is the same set as a predicate; this is the same set as
    # data. Two conditional writes were carrying it as a hardcoded SQL literal,
    # which is a fifth and sixth encoding of "settled" in a file whose whole
    # point is that there were already too many.
    sub _settled_statuses ($class) {
        return [qw( completed refunded partially_refunded refund_pending )];
    }

    sub _money_has_moved ($class, $status) {
        my $s = $status // '';
        return ( any { $_ eq $s } @{ $class->_settled_statuses } ) ? 1 : 0;
    }

    method _record_retrieval_failure ($db, $error) {
        # Re-read under the lock before writing a failure. This runs when Stripe
        # could not be reached, which says nothing about the row -- and another
        # settlement may have completed it while this one was waiting on the
        # network. Downgrading then leaves a live enrollment against a failed
        # payment. The success branch takes this lock; the failure branch was
        # reasoned out of it on the grounds that "nothing was applied", which is
        # true of Stripe and false of the database.
        $self->_lock_and_refresh($db);

        if ( __CLASS__->_money_has_moved($status) ) {
            return {
                success           => 0,
                already_completed => 1,
                is_unreachable    => 1,
                error             => $error,
            };
        }

        $self->_record_intent_failure_write( $db, $error );
        return { success => 0, is_unreachable => 1, error => $error };
    }

    method process_payment ($db, $payment_intent_id) {
        # Retrieve payment intent from Stripe
        my $intent;
        try {
            $intent = $self->stripe_client->retrieve_payment_intent($payment_intent_id);
        }
        catch ($e) {
            return $self->_record_retrieval_failure($db, $e);
        }

        return $self->_apply_intent($db, $intent, $payment_intent_id);
    }

    # Interpret a retrieved PaymentIntent against this payment row and move the
    # row's status accordingly. Shared by the sync and async wrappers: the
    # ownership and captured-amount guards are the security-critical part of the
    # money path and must not be able to drift apart between the two callers.
    # Take the row lock and re-read the status under it, before anything is
    # decided from that status. Both settlement paths reach here, and both
    # read-decide-write: without the lock two concurrent settlements can each
    # read 'pending', each conclude they should act, and each write.
    #
    # The lock is only a lock inside a transaction -- outside one Postgres
    # releases it as the statement ends. process_payment_async opens that
    # transaction immediately before calling this, and the webhook opens its own
    # around the whole settlement.
    #
    # Re-reading matters as much as locking: $status was loaded before the
    # Stripe round trip, so deciding on the in-memory copy would decide on a
    # value that another settlement may have moved while we waited on the
    # network.
    # Re-read every field save() will write back, not just the one being
    # decided on. save() is a whole-row write of six columns from the in-memory
    # object, so refreshing only $status leaves the other five at values loaded
    # before the Stripe round trip -- and writes those stale values over
    # whatever another settlement committed while this one waited on the
    # network. That erases a capacity debt (refund_owed_cents lives in
    # $metadata), restores a superseded intent id over a rotated one, and
    # resurrects a cleared error message.
    #
    # $amount_cents is refreshed too: it is what the intent's captured amount is
    # checked against, and a cart refreshed mid-flight must be compared against
    # its current price, not the one this object was built with.
    method _lock_and_refresh ($db) {
        my $locked = __CLASS__->find($db, { id => $id }, { for => 'update' })
            or return 0;

        $status                   = $locked->status;
        $amount_cents             = $locked->amount_cents;
        $metadata                 = $locked->metadata;
        $stripe_payment_intent_id = $locked->stripe_payment_intent_id;
        $stripe_payment_method_id = $locked->stripe_payment_method_id;
        $completed_at             = $locked->completed_at;
        $error_message            = $locked->error_message;

        return 1;
    }

    method _apply_intent ($db, $intent, $payment_intent_id) {
        # Still refreshed, for the READ decisions below -- the ownership check
        # and the already-settled report both need current data to answer
        # correctly. The WRITES no longer depend on it: each carries its own
        # legality, so a decision made on stale data is refused by the statement
        # rather than acted on. _guard_settled_write is gone with them.
        $self->_lock_and_refresh($db);

        # The posted intent id is client-controlled: only honor an intent that
        # belongs to THIS payment row -- either the id stored at creation time
        # or an intent stamped with our payment_id in its Stripe metadata.
        # Without this check, any succeeded intent id from anywhere on the
        # platform could complete an unrelated (and more expensive) enrollment.
        # Do not mutate status on mismatch: a forged id must not be able to
        # flip a payment to failed either.
        my $intent_id = $intent->{id} // $payment_intent_id;
        my $stored_intent =
            defined $stripe_payment_intent_id && $intent_id eq $stripe_payment_intent_id;
        my $owned = $stored_intent
            || ( ( $intent->{metadata}{payment_id} // '' ) eq $id );
        unless ($owned) {
            return {
                success => 0,
                error   => 'Payment intent does not belong to this payment',
            };
        }

        # A captured payment must not be demoted by a superseded intent. The
        # ownership check above cannot tell them apart: every intent ever minted
        # for this row is stamped with our payment_id (_stripe_metadata_params),
        # so the one cancelled after a declined first attempt still passes.
        # Letting it reach the else-branch flips a paid row to 'failed', which
        # sends the caller on to mint a replacement intent and offer a live card
        # form to a parent who has already paid.
        #
        # Reported as its own outcome rather than a failure: the payment is
        # fine, and the caller should carry on to completion, not show an error.
        # Widened from `completed` to every status in which money has moved.
        # A refunded row reaching the succeeded branch below is driven back to
        # completed, re-demoted by the capacity gate, and refunded a second time
        # -- with only Stripe's 24-hour key retention standing between that and
        # a genuine double refund. A refund_pending row is walked back before
        # its refund has even been issued.
        if ( __CLASS__->_money_has_moved($status) ) {
            return {
                success           => 0,
                already_completed => 1,
                error             => "Payment is already settled (status '$status')",
            };
        }

        # A stamp may learn the row is settled, as above, but only the intent
        # Registry created may move it: the seller owns the account the intent
        # is retrieved from, and can mint one stamped with our payment_id.
        unless ($stored_intent) {
            return {
                success => 0,
                error   => 'Payment intent does not belong to this payment',
            };
        }

        # Update payment status based on intent status
        if ($intent->{status} eq 'succeeded') {
            # The captured amount must match this row before completing: a
            # stale intent from before a cart refresh must not settle the
            # refreshed (differently-priced) cart. Intents without an amount
            # (internal fixtures) pass; real Stripe intents always carry one.
            # No status mutation on mismatch -- this is a refusal, not a
            # payment failure.
            if ( defined $intent->{amount} && $intent->{amount} != $amount_cents ) {
                return {
                    success => 0,
                    error   => 'Payment intent amount does not match payment record',
                };
            }

            # Branch on the write, not past it. Reporting success for a write
            # the database refused is how a captured charge ends up recorded as
            # something else while the caller carries on enrolling children.
            unless ( $self->mark_completed( $db,
                        $stripe_payment_intent_id // $intent->{id},
                        $intent->{payment_method} ) ) {
                return {
                    success => 0,
                    error   => "Payment could not be completed from status '$status'",
                };
            }

            # Record what the platform actually took, from what Stripe
            # reported -- never by recomputing the rate.
            #
            # This is the only moment the truth is available: _connect_params
            # computes the fee on the way out and keeps nothing, and afterwards
            # only Stripe knows. A figure derived later from the tenant's
            # current rate disagrees with the charge on every rate change
            # (#277), on every refund that returns the fee, and wherever
            # Stripe's rounding differs from ours -- so a revenue screen built
            # on derivation reports money that was never taken.
            $self->record_platform_fee( $db, $intent );

            return { success => 1, payment => $self };
        } elsif ($intent->{status} eq 'processing') {
            $self->_record_processing($db);

            return { success => 0, processing => 1 };
        } else {
            $self->_record_intent_failure_write( $db,
                $intent->{last_payment_error}->{message} // 'Payment failed' );

            # Surface the raw intent status: the caller must distinguish a true
            # decline (requires_payment_method) from a customer mid-3DS
            # (requires_action) before deciding to mint a replacement intent.
            return {
                success       => 0,
                error         => $error_message,
                intent_status => $intent->{status},
            };
        }
    }
    
    # Write down the application fee and the platform terms it was charged under.
    # All three settlement paths -- process_payment (via _apply_intent), the
    # payment_intent webhook, and the instalment invoice handler -- call this, so
    # the missing-fee rule lives here once. $intent is whatever Stripe object
    # reported the fee: the payment intent, or the invoice for instalments 2..N.
    #
    # Best effort: a failure here must not undo a captured charge. The payment is
    # settled and the enrolment is the point; an unrecorded fee leaves a NULL,
    # which the revenue view reports as a gap rather than silently summing as
    # zero.
    #
    # The stamp is the offer version and plan create snapshotted beside the
    # rate, so it names the terms that priced the fee even when the tenant
    # moves to another version between quote and settle (up to a day). The
    # tenant's live terms only for a row create did not snapshot -- one with
    # no seller account.
    method record_platform_fee ( $db, $intent ) {
        $db = $db->db if $db isa Registry::DAO;

        # Stripe omits a zero application fee rather than sending 0, so a
        # charge on a seller's account that reports none took nothing. A row
        # with no seller account sent no Connect params: its fee stays NULL.
        my $connected = ref $metadata eq 'HASH' && $metadata->{stripe_account_id};
        my $fee = $intent->{application_fee_amount} // ( $connected ? 0 : undef );
        return unless defined $fee && !ref $fee;

        my $slug = ( ref $metadata eq 'HASH' ? $metadata->{tenant_slug} : undef );

        my %stamp;
        if ( $connected ) {
            %stamp = ( version => $metadata->{platform_offer_version_id},
                       plan    => $metadata->{platform_payment_plan_id} );
        }
        elsif ( defined $slug && !ref $slug && length $slug ) {
            # Best-effort like the write below: unreadable terms must not fail settlement.
            eval {
                my $terms = Registry::PriceOps::PlatformTerms::platform_terms_for_tenant( $db, $slug );
                %stamp = ( version => $terms->{id}, plan => $terms->{plan_id} );
                1;
            } or do {
                my $err = $@ || 'unknown error';
                $err =~ s/\s+/ /g;
                warn "could not resolve platform terms for payment $id: $err\n";
            };
        }

        eval {
            $db->update( 'payments',
                { platform_fee_cents        => $fee,
                  platform_offer_version_id => $stamp{version},
                  platform_payment_plan_id  => $stamp{plan} },
                { id => $id } );
            $platform_fee_cents        = $fee;
            $platform_offer_version_id = $stamp{version};
            $platform_payment_plan_id  = $stamp{plan};
            1;
        } or do {
            my $err = $@ || 'unknown error';
            $err =~ s/\s+/ /g;
            warn "could not record platform fee for payment $id: $err\n";
        };

        return;
    }

    # The platform terms this payment's fee was taken under: the offer version
    # and payment plan stamped on it, superseded or not. Refunds resolve
    # backwards from these, never from the tenant's current terms. Dies when
    # the payment carries no stamp.
    method stamped_platform_terms ($db) {
        my $meta    = ref $metadata eq 'HASH' ? $metadata : {};
        my $version = $platform_offer_version_id // $meta->{platform_offer_version_id};
        my $plan    = $platform_payment_plan_id  // $meta->{platform_payment_plan_id};
        die "payment $id carries no platform terms stamp\n" unless $version && $plan;
        return Registry::PriceOps::PlatformTerms::platform_version_terms( $db, $version, $plan );
    }

    # The obligation, one increment at a time.
    #
    # Every method here is a targeted UPDATE naming only the columns it changes,
    # never save(). save() is a whole-row write of six columns from the
    # in-memory object, so from a stale object it is a restore; and the
    # arithmetic below has to be atomic against a concurrent settlement anyway.
    # This is the shape the settlement spec's section 2.3 generalises.

    # What still has to reach Stripe. Ordered by seq so a retry sends the oldest
    # debt first, and so the caller's behaviour does not depend on jsonb order.
    method unsettled_refund_increments ($db) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( <<'SQL', $id )->hashes->to_array;
            SELECT (e->>'seq')::int AS seq, (e->>'cents')::int AS cents
              FROM payments p, jsonb_array_elements(p.refund_increments) e
             WHERE p.id = ? AND e->>'settled_at' IS NULL
             ORDER BY (e->>'seq')::int
SQL
    }

    # Discharge one increment: mark it settled, subtract exactly its amount, and
    # add exactly its amount to the cumulative total returned.
    #
    # Subtracting, not deleting. The old code deleted the whole obligation, so a
    # debt that grew during the Stripe round trip was erased along with the part
    # that was actually paid -- no row, no status, nothing for the runbook.
    #
    # Idempotent: the settled_at IS NULL guard means a second call moves no
    # money. Both callers can retry freely.
    method settle_refund_increment ($db, $seq, $refund = {}) {
        $db = $db->db if $db isa Registry::DAO;

        # Every reference to the increment is CORRELATED against the target
        # tuple, and the guard is an EXISTS in the WHERE rather than a CTE join.
        #
        # A CTE is materialised from the statement's snapshot. Under READ
        # COMMITTED a blocked UPDATE re-evaluates correlated subqueries against
        # the updated row via EvalPlanQual, but NOT a CTE -- so with a CTE, two
        # overlapping settles of one seq left the jsonb rewrite correctly
        # no-opping while the arithmetic still applied a stale amount. 3000
        # reached Stripe and the row recorded 6000 returned, silently, with the
        # caller's zero-row branch never firing. The bare arithmetic it replaced
        # at least aborted loudly on the CHECK.
        #
        # SUM, because the jsonb rewrite below marks EVERY element with this seq
        # settled: subtracting one of a duplicated pair would leave a balance
        # nothing can discharge. The EXISTS makes "no unsettled increment with
        # this seq" report zero rows, which is the contract both callers' "matched
        # no row after Stripe paid" branch depends on.
        my $row = $db->query( <<'SQL', $seq, $refund->{id}, $seq, $seq, $id, $seq )->hash;
            UPDATE payments p
               SET refund_increments = COALESCE( (
                     SELECT jsonb_agg(
                              CASE WHEN (e->>'seq')::int = ?
                                    AND e->>'settled_at' IS NULL
                                   THEN e || jsonb_build_object(
                                            'settled_at', to_jsonb(NOW()),
                                            'refund_id',  to_jsonb(?::text) )
                                   ELSE e END
                              ORDER BY (e->>'seq')::int )
                       FROM jsonb_array_elements(p.refund_increments) e ),
                     -- jsonb_agg over zero rows is SQL NULL against a NOT NULL
                     -- column.
                     '[]'::jsonb ),
                   refund_owed_cents = GREATEST( 0, p.refund_owed_cents - COALESCE( (
                       SELECT SUM((e->>'cents')::int)
                         FROM jsonb_array_elements(p.refund_increments) e
                        WHERE (e->>'seq')::int = ? AND e->>'settled_at' IS NULL ), 0) ),
                   refunded_cents = LEAST( p.amount_cents, p.refunded_cents + COALESCE( (
                       SELECT SUM((e->>'cents')::int)
                         FROM jsonb_array_elements(p.refund_increments) e
                        WHERE (e->>'seq')::int = ? AND e->>'settled_at' IS NULL ), 0) )
             WHERE p.id = ?
               AND EXISTS ( SELECT 1 FROM jsonb_array_elements(p.refund_increments) e
                             WHERE (e->>'seq')::int = ? AND e->>'settled_at' IS NULL )
         RETURNING p.refund_owed_cents, p.refunded_cents, p.amount_cents
SQL
        return unless $row;

        # Status follows the money, once nothing is left owed. A part-refunded
        # cart says so rather than claiming a full refund -- the ledger
        # distinction the runbook and Leg 3 both read.
        return $row if $row->{refund_owed_cents};

        # An unresolved manual-review flag holds the status even with nothing
        # computable left owed. That flag means a share this code could not
        # work out -- refunding the children it COULD work out does not
        # discharge it. The runbook finds these rows by the flag (and by
        # refund_owed_cents), never by status: refund_pending is a refund
        # pending with Stripe. Moving the status here would still hide an
        # obligation nobody has decided about.
        #
        # The old code deleted the flag on discharge. Its stated reason was
        # mechanical: a leftover flag re-entered the obligation write and
        # stamped refund_pending back over a terminal status. That path is gone
        # -- the increment writer never wrote a zero increment -- so
        # what is left is the money question, and the answer to that is no.
        my $now = $row->{refunded_cents} >= $row->{amount_cents}
            ? 'refunded' : 'partially_refunded';
        # Assigned only if the row actually moved. The UPDATE is triple-guarded
        # -- an unresolved manual-review flag deliberately holds the row's
        # status -- and an unconditional assignment made the object
        # claim a status the row had refused. That object is reused across the
        # caller's loop, and refund_async gates on this in-memory $status.
        # Not while another refund of it is pending: that keeps refund_pending,
        # and its settling decides from the money then.
        my $moved = $db->query( <<'SQL', $now, $id )->rows;
            UPDATE payments SET status = ?
             WHERE id = ? AND status IN ('completed', 'partially_refunded', 'refund_pending')
               AND COALESCE(jsonb_array_length(metadata->'refund_manual_review'), 0) = 0
               AND COALESCE(metadata->'pending_refunds', '{}'::jsonb) = '{}'::jsonb
SQL
        $status = $now if $moved;
        return $row;
    }



    # refund.updated for a refund _apply_refund_result held as pending. A
    # terminal answer is recorded as _apply_refund_result records any other,
    # from what the refund was sent as; a succeeded one then discharges the
    # increment it was sent for, if it was one. Returns the
    # status recorded, or nothing when the refund is not held here or is
    # still in flight. Once: the hold is released by the recording.
    method settle_pending_refund ($db, $refund) {
        $db = $db->db if $db isa Registry::DAO;
        return if __CLASS__->refund_is_pending($refund);

        my $row = $db->query( <<'SQL', $refund->{id}, $id )->expand->hash;
            SELECT metadata->'pending_refunds'->?::text AS held
              FROM payments WHERE id = ? FOR UPDATE
SQL
        my $held = $row && $row->{held} or return;
        my $key  = $held->{key} // '';
        my ($seq)        = $key =~ /\Arefund:capacity:\Q$id\E:(\d+)\z/;

        $self->_apply_refund_result( $db, $refund, $held->{cents}, $held->{reason},
            defined $seq ? 1 : 0, $held->{key} );

        if ( ( $refund->{status} // '' ) eq 'succeeded' ) {
            $self->settle_refund_increment( $db, $seq, $refund ) if defined $seq;
        }
        else {
            # So a replay of this refund's first "pending" answer is not held again.
            $db->query( q{UPDATE payments SET metadata = metadata || jsonb_build_object('failed_refunds',
                    COALESCE(metadata->'failed_refunds', '{}'::jsonb) || jsonb_build_object(?::text, ?::text))
                 WHERE id = ?}, $refund->{id}, $refund->{status} // 'unknown', $id );
            __PACKAGE__->note_refund_failure( $db, $id, $refund->{id}, $held->{key} );
            # Whatever was recorded of it as given back is taken back: it was not.
            require Registry::DAO::Entitlement;
            my $undone = Registry::DAO::Entitlement->reverse_refund( $db, $refund->{id} );
            Registry::DAO::Entitlement->restore_after_failed_refund( $db, $refund->{id}, $undone );
            $self->record_refund_failure( $db, "Stripe refund $refund->{id} on payment $id is "
                . ( $refund->{status} // 'unknown' )
                . ( defined $refund->{failure_reason} ? " ($refund->{failure_reason})" : '' ) );
        }
        return $refund->{status};
    }

    # status = 'failed', with its legality in the WHERE. Three call sites wrote
    # this: the two intent-creation failures and the retrieval failure. Each
    # guarded it differently -- one with _guard_settled_write, one with
    # _money_has_moved, one not at all -- which is how a failure branch once
    # routed into the success path. One writer, one predicate.
    method _record_intent_failure_write ($db, $error) {
        $db = $db->db if $db isa Registry::DAO;

        my $from  = __CLASS__->_legal_predecessors('failed');
        my $moved = $db->query( <<'SQL', "$error", $id, $from )->rows;
            UPDATE payments
               SET status = 'failed', error_message = ?
             WHERE id = ? AND status = ANY(?)
SQL
        return 0 unless $moved;

        $status        = 'failed';
        $error_message = "$error";
        return 1;
    }

    # status = 'processing'. Same shape; only pending may precede it.
    method _record_processing ($db) {
        $db = $db->db if $db isa Registry::DAO;

        my $from  = __CLASS__->_legal_predecessors('processing');
        my $moved = $db->query( <<'SQL', $id, $from )->rows;
            UPDATE payments SET status = 'processing'
             WHERE id = ? AND status = ANY(?)
SQL
        return 0 unless $moved;
        $status = 'processing';
        return 1;
    }

    # The intent id, which is not a status transition: it is legal exactly while
    # the money has not moved. Named alone, so it cannot restore five other
    # columns from a stale object on its way past.
    method _record_intent_id ($db, $intent_id) {
        $db = $db->db if $db isa Registry::DAO;

        # The intent it replaces is kept: a decline's cancel is best-effort, and
        # if it failed a stale tab can still pay the old one. The webhook
        # refunds a superseded intent that succeeds; it settles nothing.
        # SET reads the row as it was, so the old id is the one appended. The
        # new id leaves the list: an A-B-A resubmit re-stores a superseded one.
        # The newest 20 are kept, as each decline retry adds one.
        # shortcut: an older intent paid from a stale tab is only warned about
        # by the webhook, not refunded; raise the cap if that warning shows up.
        my $moved = $db->query( <<'SQL', $intent_id, $intent_id, $intent_id, $id, __CLASS__->_settled_statuses )->rows;
            UPDATE payments
               SET metadata = CASE
                       WHEN stripe_payment_intent_id IS NULL
                         OR stripe_payment_intent_id = ? THEN metadata
                       ELSE jsonb_set( COALESCE(metadata, '{}'::jsonb), '{superseded_intent_ids}',
                                jsonb_path_query_array(
                                    ( COALESCE(metadata->'superseded_intent_ids', '[]'::jsonb)
                                      || to_jsonb(stripe_payment_intent_id) ) - ?::text,
                                    '$[last - 19 to last]' ) )
                   END,
                   stripe_payment_intent_id = ?
             WHERE id = ? AND NOT (status = ANY(?))
SQL
        return 0 unless $moved;
        $stripe_payment_intent_id = $intent_id;
        return 1;
    }

    # The one way a payment reaches 'completed'.  Both settlement paths call it,
    # so a webhook-settled payment and a callback-settled one end up the same
    # shape -- before this, only the callback path stamped completed_at and the
    # webhook left it NULL on an otherwise identical row.
    #
    # Not a swap for the intent-recording writes: _record_intent stamps an id on
    # a still-pending row and _record_intent_failure marks a failure.  Neither
    # completes anything, and routing them through here would complete a payment
    # at intent-creation time and again on failure.
    method mark_completed ($db, $payment_intent_id, $payment_method_id = undef) {
        $db = $db->db if $db isa Registry::DAO;

        # Names three columns and carries its own legality. Zero rows is the
        # refusal, by construction -- no lock, no prior read, and no return
        # shape a caller can misread as success. save() wrote six columns from
        # the in-memory object, so a walk-back was a restore of whatever that
        # object last held.
        my $from  = __CLASS__->_legal_predecessors('completed');
        # All binds on the <<'SQL' line: a continuation line after it is
        # swallowed into the heredoc body.
        my @bind = ( $payment_intent_id, $payment_method_id, $id, $from );
        my $moved = $db->query( <<'SQL', @bind )->rows;
            UPDATE payments
               SET status = 'completed',
                   stripe_payment_intent_id = ?,
                   -- COALESCE, so a caller with no method in hand does not
                   -- erase one already recorded. save() carried this column and
                   -- the first conversion dropped it entirely, silently.
                   stripe_payment_method_id = COALESCE(?, stripe_payment_method_id),
                   completed_at = NOW()
             WHERE id = ?
               AND status = ANY(?)
SQL
        return 0 unless $moved;

        $status                   = 'completed';
        $stripe_payment_intent_id = $payment_intent_id;
        $stripe_payment_method_id = $payment_method_id if $payment_method_id;
        return $self;
    }

    # Replace the idempotency token with a fresh UUID and persist immediately.
    # Call this before retrying a declined intent so the retry is a genuinely
    # new Stripe charge rather than a duplicate of the failed one.
    # The token, alone. Legal exactly while the money has not moved -- and the
    # refusal is the same statement as the write, so nothing can settle between
    # the two.
    method rotate_idempotency_token ($db) {
        $db = $db->db if $db isa Registry::DAO;

        # One statement: generate, merge into the jsonb, and refuse a settled
        # row -- rather than read, decide, then save six columns from an object
        # that may have gone stale in between. Returns the new token, or undef
        # if the row was settled.
        my $row = $db->query( <<'SQL', $id, __CLASS__->_settled_statuses )->hash;
            UPDATE payments
               SET metadata = jsonb_set( COALESCE(metadata, '{}'::jsonb),
                       '{idempotency_token}', to_jsonb(gen_random_uuid()::text) )
             WHERE id = ? AND NOT (status = ANY(?))
         RETURNING metadata->>'idempotency_token' AS token
SQL
        return unless $row;

        $metadata->{idempotency_token} = $row->{token};
        return $row->{token};
    }

    # Money has moved for exactly two statuses: a completed payment, and one
    # marked refund_pending on its way to being refunded. A guard that only
    # admits 'completed' would keep that refund from ever reaching Stripe.
    #
    # An allow-list rather than a widened deny-list: 'pending' and 'failed' rows
    # were never charged, and refunding one would send money that never arrived.
    # A third status classifier, and it is deliberately named rather than
    # inlined at its one call site so that the collapse in the settlement
    # spec's section 2.1 has something to grep for. It answers a question
    # neither of the other two asks: not "did money move" (_money_has_moved,
    # which includes completed) and not "may we refund" (_refundable_status,
    # which also includes completed), but "has this money gone back to the
    # payer" -- the set in which no further seat may be granted.
    #
    # refund_pending is deliberately NOT in it, and the honest reason is
    # conservatism rather than a demonstrated need. That money is owed, not yet
    # returned, so refusing to adjudicate is a stronger claim than the evidence
    # supports: no known production path leaves a cart item unadjudicated after
    # the first delivery, because every item with a session_id gets an
    # enrollment row on that pass -- seated on the fits branch, waitlisted on
    # the other -- and drops set status='cancelled' rather than deleting.
    #
    # An earlier version of this comment claimed the exclusion is what lets a
    # second delivery demote a second child and accumulate the balance. That is
    # false: the two tests covering it manufacture the state by hand, and the
    # refund retry does not depend on it either way, since the caller re-reads
    # refund_owed_cents straight off the row.
    #
    # It stays excluded because including it is the change that cannot be
    # undone safely: if such a state ever does arise, a gate that refuses to
    # adjudicate strands a paid-for child with no seat and no refund. Leaving
    # the row adjudicable is a no-op in every path we can find.
    # Which statuses may precede which, for the writes on the intent path.
    #
    # It covers those three and no more. An earlier version listed
    # refund_pending, refunded and partially_refunded too, which no writer
    # consulted and which contradicted the predicates the real refund writers
    # use -- the increment writers and _apply_refund_result carried headroom
    # and increment conditions this table cannot express. A table that is half
    # documentation and half false is worse than a smaller true one, in the
    # place a future author will trust.
    #
    # This is what section 2.3 of the settlement spec keeps from the state
    # table: a pure predicate, not a god-method taking an untyped column bag
    # through which {status => 'completed'} would bypass the machine entirely.
    # Each write still names its own columns; only legality is shared.
    sub _legal_predecessors ($class, $to = undef) {
        # 'failed' is NOT terminal here, and treating it as such strands
        # captured money. _apply_intent writes 'failed' for any intent status it
        # does not recognise -- including requires_action, an ordinary 3DS
        # payment mid-authentication -- and the decline-retry path deliberately
        # reuses the same row rather than orphaning it. Both legitimately reach
        # completed when the money lands. Refusing that leaves a charge Stripe
        # took sitting at 'failed' with completed_at NULL, outside
        # _refundable_status and so unrefundable forever, while
        # the child's place is still booked.
        #
        # failed -> failed is legal because each decline must record its own
        # reason; refusing it showed the parent the previous card's error.
        state $graph = {
            processing         => [qw( pending failed )],
            completed          => [qw( pending processing failed )],
            failed             => [qw( pending processing failed )],
        };
        return $graph unless defined $to;
        # die, not `// []`. An empty list makes `status = ANY('{}')` -- a writer
        # that refuses every row, silently, which is the worst possible response
        # to a typo in a status name.
        return $graph->{$to} // die "no transition rule for status '$to'\n";
    }

    sub _money_returned ($class, $status) {
        return ( $status // '' )
            =~ /\A (?: refunded | partially_refunded ) \z/x
            ? 1 : 0;
    }

    # partially_refunded, so a second drop from one cart can be refunded (005
    # 8a); refund_async's past-captured guard caps it at what remains.
    sub _refundable_status ($class, $status) {
        return ( $status // '' )
            =~ /\A (?: completed | refund_pending | partially_refunded ) \z/x ? 1 : 0;
    }

    # The bookkeeping the refund path applies once Stripe confirms.
    #
    # A synchronous refund() used to sit alongside refund_async with its own
    # copy of this: its own status transition, metadata writes and debt
    # clearing. The two drifted -- a fix applied to one silently left the other
    # behind -- and nothing in lib/ ever called the sync one, because every
    # money path runs under the daemon's event loop where _await refuses. It is
    # gone; this is the only copy.
    # Records the Stripe reference for the most recent refund, and nothing else.
    #
    # It used to own the discharge as well: set the status, and DELETE the whole
    # obligation. Both are wrong now and one always was. Deleting erased a debt
    # that grew during the round trip -- $refund_cents is captured before the
    # network call, so an increment recorded while it was in flight vanished
    # with the part actually paid, leaving no row and nothing for the runbook.
    # And the status cannot be decided from one refund's amount once refunds are
    # per-increment, because a 3000 increment of a 20000 cart is not a partial
    # refund of the cart, it is one instalment of the debt.
    #
    # settle_refund_increment owns both: it subtracts exactly the increment it
    # settles, adds exactly that to refunded_cents, and moves the status only
    # when nothing is left owed.
    method _apply_refund_result ($db, $refund, $refund_cents, $reason, $is_increment = 0, $key = undef) {
        $db = $db->db if $db isa Registry::DAO;

        # Only a succeeded refund has moved money. A pending one may still fail
        # and a failed or canceled one never will, so none of them moves status
        # or refunded_cents, or is remembered as counted.
        # A pending one is held under pending_refunds with what it was sent
        # as, so settle_pending_refund can count it when refund.updated says
        # it succeeded; any other answer releases the hold.
        my $pending   = ( $refund->{status} // '' ) eq 'succeeded' ? 0 : 1;
        my $hold      = $is_increment || $pending ? 1 : 0;
        my $in_flight = __CLASS__->refund_is_pending($refund);

        # A targeted jsonb merge, not save(). save() would write six columns
        # from an object loaded before the Stripe round trip, over a row
        # settle_refund_increment may have moved in the meantime.
        #
        # The status move is conditional on THIS refund being an increment, not
        # on the row having any. Increments are never removed, so a
        # "has increments" test latched permanently on the first capacity
        # demotion -- and a later direct refund on the same payment then left
        # the bank while the ledger denied it.
        #
        # settle_refund_increment owns the status for an increment, because the
        # amount of any one instalment says nothing about whether the cart is
        # fully refunded. A direct refund has nothing else to move it, so it is
        # owned here -- and it ACCUMULATES refunded_cents rather than assigning,
        # so two successive direct refunds do not overwrite each other.
        # A direct refund is refused outright while a capacity debt is
        # outstanding. Writing a terminal status over a refund_pending row takes
        # it out of the runbook's queue AND out of _refundable_status, so the
        # outstanding increments can never be paid -- the money is stranded with
        # no operator able to find it.
        #
        # A counted refund is remembered by its Stripe id (with the key it went
        # out under), and the whole write is skipped for an id already there: a
        # retry under the same Idempotency-Key gets the same refund back, and
        # adding it again told the ledger more went back than the bank sent.
        #
        # A refund that has moved money retires record_refund_failure's stamp,
        # which the runbook reads first; a pending one may still fail, so not yet.
        # shortcut: one failure slot per payment, so a sibling drop's success on the same cart clears it too (that drop stays findable by its enrollment's refund_status); key the record by idempotency key if that ever misleads an operator.
        $db->query( <<'SQL', $pending, $refund->{id}, encode_json({
            UPDATE payments
               SET metadata = ( CASE WHEN ?::boolean THEN COALESCE(metadata, '{}'::jsonb)
                                     ELSE COALESCE(metadata, '{}'::jsonb) - 'refund_last_failure' END
                                #- ARRAY['pending_refunds', ?::text] )
                   || ?::jsonb
                   || CASE WHEN ?::boolean THEN '{}'::jsonb
                      ELSE jsonb_build_object('recorded_refunds',
                          COALESCE(metadata->'recorded_refunds', '{}'::jsonb)
                          || jsonb_build_object(?::text, ?::text)) END
                   || CASE WHEN ?::boolean THEN jsonb_build_object('pending_refunds',
                          COALESCE(metadata->'pending_refunds', '{}'::jsonb)
                          || jsonb_build_object(?::text, ?::jsonb))
                      ELSE '{}'::jsonb END,
                   status = CASE
                       -- This refund, or another, is pending with Stripe: the
                       -- payment says so, whatever it was before.
                       WHEN ?::boolean
                         OR (COALESCE(metadata->'pending_refunds', '{}'::jsonb) - ?::text) <> '{}'::jsonb
                           THEN CASE WHEN status IN ('completed', 'partially_refunded', 'refund_pending')
                                     THEN 'refund_pending' ELSE status END
                       -- An increment's status is settle_refund_increment's, and a
                       -- debt recorded between refund_async's check and this write
                       -- must not be buried under a terminal status (the pre-flight
                       -- read cannot be atomic with the Stripe call, so the write
                       -- re-checks). Neither moves the status, except off
                       -- refund_pending, which only a pending refund puts it on:
                       -- there the money decides.
                       WHEN ?::boolean OR refund_owed_cents > 0
                           THEN CASE WHEN status = 'refund_pending' THEN
                                     CASE WHEN refunded_cents >= amount_cents THEN 'refunded'
                                          WHEN refunded_cents > 0 THEN 'partially_refunded'
                                          ELSE 'completed' END
                                     ELSE status END
                       WHEN refunded_cents + ?::integer >= amount_cents THEN 'refunded'
                       ELSE 'partially_refunded' END,
                   refunded_cents = CASE
                       WHEN ?::boolean THEN refunded_cents
                       -- Same re-check as the status above. Guarding only the
                       -- status let refunded_cents consume the whole cart while
                       -- a debt recorded mid-round-trip survived beside it:
                       -- owed + refunded then exceeds amount_cents, which is the
                       -- shape verify treats as fatal, and the increment loop
                       -- POSTs against a fully-refunded intent forever.
                       WHEN refund_owed_cents > 0 THEN refunded_cents
                       ELSE LEAST(amount_cents, refunded_cents + ?::integer) END
             WHERE id = ?
               AND metadata->'recorded_refunds'->?::text IS NULL
SQL
            refund_id           => $refund->{id},
            refund_amount_cents => $refund_cents,
            refund_reason       => $reason,
            refund_status       => $refund->{status},
        }), $hold, $refund->{id}, $key,
            $in_flight, $refund->{id},
            encode_json({ key => $key, cents => $refund_cents, reason => $reason, held_at => time }),
            $in_flight, $refund->{id}, $hold, $refund_cents, $hold, $refund_cents,
            $id, $refund->{id} );

        # Refresh the in-memory status for the direct path. refund_async gates
        # on this field, and leaving it stale let a second full refund through
        # on the same object -- a regression from main, where the status guard
        # caught it.
        $status = $db->query( 'SELECT status FROM payments WHERE id = ?', $id )
            ->hash->{status} unless $is_increment;
        return;
    }

    sub for_user ($class, $db, $user_id) {
        $db = $db->db if $db isa Registry::DAO;
        my $payments = $db->select(
            'payments',
            '*',
            { user_id => $user_id },
            { order_by => { -desc => 'created_at' } }
        )->hashes;
        
        return [
            map { $class->new(%$_) } @$payments
        ];
    }
    
    # The child a cart line is charging for, named from whichever keys the
    # snapshot happens to carry.
    #
    # family_members has one child_name column; first_name and last_name appear
    # in no migration. MultiChildSessionSelection synthesises them anyway --
    # first_name gets the whole child_name and last_name the empty string -- so
    # interpolating both put two spaces before the dash, and any caller passing
    # a row straight off the family tables interpolated two undefs instead:
    # a description reading " - Pottery Week", and two uninitialized-value
    # warnings for every item on every receipt.
    my sub _child_label ($child) {
        my $name = $child->{child_name};
        return $name if defined $name && length $name;

        return join ' ', grep { defined && length }
          $child->{first_name}, $child->{last_name};
    }

    # Async payment methods. These are what the web request path uses: a
    # blocking Stripe call inside the running IOLoop can never settle, because
    # Mojo::Promise::wait is a no-op once its loop is already running.
    method create_payment_intent_async ($db, $args = {}) {
        # The customer is resolved INSIDE the chain. _intent_params is called
        # synchronously, so anything it needed from the network would be a
        # blocking call in the live IOLoop -- which is what #284 was: a parent
        # choosing instalments could not check out, because _await can never
        # settle once the loop is running.
        # Only an instalment needs one. Resolving unconditionally would mint a
        # Stripe customer for every one-off enrolment, which is a cost and a
        # mess rather than a bug -- and is what the one-off subtest pins.
        my $customer = $self->saves_card
            ? $self->_stripe_customer_async($db)
            : Mojo::Promise->resolve(undef);

        my $sent;    # set once the request is on its way; an error before that made nothing at Stripe
        return $customer->then( sub ($customer_id) {
            my $client = $self->stripe_client;
            my $params = $self->_intent_params( $db, $args, $customer_id );
            $sent = 1;
            $client->create_payment_intent_async($params);
        } )->then(
            sub ($intent) { $self->_record_intent($db, $intent) },
            sub ($error)  { $self->_record_intent_failure( $db, $error, !$sent ) },
        );
    }
    
    # Two-argument then: the rejection handler must see only a failed retrieval.
    # A single trailing ->catch would also swallow anything _apply_intent threw
    # and mis-record it as a Stripe transport failure.
    #
    # $settle runs the caller's own settlement inside the same transaction as
    # _apply_intent's completed-write. Both are money writes on the same row and
    # splitting them across transactions leaves the window this exists to close:
    # a failure after the status write but before the enrollment strands a row
    # marked paid with nothing delivered. The transaction cannot open any
    # earlier -- retrieve_payment_intent_async is a network round trip, and
    # holding a payment row locked across it is exactly what the leg forbids.
    #
    # Called without $settle the method behaves as before, so callers that only
    # want the intent applied are unaffected.
    method process_payment_async ($db, $payment_intent_id, $settle = undef) {
        return $self->stripe_client->retrieve_payment_intent_async($payment_intent_id)
            ->then(
                sub ($intent) {
                    my $tx     = $db->begin;
                    my $result = $self->_apply_intent($db, $intent, $payment_intent_id);
                    my $out    = $settle ? $settle->($result) : $result;
                    $tx->commit;
                    return $out;
                },
                sub ($error)  {
                    # This branch needs the same transaction as the success one.
                    # Its own write is a single statement -- but when the row is
                    # already settled it returns already_completed, and
                    # _settle_callback treats that exactly like success, so the
                    # whole settlement runs here: capacity re-check, demotion,
                    # debt write. Unprotected, that oversells a session and
                    # leaves the demotion and its obligation able to come apart.
                    my $tx     = $db->begin;
                    my $result = $self->_record_retrieval_failure($db, $error);
                    my $out    = $settle ? $settle->($result) : $result;
                    $tx->commit;
                    return $out;
                },
            );
    }
    
    # Asks Stripe what became of this payment's intent: a promise of the intent. One that is paid, settling or
    # cancelled is written on the row. An answer that did not come is a rejection, and changes nothing.
    method ask_stripe_async ($db) {
        my $intent_id = $stripe_payment_intent_id;
        return Mojo::Promise->resolve->then( sub { $self->stripe_client->retrieve_payment_intent_async($intent_id) } )->then( sub ($intent) {
            my $is = $intent->{status} // '';
            if ( $is eq 'succeeded' || $is eq 'processing' ) {
                my $tx = $db->begin;
                $self->_apply_intent( $db, $intent, $intent_id );
                $tx->commit;
            }
            $self->record_cancelled($db) if $is eq 'canceled';
            return $intent;
        } );
    }

    # Stripe says that this payment's intent is cancelled: nobody can pay it any more. The row fails, unless its money has moved.
    method record_cancelled ($db) {
        $self->_record_intent_failure_write( $db, 'Cancelled before it was paid.' ) unless $status eq 'failed';
        $db->query( q{UPDATE payments SET metadata = COALESCE(metadata, '{}'::jsonb) || jsonb_build_object('cancelled_intent_id', ?::text)
                       WHERE id = ?}, $stripe_payment_intent_id, $id );
        $metadata->{cancelled_intent_id} = $stripe_payment_intent_id;
        return;
    }

    # The person came back from Stripe, which says that their card was declined for $why.
    method record_decline ( $db, $why ) { $self->_record_intent_failure_write( $db, $why ) }

    # Notes that Stripe is now asked to make this payment's intent, unless another press is asking already. The mark, for
    # unmark_starting. It is a hash in the metadata, since every plain value there is sent to Stripe.
    method mark_starting ($db) {
        my $mark = $db->query( q{UPDATE payments SET metadata = COALESCE(metadata, '{}'::jsonb) || jsonb_build_object('starting',
                jsonb_build_object('mark', gen_random_uuid(), 'at', extract(epoch FROM clock_timestamp())))
             WHERE id = ? RETURNING metadata->'starting'->>'mark'}, $id )->array unless $self->is_starting($db);
        return $mark && $mark->[0];
    }

    # The ask that made $mark has ended without an intent.
    method unmark_starting ( $db, $mark ) {
        $db->query( q{UPDATE payments SET metadata = metadata - 'starting' WHERE id = ? AND metadata->'starting'->>'mark' = ?}, $id, $mark ) if defined $mark;
        return;
    }

    # Whether Stripe is being asked for this payment's intent at this moment. A mark of over two minutes is of a request that died:
    # none takes so long.
    method is_starting ($db) {
        return $db->query( 'SELECT 1 FROM payments p WHERE p.id = ? AND ' . __PACKAGE__->_starting_sql('p'), $id )->rows ? 1 : 0;
    }

    sub _starting_sql ( $class, $p ) {
        return "($p.stripe_payment_intent_id IS NULL AND ($p.metadata->'starting'->>'at')::float8 > extract(epoch FROM clock_timestamp()) - 120)";
    }

    # Whether this payment has an intent that is not known to be cancelled: it may be paid, now or later.
    method has_open_intent {
        return 0 unless defined $stripe_payment_intent_id;
        return ( ( $metadata // {} )->{cancelled_intent_id} // '' ) eq $stripe_payment_intent_id ? 0 : 1;
    }

    # Whether payment row $p is not paid and may be, as has_open_intent and is_starting say it of one payment.
    sub may_be_paid_sql ( $class, $p ) {
        my $starting = $class->_starting_sql($p);
        return "($p.status IN ('pending', 'processing', 'failed') AND ($starting OR $p.stripe_payment_intent_id IS NOT NULL
            AND $p.metadata->>'cancelled_intent_id' IS DISTINCT FROM $p.stripe_payment_intent_id))";
    }

    # Every failure before the request is dispatched carries this. Nothing
    # downstream of create_refund_async may use it.
    use constant REFUND_NOT_SENT => 'REFUND_NOT_SENT';

    # Did this failure happen before anything was sent to Stripe?
    #
    #   not_sent -- certain. No request was dispatched, so no money moved, and
    #               the runbook's list-refunds-before-issuing step is wasted.
    #   unknown  -- everything else. A Stripe error response and a response
    #               that was lost look the same from here, and both are
    #               reported as unknown rather than guessed at: claiming a
    #               refund failed when it succeeded invites a second one.
    sub classify_refund_failure ($class, $err) {
        my $marker = REFUND_NOT_SENT;
        return 'not_sent' if defined $err && $err =~ /\Q$marker\E/;
        return 'unknown';
    }

    # Stripe has not moved the money yet and may still fail: settled later by
    # refund.updated, and until then neither counted nor treated as done.
    sub refund_is_pending ( $class, $refund ) {
        return ( ( ref $refund eq 'HASH' ? $refund->{status} : undef ) // '' )
            =~ /\A(?:pending|requires_action)\z/ ? 1 : 0;
    }

    # The log is where an operator looks second; the row is where the runbook
    # looks first. Best-effort: a stamp that cannot be written must not turn a
    # refund failure into a second failure on top of it.
    # $key, when given, is the idempotency key of the refund that failed, so a
    # later ask that finds that refund made can clear this record.
    method record_refund_failure ($db, $err, $key = undef) {
        $db = $db->db if $db isa Registry::DAO;

        my $record = {
            classification => __CLASS__->classify_refund_failure($err),
            message        => "$err",
            at             => time(),
            ( defined $key ? ( idempotency_key => $key ) : () ),
        };

        eval {
            $db->query(
                q{UPDATE payments
                     SET metadata = COALESCE(metadata, '{}'::jsonb) || ?::jsonb
                   WHERE id = ?},
                encode_json( { refund_last_failure => $record } ), $id
            );
            1;
        } or warn "could not record refund failure on payment $id: $@";

        return $record;
    }

    # The refunds Stripe has of this payment, newest first.
    method refunds_at_stripe ($db) {
        return $self->stripe_client->list_refunds_async( { payment_intent => $stripe_payment_intent_id, limit => 100 } )
            ->then( sub ($list) { $list->{data} // [] } );
    }

    # Among $shown (what refunds_at_stripe gave), the refund that Registry itself asked for under $key and that did not fail, or undef.
    sub made_under ( $class, $shown, $key ) {
        return ( grep { ( ( $_->{metadata} // {} )->{asked_as} // '' ) eq $key && ( $_->{status} // '' ) !~ /\A(?:failed|canceled)\z/ } @$shown )[0];
    }

    # Records $made, the refund asked under $key whose answer was lost, as if Stripe answered now.
    method take_answer ( $db, $made, $key ) {
        $self->_apply_refund_result( $db, $made, $made->{amount}, 'requested_by_customer', 0, $key );
    }

    # What the error of a refund that an admin seems to have made already begins with; the rest of it is for the admins.
    use constant MADE_BY_HAND => 'MADE_BY_HAND';

    # Looks at Stripe before a refund is asked under $key again. Stripe forgets a key after a day, and the same ask would
    # then be a second refund: one that is there is recorded. When there is another that Registry did not make,
    # since $since and not among the ids @$known, it rejects, because that may be the same money.
    method look_before_asking_again ( $db, $key, $since, $known ) {
        my $class = __CLASS__;    # in the callbacks below it would be read off their first argument
        return Mojo::Promise->resolve->then( sub { $self->refunds_at_stripe($db) } )->catch( sub ($error) {
            die REFUND_NOT_SENT . ": Stripe's refunds of payment $id could not be read: $error";
        } )->then( sub ($shown) {
            if ( my $made = $class->made_under( $shown, $key ) ) { return $self->take_answer( $db, $made, $key ) }
            my @others = $self->refunds_by_hand( $db, $since, $known, $shown );
            die REFUND_NOT_SENT . ' ' . MADE_BY_HAND . ': Stripe has ' . $class->refund_words(@others)
                . " on this payment that Registry did not make. Registry stopped so as not to pay twice.\n" if @others;
            return;
        } );
    }

    # The refunds of this payment that Registry did not make, since $since (epoch) and without the ids @$known, each
    # { id, cents, date }: those Stripe has reported, and those among $shown, what refunds_at_stripe gave, if it could be asked.
    method refunds_by_hand ( $db, $since, $known, $shown = undef ) {
        my $own = $db->query( q{SELECT coalesce(metadata->'recorded_refunds', '{}') || coalesce(metadata->'pending_refunds', '{}') FROM payments WHERE id = ?}, $id )
            ->expand->array->[0];
        my %skip = map { $_ => 1 } keys %$own, @$known;
        my %found;
        for my $refund ( ( $shown // [] )->@* ) {
            my $about = $refund->{metadata} // {};
            if ( $about->{asked_as} || $about->{payment_id} || ( $refund->{status} // '' ) !~ /\A(?:succeeded|pending|requires_action)\z/ ) { $skip{ $refund->{id} } = 1; next }
            next if ( $refund->{created} // 0 ) < $since;
            $found{ $refund->{id} } = { id => $refund->{id}, cents => $refund->{amount}, date => Mojo::Date->new( $refund->{created} )->to_datetime =~ s/T.*//r };
        }
        # A lost dispute is recorded in the same table, and is no refund.
        $found{ $_->{id} } //= $_ for $db->query( q{
            SELECT stripe_refund_id AS id, sum(amount_cents)::int AS cents, to_char(min(recorded_at) AT TIME ZONE 'UTC', 'YYYY-MM-DD') AS date
              FROM entitlement_refunds WHERE payment_id = ? AND recorded_at >= to_timestamp(?) AND stripe_refund_id !~ '^d[up]_'
             GROUP BY stripe_refund_id }, $id, $since )->hashes->each;
        return sort { $a->{date} cmp $b->{date} || $a->{id} cmp $b->{id} } grep { !$skip{ $_->{id} } } values %found;
    }

    # Those refunds in words: "a refund of $30.00 (2026-12-28, re_1)".
    sub refund_words ( $class, @refunds ) { join ' and ', map { sprintf 'a refund of $%.2f (%s, %s)', $_->{cents} / 100, @$_{qw( date id )} } @refunds }

    # Records the refund $ask of a change, { entitlement_id, idempotency_key }, as made with $refund_id, of $cents,
    # although an admin made it. In the caller's transaction. A report of it that came first was shared among all the
    # bookings of the payment, and is this one's alone.
    method record_by_hand ( $db, $ask, $refund_id, $cents ) {
        require Registry::DAO::Entitlement;
        $db->query( 'SELECT 1 FROM payments WHERE id = ? FOR UPDATE', $id );
        $self->_apply_refund_result( $db, { id => $refund_id, status => 'succeeded' }, $cents, 'requested_by_customer', 0, $ask->{idempotency_key} );
        $db->query( 'DELETE FROM entitlement_refunds WHERE payment_id = ? AND stripe_refund_id = ?', $id, $refund_id );
        Registry::DAO::Entitlement->find( $db, { id => $ask->{entitlement_id} } )
            ->record_refund( $db, { amount_cents => $cents, stripe_refund_id => $refund_id, payment_id => $id } );
        return;
    }

    # Stripe reports refund $refund_id of $cents. When an admin said that they made one of that much, and Stripe could
    # not be asked for it then, this is it: it takes the place of the admin's word. True when it did.
    sub take_as_by_hand ( $class, $db, $payment_id, $refund_id, $cents ) {
        my $word = $db->query( q{
            SELECT r.stripe_refund_id FROM entitlement_refunds r
             WHERE r.payment_id = ? AND r.amount_cents = ? AND starts_with(r.stripe_refund_id, 'by_hand:') LIMIT 1 }, $payment_id, $cents )->array or return 0;
        $db->query( 'UPDATE entitlement_refunds SET stripe_refund_id = ? WHERE payment_id = ? AND stripe_refund_id = ?', $refund_id, $payment_id, $word->[0] );
        $db->query( q{
            UPDATE payments SET metadata = jsonb_set( metadata, '{recorded_refunds}', (metadata->'recorded_refunds') - ?::text
                       || jsonb_build_object(?::text, metadata->'recorded_refunds'->?::text) )
             WHERE id = ? }, $word->[0], $refund_id, $word->[0], $payment_id );
        return 1;
    }

    method refund_async ($db, $args = {}) {
        # Every sibling opens with this. refund_async did not, and round 3 added
        # a raw $db->query here -- Registry::DAO::query returns a plain hashref,
        # so a DAO handle (which WorkflowProcessor passes straight through) threw
        # method-not-found inside the workflow step's ->catch, where it is a
        # silent warn and no refund.
        $db = $db->db if $db isa Registry::DAO;

        # A retry (a drop whose step died after Stripe paid) of a refund already
        # recorded under this key gets that refund back. The guards below would
        # refuse it, because the payment already reflects it. Only a succeeded
        # refund is ever recorded there, so 'succeeded' is what was recorded.
        # refund_last_failure is left alone: only a non-increment (drop) refund
        # is recorded, and recording it cleared the slot, so a failure here now
        # is a sibling's on the same cart -- still owed, and this moved no money.
        if ( my $key = $args->{idempotency_key} ) {
            my $done = $db->query( q{
                SELECT r.key AS id, 'succeeded' AS status
                  FROM payments, jsonb_each_text(metadata->'recorded_refunds') r
                 WHERE payments.id = ? AND r.value = ?}, $id, $key )->hash;
            if ($done) {
                # A failure stamped by a racing ask of this same refund (Stripe's
                # 409 "key in use") is stale: the refund was made.
                $db->query( q{UPDATE payments SET metadata = metadata - 'refund_last_failure'
                               WHERE id = ? AND metadata->'refund_last_failure'->>'idempotency_key' = ?}, $id, $key );
                return Mojo::Promise->resolve($done);
            }
        }

        # Still pending under this key: resending replays "pending" inside
        # Stripe's 24h key window, and past it creates a second real refund.
        if ( my $key = $args->{idempotency_key} ) {
            my $held = $db->query( q{
                SELECT p.key AS id, 'pending' AS status
                  FROM payments, jsonb_each(metadata->'pending_refunds') p
                 WHERE payments.id = ? AND p.value->>'key' = ?}, $id, $key )->hash;
            return Mojo::Promise->resolve($held) if $held;
        }

        # Marked, because what an operator needs to know first is whether any
        # money can have moved, and for these it certainly cannot: the request
        # is never dispatched. Classifying on a marker rather than on wording --
        # Stripe's or ours -- keeps that answer from turning on a message
        # somebody reworded.
        die REFUND_NOT_SENT . ": Cannot refund a payment with status '$status'"
            unless __CLASS__->_refundable_status($status);
        die REFUND_NOT_SENT . ": No Stripe payment intent ID"
            unless $stripe_payment_intent_id;

        # Read fresh: the object may predate a settled increment.
        my $fresh = $db->query(
            'SELECT refunded_cents, refund_owed_cents FROM payments WHERE id = ?', $id
        )->hash // {};
        my $refunded = $fresh->{refunded_cents} // 0;
        # With no amount, return what is left, not the whole charge again (005 8a).
        my $refund_cents = $args->{amount_cents} // $amount_cents - $refunded;
        my $reason = $args->{reason} // 'requested_by_customer';

        # Stripe refuses these too, after the request, where it reads as unknown.
        die REFUND_NOT_SENT . ": Refund of $refund_cents cents on payment $id is not positive\n"
            unless $refund_cents > 0;

        # Stripe would refuse it too, but only after the request went out.
        # Capacity debt is money already owed back on this charge, so it counts
        # against what is left -- except for an increment, which IS that debt.
        my $owed = $args->{increment} ? 0 : $fresh->{refund_owed_cents} // 0;
        die REFUND_NOT_SENT . ": Refund of $refund_cents cents would take payment $id "
          . "past its $amount_cents captured cents ($refunded already refunded, "
          . "$owed owed)\n"
            if $refunded + $owed + $refund_cents > $amount_cents;

        # Refused BEFORE the money moves. An earlier version of this guard sat
        # in _apply_refund_result, which runs inside create_refund_async's
        # ->then -- so it fired after Stripe had already paid, recorded nothing,
        # and the ->catch below rewrote it as "Refund failed". That tells the
        # caller no money moved when it did, and the direct path sends no
        # idempotency key, so the retry it invites is a second real refund.
        #
        # Writing a terminal status over a refund_pending row would take it out
        # of both the runbook's queue and _refundable_status, stranding the
        # outstanding increments where nobody can find them.
        unless ( $args->{idempotency_key} ) {
            my $owed = $db->query(
                'SELECT refund_owed_cents FROM payments WHERE id = ?', $id
            )->hash->{refund_owed_cents} // 0;
            die REFUND_NOT_SENT . ": Cannot issue a direct refund while $owed "
              . "cents of capacity debt is outstanding on payment $id\n" if $owed;
        }

        # stripe_client refuses too, but unmarked; this says no money moved.
        die REFUND_NOT_SENT . ": payment $id has no seller Stripe account\n"
            unless ref $metadata eq 'HASH' && $metadata->{stripe_account_id};

        return $self->stripe_client->create_refund_async({
            payment_intent => $stripe_payment_intent_id,
            amount         => $refund_cents,
            reason         => $reason,
            # Which entitlement the refund is for, so Stripe's report of it
            # can be applied to that entitlement alone.
            ( map { ( "metadata[$_]" => $args->{metadata}{$_} ) } sort keys %{ $args->{metadata} // {} } ),
            $args->{idempotency_key}
                ? ( _idempotency_key => $args->{idempotency_key} ) : (),
        })->then(sub ($refund) {
            # A key replayed inside Stripe's window answers with the refund's
            # first response, "pending", for a refund refund.updated already failed.
            my $failed = $db->query( q{SELECT metadata->'failed_refunds'->>?::text AS status
                FROM payments WHERE id = ?}, $refund->{id}, $id )->hash->{status};
            die "Stripe refund $refund->{id} on payment $id is $failed\n" if $failed;
            # Told, not inferred. This used to read the presence of an
            # idempotency key as "this is a capacity increment", because at the
            # time only increments carried one. They are two independent
            # decisions -- whether settle_refund_increment owns the status, and
            # whether a retry is safe -- and a direct refund that wants
            # idempotency (a dropped seat, #286) was silently accounted as an
            # increment, so refunded_cents never moved and the ledger denied a
            # refund the bank had made.
            $self->_apply_refund_result( $db, $refund, $refund_cents, $reason,
                $args->{increment} ? 1 : 0, $args->{idempotency_key} );
            # Recorded as such above; the caller's failure branch keeps it owed.
            die "Stripe refund $refund->{id} on payment $id is $refund->{status}\n"
                if ( $refund->{status} // '' ) =~ /\A(?:failed|canceled)\z/;
            return $refund;
        })->catch(sub ($error) {
            die "Refund failed: $error";
        });
    }

    # Returning the platform's fee: the exception to keeping it on a refund
    # (005), applied by the platform tenant's admin. The charge is the seller's,
    # so its fee id is read through the seller-bound client; the fee is the
    # platform's, so it is read and refunded on an unbound one. A fee refund
    # sent is recorded later, from application_fee.refunded; a fee Stripe shows
    # already returned in full is recorded here, and nothing is sent.
    method refund_platform_fee_async ($db, $args = {}) {
        $db = $db->db if $db isa Registry::DAO;
        die REFUND_NOT_SENT . ": No Stripe payment intent ID\n"
            unless $stripe_payment_intent_id;
        die REFUND_NOT_SENT . ": payment $id has no seller Stripe account\n"
            unless ref $metadata eq 'HASH' && $metadata->{stripe_account_id};

        # The exception is a term of the platform offer version stamped on the
        # payment, read backwards: a version whose refund policy has none, or
        # a payment with no stamp, keeps its fee.
        my $policy = eval { $self->stamped_platform_terms($db)->{refund_policy}{kind} } // 'none';
        die REFUND_NOT_SENT . ": payment $id was charged under a refund policy ($policy) with no "
          . "admin exception to return the platform fee\n"
            unless $policy eq 'keep_fee_with_admin_exception';

        my $asked = $args->{amount_cents};
        die REFUND_NOT_SENT . ": Fee refund of '$asked' cents on payment $id is not a positive whole number\n"
            if defined $asked && !( $asked =~ /\A[0-9]+\z/ && $asked > 0 );

        my $platform = Registry::Service::Stripe->from_env;
        my $charge_id;

        return $self->stripe_client->retrieve_payment_intent_async(
            $stripe_payment_intent_id, { 'expand[]' => 'latest_charge' }
        )->then(sub ($intent) {
            my $charge = $intent->{latest_charge};
            my $fee_id = ref $charge eq 'HASH' ? $charge->{application_fee} : undef;
            die REFUND_NOT_SENT . ": the charge for payment $id took no application fee\n"
                unless $fee_id;
            $charge_id = $charge->{id};
            return $platform->retrieve_application_fee_async($fee_id);
        })->then(sub ($fee) {
            my $plan = $self->platform_fee_refund_plan( $fee, $charge_id, $asked );
            if ( defined $plan->{differs} ) {
                require Registry::DAO::Notification;
                Registry::DAO::Notification->alert_platform( $db, 'Stripe and Registry disagree on a platform fee',
                    sprintf( 'Registry asked to return %.2f of the platform fee on payment %s, but Stripe took a fee of %.2f, so '
                        . 'at most that is returned. Check the application fee %s in Stripe.',
                        $asked / 100, $id, $plan->{differs} / 100, $fee->{id} ), { payment_id => $id } )
                    if Registry::DAO::Payment->claim_disagreement( $db, $id, 'platform_fee_disagreement_told' );
            }
            if ( defined $plan->{returned} ) {
                # As application_fee.refunded records it: the highest figure wins.
                $db->query( q{UPDATE payments
                     SET platform_fee_refunded_cents = GREATEST(COALESCE(platform_fee_refunded_cents, 0), ?)
                   WHERE id = ?}, $plan->{returned}, $id );
                return { already_returned_cents => $plan->{returned} };
            }
            return $platform->create_application_fee_refund_async( $fee->{id}, {
                amount => $plan->{send},
                $args->{idempotency_key}
                    ? ( _idempotency_key => $args->{idempotency_key} ) : (),
            } );
        });
    }

    # What returning $asked cents (undef: all that is left) of Stripe's $fee,
    # read from charge $charge_id, comes to: { send => cents }, or
    # { returned => cents } when none of it is left -- an earlier press, or a
    # return outside the workflow, already took it back. A request above what
    # is left is capped there, and one above the whole fee is cut the same way
    # and marked `differs` (Stripe's fee); a fee that is not this payment's is refused.
    method platform_fee_refund_plan ( $fee, $charge_id, $asked = undef ) {
        my $account = ref $metadata eq 'HASH' ? $metadata->{stripe_account_id} // '' : '';
        die REFUND_NOT_SENT . ": fee $fee->{id} is on charge '" . ( $fee->{charge} // '' )
          . "', not payment $id's charge '" . ( $charge_id // '' ) . "'\n"
            unless defined $charge_id && ( $fee->{charge} // '' ) eq $charge_id;
        die REFUND_NOT_SENT . ": fee $fee->{id} came from account '" . ( $fee->{account} // '' )
          . "', not payment $id's seller account '$account'\n"
            unless length $account && ( $fee->{account} // '' ) eq $account;
        # Stripe holds the fee: a request above it (Registry's record ran ahead) is cut to what Stripe
        # has left, never refused on every press, and flagged so the caller tells the platform.
        my %differs = defined $asked && $asked > $fee->{amount} ? ( differs => $fee->{amount} ) : ();

        my $left = $fee->{amount} - $fee->{amount_refunded};
        return { returned => $fee->{amount_refunded}, %differs } unless $left > 0;
        return { send => defined $asked && $asked < $left ? $asked : $left, %differs };
    }
}

1;