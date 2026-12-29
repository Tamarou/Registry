use 5.42.0;
use Object::Pad;

class Registry::DAO::Event :isa(Registry::DAO::Object) {
    use Carp         qw( carp );
    use DateTime;
    use Registry::DAO::Entitlement;
    use Registry::DAO::Location;


    field $id :param :reader;
    field $time :param :reader = undef;
    field $duration :param :reader = undef;
    field $location_id :param :reader = undef;
    field $project_id :param :reader = undef;
    field $teacher_id :param :reader = undef;
    field $metadata :param :reader = {};
    field $notes :param :reader = '';
    field $created_at :param :reader = undef;
    field $updated_at :param :reader = undef;
    field $min_age :param :reader = undef;
    field $max_age :param :reader = undef;
    field $capacity :param :reader = undef;

    sub table { 'events' }

    sub create ( $class, $db, $data ) {
        # Convert start_time/end_time to time/duration if needed
        if (exists $data->{start_time} && exists $data->{end_time}) {
            $data->{time} = $data->{start_time};
            # Calculate duration in minutes
            my $duration_obj = $data->{end_time} - $data->{start_time};
            $data->{duration} = int($duration_obj->in_units('minutes'));
            delete $data->{start_time};
            delete $data->{end_time};
        }
        
        # Handle JSON field encoding
        if (exists $data->{metadata} && ref $data->{metadata}) {
            $data->{metadata} = { -json => $data->{metadata} };
        }
        
        my $event = $class->SUPER::create( $db, $data );
        
        return $event;
    }

    method location ($db) {
        Registry::DAO::Location->find( $db, { id => $location_id } );
    }

    # Its start in its location's IANA time zone: { start => 'YYYY-MM-DD HH:MI',
    # date => 'YYYY-MM-DD', utc_offset => '+HH:MM', time_zone => name }. The
    # offset tells apart the two instants of a fall-back hour's one wall time.
    method local_start ($db) {
        $db = $db->db if $db isa Registry::DAO;
        my $row = $db->query( q{
            SELECT to_char(e.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD HH24:MI') AS start,
                   to_char(e.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD') AS date,
                   extract(epoch FROM (e.time AT TIME ZONE l.time_zone) - (e.time AT TIME ZONE 'UTC'))::int AS offset,
                   l.time_zone
              FROM events e JOIN locations l ON l.id = e.location_id
             WHERE e.id = ?
        }, $id )->hash;
        my $offset = delete $row->{offset};
        $row->{utc_offset} = sprintf '%s%02d:%02d', $offset < 0 ? '-' : '+', abs($offset) / 3600, abs($offset) % 3600 / 60;
        return $row;
    }

    method teacher ($db) {
        Registry::DAO::User->find( $db, { id => $teacher_id } );
    }

    # Note: Age and capacity constraints are now stored in metadata if needed
    # These constraints can be accessed via $self->metadata->{min_age}, etc.
    
    # Get the project (curriculum) associated with this event
    method project($db) {
        return unless $project_id;
        
        require Registry::DAO::Project;
        Registry::DAO::Project->find($db, { id => $project_id });
    }
    
    # Children holding units of its session or occurrence resource, as of
    # the day's start and whose offer records attendance, by name: each { entitlement_id, child_name, grade, mark }, where
    # mark is what has been recorded for this day (present, absent) or undef.
    method roster ($db) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Entitlement;
        my $held = Registry::DAO::Entitlement->held_at_start_sql( 'e', 'ev' );
        return $db->query( qq{
            SELECT e.id AS entitlement_id, fm.child_name, fm.grade, x.mark
              FROM events ev
              JOIN resources r ON r.id = ev.session_resource_id OR r.event_id = ev.id
              JOIN entitlements e ON $held
              JOIN offer_versions ov ON ov.id = e.offer_version_id
                                    AND ov.policies->'use'->>'kind' IN ('optional_attendance', 'makeup')
              JOIN family_members fm ON fm.id = e.holder_family_member_id
              LEFT JOIN entitlement_uses x ON x.entitlement_id = e.id AND x.event_id = ev.id
             WHERE ev.id = ? AND EXISTS (SELECT 1 FROM entitlement_units u WHERE u.entitlement_id = e.id AND u.resource_id = r.id)
             GROUP BY e.id, fm.child_name, fm.grade, x.mark
             ORDER BY fm.child_name, e.id
        }, $id )->hashes->to_array;
    }

    # How many children hold a place in event e's session or occurrence as of
    # the event's start, by the same rule as the roster.
    my $ENROLLED_COUNT = q{(
        SELECT count(DISTINCT x.id) FROM entitlement_units u
          JOIN resources r ON r.id = u.resource_id AND (r.id = e.session_resource_id OR r.event_id = e.id)
          JOIN entitlements x ON x.id = u.entitlement_id AND x.holder_family_member_id IS NOT NULL
           AND } . Registry::DAO::Entitlement->held_at_start_sql( 'x', 'e' ) . q{
    )};

    # Whether event e's register has a holder (the roster's rule), and the
    # same with a holder who has no mark for the day: what the attendance
    # check watches for.
    my $HOLDERS = q{
        FROM entitlement_units u
          JOIN resources r ON r.id = u.resource_id AND (r.id = e.session_resource_id OR r.event_id = e.id)
          JOIN entitlements x ON x.id = u.entitlement_id AND x.holder_family_member_id IS NOT NULL
           AND } . Registry::DAO::Entitlement->held_at_start_sql( 'x', 'e' ) . q{
          JOIN offer_versions ov ON ov.id = x.offer_version_id
           AND ov.policies->'use'->>'kind' IN ('optional_attendance', 'makeup')
    };
    my $HAS_HOLDER   = qq{EXISTS (SELECT 1 $HOLDERS)};
    my $HAS_UNMARKED = qq{EXISTS (SELECT 1 $HOLDERS
        WHERE NOT EXISTS (SELECT 1 FROM entitlement_uses m WHERE m.entitlement_id = x.id AND m.event_id = e.id))};

    # Get events for a teacher on a specific date
    sub get_teacher_events_for_date($class, $db, $teacher_id, $date, %opts) {
        my $results = $db->query(qq{
            SELECT
                e.id,
                e.time as start_time,
                e.duration,
                e.capacity,
                l.name as location_name,
                p.name as program_name,
                $ENROLLED_COUNT AS enrolled_count
            FROM events e
            JOIN locations l ON e.location_id = l.id
            JOIN projects p ON e.project_id = p.id
            WHERE e.teacher_id = ?
              AND DATE(e.time) = ?
            ORDER BY e.time
        }, $teacher_id, $date);

        return $results->hashes->to_array;
    }

    # Get upcoming events for a teacher (next N days)
    sub get_teacher_upcoming_events($class, $db, $teacher_id, $days, %opts) {
        my $end_date = DateTime->today->add(days => $days)->ymd;

        my $results = $db->query(qq{
            SELECT
                e.id,
                e.time as start_time,
                e.duration,
                e.capacity,
                l.name as location_name,
                p.name as program_name,
                $ENROLLED_COUNT AS enrolled_count
            FROM events e
            JOIN locations l ON e.location_id = l.id
            JOIN projects p ON e.project_id = p.id
            WHERE e.teacher_id = ?
              AND DATE(e.time) > CURRENT_DATE
              AND DATE(e.time) <= ?
            ORDER BY e.time
        }, $teacher_id, $end_date);

        return $results->hashes->to_array;
    }
    
    # Attendance monitoring methods for background jobs
    
    # Find events that started in the last 15 minutes whose register has an unmarked holder
    sub find_events_missing_attendance($class, $db) {
        my $sql = qq{
            SELECT 
                e.id,
                e.teacher_id,
                e.metadata->>'title' as title,
                e.time as start_time,
                e.time + (e.duration || ' minutes')::interval as end_time,
                l.name as location_name,
                p.name as program_name,
                $ENROLLED_COUNT AS enrolled_count
            FROM events e
            JOIN locations l ON e.location_id = l.id
            JOIN projects p ON e.project_id = p.id
            WHERE 
                -- Event started in the last 15 minutes
                e.time BETWEEN 
                    now() - interval '15 minutes' AND now()
                -- And a holder on its register has no mark
                AND $HAS_UNMARKED
            ORDER BY e.time DESC
        };
        
        return $db->query($sql)->hashes->to_array;
    }
    
    # Find events starting in the next 5 minutes
    sub find_events_starting_soon($class, $db) {
        my $sql = qq{
            SELECT 
                e.id,
                e.teacher_id,
                e.metadata->>'title' as title,
                e.time as start_time,
                e.time + (e.duration || ' minutes')::interval as end_time,
                l.name as location_name,
                p.name as program_name,
                $ENROLLED_COUNT AS enrolled_count
            FROM events e
            JOIN locations l ON e.location_id = l.id
            JOIN projects p ON e.project_id = p.id
            WHERE 
                -- Event starts in the next 5 minutes
                e.time BETWEEN 
                    now() AND now() + interval '5 minutes'
                -- And has holders on its register
                AND $HAS_HOLDER
            ORDER BY e.time ASC
        };
        
        return $db->query($sql)->hashes->to_array;
    }
    
    # The coming days of the bookings a parent pays for, for the next $days days,
    # soonest first: the day, start and end in the location's zone, how many of
    # the location's days away it is, and the mark taken for it, if any.
    sub get_upcoming_for_parent($class, $db, $parent_id, $days = 7) {
        $db = $db->db if $db isa Registry::DAO;
        $days = 7 unless defined $days && $days =~ /\A\d{1,3}\z/;

        # One row for each child and day, however many seats or bookings reach it.
        my $events = $db->query(q{
            SELECT * FROM (
                SELECT DISTINCT ON (fm.id, ev.id)
                       ev.id AS event_id, ev.time AS at,
                       to_char(ev.time AT TIME ZONE l.time_zone, 'Mon DD') AS date,
                       to_char(ev.time AT TIME ZONE l.time_zone, 'HH12:MI AM') AS start,
                       to_char((ev.time + ev.duration * interval '1 minute') AT TIME ZONE l.time_zone, 'HH12:MI AM') AS finish,
                       (ev.time AT TIME ZONE l.time_zone)::date - (now() AT TIME ZONE l.time_zone)::date AS days_away,
                       coalesce(ev.metadata->>'session_title', r.name) AS session_name, l.name AS location_name,
                       l.address_info AS location_address,
                       fm.child_name, x.mark AS attendance_status
                  FROM entitlements e
                  JOIN family_members fm ON fm.id = e.holder_family_member_id AND fm.family_id = ?
                  JOIN entitlement_units u ON u.entitlement_id = e.id
                  JOIN resources r ON r.id = u.resource_id
                  JOIN events ev ON ev.session_resource_id = r.id OR ev.id = r.event_id
                  JOIN locations l ON l.id = ev.location_id
                  LEFT JOIN entitlement_uses x ON x.entitlement_id = e.id AND x.event_id = ev.id
                 WHERE e.payer_user_id = ? AND e.state = 'active'
                   AND ev.time >= now() AND ev.time <= now() + make_interval(days => ?)
                 ORDER BY fm.id, ev.id, (x.mark IS NULL), r.name
            ) days ORDER BY at, child_name, event_id
        }, $parent_id, $parent_id, $days)->expand->hashes->to_array;
        $_->{location_address} = Registry::DAO::Location->address_line( $_->{location_address} // {} ) for @$events;
        return $events;
    }

    # What only a day's list reads, per event: the last day of its session, which tells one from another that is alike
    # until then, the marks taken and whether it has a register.
    my $ATTENDANCE_COLUMNS = qq{,
                (SELECT to_char(max(d.time AT TIME ZONE dl.time_zone), 'YYYY-MM-DD') FROM events d JOIN locations dl ON dl.id = d.location_id
                  WHERE d.session_resource_id = e.session_resource_id) AS session_last_day,
                (SELECT count(*) FROM entitlement_uses x WHERE x.event_id = e.id) AS attendance_taken,
                (SELECT count(*) FROM entitlement_uses x WHERE x.event_id = e.id AND x.mark = 'present') AS present_count,
                (SELECT count(*) FROM entitlement_uses x WHERE x.event_id = e.id AND x.mark = 'absent') AS absent_count,
                $HAS_HOLDER AS has_register};

    # Events on local date $date (YYYY-MM-DD) at their own locations, for the admin dashboard: when each starts and
    # ends in its location's zone, the children on its register (the roster's rule) and what has been marked.
    # attendance_status is completed once any mark is recorded, missing when the day has begun with a register
    # and no marks, no_register when nobody holds a place, and pending otherwise. teacher_id => $id keeps only
    # that teacher's events; to => $later ends the range on that local date, inclusive, and keeps each event's
    # local_date.
    sub get_events_for_date($class, $db, $date, %opt) {
        $db = $db->db if $db isa Registry::DAO;
        my $to = $opt{to} // $date;
        /\A\d{4}-\d\d-\d\d\z/ or die "not a date: $_\n" for $date, $to;

        my $results = $class->_events_between($db, $date, $to, $ATTENDANCE_COLUMNS, $opt{teacher_id});
        # One day's list needs no date; a range keeps each event's local_date.
        if ( $to eq $date ) { delete $_->{local_date} for @$results }

        for my $event (@$results) {
            delete $event->{session_last_day} unless defined $event->{session_last_day};    # an occurrence of a class has none
            $event->{attendance_status} =
                  $event->{attendance_taken} > 0       ? 'completed'
                : !$event->{has_register}              ? 'no_register'
                : $event->{start_time} < time()        ? 'missing'
                :                                        'pending';
        }

        return $results;
    }

    # Events on local dates $from to $to inclusive, each dated in its own location's zone:
    # [ { event_id, local_date, local_start, local_end, time_zone, event_name, session_name, program_name,
    # location_name, capacity, filled } ], by date and then start. filled is the children on its register (the roster's rule).
    sub in_range($class, $db, $from, $to) {
        $db = $db->db if $db isa Registry::DAO;
        /\A\d{4}-\d\d-\d\d\z/ or die "not a date\n" for $from, $to;
        return [ map { +{ $_->%{qw( event_id local_date local_start local_end time_zone event_name session_name program_name location_name capacity )},
                          filled => $_->{enrolled_count} } } $class->_events_between($db, $from, $to)->@* ];
    }

    # The events on local dates $from to $to inclusive with what the day's list and in_range both read, by local date then start.
    # $extra is more select-list columns, each led by a comma; $teacher_id, when defined, keeps only that teacher's events.
    sub _events_between($class, $db, $from, $to, $extra = '', $teacher_id = undef) {
        return $db->query(qq{
            SELECT
                e.id AS event_id,
                to_char(e.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD') AS local_date,
                EXTRACT(EPOCH FROM e.time)::bigint AS start_time,
                (EXTRACT(EPOCH FROM e.time) + e.duration * 60)::bigint AS end_time,
                to_char(e.time AT TIME ZONE l.time_zone, 'FMHH12:MI AM') AS local_start,
                to_char((e.time + e.duration * interval '1 minute') AT TIME ZONE l.time_zone, 'FMHH12:MI AM') AS local_end,
                l.time_zone,
                e.capacity,
                e.metadata->>'title' AS event_name,
                COALESCE(e.metadata->>'session_title', rs.name, ro.name) AS session_name,
                p.name AS program_name,
                l.name AS location_name,
                $ENROLLED_COUNT AS enrolled_count
                $extra
            FROM events e
            JOIN locations l ON l.id = e.location_id
            JOIN projects p ON p.id = e.project_id
            LEFT JOIN resources rs ON rs.id = e.session_resource_id
            LEFT JOIN resources ro ON ro.event_id = e.id
            WHERE (e.time AT TIME ZONE l.time_zone)::date BETWEEN ?::date AND ?::date
              AND (?::uuid IS NULL OR e.teacher_id = ?::uuid)
            ORDER BY (e.time AT TIME ZONE l.time_zone)::date, e.time, e.id
        }, $from, $to, $teacher_id, $teacher_id)->hashes->to_array;
    }

}
