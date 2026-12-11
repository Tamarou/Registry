# ABOUTME: A child's place in a session resource's waitlist: a first-come queue ordered by joined_at, then id.
# ABOUTME: Entries move waiting -> offered -> accepted or lapsed, or leave; each move is from its legal predecessor only.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WaitlistEntry :isa(Registry::DAO::Object) {
    use Registry::DAO::Entitlement;
    use Registry::DAO::Resource;
    use Registry::DAO::Payment;
    use Registry::DAO::WorkflowRun;
    use Carp qw( croak );
    use Mojo::Promise;
    use Digest::SHA qw( sha256_hex );
    use Crypt::URandom qw( urandom );
    use Registry::DAO::MeteringEvent;

    # A payment's own length of hold: the payment step extends a hold to twice
    # this at most, so an offer's long window is neither shortened nor stretched.
    my $LIFETIME_MINUTES = 15;
    my $PAYMENT_WINDOW_MINUTES = 30;    # the payment step's own window for a pay page left open

    field $id :param :reader;
    field $resource_id :param :reader;
    field $family_member_id :param :reader = undef;    # none for a signup entry: it has name and email instead
    field $payer_user_id :param :reader = undef;
    field $joined_at :param :reader;
    field $state :param :reader;    # waiting, offered, accepted, lapsed or left
    field $hold_id :param :reader = undef;
    field $workflow_run_id :param :reader = undef;
    field $offered_at :param :reader = undef;
    # A studio signup entry's: the person waiting, known only by email.
    field $name :param :reader = undef;
    field $email :param :reader = undef;
    field $studio_name :param :reader = undef;
    field $place_day :param :reader = undef;    # the day whose place the offer holds
    field $offer_expires_at :param :reader = undef;
    field $offer_token_hash :param :reader = undef;
    field $tenant_id :param :reader = undef;    # the studio it became

    sub table { 'waitlist_entries' }

    sub refuse ($why) { Registry::DAO::Entitlement::Refused->throw("$why\n") }

    # Puts $data->{family_member_id} at the back of $data->{resource_id}'s
    # line, paid for by $data->{payer_user_id}. Refused unless the resource
    # keeps a queue, or while the child is already waiting or offered there.
    sub join ( $class, $db, $data ) {
        $db = $db->db if $db isa Registry::DAO;
        my $kind = $db->query( q{SELECT waitlist->>'kind' FROM resources WHERE id = ?}, $data->{resource_id} )
            ->array;
        refuse("resource $data->{resource_id} keeps no waitlist") unless $kind && $kind->[0] eq 'queue';
        my $row = $db->query( q{
            INSERT INTO waitlist_entries (resource_id, family_member_id, payer_user_id) VALUES (?, ?, ?)
            ON CONFLICT (resource_id, family_member_id) WHERE state IN ('waiting', 'offered') DO NOTHING
            RETURNING *
        }, @$data{qw( resource_id family_member_id payer_user_id )} )->hash;
        refuse("child $data->{family_member_id} is already in line for $data->{resource_id}") unless $row;
        return $class->new(%$row);
    }

    # join, for a family choosing to wait: in one transaction, the entry and the
    # waitlist_joined email naming its position. A child already in line is
    # not joined or told again: undef.
    sub join_and_tell ( $class, $db, $data ) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        # Joins on one session take turns, so each is told its own place.
        Registry::DAO::Resource->locked( $db, $data->{resource_id} );
        my $entry = eval { $class->join( $db, $data ) };
        unless ($entry) {
            my $err = $@;
            die $err unless ref $err && $err->isa('Registry::DAO::Entitlement::Refused') && $err->message =~ /already in line/;
            return undef;
        }
        $entry->tell_joined($db);
        $tx->commit if $tx;
        return $entry;
    }

    # Queues the email telling the payer where the child stands.
    method tell_joined ($db) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Notification;
        my ($session) = $db->query( q{
            SELECT r.name, (SELECT l.name FROM events e JOIN locations l ON l.id = e.location_id
                             WHERE e.session_resource_id = r.id ORDER BY e.time LIMIT 1) AS location,
                   (SELECT child_name FROM family_members WHERE id = ?) AS child
              FROM resources r WHERE r.id = ?
        }, $family_member_id, $resource_id )->hashes->@*;
        Registry::DAO::Notification->create( $db, {
            user_id => $payer_user_id, type => 'waitlist_joined', channel => 'email',
            subject => "You are on the waitlist: $session->{name}",
            message => 'We have added you to the waitlist.',
            metadata => { resource_id => $resource_id, child_id => $family_member_id, child_name => $session->{child},
                session_name => $session->{name}, location_name => $session->{location},
                position => __PACKAGE__->position( $db, $id ), nothing_charged => 1 },
        } );
    }

    # The first waiting entry in $resource_id's line, its row locked until the
    # caller's transaction ends; undef when nobody waits.
    sub next_waiting ( $class, $db, $resource_id ) {
        $db = $db->db if $db isa Registry::DAO;
        my $row = $db->query( q{
            SELECT * FROM waitlist_entries WHERE resource_id = ? AND state = 'waiting'
             ORDER BY joined_at, id LIMIT 1 FOR UPDATE
        }, $resource_id )->hash;
        return $row ? $class->new(%$row) : undef;
    }

    # Every waiting entry in $resource_id's line, in order, their rows locked
    # until the caller's transaction ends.
    sub waiting_entries ( $class, $db, $resource_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return map { $class->new(%$_) } $db->query( q{
            SELECT * FROM waitlist_entries WHERE resource_id = ? AND state = 'waiting' AND family_member_id IS NOT NULL
             ORDER BY joined_at, id FOR UPDATE
        }, $resource_id )->hashes->each;
    }

    # Tells the tenant's admins, once per resource, that $session has a free
    # seat no waiting child can buy.
    sub tell_stuck ( $class, $db, $session ) {
        require Registry::DAO::Notification;
        my $told = $db->query( q{SELECT 1 FROM notifications WHERE metadata->>'stuck_resource_id' = ? LIMIT 1},
            $session->id )->array;
        return if $told;
        Registry::DAO::Notification->alert_admins( $db,
            'A free seat has no one to take it: ' . $session->name,
            'A seat in ' . $session->name . ' is free, but no child waiting for it can buy any of its prices, '
              . 'so it has not been offered. Check the session\'s prices and conditions.',
            { stuck_resource_id => $session->id } );
    }

    # Entry $entry_id's place in its line, from 1; undef unless it is waiting.
    sub position ( $class, $db, $entry_id ) {
        $db = $db->db if $db isa Registry::DAO;
        # No row unless it is waiting.
        my $row = $db->query( q{
            SELECT count(*) FROM waitlist_entries e JOIN waitlist_entries o
                ON o.resource_id = e.resource_id AND o.state = 'waiting'
               AND (o.joined_at, o.id) <= (e.joined_at, e.id)
             WHERE e.id = ? AND e.state = 'waiting'
            HAVING count(*) > 0
        }, $entry_id )->array;
        return $row ? $row->[0] : undef;
    }

    sub waiting_count ( $class, $db, $resource_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{SELECT count(*) FROM waitlist_entries WHERE resource_id = ? AND state = 'waiting'},
            $resource_id )->array->[0];
    }

    # How many children are in line or offered a seat on the resource.
    sub queued_count ( $class, $db, $resource_id ) { $class->queued_counts( $db, [$resource_id] )->{$resource_id} }

    # queued_count for each of @$ids at once: { id => count }, 0 for a resource nobody waits for.
    sub queued_counts ( $class, $db, $ids ) {
        $db = $db->db if $db isa Registry::DAO;
        return {} unless @$ids;
        return { map { @$_ } $db->query( q{
            SELECT ids.id, count(w.id) FROM unnest(?::uuid[]) AS ids(id)
              LEFT JOIN waitlist_entries w ON w.resource_id = ids.id AND w.state IN ('waiting', 'offered')
             GROUP BY ids.id
        }, $ids )->arrays->each };
    }

    # Moves it to $to, setting %$set, only from one of @$from and where %$where
    # also holds: a stale or repeated move changes nothing and is refused.
    method move ( $db, $to, $from, $set = {}, $where = {} ) {
        $db = $db->db if $db isa Registry::DAO;
        my $row = $db->update( 'waitlist_entries', { %$set, state => $to },
            { %$where, id => $id, state => { -in => $from } }, { returning => '*' } )->hash;
        refuse("waitlist entry $id is not @$from, or not as asked, so it cannot become $to") unless $row;
        return blessed($self)->new(%$row);
    }

    # A seat held by $hold for checkout run $run is offered to it: refused
    # unless that hold is on its session and was placed for that run.
    method offer ( $db, $hold, $run ) {
        return $self->move( $db, 'offered', ['waiting'],
            { hold_id => $hold, workflow_run_id => $run, offered_at => \'clock_timestamp()' },
            { -bool => \[ q{EXISTS (SELECT 1 FROM holds h WHERE h.id = ? AND h.workflow_run_id = ?
                                AND h.resource_id = waitlist_entries.resource_id)}, $hold, $run ] } );
    }

    # From lapsed too: a family that paid after its offer lapsed, and was booked, took the offer up.
    method accept ($db) { $self->move( $db, 'accepted', [ 'offered', 'lapsed' ] ) }

    # A lapsed or declined offer gives its held seat back with the move, so the
    # next child can have it at once.
    method lapse ($db) { $self->_move_and_release( $db, 'lapsed', ['offered'] ) }
    method leave ($db) { $self->_move_and_release( $db, 'left',   [ 'waiting', 'offered' ] ) }

    method _move_and_release ( $db, $to, $from ) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx  = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my $row = $self->move( $db, $to, $from );
        $db->update( 'holds', { state => 'released' }, { id => $hold_id, state => 'held' } ) if defined $hold_id;
        $tx->commit if $tx;
        return $row;
    }

    # The entry offered to checkout run $run_id, if it is still offered.
    sub offered_to_run ( $class, $db, $run_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return $class->find( $db, { workflow_run_id => $run_id, state => 'offered' }, { -asc => 'id' } );
    }

    # The entry made for checkout run $run_id, offered or lapsed.
    sub offered_or_lapsed_for_run ( $class, $db, $run_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return $class->find( $db, { workflow_run_id => $run_id, state => { -in => [ 'offered', 'lapsed' ] } }, 'id' );
    }

    # The resources with a child waiting in line.
    sub resources_waiting ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{SELECT DISTINCT resource_id FROM waitlist_entries WHERE state = 'waiting' AND family_member_id IS NOT NULL ORDER BY resource_id} )
            ->arrays->flatten->to_array->@*;
    }

    # ---- The studio signup waitlist: people known only by email, waiting for one of a day's places.

    # The resource and its daily limit, refused unless it waits people when full.
    sub _signup_limit ( $class, $db, $resource_id ) {
        my $resource = Registry::DAO::Resource->find( $db, { id => $resource_id } );
        my $limit    = $resource && $resource->limit_for('tenant_signups');
        refuse("resource $resource_id keeps no signup waitlist") unless $limit && ( $limit->{when_full} // '' ) eq 'waitlist';
        return ( $resource, $limit );
    }

    # Puts a person at the back of the signup line and queues the email saying
    # so, to the bare address. undef when that email is already waiting or offered.
    sub join_signup ( $class, $db, $data ) {
        $db = $db->db if $db isa Registry::DAO;
        $class->_signup_limit( $db, $data->{resource_id} );
        # The form's whitespace is not part of a name or an address.
        $data = { %$data, map { $_ => ( $data->{$_} // '' ) =~ s/\A\s+|\s+\z//gr } qw( name email studio_name ) };
        refuse("$_ is needed to wait for a place") for grep { !length $data->{$_} } qw( name email studio_name );
        require Registry::DAO::Notification;
        refuse("'$data->{email}' is not one plain address") unless Registry::DAO::Notification::plain_address( $data->{email} );
        my $tx  = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my $row = $db->query( q{
            INSERT INTO waitlist_entries (resource_id, name, email, studio_name) VALUES (?, ?, ?, ?)
            ON CONFLICT (resource_id, lower(email)) WHERE state IN ('waiting', 'offered') AND email IS NOT NULL DO NOTHING
            RETURNING *
        }, @$data{qw( resource_id name email studio_name )} )->hash or return undef;
        my $entry = $class->new(%$row);
        require Registry::DAO::Notification;
        Registry::DAO::Notification->create( $db, {
            to_email => $entry->email, to_name => $entry->name, type => 'signup_waitlist_joined', channel => 'email',
            subject  => 'You are on the waitlist for a new studio place',
            message  => 'We have added you to the waitlist.',
            metadata => { studio_name => $entry->studio_name },
        } );
        $tx->commit if $tx;
        return $entry;
    }

    # The resources with a when_full waitlist limit and a signup entry waiting, or offered
    # (an offer left to lapse still has to be found when nobody waits behind it).
    sub limited_resources_waiting ( $class, $db ) { $class->_limited_resources( $db, 'waiting' ) }
    sub limited_resources_offered ( $class, $db ) { $class->_limited_resources( $db, 'offered' ) }

    sub _limited_resources ( $class, $db, $state ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT DISTINCT w.resource_id FROM waitlist_entries w JOIN resources r ON r.id = w.resource_id
             WHERE w.state = ? AND w.family_member_id IS NULL AND r.limits @> '[{"when_full": "waitlist"}]'
             ORDER BY w.resource_id
        }, $state )->arrays->flatten->to_array;
    }

    # Offers the day's free places to the oldest waiting, under the metering
    # lock, so two sweeps (or a sweep and a signup) never offer one place twice.
    # Returns the ids offered.
    sub offer_signup_places ( $class, $db, $resource_id ) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        Registry::DAO::MeteringEvent->lock_for( $db, $resource_id );
        my ($resource) = $class->_signup_limit( $db, $resource_id );
        my $left = Registry::DAO::MeteringEvent->remaining( $db, undef, $resource->name, {} ) // 0;
        my $day  = Registry::DAO::MeteringEvent->place_day( $db, $resource->name );
        my @offered;
        while ( $left-- > 0 and my $entry = $class->next_waiting( $db, $resource_id ) ) {
            push @offered, $class->_offer_signup( $db, $entry, $day )->id;
        }
        $tx->commit if $tx;
        return \@offered;
    }

    # Entry $entry waits no more: it holds $day's place for the limit's hours,
    # by a token only its email gets.
    sub _offer_signup ( $class, $db, $entry, $day ) {
        my ( $resource, $limit ) = $class->_signup_limit( $db, $entry->resource_id );
        my $token = unpack 'H*', urandom(32);
        my $offered = $entry->move( $db, 'offered', ['waiting'], {
            place_day => $day, offered_at => \'now()', offer_token_hash => sha256_hex($token),
            offer_expires_at => \[ 'now() + make_interval(hours => ?)', $limit->{offer_hold_hours} ],
        } );
        my ($deadline) = $db->query( q{SELECT to_char(offer_expires_at AT TIME ZONE ?, 'FMDay, FMMonth FMDD "at" FMHH12:MI AM')
                                         FROM waitlist_entries WHERE id = ?}, $limit->{period}{zone}, $offered->id )->array->@*;
        require Registry::DAO::Notification;
        require Registry::Utility::BaseDomain;
        Registry::DAO::Notification->create( $db, {
            to_email => $offered->email, to_name => $offered->name, type => 'signup_place_offered', channel => 'email',
            subject  => 'A place is open for ' . $offered->studio_name,
            message  => 'A place has opened up for you.',
            metadata => { studio_name => $offered->studio_name, deadline => "$deadline (New York time)",
                place_url => Registry::Utility::BaseDomain::tenant_url( 'registry', "/tenant-signup?place=$token" ) },
        } );
        return $offered;
    }

    # $day's place, given up or lapsed, goes to the oldest waiting with a fresh
    # hold; undef when nobody waits. The caller holds the metering lock.
    sub _pass_place ( $class, $db, $resource_id, $day ) {
        my $next = $class->next_waiting( $db, $resource_id ) or return undef;
        return $class->_offer_signup( $db, $next, $day );
    }

    # Lapses the offers past their hold, telling each person and passing the
    # place on. Returns the ids lapsed.
    sub lapse_signup_offers ( $class, $db, $resource_id ) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        Registry::DAO::MeteringEvent->lock_for( $db, $resource_id );
        require Registry::DAO::Notification;
        my @lapsed;
        for my $row ( $db->query( q{
                SELECT * FROM waitlist_entries WHERE resource_id = ? AND state = 'offered' AND family_member_id IS NULL
                   AND offer_expires_at <= now() ORDER BY offered_at, id FOR UPDATE
            }, $resource_id )->hashes->each ) {
            my $entry = $class->new(%$row)->move( $db, 'lapsed', ['offered'] );
            Registry::DAO::Notification->create( $db, {
                to_email => $entry->email, to_name => $entry->name, type => 'signup_place_lapsed', channel => 'email',
                subject  => 'Your place has lapsed', message => 'The place held for you has gone to the next person waiting.',
                metadata => { studio_name => $entry->studio_name },
            } );
            $class->_pass_place( $db, $resource_id, $entry->place_day );
            push @lapsed, $entry->id;
        }
        $tx->commit if $tx;
        return \@lapsed;
    }

    # The offered, unexpired entry whose token this is; undef for anything else.
    sub signup_place ( $class, $db, $token ) {
        $db = $db->db if $db isa Registry::DAO;
        return undef unless defined $token && length $token;
        my $row = $db->query( q{SELECT * FROM waitlist_entries WHERE offer_token_hash = ? AND state = 'offered' AND offer_expires_at > now()},
            sha256_hex($token) )->hash;
        return $row ? $class->new(%$row) : undef;
    }

    # The entry $id if it is still offered and unexpired, else undef: the place a run carries.
    sub held_signup_place ( $class, $db, $id ) {
        $db = $db->db if $db isa Registry::DAO;
        my $row = $db->query( q{SELECT * FROM waitlist_entries WHERE id::text = ? AND state = 'offered' AND family_member_id IS NULL AND offer_expires_at > now()},
            $id // '' )->hash;
        return $row ? $class->new(%$row) : undef;
    }

    # The person gives the place up: it passes at once to the next waiting
    # (returned, or undef).
    method decline_signup ($db) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        Registry::DAO::MeteringEvent->lock_for( $db, $resource_id );
        $self->move( $db, 'left', ['offered'] );
        my $next = blessed($self)->_pass_place( $db, $resource_id, $place_day );
        $tx->commit if $tx;
        return $next;
    }

    # The place is used by studio $studio_id; refused once the offer has lapsed or gone.
    method accept_signup ( $db, $studio_id ) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        Registry::DAO::MeteringEvent->lock_for( $db, $resource_id );
        my $row = $self->move( $db, 'accepted', ['offered'], { tenant_id => $studio_id }, { offer_expires_at => { '>' => \'now()' } } );
        $tx->commit if $tx;
        return $row;
    }

    # Offers the next waiting child the seat a session has free, if it has one
    # and a child waits: a session-checkout run made for the payer, at its
    # cart, with the seat held for it. The seat is held for the offer window
    # (offer_hold_hours) but recorded with a payment's own lifetime, so the
    # payment step's extension adds nothing to it. Returns the entry, now
    # offered, or undef.
    #
    # The session's lock comes first, as in every cart, and serializes
    # offers: a second caller finds the seat already held. The run made here
    # is new, so no cart holds it and nothing can wait on a run lock while
    # this holds the session's: runs lock before sessions, never the reverse.
    # The email is a notification row written with the offer, sent after commit.
    sub offer_next ( $class, $db, $resource_id ) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx      = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my $session = Registry::DAO::Resource->locked( $db, $resource_id );
        return undef unless ( ( $session->waitlist // {} )->{kind} // '' ) eq 'queue'
            && $session->on_sale($db) && $session->free_units($db) > 0;

        require Registry::DAO::WorkflowSteps::SessionCart;
        my $cart = 'Registry::DAO::WorkflowSteps::SessionCart';
        # The first child in line who can be offered the seat. One who already has
        # a place leaves the line; one who can buy no price stays where they are and
        # is passed over, so the child behind is not kept from a seat that sits free.
        my ( $entry, $line, $version, $plan, $waiting );
        for my $candidate ( $class->waiting_entries( $db, $resource_id ) ) {
            $waiting++;
            if ( $cart->has_place( $db, $candidate->family_member_id, $resource_id ) ) {
                $candidate->leave($db);
                $waiting--;
                next;
            }
            ( $version, $plan ) = $cart->offerable_line( $db, $resource_id, $candidate->family_member_id ) or next;
            $entry = $candidate;
            last;
        }
        unless ($entry) {
            $class->tell_stuck( $db, $session ) if $waiting;
            $tx->commit if $tx;
            return undef;
        }
        # The line the family pays: the version in effect at the offer, by the
        # plan the cart would preselect; later versions leave it be.
        $line = { family_member_id => $entry->family_member_id, resource_id => $resource_id,
                  offer_version_id => $version->id, payment_plan_id => $plan->{id} };

        require Registry::DAO::Workflow;
        require Registry::PriceOps::Hold;
        my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'session-checkout' } )
            or croak 'no session-checkout workflow to offer the seat through';
        # The parent must be able to take the seat: the run below is the system's, which always proceeds, but the
        # parent's own steps are gated. With no right to session-checkout left, offer nothing; the entry keeps waiting.
        my ($tenant_id) = $db->query('SELECT id FROM registry.tenants WHERE slug = current_schema()')->array->@*;
        unless ( ( Registry::DAO::Workflow->can_run( $db, $workflow, { tenant_id => $tenant_id, started_by => 'parent' } ) )[0] ) {
            $tx->commit if $tx;
            return undef;
        }
        # At its cart: the account and children steps are done.
        my $run = $workflow->new_run( $db, { system => 1, latest_step_id => $workflow->get_step( $db, { slug => 'children' } )->id } );
        my $key = CORE::join ':', $entry->family_member_id, $resource_id;
        my $hold = Registry::PriceOps::Hold->place( $db, {
            resource_id     => $resource_id,
            units           => 1,
            workflow_run_id => $run->id,
            expires_at      => \[ 'clock_timestamp() + make_interval(hours => ?)', $session->waitlist->{offer_hold_hours} ],
        } );
        $hold->record_lifetime( $db, $LIFETIME_MINUTES );
        # Its held seat for the child is the offer's, so the hold step keeps it.
        $run->update_data( $db, {
            user_id            => $entry->payer_user_id,
            __tenant_slug      => $db->query('SELECT current_schema()')->array->[0],
            selected_child_ids => [ $entry->family_member_id ],
            cart_lines         => [$line],
            cart_holds         => { $key => $hold->id },
            waitlist_entry_id  => $entry->id,
            offered_line       => $line,
        } );
        my $offered = $entry->offer( $db, $hold->id, $run->id );
        $offered->tell_offered( $db );
        $tx->commit if $tx;
        return $offered;
    }

    # The offered entries whose held seat has gone (lapsed or given back) and
    # that no paid checkout turned into a booking, each lapsed with its payer
    # told; their ids. Each is taken under its session's lock, the order
    # offer_next takes, and judged again there.
    sub lapse_expired ( $class, $db, $on_paid = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::PriceOps::Hold;
        my $live = Registry::PriceOps::Hold->live_sql('h');
        my $base = qq{w.state = 'offered' AND NOT $live AND h.state <> 'converted'};
        my $gone = "$base AND NOT " . $class->paying_sql('w');

        # A pay page opened and left leaves a pending payment and an open intent
        # at Stripe. Past the window, the intent is cancelled first, as the change
        # pay step does: one that succeeded meanwhile is settled and its run goes
        # on to book (never lapsed, nor its seat offered on), one still settling
        # is waited for, and only a cancelled one lets the offer lapse.
        my $owed  = $class->owed_payment_sql('r');
        my %kept;
        for my $stale ( $db->query( qq{SELECT w.id, w.workflow_run_id, p.id AS payment_id
                                         FROM waitlist_entries w JOIN holds h ON h.id = w.hold_id
                                         JOIN workflow_runs r ON r.id = w.workflow_run_id
                                         JOIN payments p ON p.id = $owed
                                        WHERE $base AND p.status = 'pending' AND r.data->'checkout_outcome' IS NULL
                                          AND p.updated_at <= now() - make_interval(mins => ?)
                                        ORDER BY w.offered_at, w.id}, $PAYMENT_WINDOW_MINUTES )->hashes->each ) {
            my @r;
            $class->retire_stale_payment_p( $db, $stale->{workflow_run_id}, $stale->{payment_id} )->then( sub (@v) { @r = @v } )->wait;
            my ( $kept, $paid, $run ) = @r;
            next unless defined $kept;
            if ($kept) {
                $kept{ $stale->{id} } = 1;
                $on_paid->( $run->id ) if $paid && $on_paid;
            }
        }

        # Paid, but its checkout never ran (the continue job failed): driven again, once, never
        # lapsed. A run whose job keeps failing is then left to that driver's own last-attempt alert.
        if ($on_paid) {
            for my $run_id ( $db->query( qq{SELECT w.workflow_run_id
                    FROM waitlist_entries w JOIN workflow_runs r ON r.id = w.workflow_run_id JOIN payments p ON p.id = $owed
                   WHERE w.state = 'offered' AND p.status = 'completed' AND r.data->'checkout_outcome' IS NULL
                     AND r.data->'checkout_requeued' IS NULL
                     AND p.updated_at <= now() - make_interval(mins => ?)}, $PAYMENT_WINDOW_MINUTES )->arrays->flatten->each ) {
                Registry::DAO::WorkflowRun->find( $db, { id => $run_id } )->update_data( $db, { checkout_requeued => 1 } );
                $on_paid->($run_id);
            }
        }

        my @lapsed;
        for my $due ( $db->query( qq{SELECT w.id, w.resource_id FROM waitlist_entries w JOIN holds h ON h.id = w.hold_id
                                      WHERE $gone ORDER BY w.offered_at, w.id} )->hashes->each ) {
            next if $kept{ $due->{id} };
            my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
            Registry::DAO::Resource->locked( $db, $due->{resource_id} );
            my $row = $db->query( qq{SELECT w.* FROM waitlist_entries w JOIN holds h ON h.id = w.hold_id
                                      WHERE w.id = ? AND $gone FOR UPDATE OF w}, $due->{id} )->hash or next;
            my $entry = $class->new(%$row);
            $entry->lapse($db);
            $entry->tell_lapsed($db);
            $tx->commit if $tx;
            push @lapsed, $entry->id;
        }
        return \@lapsed;
    }

    # A pay page left open past the window: cancels the payment's Stripe intent
    # and marks the payment cancelled. A promise of (0) once cancelled, or of
    # (1, $paid, $run) when the intent had already succeeded or could not be
    # cancelled (still settling): the payment then stands and checkout must
    # finish. Of nothing if the payment is gone.
    sub retire_stale_payment_p ( $class, $db, $run_id, $payment_id ) {
        my $payment = Registry::DAO::Payment->find( $db, { id => $payment_id } ) or return Mojo::Promise->resolve;
        my $cancel = sub { $db->query( q{UPDATE payments SET status = 'cancelled' WHERE id = ? AND status = 'pending'}, $payment->id ); 0 };
        return Mojo::Promise->resolve( $cancel->() ) unless defined $payment->stripe_payment_intent_id;
        my $run  = Registry::DAO::WorkflowRun->find( $db, { id => $run_id } );
        my $step = $run->workflow($db)->get_step( $db, { slug => 'payment' } );
        return $step->_retire_intent( $db, $run, $payment, 1 )->then(
            sub ($paid) { $paid ? ( 1, $paid, $run ) : $cancel->() },
            sub ($why)  { ( 1, 0, $run ) },
        );
    }

    # The payment a run's owed_payment_id names, as a uuid; null for anything else.
    sub owed_payment_sql ( $class, $run = 'r' ) {
        return qq{(CASE WHEN $run.data->>'owed_payment_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\$'
                        THEN ($run.data->>'owed_payment_id')::uuid END)};
    }

    # SQL true when entry $w's payer is paying now: the run's payment is
    # processing, or paid and not yet through checkout, or pending and touched
    # within the window. Past the window an unfinished pay page is abandoned. One rule for the lapse, the seat count and the next offer.
    sub paying_sql ( $class, $w = 'w' ) {
        my $owed = $class->owed_payment_sql('r');
        return qq{EXISTS (SELECT 1 FROM workflow_runs r JOIN payments p ON p.id = $owed
                           WHERE r.id = $w.workflow_run_id
                             AND ( p.status = 'processing'
                                OR ( p.status = 'completed' AND r.data->'checkout_outcome' IS NULL )
                                OR ( p.status = 'pending' AND p.updated_at > now() - interval '$PAYMENT_WINDOW_MINUTES minutes' ) ) )};
    }

    # The entry $id if $user_id is its payer; undef for anyone else's, or an id that is no entry's.
    sub find_for_payer ( $class, $db, $id, $user_id ) {
        return undef unless defined $id && defined $user_id
            && $id =~ /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i;
        return $class->find( $db, { id => $id, payer_user_id => $user_id }, 'id' );
    }

    # What a family sees of its entry: the facts the emails give, its place in
    # line while it waits, and whether its offer's payment is in flight.
    method summary ($db) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::PriceOps::Hold;
        # live: the offered seat is still held; a held seat past its end awaits the sweep.
        my $live = defined $hold_id && $db->query( q{SELECT } . Registry::PriceOps::Hold->live_sql('h') . q{ FROM holds h WHERE h.id = ?}, $hold_id )->array->[0];
        return { %{ $self->facts($db) // {} }, id => $id, state => $state, position => __PACKAGE__->position( $db, $id ),
                 paying => $self->paying($db), live => !!$live };
    }

    # The summaries of the entries $user_id pays for that are waiting or offered, oldest first,
    # in one query: each is summary's, with family_member_id.
    sub summaries_for_payer ( $class, $db, $user_id ) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::PriceOps::Hold;
        my $live   = Registry::PriceOps::Hold->live_sql('h');
        my $paying = $class->paying_sql('w');
        return $db->query( qq{
            SELECT w.id, w.state, w.family_member_id, r.name AS session, l.name AS location, fm.child_name AS child,
                   to_char(h.expires_at AT TIME ZONE l.time_zone, 'FMDay, FMMonth FMDD "at" FMHH12:MI AM')
                       || ' (' || l.time_zone || ')' AS deadline,
                   (SELECT count(*) FROM waitlist_entries o
                     WHERE o.resource_id = w.resource_id AND o.state = 'waiting' AND w.state = 'waiting'
                       AND (o.joined_at, o.id) <= (w.joined_at, w.id)) AS position,
                   coalesce($paying, false) AS paying, coalesce($live, false) AS live
              FROM waitlist_entries w
              JOIN resources r ON r.id = w.resource_id
              JOIN family_members fm ON fm.id = w.family_member_id
              LEFT JOIN LATERAL (SELECT lo.name, lo.time_zone FROM events e JOIN locations lo ON lo.id = e.location_id
                                  WHERE e.session_resource_id = r.id ORDER BY e.time LIMIT 1) l ON true
              LEFT JOIN holds h ON h.id = w.hold_id
             WHERE w.payer_user_id = ? AND w.state IN ('waiting', 'offered')
             ORDER BY w.joined_at, w.id
        }, $user_id )->hashes->map( sub {
            $_->{position} ||= undef;    # in line only while waiting, as position gives
            my $row = $_;
            $row->{$_} = !!$row->{$_} for qw( paying live );
            $row;
        } )->to_array;
    }

    # True when this entry's offer is being paid for (see paying_sql).
    method paying ($db) {
        $db = $db->db if $db isa Registry::DAO;
        return !!$db->query( q{SELECT 1 FROM waitlist_entries w WHERE w.id = ? AND } . __PACKAGE__->paying_sql('w'), $id )->array;
    }

    # The family gives the offered seat up: the entry leaves the line, its hold
    # is released and the next child is offered the seat, all at once. Returns
    # that next entry, or undef. Refused unless the entry is offered, and while
    # its payment is in flight (a family declining mid-payment would free a seat
    # it may yet be charged for). The session's lock comes first, as in
    # offer_next and lapse_expired, and the entry is judged again under it, so
    # a sweep at the same moment either lapses it first (this is then refused)
    # or finds it left; the seat is offered once either way.
    # decline, once a pay page left open past the window is retired: its Stripe
    # intent is cancelled first, as the sweep does, or the old tab could pay for
    # a seat this gives away. Paid or still settling, the payment stands and the
    # decline is refused so checkout finishes. A promise of the next entry (or
    # nothing), rejected with Refused when refused.
    # shortcut: a payer can start paying between the retire and decline's lock (the hold_for_charge to _charge gap); accepted, not fixed.
    method decline_p ($db) {
        $db = $db->db if $db isa Registry::DAO;
        my $stale = $state eq 'offered' && defined $workflow_run_id && $db->query( qq{
            SELECT p.id FROM workflow_runs r JOIN payments p ON p.id = } . __PACKAGE__->owed_payment_sql('r') . qq{
             WHERE r.id = ? AND p.status = 'pending' AND r.data->'checkout_outcome' IS NULL
               AND p.updated_at <= now() - make_interval(mins => ?)}, $workflow_run_id, $PAYMENT_WINDOW_MINUTES )->array;
        my $retired = $stale ? __PACKAGE__->retire_stale_payment_p( $db, $workflow_run_id, $stale->[0] ) : Mojo::Promise->resolve(0);
        return $retired->then( sub ( $kept = 0, @ ) {
            refuse('The payment for this offer is being processed, so it cannot be declined now.') if $kept;
            return $self->decline($db);
        } );
    }

    method decline ($db) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        Registry::DAO::Resource->locked( $db, $resource_id );
        my $row = $db->query( q{SELECT * FROM waitlist_entries WHERE id = ? FOR UPDATE}, $id )->hash;
        my $now = blessed($self)->new(%$row);
        refuse('There is no open offer for this child.') unless $now->state eq 'offered';
        refuse('The payment for this offer is being processed, so it cannot be declined now.') if $now->paying($db);
        $now->leave($db);
        my $next = blessed($self)->offer_next( $db, $resource_id );
        $tx->commit if $tx;
        return $next;
    }

    # What the offer and lapse emails say: session, location, child, and the
    # hold's expiry in the location's zone.
    method facts ($db) {
        return $db->query( q{
            SELECT r.name AS session, l.name AS location, fm.child_name AS child,
                   to_char(h.expires_at AT TIME ZONE l.time_zone, 'FMDay, FMMonth FMDD "at" FMHH12:MI AM')
                       || ' (' || l.time_zone || ')' AS deadline
              FROM resources r
              LEFT JOIN LATERAL (SELECT lo.name, lo.time_zone FROM events e JOIN locations lo ON lo.id = e.location_id
                                   WHERE e.session_resource_id = r.id ORDER BY e.time LIMIT 1) l ON true
              JOIN family_members fm ON fm.id = ?
              LEFT JOIN holds h ON h.id = ?
             WHERE r.id = ?
        }, $family_member_id, $hold_id, $resource_id )->hash;
    }

    # Queues the email giving the payer the offered seat's checkout link.
    method tell_offered ($db) {
        require Registry::DAO::Notification;
        require Registry::Utility::BaseDomain;
        my $facts = $self->facts($db);
        my $slug  = $db->query('SELECT current_schema()')->array->[0];
        Registry::DAO::Notification->create( $db, {
            user_id => $payer_user_id, type => 'waitlist_offered', channel => 'email',
            subject => "A place is open: $facts->{session}",
            message => 'A place has opened up for you.',
            metadata => { resource_id => $resource_id, child_id => $family_member_id, child_name => $facts->{child},
                session_name => $facts->{session}, location_name => $facts->{location}, deadline => $facts->{deadline},
                run_url => Registry::Utility::BaseDomain::tenant_url( $slug, "/session-checkout/$workflow_run_id/cart" ) },
        } );
    }

    # Queues the email telling the payer the offer has lapsed.
    method tell_lapsed ($db) {
        require Registry::DAO::Notification;
        my $facts = $self->facts($db);
        Registry::DAO::Notification->create( $db, {
            user_id => $payer_user_id, type => 'waitlist_lapsed', channel => 'email',
            subject => "Your offer has lapsed: $facts->{session}",
            message => 'The offered place has gone to the next child in line.',
            metadata => { resource_id => $resource_id, child_id => $family_member_id, child_name => $facts->{child},
                session_name => $facts->{session}, location_name => $facts->{location} },
        } );
    }
}

1;
