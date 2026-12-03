# ABOUTME: A child's place in a session resource's waitlist: a first-come queue ordered by joined_at, then id.
# ABOUTME: Entries move waiting -> offered -> accepted or lapsed, or leave; each move is from its legal predecessor only.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WaitlistEntry :isa(Registry::DAO::Object) {
    use Registry::DAO::Entitlement;
    use Registry::DAO::Resource;

    field $id :param :reader;
    field $resource_id :param :reader;
    field $family_member_id :param :reader;
    field $payer_user_id :param :reader;
    field $joined_at :param :reader;
    field $state :param :reader;    # waiting, offered, accepted, lapsed or left
    field $hold_id :param :reader = undef;
    field $workflow_run_id :param :reader = undef;
    field $offered_at :param :reader = undef;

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
                event_name => $session->{name}, location_name => $session->{location},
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

    method accept ($db) { $self->move( $db, 'accepted', ['offered'] ) }
    method lapse ($db)  { $self->move( $db, 'lapsed',   ['offered'] ) }
    method leave ($db)  { $self->move( $db, 'left',     [ 'waiting', 'offered' ] ) }
}

1;
