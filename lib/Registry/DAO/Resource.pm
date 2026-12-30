# ABOUTME: A PriceOps resource: something a tenant controls access to.
# ABOUTME: Finite resources carry a capacity; unbounded ones are limited only by policy.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::Resource :isa(Registry::DAO::Object) {
    use DateTime;
    use Carp qw( croak );
    use List::Util qw( uniq );

    field $id :param :reader;
    field $name :param :reader;
    field $kind :param :reader;    # 'finite' or 'unbounded'
    field $capacity :param :reader = undef;
    field $event_id :param :reader = undef;    # the occurrence it is, if any
    field $waitlist :param :reader = { kind => 'none' };    # none, or a queue with offer_hold_hours
    field $limits :param :reader = [];    # everyone-limits on metered use; see registry.metering_limits_ok
    field $created_at :param :reader;

    sub table { 'resources' }

    # Registry's resource named $name exactly, or undef: the platform's rights are found by
    # name (registry-resource-names-unique), whichever schema $db is in.
    sub in_registry ( $class, $db, $name ) {
        $db = $db->db if $db isa Registry::DAO;
        my $row = $db->query( q{SELECT * FROM registry.resources WHERE name = ?}, $name )->expand->hash;
        return $row ? $class->new(%$row) : undef;
    }

    # The limit on metered use of $meter_key, or undef.
    method limit_for ($meter_key) { ( grep { $_->{meter} eq $meter_key } @$limits )[0] }

    # The operator's edit of how many a limit allows, in whole numbers.
    sub set_limit_units ( $class, $db, $resource_id, $meter_key, $units ) {
        $db = $db->db if $db isa Registry::DAO;
        croak 'no such resource' unless defined $resource_id && $resource_id =~ /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i;
        croak 'units must be a whole number, 0 or more' unless defined $units && $units =~ /\A[0-9]{1,9}\z/;
        $db->query( <<~'SQL', $units, $meter_key, $resource_id )->rows or croak "no limit on $meter_key to set";
            UPDATE resources SET limits = (
                SELECT jsonb_agg(CASE WHEN l->>'meter' = $2 THEN jsonb_set(l, '{units}', to_jsonb($1::int)) ELSE l END)
                  FROM jsonb_array_elements(limits) l )
             WHERE id = $3 AND limits @> jsonb_build_array(jsonb_build_object('meter', $2::text))
            SQL
    }

    # The finite resource that is occurrence $event_id, with the event's seats,
    # or its class's default seats when the event states none.
    sub for_occurrence ( $class, $db, $event_id ) {
        $db = $db->db if $db isa Registry::DAO;
        my $row = $db->query( q{
            INSERT INTO resources (name, kind, capacity, event_id)
            SELECT p.name || ' ' || e.time, 'finite', COALESCE(e.capacity, p.seats_per_occurrence), e.id
              FROM events e JOIN projects p ON p.id = e.project_id
             WHERE e.id = ?
            RETURNING *
        }, $event_id )->expand->hash;
        croak "no event $event_id here" unless $row;
        return $class->new(%$row);
    }

    # The most seats that a person may give a resource. The column holds twice that.
    use constant MAX_CAPACITY => 999_999_999;

    # Whether $text, as somebody typed it, is a number of seats: whole, and from 1 to MAX_CAPACITY.
    sub is_capacity ( $class, $text ) {
        return defined $text && !ref $text && $text =~ /\A[1-9][0-9]*\z/ && $text <= MAX_CAPACITY;
    }

    # A session: one finite resource of $data->{capacity} seats whose days are
    # its events, one event per date in $data->{days} (at least one), each at
    # $data->{start} (HH:MM) in the location's zone for $data->{minutes}.
    # $data->{start} may instead map weekdays (1 Monday to 7 Sunday) to their
    # own times; every day's weekday must then be in it. $data->{status}
    # (default published) is the status of every day. $data->{title} is the name
    # without the days, for a name that has them: title() gives it back. A start that does not
    # exist on a day (the spring DST gap) moves forward, by GenerateOccurrences'
    # rule. In list context also returns those days as [ { asked, local_start } ],
    # as that step reports them.
    sub create_session ( $class, $db, $data ) {
        $db = $db->db if $db isa Registry::DAO;
        my $starts  = $class->_starts( $db, $data );
        my $tx      = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my $session = $class->create( $db, {
            name     => $data->{name},
            kind     => 'finite',
            capacity => $data->{capacity},
            waitlist => { -json => $data->{waitlist} // { kind => 'none' } },
        } );
        my @shifted;
        for my $slot (@$starts) {
            push @shifted, { $slot->%{qw( asked local_start )} } if $slot->{shifted};
            $db->insert( 'events', {
                project_id => $data->{project_id}, location_id => $data->{location_id},
                teacher_id => $data->{teacher_id}, time => $slot->{instant}, duration => $data->{minutes},
                capacity   => $data->{capacity}, status => $data->{status} // 'published', session_resource_id => $session->id,
                ( length( $data->{title} // '' ) ? ( metadata => { -json => { session_title => $data->{title} } } ) : () ),
            } );
        }
        $tx->commit if $tx;
        return wantarray ? ( $session, \@shifted ) : $session;
    }

    # The session of the program at the location that meets at exactly the times that create_session would make of
    # $data, or undef. In a transaction it holds back whoever else asks this of the program until that ends.
    sub same_session ( $class, $db, $data ) {
        $db = $db->db if $db isa Registry::DAO;
        $db->query( 'SELECT 1 FROM projects WHERE id = ? FOR NO KEY UPDATE', $data->{project_id} );
        my $found = $db->query( q{
            SELECT session_resource_id FROM events
             WHERE project_id = ? AND location_id = ? AND session_resource_id IS NOT NULL
             GROUP BY session_resource_id HAVING array_agg(time ORDER BY time) = ?::timestamptz[] LIMIT 1
        }, $data->@{qw( project_id location_id )}, [ map { $_->{instant} } $class->_starts( $db, $data )->@* ] )->array;
        return $found ? scalar $class->find( $db, { id => $found->[0] } ) : undef;
    }

    # When each of a session's days starts, in the order of $data->{days}, as GenerateOccurrences->instant gives it
    # and with the local time that was asked. $data is that of create_session.
    sub _starts ( $class, $db, $data ) {
        require Registry::DAO::WorkflowSteps::GenerateOccurrences;
        croak 'a session has at least one day' unless ref $data->{days} eq 'ARRAY' && $data->{days}->@*;
        for my $start ( ref $data->{start} eq 'HASH' ? values $data->{start}->%* : $data->{start} ) {
            croak "the start time is a local time like 09:00, not '" . ( $start // '' ) . "'"
                unless ( $start // "" ) =~ /\A(?:[01]?[0-9]|2[0-3]):[0-5][0-9]\z/;
        }
        my $zone = $db->select( 'locations', 'time_zone', { id => $data->{location_id} } )->array
            or croak "no location $data->{location_id} here";
        return [ map {
            my $day   = $_;
            my $start = $data->{start};
            if ( ref $start eq 'HASH' ) {
                my ( $y, $m, $d ) = split /-/, $day;
                my $dow = DateTime->new( year => $y, month => $m, day => $d )->day_of_week;
                $start = $start->{$dow} // croak "no start time for weekday $dow ($day)";
            }
            my $asked = "$day $start";
            +{ asked => $asked, Registry::DAO::WorkflowSteps::GenerateOccurrences->instant( $db, $asked, $zone->[0] )->%* };
        } $data->{days}->@* ];
    }

    # What a session is called where its days stand beside it. A session whose name has its days in it, as those of
    # GenerateEvents have, keeps its title on each of its days (metadata->>'session_title'). Any other is called by its
    # name. $resources is what the query calls the resources.
    sub title_sql ( $class, $resources = 'r' ) {
        return "coalesce((SELECT min(titled.metadata->>'session_title') FROM events titled "
            . "WHERE titled.session_resource_id = $resources.id), $resources.name)";
    }

    # From when to when, in words: the first day and the last, or the one there is.
    sub range_words ( $class, $first, $last ) { return $first eq $last ? $first : "$first to $last" }

    # What a session is called where nothing else says when it is: its title with its days, whether its name has them
    # or not. What has no days is called by its name.
    method name_with_days ($db) {
        $db = $db->db if $db isa Registry::DAO;
        my $about = $db->query( 'SELECT ' . __PACKAGE__->title_sql . q{ AS title,
                   min(to_char(e.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD')) AS first_day,
                   max(to_char(e.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD')) AS last_day
              FROM resources r JOIN events e ON e.session_resource_id = r.id JOIN locations l ON l.id = e.location_id
             WHERE r.id = ? GROUP BY r.id
        }, $id )->hash or return $name;
        return "$about->{title}, " . __PACKAGE__->range_words( $about->@{qw( first_day last_day )} );
    }

    # Its days (events) as { id, time, duration }, in time order; none unless
    # it is a session.
    method session_days ($db) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->select( 'events', [qw( id time duration )], { session_resource_id => $id }, 'time' )
            ->hashes->to_array;
    }

    method is_session ($db) { !!$self->session_days($db)->@* }

    # Changes a session's seats and waitlist: $change->{capacity} (a whole
    # number of at least one, never below the units held now or later) and
    # $change->{waitlist} (none, or a queue with whole offer_hold_hours). What
    # is not given is left alone; a refusal writes nothing.
    method update_session_settings ( $db, $change ) {
        $db = $db->db if $db isa Registry::DAO;
        my %set;
        if ( exists $change->{capacity} ) {
            my $wanted = $change->{capacity};
            croak 'Capacity is a whole number of at least one.' unless defined $wanted && $wanted =~ /\A[1-9][0-9]*\z/;
            $set{capacity} = 0 + $wanted;
        }
        if ( exists $change->{waitlist} ) {
            my $w = $change->{waitlist};
            if ( ref $w eq 'HASH' && ( $w->{kind} // '' ) eq 'queue' ) {
                croak 'A waitlist holds an offer for a whole number of hours, from 1 to 9999.'
                    unless ( $w->{offer_hold_hours} // '' ) =~ /\A[1-9][0-9]{0,3}\z/;
                $set{waitlist} = { -json => { kind => 'queue', offer_hold_hours => 0 + $w->{offer_hold_hours} } };
            }
            elsif ( ref $w eq 'HASH' && ( $w->{kind} // '' ) eq 'none' ) {
                $set{waitlist} = { -json => { kind => 'none' } };
            }
            else { croak 'Choose no waitlist or a queue.' }
        }
        return $self unless %set;

        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my $locked = ref($self)->locked( $db, $id );    # a booking cannot take a seat while the floor is read
        if ( exists $set{capacity} ) {
            my $committed = $locked->committed_units($db);
            croak "Capacity cannot go below $committed, the seats already held or offered." if $set{capacity} < $committed;
        }
        if ( $set{waitlist} && $set{waitlist}{-json}{kind} eq 'none' ) {
            require Registry::DAO::WaitlistEntry;
            # Children in line would get no more offers, and the public could take the seat that is theirs.
            my $queued = Registry::DAO::WaitlistEntry->queued_count( $db, $id );
            croak sprintf 'The waitlist cannot be turned off while %d %s waiting or offered a seat.',
                $queued, $queued == 1 ? 'child is' : 'children are' if $queued;
        }
        my $row = $db->update( 'resources', \%set, { id => $id }, { returning => '*' } )->expand->hash;
        $tx->commit if $tx;
        return ref($self)->new(%$row);
    }

    # Lists or hides the session: every one of its days is published, or a draft.
    method set_session_published ( $db, $published ) {
        $db = $db->db if $db isa Registry::DAO;
        croak "$name ($id) has no days to publish" unless $self->is_session($db);
        $db->update( 'events', { status => $published ? 'published' : 'draft' }, { session_resource_id => $id } );
        return $self;
    }

    # published or closed when every one of its days is, and else draft: what the admin dashboard says of the session.
    method session_status ($db) {
        $db = $db->db if $db isa Registry::DAO;
        my $all = $db->query( 'SELECT DISTINCT status FROM events WHERE session_resource_id = ?', $id )->arrays->flatten;
        return $all->size == 1 && ( $all->first // '' ) =~ /\A(published|closed)\z/ ? $1 : 'draft';
    }

    # The programs its days belong to, by name: a session may span several.
    method session_projects ($db) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Project;
        return $db->query( q{
            SELECT p.* FROM projects p
             WHERE p.id IN (SELECT project_id FROM events WHERE session_resource_id = ?)
             ORDER BY p.name, p.id
        }, $id )->expand->hashes->map( sub { Registry::DAO::Project->new(%$_) } )->to_array;
    }

    # Whether a version of an offer in effect now sells it for money.
    method is_priced ($db) {
        $db = $db->db if $db isa Registry::DAO;
        return !!$db->query( q{
            SELECT 1 FROM offer_versions v
             WHERE v.published_at IS NOT NULL AND v.superseded_at IS NULL AND v.price_cents > 0
               AND (v.resource_id = ? OR EXISTS (SELECT 1 FROM offer_version_resources s
                                                  WHERE s.offer_version_id = v.id AND s.resource_id = ?))
             LIMIT 1
        }, $id, $id )->array;
    }

    # The sessions of program $project_id, by first day, then name.
    sub sessions_of ( $class, $db, $project_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT r.* FROM resources r
              JOIN (SELECT session_resource_id, min(time) AS first FROM events
                     WHERE project_id = ? AND session_resource_id IS NOT NULL GROUP BY session_resource_id) d
                ON d.session_resource_id = r.id
             ORDER BY d.first, r.name
        }, $project_id )->expand->hashes->map( sub { $class->new(%$_) } )->to_array;
    }

    # The resources whose occurrence or days belong to a project that
    # $resource_id's occurrence or days belong to (itself included), by first
    # day, then id: what a change's same_program covers.
    sub in_program_of ( $class, $db, $resource_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            WITH program AS (
                SELECT DISTINCT e.project_id FROM events e JOIN resources r ON r.id = ?
                 WHERE e.id = r.event_id OR e.session_resource_id = r.id
            )
            SELECT r.* FROM resources r JOIN events e ON e.id = r.event_id OR e.session_resource_id = r.id
             WHERE e.project_id IN (SELECT project_id FROM program)
             GROUP BY r.id ORDER BY min(e.time), r.id
        }, $resource_id )->expand->hashes->map( sub { $class->new(%$_) } )->to_array;
    }

    # Whether every one of @ids names a resource here with days: an
    # occurrence's event or a session's. None named is not.
    sub all_have_days ( $class, $db, @ids ) {
        $db = $db->db if $db isa Registry::DAO;
        my @distinct = uniq @ids or return 0;
        return $db->query( q{
            SELECT count(DISTINCT r.id) FROM resources r
              JOIN events e ON e.id = r.event_id OR e.session_resource_id = r.id
             WHERE r.id::text = ANY(?)
        }, \@distinct )->array->[0] == @distinct;
    }

    # The events it is: its occurrence's one, or a session's days. The one
    # WHERE every window and sale question reads them through.
    my $EVENTS = 'FROM events WHERE id = ? OR session_resource_id = ?';

    # Its start and end instants: an occurrence's, or from a session's first
    # day's start to its last day's end. The one place they are computed.
    method occurrence_window ($db) {
        $db = $db->db if $db isa Registry::DAO;
        my @window = $db->query( "SELECT min(time), max(time + duration * interval '1 minute') $EVENTS",
            $event_id, $id )->array->@*;
        croak "$name ($id) is neither an occurrence nor a session" unless defined $window[0];
        return @window;
    }

    # Whether a booking may take seats now: every one of its events is
    # published and the first is still to start. Coverage
    # (OfferVersion->covered_resources) ignores both, so the booking steps ask
    # this as well.
    method on_sale ($db) {
        $db = $db->db if $db isa Registry::DAO;
        return !!$db->query( "SELECT bool_and(status = 'published') AND clock_timestamp() < min(time) $EVENTS",
            $event_id, $id )->array->[0];
    }

    # The resource, its row locked until the caller's transaction ends: every
    # grant and hold takes this lock first, so capacity is read and claimed
    # with no other claim in between.
    #
    # The order in which one transaction locks rows, so that no two wait for each other:
    #   1. the workflow run
    #   2. the entitlement that a change moves (a make-up credit, which has no place yet, comes after its place)
    #   3. places: all it will need, by id (locked_in_order)
    #   4. a place's waitlist entries, and its holds
    #   5. offers: all it will need, by id (PublishOfferVersion, OfferVersion::with_offer_locked)
    #   6. an offer's version (OfferVersion->lock_on_sale, Entitlement->accept, publishing, taking off sale)
    # Leave out what you do not need, and never go back. Writing an entitlement locks no offer that anyone waits for, but
    # drafting a version locks the place that it names: whoever drafts in a transaction of their own locks the place first.
    # "places are locked before offers" in t/dao/offer-withdrawal.t races each pair: add yours there.
    sub locked ( $class, $db, $id ) {
        my $row = $db->query( 'SELECT * FROM resources WHERE id = ? FOR UPDATE', $id )->expand->hash;
        croak "no resource $id here" unless $row;
        return $class->new(%$row);
    }

    # Every resource of @ids locked, in id order and each once: the one rule for
    # a transaction claiming units of several, so two of them never deadlock.
    # Returns { id => resource }.
    sub locked_in_order ( $class, $db, @ids ) {
        my %once = map { $_ => 1 } @ids;
        return { map { $_ => $class->locked( $db, $_ ) } sort keys %once };
    }

    # Refuses $wanted units unless it is a whole number of at least one and
    # that many are free. Call it holding locked()'s lock.
    method claim ( $db, $wanted, $own_run = undef ) {
        croak "$name ($id) is unbounded: it has no units to hold" unless $kind eq 'finite';
        croak "a claim on $name ($id) holds at least one unit"
            unless defined $wanted && $wanted =~ /\A[1-9][0-9]*\z/;
        my $free = $self->free_units( $db, $own_run );
        croak sprintf '%s (%s) has %d of %d units free: %d asked for',
            $name, $id, $free, $capacity, $wanted
            if $wanted > $free;
    }

    # Unit numbers held by entitlements in effect now or later, by the one
    # in-effect rule: ended ones free theirs at once.
    method held_units ($db) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Entitlement;
        my $in_effect = Registry::DAO::Entitlement->in_effect_sql( 'e', 'tstzrange(now(), NULL)' );
        return $db->query( qq{
            SELECT u.unit FROM entitlement_units u JOIN entitlements e ON e.id = u.entitlement_id
             WHERE u.resource_id = ? AND $in_effect
             ORDER BY u.unit
        }, $id )->arrays->flatten->to_array;
    }

    # How many units are free right now: capacity less units held by
    # entitlements and by live holds (held and not yet lapsed), and by the
    # seat of an offered child whose hold ran out while their payment is still
    # pending or processing (their checkout may yet book it). $own_run, a run
    # id, leaves out that run's own seat, for the payer asking about it.
    method free_units ( $db, $own_run = undef ) {
        return $capacity - $self->committed_units( $db, $own_run );
    }

    # How many units are spoken for, for each of @$ids at once: { id => count }, 0 for one with nothing. The one
    # rule committed_units and free_units use, as one query: units held by entitlements in effect now or later,
    # live holds, and the seat of an offered child whose hold ran out while their payment is still pending.
    sub committed_units_for ( $class, $db, $ids, $own_run = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        return {} unless @$ids;
        require Registry::PriceOps::Hold;
        require Registry::DAO::Entitlement;
        require Registry::DAO::WaitlistEntry;
        my $in_effect = Registry::DAO::Entitlement->in_effect_sql( 'e', 'tstzrange(now(), NULL)' );
        my $live      = Registry::PriceOps::Hold->live_sql('holds');
        my $dead      = Registry::PriceOps::Hold->live_sql('h');
        my $mine      = Registry::PriceOps::Hold->live_sql('l');    # the offered child's own line already counts its seat
        my $paid      = Registry::DAO::WaitlistEntry->paying_sql('w');
        return { map { @$_ } $db->query( qq{
            SELECT ids.id,
                   (SELECT count(*) FROM entitlement_units u JOIN entitlements e ON e.id = u.entitlement_id
                     WHERE u.resource_id = ids.id AND $in_effect)
                 + (SELECT coalesce(sum(units), 0) FROM holds WHERE resource_id = ids.id AND $live)
                 + (SELECT count(*) FROM waitlist_entries w JOIN holds h ON h.id = w.hold_id
                     WHERE w.resource_id = ids.id AND w.state = 'offered' AND NOT $dead AND h.state <> 'converted'
                       AND w.workflow_run_id IS DISTINCT FROM ?::uuid
                       AND NOT EXISTS (SELECT 1 FROM workflow_runs rr JOIN holds l
                                         ON l.id::text = rr.data->'cart_holds'->>(w.family_member_id::text || ':' || w.resource_id::text)
                                        WHERE rr.id = w.workflow_run_id AND ($mine OR l.state = 'converted'))
                       AND $paid) AS committed
              FROM unnest(?::uuid[]) AS ids(id)
        }, $own_run, $ids )->arrays->each };
    }

    # How many units are spoken for: capacity less the free ones, so booked
    # units, live holds and offered seats being paid for all count.
    method committed_units ( $db, $own_run = undef ) { $self->committed_units_for( $db, [$id], $own_run )->{$id} }

    # What a public visitor may take: the free units, or none while any child
    # waits in its line, so a freed seat goes to the queue's offer first.
    method free_for_public ($db) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::WaitlistEntry;
        return ( ( $waitlist // {} )->{kind} // '' ) eq 'queue' && Registry::DAO::WaitlistEntry->waiting_count( $db, $id )
            ? 0 : $self->free_units($db);
    }
}

1;
