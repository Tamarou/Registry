use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::Message :isa(Registry::DAO::Object) {
    use Carp qw( croak );
    use Mojo::JSON qw( decode_json encode_json );
    use JSON::PP ();    # JSON::PP::true below
    use DateTime;
    
    field $id :param :reader;
    field $sender_id :param :reader;
    field $subject :param :reader;
    field $body :param :reader;
    field $message_type :param :reader;
    field $scope :param :reader;
    field $scope_id :param :reader;
    field $scheduled_for :param :reader;
    field $sent_at :param :reader;
    field $cancelled_at :param :reader = undef;
    field $created_at :param :reader;
    field $updated_at :param :reader;
    
    sub table { 'messages' }

    # The recipient type a family's messages carry, which every family reader reads by. A student is
    # family (ADR 008, decision 10): compose addresses whoever recipients_for finds, and a student who
    # holds a booking, whoever pays for it, is one of them, written with this type like any parent.
    # Each reader reads only the rows whose recipient is their own user id, in the schema $db is on,
    # so only this tenant's.
    our $FAMILY_RECIPIENT = 'parent';

    # Whom a tenant's program, session, location and tenant-wide messages reach
    # (registry.tenants.message_reach): the people paying, the attendees (holders with an account),
    # or both, the default. The widest first; a sender may narrow the tenant's reach for one message.
    our @REACHES       = qw( payers_and_attendees payers attendees );
    our $DEFAULT_REACH = 'payers_and_attendees';
    our %REACH_LABEL   = (
        payers_and_attendees => { name => 'The people paying and the attendees',
                                  help => 'Everyone paying for a booking, and everyone holding one who has an account. '
                                        . 'A child with no account of their own is reached through whoever pays.' },
        payers    => { name => 'The people paying',
                       help => 'Whoever pays for each booking. An attendee someone else pays for receives nothing.' },
        attendees => { name => 'The attendees',
                       help => 'Whoever holds each booking and has an account. A booking held by someone with no account, '
                             . 'such as a young child, reaches nobody: their family is not messaged.' },
    );
    my %WHO = (
        payers               => 'u.id = coalesce(e.payer_user_id, e.holder_user_id)',
        attendees            => 'u.id = e.holder_user_id',
        payers_and_attendees => 'u.id IN (coalesce(e.payer_user_id, e.holder_user_id), e.holder_user_id)',
    );
    
    ADJUST {
        # Validate message type
        unless ($message_type && $message_type =~ /^(announcement|update|emergency)$/) {
            croak "Invalid message type: must be 'announcement', 'update', or 'emergency'";
        }
        
        # Validate scope
        unless ($scope && $scope =~ /^(program|session|child-specific|location|tenant-wide)$/) {
            croak "Invalid scope: must be 'program', 'session', 'child-specific', 'location', or 'tenant-wide'";
        }
    }
    
    sub create ($class, $db, $data) {
        # Validate required fields
        for my $field (qw(sender_id subject body message_type scope)) {
            croak "Missing required field: $field" unless $data->{$field};
        }
        
        $class->SUPER::create($db, $data);
    }
    
    # Send a message to specified recipients. A bulk message (announcement or update)
    # that is to be sent or scheduled is refused whole, with OverAllowance, when its
    # recipients exceed the studio's remaining bulk email allowance; the check and the
    # writes share one transaction under the studio's sending lock.
    sub send_message ($class, $db, $message_data, $recipient_ids, %opts) {
        $db = $db->db if $db isa Registry::DAO;
        my $made;
        try {
            my $tx = $db->begin;
            # A message with a time waits for it, whatever send_now says: send_due_scheduled sends it.
            my $now     = $opts{send_now} && !$message_data->{scheduled_for};
            my $sending = $now || $message_data->{scheduled_for};
            if ( $sending && $message_data->{message_type} ne 'emergency' ) {
                $class->_sending_lock($db);
                my $left = $class->_bulk_left($db);
                _refuse( scalar @$recipient_ids, $left ) if defined $left && $left < @$recipient_ids;
            }

            # Create the message
            my $message = $class->create($db, {
                %$message_data,
                sent_at => $now ? \'now()' : undef
            });
            
            # Add recipients
            for my $recipient_id (@$recipient_ids) {
                $db->insert('message_recipients', {
                    message_id => $message->id,
                    recipient_id => $recipient_id,
                    recipient_type => $opts{recipient_type} || $FAMILY_RECIPIENT
                });
            }

            # If sending now, write the notification rows with the message
            $made = $class->_send_notifications($db, $message, $recipient_ids, %opts, defer => 1) if $now;

            $tx->commit;

            # Email goes after commit; a failed send leaves its row unsent for SendNotifications to retry.
            $_->send($db) for @{ $made // [] };
            return $message;
        }
        catch ($e) {
            die $e if builtin::blessed($e) && $e isa Registry::DAO::Message::OverAllowance;
            croak "Failed to send message: $e";
        }
    }

    sub _refuse ($needed, $left) {
        my $e = Registry::DAO::Message::OverAllowance->new( sprintf
            'This message goes to %d %s and you have %d bulk %s left. Verify your domain to send without a limit.',
            $needed, $needed == 1 ? 'family' : 'families', $left, $left == 1 ? 'email' : 'emails' );
        die $e->needed($needed)->left($left);
    }

    # How many more bulk emails this studio may queue, queued and scheduled mail counted; undef for no limit.
    sub _bulk_left ($class, $db) {
        require Registry::DAO::MeteringEvent;
        my $holder = $db->query('SELECT id FROM registry.tenants WHERE slug = current_schema()')->array // return undef;
        my $grant  = Registry::DAO::MeteringEvent->entitlement_for( $db, $holder->[0], 'email sending', 'email_sends' ) // return undef;
        return Registry::DAO::MeteringEvent->remaining( $db, $grant, 'email sending', { bulk => JSON::PP::true } );
    }
    
    # Send notifications via the notification system
    sub _send_notifications ($class, $db, $message, $recipient_ids, %opts) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Notification;
        require Registry::DAO::UserPreference;

        # defer => 1 leaves the email rows unsent and returns them, for the caller to send after its commit.
        my @made;
        for my $recipient_id (@$recipient_ids) {
            # Check if user wants message notifications via email
            if (Registry::DAO::UserPreference->wants_notification(
                $db, $recipient_id, 'message_' . $message->message_type, 'email'
            )) {
                my $n = Registry::DAO::Notification->create($db, {
                    user_id => $recipient_id,
                    type => 'message_' . $message->message_type,
                    channel => 'email',
                    subject => $message->subject,
                    message => $message->body,
                    metadata => { 
                        message_id => $message->id,
                        scope => $message->scope,
                        scope_id => $message->scope_id 
                    }
                });
                $opts{defer} ? push @made, $n : $n->send($db);
            }
            
            # Check if user wants message notifications via in-app
            if (Registry::DAO::UserPreference->wants_notification(
                $db, $recipient_id, 'message_' . $message->message_type, 'in_app'
            )) {
                Registry::DAO::Notification->create($db, {
                    user_id => $recipient_id,
                    type => 'message_' . $message->message_type,
                    channel => 'in_app',
                    subject => $message->subject,
                    message => $message->body,
                    metadata => { 
                        message_id => $message->id,
                        scope => $message->scope,
                        scope_id => $message->scope_id 
                    }
                })->send($db);
            }
            
            # Mark as delivered
            $db->update('message_recipients', 
                { delivered_at => \'now()' },
                { message_id => $message->id, recipient_id => $recipient_id }
            );
        }
        return \@made;
    }
    
    # The messages addressed to family reader $parent_id, a parent or a student (includes
    # child-specific and relevant program/session messages)
    sub get_messages_for_parent ($class, $db, $parent_id, %opts) {
        $db = $db->db if $db isa Registry::DAO;
        my $limit = $opts{limit} || 50;
        my $offset = $opts{offset} || 0;
        
        # Get messages where parent is a direct recipient
        my $sql = q{
            SELECT DISTINCT 
                m.id, m.sender_id, m.subject, m.body, m.message_type, 
                m.scope, m.scope_id, m.scheduled_for, m.sent_at, 
                m.created_at, m.updated_at,
                mr.delivered_at, mr.read_at,
                up.name as sender_name,
                CASE 
                    WHEN m.scope = 'program' THEN p.name
                    WHEN m.scope = 'session' THEN s.name
                    WHEN m.scope = 'location' THEN l.name
                    ELSE 'General'
                END as scope_name
            FROM messages m
            JOIN message_recipients mr ON m.id = mr.message_id
            LEFT JOIN user_profiles up ON m.sender_id = up.user_id
            LEFT JOIN projects p ON m.scope = 'program' AND m.scope_id = p.id
            LEFT JOIN resources s ON m.scope = 'session' AND m.scope_id = s.id  
            LEFT JOIN locations l ON m.scope = 'location' AND m.scope_id = l.id
            WHERE mr.recipient_id = ?
              AND mr.recipient_type = ?
              AND m.sent_at IS NOT NULL
        };
        
        # Add filters
        if ($opts{message_type}) {
            $sql .= ' AND m.message_type = ?';
        }
        if ($opts{unread_only}) {
            $sql .= ' AND mr.read_at IS NULL';
        }
        
        $sql .= ' ORDER BY m.created_at DESC LIMIT ? OFFSET ?';
        
        my @params = ($parent_id, $FAMILY_RECIPIENT);
        push @params, $opts{message_type} if $opts{message_type};
        push @params, $limit, $offset;
        
        return $db->query($sql, @params)->hashes->to_array;
    }
    
    # The tenant's reach, as stored on its registry.tenants row, or the default. The tenant is the
    # one whose schema $db is on.
    sub reach ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        my $row = $db->query('SELECT message_reach FROM registry.tenants WHERE slug = current_schema()')->array;
        return ( $row && $row->[0] ) // $DEFAULT_REACH;
    }

    # The reaches one message may take: the tenant's first, then any narrower.
    sub reach_choices ( $class, $db ) {
        my $reach = $class->reach($db);
        return $reach eq 'payers_and_attendees' ? [@REACHES] : [$reach];
    }

    # Who a message to { scope, id, reach } reaches: of the active entitlements still in effect or
    # yet to start that hold units of the program's (or location's) sessions and occurrences, of that
    # session, or of any resource at all for the tenant, the payers (the payer, or the holder who paid
    # for themselves), the attendees (the holder, when the holder has an account; a family member
    # has none) or both, as reach says, the tenant's reach when it says nothing. Each person once, as
    # { id, name, email }. A reach wider than the tenant's dies. Past due is still active; ended,
    # refunded and expired are not. A make-up credit holds no units until it is booked into an
    # occurrence, so alone it makes nobody a recipient. 'child-specific' is that child's family.
    sub recipients_for ( $class, $db, $to ) {
        $db = $db->db if $db isa Registry::DAO;
        my ( $scope, $id ) = ( $to->{scope} // '', $to->{id} );
        my $reach = $to->{reach} // $class->reach($db);
        croak "message reach '$reach' is not one this tenant allows"
            unless grep { $_ eq $reach } $class->reach_choices($db)->@*;
        my $uuid = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;
        return [] if $scope ne 'tenant' && $scope ne 'tenant-wide' && !( defined $id && $id =~ $uuid );

        if ( $scope eq 'child-specific' ) {
            return $db->query( q{
                SELECT u.id, up.name, up.email
                  FROM users u
                  JOIN user_profiles up ON u.id = up.user_id
                  JOIN family_members fm ON u.id = fm.family_id
                 WHERE fm.id = ?
            }, $id )->hashes->to_array;
        }

        my $of = q{n.resource_id IN (SELECT r.id FROM resources r
                      JOIN events ev ON ev.id = r.event_id OR ev.session_resource_id = r.id WHERE ev.%s = ?)};
        my %within = (
            program  => [ sprintf( $of, 'project_id' ),  $id ],
            location => [ sprintf( $of, 'location_id' ), $id ],
            # A session's days have no occurrence resources (a trigger forbids it), so its units are all there is.
            session  => [ 'n.resource_id = ?',           $id ],
            tenant   => ['true'],
        );
        my ( $within, @bind ) = ( $within{ $scope eq 'tenant-wide' ? 'tenant' : $scope } // return [] )->@*;
        require Registry::DAO::Entitlement;
        my $live = Registry::DAO::Entitlement->in_effect_sql( 'e', 'tstzrange(now(), NULL)' );
        return $db->query( qq{
            SELECT DISTINCT u.id, up.name, up.email
              FROM entitlements e
              JOIN entitlement_units n ON n.entitlement_id = e.id
              JOIN users u ON $WHO{$reach}
              LEFT JOIN user_profiles up ON up.user_id = u.id
             WHERE $live AND $within
        }, @bind )->hashes->to_array;
    }

    # How many bookings in effect now or yet to start, holding units, are held by someone with no
    # account (a family member): those an 'attendees' reach leaves unreached. This tenant's only.
    sub held_without_account ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::Entitlement;
        my $live = Registry::DAO::Entitlement->in_effect_sql( 'e', 'tstzrange(now(), NULL)' );
        return $db->query( qq{
            SELECT count(*) FROM entitlements e
             WHERE $live AND e.holder_user_id IS NULL
               AND EXISTS (SELECT 1 FROM entitlement_units n WHERE n.entitlement_id = e.id)
        } )->array->[0];
    }

    # What staff may address a message to: published programs, sessions that have not finished (with
    # their program) and locations.
    sub scope_choices ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        return {
            programs  => $db->select( 'projects', [ 'id', 'name' ], { status => 'published' } )->hashes->to_array,
            locations => $db->select( 'locations', [ 'id', 'name' ] )->hashes->to_array,
            sessions  => $db->query( q{
                SELECT r.id, r.name, min(ev.project_id::text) AS project_id
                  FROM resources r JOIN events ev ON ev.session_resource_id = r.id
                 GROUP BY r.id, r.name
                HAVING max(ev.time + ev.duration * interval '1 minute') > now()
                 ORDER BY min(ev.time), r.name
            } )->hashes->to_array,
        };
    }

    # Whether user $user_id is one of this message's recipients.
    method is_sent_to ( $db, $user_id ) {
        return scalar grep { $_->{recipient_id} eq $user_id } $self->recipients($db)->@*;
    }

    # Mark message as read for a specific recipient
    method mark_as_read ($db, $recipient_id) {
        $db = $db->db if $db isa Registry::DAO;
        $db->update('message_recipients',
            { read_at => \'now()' },
            { message_id => $id, recipient_id => $recipient_id, read_at => undef }
        );
    }
    
    # Get recent messages for parent (moved from ParentDashboard controller)
    sub get_recent_for_parent($class, $db, $parent_id, $limit = 5) {
        $db = $db->db if $db isa Registry::DAO;
        my $messages = $class->get_messages_for_parent($db, $parent_id, limit => $limit);

        # The dashboard template renders sent_at via DateTime->from_epoch, which
        # needs a numeric epoch. get_messages_for_parent returns the raw Postgres
        # timestamp string (the inbox view parses that form), so convert here.
        for my $message (@$messages) {
            next unless $message->{sent_at};
            $message->{sent_at} =
                $db->query('SELECT EXTRACT(EPOCH FROM ?::timestamptz)::bigint',
                    $message->{sent_at})->array->[0];
        }

        return $messages;
    }

    # How many of family reader $parent_id's messages are unread
    sub get_unread_count ($class, $db, $parent_id) {
        $db = $db->db if $db isa Registry::DAO;
        my $sql = q{
            SELECT COUNT(*)
            FROM message_recipients mr
            JOIN messages m ON mr.message_id = m.id
            WHERE mr.recipient_id = ?
              AND mr.recipient_type = ?
              AND mr.read_at IS NULL
              AND m.sent_at IS NOT NULL
        };

        return $db->query($sql, $parent_id, $FAMILY_RECIPIENT)->array->[0] || 0;
    }
    
    # The home's messages panel: of the sent messages user $user_id is a recipient of (as any
    # recipient type), how many are unread, and the $limit most recent with their sender and
    # whether each is read. Only the schema $db is on, so only this tenant's.
    sub inbox_summary ( $class, $db, $user_id, $limit = 5 ) {
        $db = $db->db if $db isa Registry::DAO;
        my $unread = $db->query( q{
            SELECT count(*) FROM message_recipients mr JOIN messages m ON m.id = mr.message_id
             WHERE mr.recipient_id = ? AND mr.read_at IS NULL AND m.sent_at IS NOT NULL
        }, $user_id )->array->[0];
        my $recent = $db->query( q{
            SELECT m.id, m.subject, m.message_type, m.sent_at, mr.read_at, up.name AS sender_name
              FROM message_recipients mr
              JOIN messages m ON m.id = mr.message_id
              LEFT JOIN user_profiles up ON up.user_id = m.sender_id
             WHERE mr.recipient_id = ? AND m.sent_at IS NOT NULL
             ORDER BY m.sent_at DESC, m.id
             LIMIT ?
        }, $user_id, $limit )->hashes->to_array;
        return { unread => 0 + $unread, recent => $recent };
    }

    # Schedule a message for later sending
    method schedule_for_later ($db, $send_time) {
        $self->update($db, { scheduled_for => $send_time });
    }
    
    # The key compose, send and cancel serialise on, so a message is cancelled or sent, never both.
    sub _sending_lock ($class, $db) {
        require Registry::DAO::MeteringEvent;
        my $holder = $db->query('SELECT id FROM registry.tenants WHERE slug = current_schema()')->array;
        Registry::DAO::MeteringEvent->lock_for($db, ($holder ? $holder->[0] : 'registry') . ':email sending');
    }

    # Send a scheduled message: 1 when this call sent it; 0 when it is HELD (the bulk
    # allowance is spent: it stays unsent and uncancelled, still holding its share, for a
    # later run); undef when it was lost (already claimed, cancelled, or failed before
    # commit). It claims the message first, in one transaction with its notification
    # rows, so the allowance's pending count sees the recipients or the notifications,
    # never both; the recheck after the claim therefore excludes its own recipients.
    # Email goes after commit.
    method send_scheduled_message ($db) {
        $db = $db->db if $db isa Registry::DAO;
        my $made;
        try {
            my $tx = $db->begin;
            $self->_sending_lock($db);
            my $claimed = $db->query(
                'UPDATE messages SET sent_at = now() WHERE id = ? AND sent_at IS NULL AND cancelled_at IS NULL RETURNING id',
                $id )->array;
            return undef unless $claimed;

            my @recipient_ids = map { $_->[0] }
                $db->select('message_recipients', ['recipient_id'], { message_id => $id })->arrays->each;
            if ( $message_type ne 'emergency' ) {
                my $left = $self->_bulk_left($db);
                if ( defined $left && $left < @recipient_ids ) {
                    warn "Message $id: bulk allowance reached at send; not sent\n";
                    return 0;    # the transaction rolls back the claim
                }
            }
            $made = $self->_send_notifications($db, $self, \@recipient_ids, defer => 1);
            $tx->commit;
        }
        catch ($e) {
            warn "Failed to send scheduled message $id: $e";
            return undef;
        }
        # A failed send leaves the row unsent for SendNotifications to retry.
        $_->send($db) for @$made;
        return 1;
    }

    # Send every message due now, oldest first. One message's error is logged and the rest still go.
    sub send_due_scheduled ($class, $db) {
        $db = $db->db if $db isa Registry::DAO;
        my %n = (sent => 0, held => 0);
        for my $message (@{ $class->get_messages_to_send($db) }) {
            my $r = eval { $message->send_scheduled_message($db) };
            if ($@) { warn "Scheduled message " . $message->id . " failed: $@"; next }
            $r ? $n{sent}++ : defined $r ? $n{held}++ : ();
        }
        return \%n;
    }

    # Cancel a scheduled message not yet sent: 1, or 0 when it was sent or cancelled already.
    method cancel ($db) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx = $db->begin;
        $self->_sending_lock($db);
        my $row = $db->query( <<~'SQL', $id )->array;
            UPDATE messages SET cancelled_at = now()
             WHERE id = ? AND scheduled_for IS NOT NULL AND sent_at IS NULL AND cancelled_at IS NULL
            RETURNING id
            SQL
        $tx->commit;
        return $row ? 1 : 0;
    }

    # Scheduled messages not yet sent or cancelled, soonest first, for the staff list.
    sub get_scheduled_unsent ($class, $db) {
        $db = $db->db if $db isa Registry::DAO;
        return [ map { $class->new(%$_) } $db->query( <<~'SQL' )->hashes->each ];
            SELECT * FROM messages
             WHERE scheduled_for IS NOT NULL AND sent_at IS NULL AND cancelled_at IS NULL
             ORDER BY scheduled_for
            SQL
    }

    # Get scheduled messages that are ready to send
    sub get_messages_to_send ($class, $db) {
        $db = $db->db if $db isa Registry::DAO;
        my $results = $db->query( <<~'SQL' )->hashes;
            SELECT * FROM messages
             WHERE scheduled_for <= now()
               AND sent_at IS NULL AND cancelled_at IS NULL
             ORDER BY scheduled_for ASC
            SQL
        return [ map { $class->new(%$_) } @$results ];
    }
    
    # Get related objects
    method sender ($db) {
        require Registry::DAO::User;
        Registry::DAO::User->find($db, { id => $sender_id });
    }
    
    method recipients ($db) {
        my $results = $db->select('message_recipients',
            ['recipient_id', 'recipient_type', 'delivered_at', 'read_at'],
            { message_id => $id }
        )->hashes;
        
        return $results->to_array;
    }
    
    # Helper methods
    method is_sent { defined $sent_at }
    method is_scheduled { defined $scheduled_for && !defined $sent_at }
    method is_emergency { $message_type eq 'emergency' }
    method is_announcement { $message_type eq 'announcement' }
    method is_update { $message_type eq 'update' }
    
    method scope_description {
        return "All families" if $scope eq 'tenant-wide';
        return "Program: " . ($scope_id || 'Unknown') if $scope eq 'program';
        return "Session: " . ($scope_id || 'Unknown') if $scope eq 'session';
        return "Location: " . ($scope_id || 'Unknown') if $scope eq 'location';
        return "Individual child" if $scope eq 'child-specific';
        return "Unknown scope";
    }
}

package Registry::DAO::Message::OverAllowance { use Mojo::Base 'Mojo::Exception'; __PACKAGE__->attr([qw( needed left )]) }

1;
