# ABOUTME: AdminDashboard DAO for aggregating administrative dashboard data and statistics
# ABOUTME: Counts entitlements, sums payments per currency and buckets dates by each row's own location zone.
use 5.42.0;
use Object::Pad;

class Registry::DAO::AdminDashboard :isa(Registry::DAO::Object) {
    use DateTime;
    use List::Util qw( sum0 );
    use Registry::DAO::Entitlement;
    use Registry::DAO::EntitlementRequest;
    use Registry::DAO::Offer;
    use Registry::DAO::OfferVersion;
    use Registry::DAO::Payment;
    use Registry::DAO::Resource;
    use Registry::DAO::WaitlistEntry;

    sub table { 'admin_dashboard' } # This DAO doesn't map to a single table

    # The first event of an entitlement's units, as a join: its location's time zone and the session's name.
    # Every date the dashboard shows or buckets is read in this zone, never in a tenant-wide one.
    my sub first_event ($e) {
        return qq{
            JOIN LATERAL (
                SELECT l.time_zone, r.name AS session_name, ev.project_id
                  FROM entitlement_units u
                  JOIN resources r ON r.id = u.resource_id
                  JOIN events ev ON ev.id = r.event_id OR ev.session_resource_id = r.id
                  JOIN locations l ON l.id = ev.location_id
                 WHERE u.entitlement_id = $e
                 ORDER BY ev.time, ev.id
                 LIMIT 1
            ) z ON true
        };
    }

    # first_event for a row that may have no event, so it is kept with no zone.
    my sub first_event_if_any ($e) { first_event($e) =~ s/JOIN LATERAL/LEFT JOIN LATERAL/r }

    # What a booking has paid and been paid back, one row for each money movement, in the payment's own currency:
    #   - its share of the payment that created it (a settled payment's share, whatever refunds followed);
    #   - each settled instalment or change payment of its own, less any change fee Stripe took back;
    #   - each refund or lost dispute recorded against it, negative (Entitlement->take_back records both).
    # settled_at is when that payment settled. The bind values are the settled statuses, twice.
    my $MONEY = q{
        money AS (
            SELECT m.id AS entitlement_id, coalesce(upper(p.currency), 'USD') AS currency,
                   m.payment_share_cents AS cents, coalesce(p.completed_at, p.created_at) AS settled_at
              FROM entitlements m JOIN payments p ON p.id = m.payment_id
             WHERE p.status = ANY(?)
            UNION ALL
            SELECT p.entitlement_id, coalesce(upper(p.currency), 'USD'),
                   p.amount_cents - coalesce((SELECT sum(t.value::int)
                                                FROM jsonb_each_text(coalesce(p.metadata->'change_fee_taken', '{}')) t), 0),
                   coalesce(p.completed_at, p.created_at)
              FROM payments p
             WHERE p.entitlement_id IS NOT NULL AND p.status = ANY(?)
            UNION ALL
            SELECT r.entitlement_id, coalesce(upper(p.currency), 'USD'), -r.amount_cents, r.recorded_at
              FROM entitlement_refunds r
              JOIN entitlements m ON m.id = r.entitlement_id
              JOIN payments p ON p.id = coalesce(r.payment_id, m.payment_id)
        )
    };

    # Each entitlement and the entitlement it is now, once transfers have moved it on: a transferred booking's
    # money belongs to the place its successor holds.
    my $LINEAGE = q{
        lineage(id, head) AS (
            SELECT e.id, e.id FROM entitlements e
             WHERE NOT EXISTS (SELECT 1 FROM entitlements s WHERE s.transferred_from_entitlement_id = e.id)
            UNION ALL
            SELECT c.transferred_from_entitlement_id, l.head
              FROM lineage l JOIN entitlements c ON c.id = l.id
             WHERE c.transferred_from_entitlement_id IS NOT NULL
        )
    };

    my sub cents_list ($rows) { [ map { { currency => $_->{currency}, cents => 0 + $_->{cents} } } @$rows ] }

    # Money collected, refunded and kept (net) in each day, week (from Monday) or month, a figure for each currency
    # (never added across them), as [ { period_start => 'YYYY-MM-DD', collected, refunded, net } ] in date order. The
    # ledger is $MONEY: each movement belongs to the period its settled_at falls in, read in its booking's own studio
    # zone. Collected is the positive movements, refunded the negative ones (refunds and lost disputes, in the period
    # they were recorded, so a figure here is negative), net their sum. Give from and to (inclusive local dates), or
    # current => 1 for the period containing now. A period with no movement is absent.
    sub revenue_by_period ( $class, $db, %o ) {
        $db = $db->db if $db isa Registry::DAO;
        my $period = $o{period} // '';
        die "Unknown period '$period'\n" unless $period =~ /\A(?:day|week|month)\z/;    # interpolated below
        my $local = q{money.settled_at AT TIME ZONE z.time_zone};
        my ( $where, @bind ) = $o{current}
            ? ( "date_trunc('$period', $local) = date_trunc('$period', now() AT TIME ZONE z.time_zone)" )
            : ( "($local)::date BETWEEN ?::date AND ?::date", @o{qw( from to )} );
        my $settled = Registry::DAO::Payment->_settled_statuses;
        my $rows = $db->query( qq{
            WITH $MONEY
            SELECT date_trunc('$period', $local)::date::text AS period_start, money.currency,
                   coalesce(sum(money.cents) FILTER (WHERE money.cents > 0), 0)::bigint AS collected,
                   coalesce(sum(money.cents) FILTER (WHERE money.cents < 0), 0)::bigint AS refunded,
                   sum(money.cents)::bigint AS net
              FROM money } . first_event('money.entitlement_id') . qq{
             WHERE $where
             GROUP BY 1, 2
             ORDER BY 1, 2
        }, $settled, $settled, @bind )->hashes->to_array;
        my ( @periods, %at );
        for my $r (@$rows) {
            my $p = $at{ $r->{period_start} } //= do { push @periods, { period_start => $r->{period_start}, collected => [], refunded => [], net => [] }; $periods[-1] };
            push $p->{$_}->@*, { currency => $r->{currency}, cents => 0 + $r->{$_} } for qw( collected refunded net );
        }
        return \@periods;
    }

    # This month's revenue, a figure for each currency (never added across them): the net of the current month of
    # revenue_by_period, which holds the rules for what counts: a payment's cents (less a change fee Stripe took back),
    # refunds and lost disputes in the month they were recorded, and payments tied to a booking only, so the tenant's
    # own platform charges are not the studio's revenue. The studio's own time zone decides where the month starts.
    sub monthly_revenue ( $class, $db ) {
        # Studios in different zones can be in different months for a few hours, so more than one period may come back.
        my %net;
        $net{ $_->{currency} } += $_->{cents} for map { $_->{net}->@* } $class->revenue_by_period( $db, period => 'month', current => 1 )->@*;
        return [ map { { currency => $_, cents => $net{$_} } } sort keys %net ];
    }

    # Get overview statistics for admin dashboard
    sub get_overview_stats($class, $db) {
        $db = $db->db if $db isa Registry::DAO;

        # Bookings held for a child and in effect now: past due counts, ended does not. A make-up credit is not
        # one: it is a right to a seat, holding none until it is booked.
        my $units = q{EXISTS (SELECT 1 FROM entitlement_units u WHERE u.entitlement_id = e.id)};
        my $in_effect = Registry::DAO::Entitlement->in_effect_sql( 'e', q{tstzrange(now(), now(), '[]')} );
        my $active_enrollments = $db->query(
            "SELECT count(*) FROM entitlements e WHERE e.holder_family_member_id IS NOT NULL AND $units AND $in_effect"
        )->array->[0];

        my $active_programs = $db->select('projects', 'COUNT(*)')->array->[0] || 0;

        my $waitlist_entries = $db->select('waitlist_entries', 'COUNT(*)', {
            state => ['waiting', 'offered']
        })->array->[0] || 0;

        # Today is the date at each event's own location.
        my $todays_events = $db->query( q{
            SELECT count(*) FROM events ev JOIN locations l ON l.id = ev.location_id
             WHERE (ev.time AT TIME ZONE l.time_zone)::date = (now() AT TIME ZONE l.time_zone)::date
        } )->array->[0];

        return {
            active_enrollments => $active_enrollments,
            active_programs    => $active_programs,
            waitlist_entries   => $waitlist_entries,
            todays_events      => $todays_events,
            monthly_revenue    => $class->monthly_revenue($db),
            pending_requests   => scalar $class->pending_requests($db)->@*,
        };
    }

    # Every session (a resource whose days are events) with what the screens read of it: its program, the
    # location and zone of its first day, its first and last day as local dates (each day in its own zone), today's
    # local date there, its status from its days, the seats held now and the children still in its line.
    sub _sessions ( $class, $db, $project_id = undef ) {
        my $TITLE     = Registry::DAO::Resource->title_sql;
        my $in_effect = Registry::DAO::Entitlement->in_effect_sql( 'e', 'tstzrange(now(), NULL)' );
        return $db->query( qq{
            SELECT r.id, r.name, $TITLE AS title, r.capacity, d.project_id AS program_id, p.name AS program_name, p.status AS program_status,
                   d.location_name, d.time_zone, d.first_day, d.last_day,
                   to_char(now() AT TIME ZONE d.time_zone, 'YYYY-MM-DD') AS today, d.status,
                   (SELECT count(*) FROM entitlement_units u JOIN entitlements e ON e.id = u.entitlement_id
                     WHERE u.resource_id = r.id AND $in_effect) AS held,
                   (SELECT count(*) FROM waitlist_entries w
                     WHERE w.resource_id = r.id AND w.state IN ('waiting', 'offered')) AS waiting
              FROM resources r
              JOIN LATERAL (
                  SELECT (array_agg(ev.project_id ORDER BY ev.time))[1] AS project_id,
                         (array_agg(l.name ORDER BY ev.time))[1] AS location_name,
                         (array_agg(l.time_zone ORDER BY ev.time))[1] AS time_zone,
                         min(to_char(ev.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD')) AS first_day,
                         max(to_char(ev.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD')) AS last_day,
                         CASE WHEN bool_and(ev.status = 'published') THEN 'published'
                              WHEN bool_and(ev.status = 'closed') THEN 'closed' ELSE 'draft' END AS status
                    FROM events ev JOIN locations l ON l.id = ev.location_id
                   WHERE ev.session_resource_id = r.id
              ) d ON d.first_day IS NOT NULL
              JOIN projects p ON p.id = d.project_id
             WHERE ?::uuid IS NULL OR d.project_id = ?
             ORDER BY d.first_day, r.name, r.id
        }, ( $project_id ) x 2 )->hashes->to_array;
    }

    # Every in-studio occurrence (a resource that is one event) with its program, its local date (first_day,
    # in its location's zone) and today's local date there.
    sub _occurrences ( $class, $db, $project_id = undef ) {
        return $db->query( q{
            SELECT r.id, r.name, r.capacity, ev.project_id AS program_id, p.name AS program_name, p.status AS program_status,
                   l.time_zone, to_char(ev.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD"T"HH24:MI') AS local_start,
                   to_char(ev.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD') AS first_day,
                   to_char(now() AT TIME ZONE l.time_zone, 'YYYY-MM-DD') AS today
              FROM resources r
              JOIN events ev ON ev.id = r.event_id
              JOIN locations l ON l.id = ev.location_id
              JOIN projects p ON p.id = ev.project_id
             WHERE ?::uuid IS NULL OR ev.project_id = ?
             ORDER BY ev.time, r.name, r.id
        }, ( $project_id ) x 2 )->hashes->to_array;
    }

    # Today's local date at the studio's locations, the earliest and the latest: ( $min, $max ) as 'YYYY-MM-DD'. With
    # no location both are the database's current date.
    sub local_today_range ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT coalesce(min((now() AT TIME ZONE time_zone)::date), current_date)::text,
                   coalesce(max((now() AT TIME ZONE time_zone)::date), current_date)::text
              FROM locations
        } )->array->@*;
    }

    # The in-studio classes by program: [ { program_id, program_name, program_status, occurrence_count, total_capacity,
    # filled, waitlist_count, earliest_start, latest_start } ], the starts as local dates. $range is as for
    # program_overview: 'current' is an occurrence today at its location, 'upcoming' one not yet begun, 'all' every one.
    # filled is seats committed (booked, held or offered), waitlist_count the children in line or offered.
    sub class_overview ( $class, $db, $range = 'all' ) {
        $db = $db->db if $db isa Registry::DAO;
        my ( %program, @order );
        for my $o ( $class->_occurrences($db)->@* ) {
            next if $range eq 'current'  && $o->{first_day} ne $o->{today};
            next if $range eq 'upcoming' && $o->{first_day} le $o->{today};
            push @order, $o->{program_id} unless $program{ $o->{program_id} };
            push @{ $program{ $o->{program_id} } }, $o;
        }
        my @ids    = map { $_->{id} } map { @$_ } values %program;
        my $filled = Registry::DAO::Resource->committed_units_for( $db, \@ids );
        my $queued = Registry::DAO::WaitlistEntry->queued_counts( $db, \@ids );
        return [ map {
            my @occ = $program{$_}->@*;
            +{ program_id => $_, program_name => $occ[0]{program_name}, program_status => $occ[0]{program_status} // 'draft',
               occurrence_count => scalar @occ, total_capacity => sum0( map { $_->{capacity} // 0 } @occ ),
               filled => sum0( map { $filled->{ $_->{id} } } @occ ),
               waitlist_count => sum0( map { $queued->{ $_->{id} } } @occ ),
               earliest_start => ( sort map { $_->{first_day} } @occ )[0], latest_start => ( sort map { $_->{first_day} } @occ )[-1] }
        } sort { $program{$a}[0]{program_name} cmp $program{$b}[0]{program_name} || $a cmp $b } @order ];
    }

    # One program: its sessions (with their days as local dates) and its in-studio occurrences, each with capacity,
    # seats filled (committed_units) and children waiting, and its offers: the published, unsuperseded versions buying any
    # of its resources, by offer name. Without finances => 1 (it fails closed) a version has no currency or price_cents.
    # undef when this studio has no such program.
    sub program_detail ( $class, $db, $project_id, %o ) {
        $db = $db->db if $db isa Registry::DAO;
        my $finances = $o{finances} // 0;
        my $p = $db->select( 'projects', [qw( id name status )], { id => $project_id } )->hash or return undef;
        my @sessions    = $class->_sessions( $db, $p->{id} )->@*;
        my @occurrences = $class->_occurrences( $db, $p->{id} )->@*;
        my @ids         = map { $_->{id} } @sessions, @occurrences;
        my $filled      = Registry::DAO::Resource->committed_units_for( $db, \@ids );
        my $queued      = Registry::DAO::WaitlistEntry->queued_counts( $db, \@ids );
        my $seats       = sub ($r) { ( filled => $filled->{ $r->{id} }, waitlist => $queued->{ $r->{id} } ) };
        my %days;
        push $days{ $_->[0] }->@*, $_->[1] for $db->query( q{
            SELECT ev.session_resource_id, to_char(ev.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD') FROM events ev
              JOIN locations l ON l.id = ev.location_id WHERE ev.session_resource_id = ANY(?::uuid[]) ORDER BY ev.time, ev.id
        }, [ map { $_->{id} } @sessions ] )->arrays->each;
        my %offer_name;
        my $at = $db->query( q{SELECT to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')} )->array->[0];
        my %version;
        for my $r ( @sessions, @occurrences ) {
            $version{ $_->{version}->id } //= $_->{version} for Registry::DAO::OfferVersion->choosable_for( $db, $r->{id}, { at => $at } )->@*;
        }
        my %offer;
        push $offer{ $_->offer_id }->@*, $_ for sort { $a->version <=> $b->version } values %version;
        my @offers = sort { $a->{name} cmp $b->{name} || $a->{offer_id} cmp $b->{offer_id} } map {
            +{ offer_id => $_, name => $offer_name{$_} //= Registry::DAO::Offer->find( $db, { id => $_ } )->name,
               versions => [ map { +{ offer_version_id => $_->id, version => $_->version,
                                      ( $finances ? ( currency => uc $_->currency, price_cents => $_->price_cents ) : () ),
                                      conditions => [ map { $_->{kind} } $_->conditions->@* ] } } $offer{$_}->@* ] }
        } keys %offer;
        return {
            program_id => $p->{id}, name => $p->{name}, status => $p->{status} // 'draft', offers => \@offers,
            sessions => [ map {
                my $r = $_;
                +{ resource_id => $r->{id}, name => $r->{name}, first_day => $r->{first_day}, last_day => $r->{last_day},
                   days => $days{ $r->{id} } // [],
                   capacity => $r->{capacity}, $seats->($r) }
            } @sessions ],
            occurrences => [ map {
                +{ resource_id => $_->{id}, local_start => $_->{local_start}, time_zone => $_->{time_zone}, capacity => $_->{capacity}, $seats->($_) }
            } @occurrences ],
        };
    }

    # The seats and prices of what is on sale, its first day (a local date) from today to $o{through}, by first day:
    # [ { program_id, program_name, resource_id, name, kind => 'session'|'class', first_day, capacity, open_seats,
    # prices => [ { offer_name, offer_version_id, currency, price_cents, conditional, conditions, potential_cents } ] } ].
    # open_seats is capacity less committed_units, so a seat owed to an offered child is taken. A price is a current
    # version someone could still choose (not a closed early bird); conditional is 1 when it has any condition, which
    # only some buyers meet. potential_cents is open_seats times the price: what could come in, never summed across
    # currencies. Without finances => 1 no row carries prices.
    sub capacity_and_pricing ( $class, $db, %o ) {
        $db = $db->db if $db isa Registry::DAO;
        my $finances = $o{finances} // 0;    # fails closed: money only when asked for
        my %offer_name;
        my $at       = $db->query( q{SELECT to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')} )->array->[0];
        my @rows;
        for my $r ( ( map { +{ %$_, kind => 'session' } } $class->_sessions($db)->@* ),
                    ( map { +{ %$_, kind => 'class' } } $class->_occurrences($db)->@* ) ) {
            next unless $r->{first_day} ge $r->{today} && $r->{first_day} le $o{through};
            my $resource = Registry::DAO::Resource->find( $db, { id => $r->{id} } );
            next unless $resource->on_sale($db);
            my $open = $resource->capacity - $resource->committed_units($db);
            my $row  = { program_id => $r->{program_id}, program_name => $r->{program_name}, resource_id => $r->{id}, name => $r->{name},
                         kind => $r->{kind}, first_day => $r->{first_day}, capacity => $r->{capacity}, open_seats => $open };
            if ($finances) {
                $row->{prices} = [ map {
                    my $v = $_;
                    +{ offer_name => $offer_name{ $v->offer_id } //= Registry::DAO::Offer->find( $db, { id => $v->offer_id } )->name, offer_version_id => $v->id,
                       currency => uc $v->currency, price_cents => $v->price_cents, conditional => $v->conditions->@* ? 1 : 0,
                       conditions => [ map { $_->{kind} } $v->conditions->@* ], potential_cents => $open * $v->price_cents }
                } grep { $_->could_be_chosen( $db, $at ) }
                  map { $_->{version} } Registry::DAO::OfferVersion->choosable_for( $db, $r->{id}, { at => $at } )->@* ];
            }
            push @rows, $row;
        }
        return [ sort { $a->{first_day} cmp $b->{first_day} || $a->{name} cmp $b->{name} || $a->{resource_id} cmp $b->{resource_id} } @rows ];
    }

    # What each session has paid, by session id and then currency: a list for each, the money of the bookings
    # that hold its seats, less refunds and lost disputes (see $MONEY).
    sub _session_revenue ( $class, $db ) {
        my $settled = Registry::DAO::Payment->_settled_statuses;
        my %by_session;
        for my $row ( $db->query( qq{
            WITH RECURSIVE $LINEAGE, $MONEY
            SELECT u.resource_id, money.currency, sum(money.cents)::bigint AS cents
              FROM money
              JOIN lineage ON lineage.id = money.entitlement_id
              JOIN (SELECT DISTINCT entitlement_id, resource_id FROM entitlement_units) u ON u.entitlement_id = lineage.head
             GROUP BY u.resource_id, money.currency
             ORDER BY money.currency
        }, $settled, $settled )->hashes->each ) {
            push @{ $by_session{ $row->{resource_id} } }, $row;
        }
        return { map { $_ => cents_list( $by_session{$_} ) } keys %by_session };
    }

    # The programs and their sessions for the program overview: per session its capacity, seats held, children
    # waiting, revenue per currency and its days as local dates; per program the same totals. $range is
    # 'current' (a day today at the session's location), 'upcoming' (not yet begun) or 'all', which also lists
    # programs with no session. With finances => 0 no row carries a revenue key.
    sub program_overview ( $class, $db, $range = 'all', %opt ) {
        $db = $db->db if $db isa Registry::DAO;
        my $finances = $opt{finances} // 1;
        my $revenue  = $finances ? $class->_session_revenue($db) : {};
        my %program;
        for my $s ( $class->_sessions($db)->@* ) {
            next if $range eq 'current'  && !( $s->{first_day} le $s->{today} && $s->{last_day} ge $s->{today} );
            next if $range eq 'upcoming' && !( $s->{first_day} gt $s->{today} );
            $s->{revenue} = $revenue->{ $s->{id} } // [] if $finances;
            push @{ $program{ $s->{program_id} } }, $s;
        }

        my @programs = map {
            +{ program_id => $_->{id}, program_name => $_->{name}, program_status => $_->{status} // 'draft',
               sessions => $program{ $_->{id} } // [] }
        } grep { $range eq 'all' || $program{ $_->{id} } }
            $db->select( 'projects', [qw( id name status )], {}, 'name' )->hashes->each;

        for my $p (@programs) {
            my @sessions = $p->{sessions}->@*;
            my %money;
            for my $s (@sessions) { $money{ $_->{currency} } += $_->{cents} for ( $s->{revenue} // [] )->@* }
            $p->{session_count}      = scalar @sessions;
            $p->{active_enrollments} = sum0 map { $_->{held} } @sessions;
            $p->{total_capacity}     = sum0 map { $_->{capacity} // 0 } @sessions;
            $p->{waitlist_count}     = sum0 map { $_->{waiting} } @sessions;
            $p->{earliest_start}     = ( sort map { $_->{first_day} } @sessions )[0];
            $p->{latest_end}         = ( sort map { $_->{last_day} } @sessions )[-1];
            $p->{revenue}            = [ map { { currency => $_, cents => $money{$_} } } sort keys %money ] if $finances;
            $p->{utilization_rate}   = $p->{total_capacity}
                ? sprintf( '%.0f', $p->{active_enrollments} / $p->{total_capacity} * 100 ) : 0;
        }
        return \@programs;
    }

    # The refund and change requests waiting for an admin, oldest first, each with the link that opens it in the
    # entitlement-decision workflow. Opening the link decides nothing.
    sub pending_requests ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        return [ map { { %$_, decide_url => '/entitlement-decision?request_id=' . $_->{id} } }
            Registry::DAO::EntitlementRequest->pending($db)->@* ];
    }

    # The instalments still owed, past due first (failed, or due before today at the booking's own location),
    # then by due date: each with its booking, child, session and currency.
    sub outstanding_instalments ( $class, $db, %opt ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT p.id, p.entitlement_id, p.amount_cents, coalesce(upper(p.currency), 'USD') AS currency, p.status,
                   p.due_date, p.instalment_seq, p.instalment_count, p.error_message, p.user_id,
                   up.name AS payer_name, up.email AS payer_email, fm.child_name, z.session_name,
                   coalesce(p.status = 'failed' OR p.due_date < (now() AT TIME ZONE z.time_zone)::date, false) AS past_due
              FROM payments p
              JOIN entitlements e ON e.id = p.entitlement_id
              LEFT JOIN family_members fm ON fm.id = e.holder_family_member_id
              LEFT JOIN user_profiles up ON up.user_id = p.user_id
        } . first_event_if_any('e.id') . q{
             WHERE p.instalment_seq IS NOT NULL AND p.status IN ('pending', 'failed')
             ORDER BY past_due DESC, p.due_date, p.instalment_seq, p.id
             LIMIT ?
        }, $opt{limit} // 50 )->hashes->to_array;
    }

    # What is still owed, totalled by program, due month and currency: [ { program_id, program_name, due_month
    # => 'YYYY-MM', currency, cents, count, past_due_cents, past_due_count, failed_count } ]. The rows and the past due test are
    # outstanding_instalments'. The program is the project of the booking's first event; a booking with no event is
    # under program_id undef, 'Unscheduled'. No payer or child column is read.
    sub owed_instalment_totals ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT o.program_id, o.program_name, o.due_month, o.currency,
                   sum(o.amount_cents)::bigint AS cents, count(*)::int AS count,
                   coalesce(sum(o.amount_cents) FILTER (WHERE o.past_due), 0)::bigint AS past_due_cents,
                   (count(*) FILTER (WHERE o.past_due))::int AS past_due_count,
                   (count(*) FILTER (WHERE o.status = 'failed'))::int AS failed_count
              FROM (
                SELECT z.project_id AS program_id, coalesce(pr.name, 'Unscheduled') AS program_name,
                       to_char(p.due_date, 'YYYY-MM') AS due_month, coalesce(upper(p.currency), 'USD') AS currency,
                       p.amount_cents, p.status,
                       coalesce(p.status = 'failed' OR p.due_date < (now() AT TIME ZONE z.time_zone)::date, false) AS past_due
                  FROM payments p
                  JOIN entitlements e ON e.id = p.entitlement_id
        } . first_event_if_any('e.id') . q{
                  LEFT JOIN projects pr ON pr.id = z.project_id
                 WHERE p.instalment_seq IS NOT NULL AND p.status IN ('pending', 'failed')
              ) o
             GROUP BY 1, 2, 3, 4
             ORDER BY 2, 3, 4, 1
        } )->hashes->map( sub { +{ %$_, cents => 0 + $_->{cents}, past_due_cents => 0 + $_->{past_due_cents} } } )->to_array;
    }

    # The children waiting or offered a seat, by session and then place in line: each with who to contact, where
    # they stand and (when offered) when the offer ends, in the session's own zone. $state is all, waiting,
    # offered or urgent (an offer ending within a day).
    sub waitlist ( $class, $db, $state = 'all' ) {
        $db = $db->db if $db isa Registry::DAO;
        my %where = (
            all     => q{w.state IN ('waiting', 'offered')},
            waiting => q{w.state = 'waiting'},
            offered => q{w.state = 'offered'},
            urgent  => q{w.state = 'offered' AND h.expires_at < now() + interval '1 day'},
        );
        my $filter = $where{$state} // $where{all};
        my $rows = $db->query( qq{
            SELECT w.id, w.state, w.resource_id, fm.child_name, up.name AS parent_name, up.email AS parent_email,
                   r.name AS session_name, d.program_name, d.location_name, d.time_zone,
                   to_char(w.joined_at AT TIME ZONE d.time_zone, 'YYYY-MM-DD') AS joined_on,
                   to_char(w.offered_at AT TIME ZONE d.time_zone, 'Mon DD HH12:MI AM') AS offered_at_local,
                   to_char(h.expires_at AT TIME ZONE d.time_zone, 'Mon DD HH12:MI AM') AS expires_at_local,
                   coalesce(w.state = 'offered' AND h.expires_at < now() + interval '1 day', false) AS urgent
              FROM waitlist_entries w
              JOIN resources r ON r.id = w.resource_id
              JOIN family_members fm ON fm.id = w.family_member_id
              LEFT JOIN user_profiles up ON up.user_id = w.payer_user_id
              LEFT JOIN holds h ON h.id = w.hold_id
              LEFT JOIN LATERAL (
                  SELECT p.name AS program_name, l.name AS location_name, l.time_zone
                    FROM events ev JOIN locations l ON l.id = ev.location_id JOIN projects p ON p.id = ev.project_id
                   WHERE ev.session_resource_id = r.id OR ev.id = r.event_id
                   ORDER BY ev.time, ev.id LIMIT 1
              ) d ON true
             WHERE $filter
             ORDER BY r.name, w.joined_at, w.id
        } )->hashes->to_array;
        $_->{position} = Registry::DAO::WaitlistEntry->position( $db, $_->{id} ) for @$rows;
        return $rows;
    }

    # Sessions with nearly every seat held (over 90%) that are not over yet, fullest first.
    sub get_enrollment_alerts($class, $db) {
        $db = $db->db if $db isa Registry::DAO;
        my @full = sort { $b->{utilization_rate} <=> $a->{utilization_rate} }
            map  { +{ %$_, session_name => $_->{name}, enrolled_count => $_->{held}, utilization_rate => $_->{held} / $_->{capacity} * 100 } }
            grep { $_->{capacity} && $_->{held} / $_->{capacity} > 0.9 && $_->{last_day} ge $_->{today} }
            $class->_sessions($db)->@*;
        return [ @full[ 0 .. ( $#full < 4 ? $#full : 4 ) ] ];
    }

    # The children in line for each resource that has any: [ { program_name, resource_id, session_name, waiting,
    # offered, expiring_soon } ], the longest line first. Children's entries only (as WaitlistEntry->resources_waiting):
    # a studio-signup entry is held by a name and email, with no family member, and is never counted or read.
    # expiring_soon is an offer whose hold ends within a day.
    sub waitlist_counts($class, $db) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT p.name AS program_name, r.id AS resource_id, r.name AS session_name,
                   count(*) FILTER (WHERE w.state = 'waiting') AS waiting,
                   count(*) FILTER (WHERE w.state = 'offered') AS offered,
                   count(*) FILTER (WHERE w.state = 'offered' AND h.expires_at < now() + interval '1 day') AS expiring_soon
              FROM waitlist_entries w
              JOIN resources r ON r.id = w.resource_id
              LEFT JOIN holds h ON h.id = w.hold_id
              LEFT JOIN projects p ON p.id = (SELECT ev.project_id FROM events ev
                                               WHERE ev.session_resource_id = r.id OR ev.id = r.event_id
                                               ORDER BY ev.time, ev.id LIMIT 1)
             WHERE w.state IN ('waiting', 'offered') AND w.family_member_id IS NOT NULL
             GROUP BY r.id, r.name, p.name
             ORDER BY count(*) DESC, r.name, r.id
        } )->hashes->to_array;
    }

    # Get waitlist summary for admin dashboard: the ten longest lines of waitlist_counts.
    sub get_waitlist_summary($class, $db) {
        my @top = $class->waitlist_counts($db)->@*;
        return [ map { +{ session_name => $_->{session_name}, total_waiting => $_->{waiting} + $_->{offered},
                          offers_pending => $_->{offered}, expiring_soon => $_->{expiring_soon} } } @top[ 0 .. ( $#top < 9 ? $#top : 9 ) ] ];
    }

    # Get enrollment trends for charts: the bookings made for children, counted by the day each was made at its
    # own location.
    sub get_enrollment_trends($class, $db, $period) {
        $db = $db->db if $db isa Registry::DAO;
        my ($format, $start_date);

        if ($period eq 'week') {
            $format = 'YYYY-MM-DD';
            $start_date = DateTime->now->subtract(weeks => 2);
        } elsif ($period eq 'quarter') {
            $format = 'YYYY-"W"WW';
            $start_date = DateTime->now->subtract(months => 3);
        } else { # month
            $format = 'YYYY-"W"WW';
            $start_date = DateTime->now->subtract(months => 1);
        }

        my $results = $db->query( qq{
            SELECT to_char(e.created_at AT TIME ZONE z.time_zone, '$format') AS period, count(*) AS enrollments
              FROM entitlements e } . first_event('e.id') . q{
             WHERE e.holder_family_member_id IS NOT NULL AND e.created_at >= ?
             GROUP BY period
             ORDER BY period
        }, $start_date->ymd )->hashes->to_array;

        return {
            labels => [map { $_->{period} } @$results],
            data => [map { $_->{enrollments} } @$results],
            period => $period
        };
    }

    # Get export data for admin dashboard: enrollments are the children's bookings, each with what it has paid
    # (Entitlement->paid_cents: its place's price, refunds and lost disputes taken off); a booking transferred on
    # is listed as the one it became.
    # LEFT JOIN to user_profiles throughout, not JOIN: an export that silently omits rows is worse than one
    # with a blank name in it.
    # With finances => 0 the enrollments carry no paid_cents.
    sub get_export_data($class, $db, $export_type, %opt) {
        $db = $db->db if $db isa Registry::DAO;
        if ($export_type eq 'enrollments') {
            my $rows = $db->query( q{
                SELECT e.id, fm.child_name AS child, z.session_name AS session, o.name AS offer,
                       CASE WHEN e.state = 'active' AND e.past_due_since IS NOT NULL THEN 'past_due' ELSE e.state END AS state
                  FROM entitlements e
                  JOIN offers o ON o.id = e.offer_id
                  JOIN family_members fm ON fm.id = e.holder_family_member_id
            } . first_event_if_any('e.id') . q{
                 WHERE e.state <> 'transferred'
                   AND EXISTS (SELECT 1 FROM entitlement_units u WHERE u.entitlement_id = e.id)
                 ORDER BY e.created_at DESC, e.id
            } )->hashes->to_array;
            # shortcut: one paid_cents query per booking; fold into the SQL above if exports grow past a few thousand rows.
            return $rows unless $opt{finances} // 1;
            for my $row (@$rows) {
                my $e = Registry::DAO::Entitlement->find( $db, { id => delete $row->{id} } );
                $row->{paid_cents} = $e->paid_cents($db);
            }
            return $rows;
        } elsif ($export_type eq 'attendance') {
            return $db->query(q{
                SELECT x.mark, x.recorded_at,
                       ev.metadata->>'title' AS event_name,
                       to_char(ev.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD HH24:MI') AS event_time,
                       l.time_zone,
                       coalesce(ev.metadata->>'session_title', rs.name, ro.name) AS session_name,
                       fm.child_name,
                       up.name AS parent_name
                  FROM entitlement_uses x
                  JOIN events ev ON ev.id = x.event_id
                  JOIN locations l ON l.id = ev.location_id
                  LEFT JOIN resources rs ON rs.id = ev.session_resource_id
                  LEFT JOIN resources ro ON ro.event_id = ev.id
                  JOIN entitlements e ON e.id = x.entitlement_id
                  JOIN family_members fm ON fm.id = e.holder_family_member_id
                  LEFT JOIN user_profiles up ON up.user_id = coalesce(e.payer_user_id, fm.family_id)
                 ORDER BY x.recorded_at DESC, fm.child_name
            })->hashes->to_array;
        } elsif ($export_type eq 'waitlist') {
            return [ map { +{ $_->%{qw( child_name parent_name parent_email session_name program_name state position joined_on offered_at_local expires_at_local )} } }
                $class->waitlist($db)->@* ];
        }

        return [];
    }
}

1;
