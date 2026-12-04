use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::Notification :isa(Registry::DAO::Object) {
    use Carp qw( croak );
    use Email::Simple;
    use Email::Sender::Simple qw(sendmail);
    use Email::Sender::Transport::SMTP;
    use Registry::Email::Template;
    
    field $id :param :reader;
    field $user_id :param :reader;
    field $type :param :reader;
    field $channel :param :reader;
    field $subject :param :reader;
    field $message :param :reader;
    field $metadata :param :reader = {};
    field $sent_at :param :reader;
    field $read_at :param :reader;
    field $failed_at :param :reader;
    field $failure_reason :param :reader;
    field $created_at :param :reader;
    field $updated_at :param :reader;
    
    sub table { 'notifications' }
    
    ADJUST {
        # Validate type
        unless ($type && $type =~ /^(attendance_missing|attendance_reminder|general|message_announcement|message_update|message_emergency|magic_link_login|magic_link_invite|email_verification|passkey_registered|passkey_removed|enrollment_confirmation|waitlist_joined|waitlist_offer|waitlist_expiration|waitlist_offered|waitlist_lapsed|domain_verified|domain_verification_failed)$/) {
            croak "Invalid notification type: '$type' is not a recognized notification type";
        }
        
        # Validate channel
        unless ($channel && $channel =~ /^(email|in_app|sms)$/) {
            croak "Invalid notification channel: must be 'email', 'in_app', or 'sms'";
        }
    }
    
    sub create ($class, $db, $data) {
        # Validate required fields
        for my $field (qw(user_id type channel subject message)) {
            croak "Missing required field: $field" unless $data->{$field};
        }
        
        # Ensure metadata is a hash ref and encode as JSON
        $data->{metadata} //= {};
        if (exists $data->{metadata} && ref $data->{metadata}) {
            $data->{metadata} = { -json => $data->{metadata} };
        }
        
        $class->SUPER::create($db, $data);
    }
    
    # Every active admin of the schema $db is bound to, told by email (the
    # send_notifications drainer delivers it).
    sub alert_admins ($class, $db, $subject, $message, $metadata = {}) {
        $db = $db->db if $db isa Registry::DAO;
        my $admins = $db->query(
            q{SELECT id FROM users WHERE user_type = 'admin' AND deactivated_at IS NULL})->hashes;
        $class->create( $db, {
            user_id => $_->{id}, type => 'general', channel => 'email',
            subject => $subject, message => $message, metadata => {%$metadata},
        } ) for @$admins;
    }

    # The platform's own admins, in registry, from whichever schema $db is
    # bound to; told by email as alert_admins tells a tenant's.
    sub alert_platform ($class, $db, $subject, $message, $metadata = {}) {
        $db = $db->db if $db isa Registry::DAO;
        $db->query( q{
            INSERT INTO registry.notifications (user_id, type, channel, subject, message, metadata)
            SELECT id, 'general', 'email', ?, ?, ?::jsonb FROM registry.users
             WHERE user_type = 'admin' AND deactivated_at IS NULL
        }, $subject, $message, { json => $metadata } );
    }

    # Map notification type to email template name
    method _template_name_for_type {
        return 'attendance_alert'     if $type eq 'attendance_missing';
        return 'attendance_alert'     if $type eq 'attendance_reminder';
        return 'message_notification' if $type eq 'general';
        return 'message_notification' if $type eq 'message_announcement';
        return 'message_notification' if $type eq 'message_update';
        return 'message_notification' if $type eq 'message_emergency';
        return 'magic_link_login'    if $type eq 'magic_link_login';
        return 'magic_link_invite'   if $type eq 'magic_link_invite';
        return 'email_verification'  if $type eq 'email_verification';
        return 'passkey_registered'  if $type eq 'passkey_registered';
        return 'passkey_removed'     if $type eq 'passkey_removed';
        return 'enrollment_confirmation' if $type eq 'enrollment_confirmation';
        return 'waitlist_joined'         if $type eq 'waitlist_joined';
        return 'waitlist_offered'        if $type eq 'waitlist_offered';
        return 'waitlist_lapsed'         if $type eq 'waitlist_lapsed';
        return 'domain_verified'            if $type eq 'domain_verified';
        return 'domain_verification_failed' if $type eq 'domain_verification_failed';
        return '';  # unknown types use fallback
    }

    # Build template variables from notification data and user profile
    method _template_vars ($user_profile) {
        my $name = $user_profile->{name} || 'User';
        my $meta = $metadata || {};

        if ($type eq 'attendance_missing' || $type eq 'attendance_reminder') {
            return (
                name       => $name,
                event      => $meta->{event_title}    || $meta->{title}    || '',
                start_time => $meta->{event_time}     || $meta->{start_time} || '',
                location   => $meta->{location_name}  || $meta->{location} || '',
            );
        }
        # general: a subject and a message, which used to render as "No content available."
        if ($type eq 'general' || $type eq 'message_announcement' || $type eq 'message_update' || $type eq 'message_emergency') {
            return (
                name    => $name,
                subject => $subject,
                body    => $message,
                # A payment or booking message can carry the link to act on it.
                pay_link => $meta->{pay_link} // '',
                run_url  => $meta->{run_url}  // '',
            );
        }
        if ($type eq 'magic_link_login' || $type eq 'magic_link_invite') {
            return (
                tenant_name      => $meta->{tenant_name}      // 'Registry',
                magic_link_url   => $meta->{magic_link_url}   // '',
                expires_in_hours => $meta->{expires_in_hours}  // 24,

                # The invite template names who invited you and to what role.
                # Both were dropped here, so it rendered "  has invited you to
                # join X as a  " -- ignored while nothing sent invitations, and
                # wrong the moment something did.
                inviter_name     => $meta->{inviter_name}     // '',
                role             => $meta->{role}             // '',
            );
        }
        if ($type eq 'email_verification') {
            return (
                tenant_name      => $meta->{tenant_name}      // 'Registry',
                verification_url => $meta->{verification_url}  // '',
            );
        }
        if ($type eq 'passkey_registered' || $type eq 'passkey_removed') {
            return (
                tenant_name => $meta->{tenant_name} // 'Registry',
                device_name => $meta->{device_name} // 'Unknown device',
            );
        }
        if ($type eq 'enrollment_confirmation') {
            return (
                name         => $name,
                child_name   => $meta->{child_name}    // '',
                session_name => $meta->{session_name}  // '',
                first_day    => $meta->{first_day}     // '',
                last_day     => $meta->{last_day}      // '',
                amount       => $meta->{amount}        // '',
                location     => $meta->{location_name} // '',
                # A session cart's: each child's booking, in words.
                lines      => ref $meta->{lines} eq 'ARRAY' ? $meta->{lines} : [],
            );
        }
        if ( $type eq 'domain_verified' || $type eq 'domain_verification_failed' ) {
            return (
                name        => $name,
                tenant_name => $meta->{tenant_name} // 'Registry',
                domain      => $meta->{domain}      // '',
                error       => $meta->{error}       // '',
                # The failed template offers a way back. A message saying
                # verification failed and not where to retry leaves the tenant
                # hunting for a screen they visited once.
                retry_url   => $meta->{retry_url}   // '',
            );
        }
        if ($type eq 'waitlist_joined') {
            return (
                name         => $name,
                child_name   => $meta->{child_name}    // '',
                session_name => $meta->{session_name}  // '',
                location     => $meta->{location_name} // '',
                # Only asserted where it is true. The same queueing point also
                # serves a child demoted from a paid seat, whose parent WAS
                # charged and is being refunded -- telling them nothing had been
                # charged would be a lie in the one message they receive.
                nothing_charged => $meta->{nothing_charged} ? 1 : 0,
                position        => $meta->{position},
            );
        }
        if ($type eq 'waitlist_offered') {
            return (
                name       => $name,
                child_name   => $meta->{child_name}   // '',
                session_name => $meta->{session_name} // '',
                deadline     => $meta->{deadline}     // '',
                run_url      => $meta->{run_url}      // '',
            );
        }
        if ($type eq 'waitlist_lapsed') {
            return (
                name       => $name,
                child_name   => $meta->{child_name}   // '',
                session_name => $meta->{session_name} // '',
            );
        }
        return (name => $name);
    }

    # Who this message is from, as a person would read it.
    #
    # Notifications live in the tenant's own schema -- Notification's SQL is
    # unqualified and resolves through the search_path -- so current_schema()
    # names the tenant without the caller having to pass it, and every existing
    # caller keeps working. The registry schema is the platform's own mail
    # (magic links, verification) and keeps the platform identity.
    #
    # The address stays on the platform domain. Moving From to the tenant's own
    # domain needs a DKIM record the tenant has published, which is #21.
    method _sender_identity ($db) {
        my $platform = $ENV{NOTIFICATION_FROM_EMAIL} || 'noreply@registry.example.com';

        my $row = eval {
            $db->query( <<~'SQL' )->hash;
                SELECT t.name, tp.billing_email
                  FROM registry.tenants t
                  LEFT JOIN registry.tenant_profiles tp ON tp.tenant_id = t.id
                 WHERE t.slug = current_schema()
                SQL
        };

        # A lookup failure must not stop the mail: a message from "Registry"
        # with no Reply-To is worse than one naming the school, and better than
        # none at all.
        return { address => $platform } unless $row && $row->{name};

        return {
            address      => $platform,
            display_name => $row->{name},
            # The address the tenant typed under the label "Contact Email" on
            # the signup form. The column is called billing_email, which is a
            # misnomer rather than a different address -- the form has only ever
            # asked for one, and uses it for the Stripe customer too.
            reply_to     => $row->{billing_email},
        };
    }

    # RFC 2047, for header text that is not plain ASCII -- a school called
    # "Müller's Studio", or a session called "Café Kids" reaching a Subject.
    # Without this the header carries raw 8-bit bytes, which an MTA may mangle
    # or refuse.
    sub _encoded_header_text ($text) {
        return $text unless defined $text && $text =~ /[^\x00-\x7F]/;
        require MIME::Base64;
        require Encode;
        return '=?UTF-8?B?'
             . MIME::Base64::encode_base64( Encode::encode( 'UTF-8', $text ), '' )
             . '?=';
    }

    # A display name safe to put before an <address>.
    #
    # Three cases, and they do not combine: an encoded-word must NOT be quoted,
    # a phrase containing specials MUST be quoted, and anything else is left
    # alone. "Smith, Jones & Co" unquoted would read as two addresses.
    sub _display_phrase ($name) {
        return undef unless defined $name && length $name;
        return _encoded_header_text($name) if $name =~ /[^\x00-\x7F]/;
        return $name unless $name =~ /["(),:;<>@\\\[\]]/;
        ( my $quoted = $name ) =~ s/(["\\])/\\$1/g;
        return qq{"$quoted"};
    }

    sub _addressed ($name, $address) {
        my $phrase = _display_phrase($name);
        return defined $phrase ? sprintf( '%s <%s>', $phrase, $address ) : $address;
    }

    # Build a raw multipart/alternative MIME body string.
    # This avoids a dependency on Email::MIME which is not in cpanfile.
    method _build_mime_body ($boundary, $text_part, $html_part) {
        return join('',
            "--$boundary\r\n",
            "Content-Type: text/plain; charset=UTF-8\r\n",
            "Content-Transfer-Encoding: quoted-printable\r\n",
            "\r\n",
            $text_part,
            "\r\n",
            "--$boundary\r\n",
            "Content-Type: text/html; charset=UTF-8\r\n",
            "Content-Transfer-Encoding: quoted-printable\r\n",
            "\r\n",
            $html_part,
            "\r\n",
            "--$boundary--\r\n",
        );
    }

    # Send an email notification using HTML templates
    method send_email ($db) {
        return unless $channel eq 'email';
        return if $sent_at; # Already sent

        try {
            # Get user email from profile
            my $user_profile = $db->select('user_profiles', ['email', 'name'], { user_id => $user_id })->hash;
            croak "No email found for user $user_id" unless $user_profile && $user_profile->{email};

            # Render HTML and plain-text versions via the template system
            my $tmpl_name = $self->_template_name_for_type;
            my %vars      = $self->_template_vars($user_profile);
            my $rendered  = Registry::Email::Template->render($tmpl_name, %vars);

            # Use a unique boundary for the multipart message
            my $boundary = 'registry_' . sprintf('%x', int(rand(0xFFFFFFFF)));

            # A parent's first message from Registry used to arrive as a bare
            # `noreply@` with no display name and no Reply-To: nothing said
            # which school it concerned, and a reply reached nobody. Until
            # #484's drainer none of these were delivered, so no header reached
            # anyone and it did not show.
            my $sender = $self->_sender_identity($db);

            my $email = Email::Simple->create(
                header => [
                    To           => _addressed( $user_profile->{name} || 'User',
                                                $user_profile->{email} ),
                    From         => _addressed( $sender->{display_name},
                                                $sender->{address} ),
                    ( $sender->{reply_to}
                        ? ( 'Reply-To' => $sender->{reply_to} ) : () ),
                    Subject      => _encoded_header_text($subject),
                    'MIME-Version' => '1.0',
                    'Content-Type' => "multipart/alternative; boundary=\"$boundary\"",
                ],
                body => $self->_build_mime_body($boundary, $rendered->{text}, $rendered->{html}),
            );

            # Send email. In production we route through Postmark's SMTP
            # relay; tests set EMAIL_SENDER_TRANSPORT=Test and bypass this.
            if (my $transport = _postmark_transport()) {
                sendmail($email, { transport => $transport });
            }
            else {
                sendmail($email);
            }

            # Mark as sent
            $self->update($db, { sent_at => \'now()' });

            return 1;
        }
        catch ($e) {
            # Mark as failed
            $self->update($db, {
                failed_at => \'now()',
                failure_reason => $e
            });

            # Log the error but don't die
            warn "Failed to send email notification $id: $e";
            return 0;
        }
    }
    
    # Send an in-app notification (just mark as sent for now)
    method send_in_app ($db) {
        return unless $channel eq 'in_app';
        return if $sent_at; # Already sent
        
        # For in-app notifications, we just mark them as sent
        # The UI will query for unread in-app notifications
        $self->update($db, { sent_at => \'now()' });
        return 1;
    }
    
    # Send notification via appropriate channel
    method send ($db) {
        return if $sent_at; # Already sent
        
        if ($channel eq 'email') {
            return $self->send_email($db);
        }
        elsif ($channel eq 'in_app') {
            return $self->send_in_app($db);
        }
        elsif ($channel eq 'sms') {
            # SMS not implemented yet
            $self->update($db, { 
                failed_at => \'now()',
                failure_reason => 'SMS notifications not implemented'
            });
            return 0;
        }
        else {
            croak "Unknown notification channel: $channel";
        }
    }
    
    # Mark notification as read
    method mark_read ($db) {
        return if $read_at; # Already read
        $self->update($db, { read_at => \'now()' });
    }
    
    # Get notifications for a user
    sub get_user_notifications ($class, $db, $user_id, %opts) {
        my $where = { user_id => $user_id };
        
        # Filter by channel if specified
        $where->{channel} = $opts{channel} if $opts{channel};
        
        # Filter by type if specified
        $where->{type} = $opts{type} if $opts{type};
        
        # Filter by read status
        if (defined $opts{unread_only} && $opts{unread_only}) {
            $where->{read_at} = { '=' => undef };
        }
        
        # Limit to recent notifications by default
        my $limit = $opts{limit} || 50;
        
        my $results = $db->select(
            $class->table,
            undef,
            $where,
            { -desc => 'created_at', limit => $limit }
        )->hashes;
        
        return [ map { $class->new(%$_) } @$results ];
    }
    
    # Get unread count for a user
    sub get_unread_count ($class, $db, $user_id, %opts) {
        my $where = { 
            user_id => $user_id, 
            read_at => { '=' => undef },
            sent_at => { '!=' => undef } # Only count sent notifications
        };
        
        # Filter by channel if specified
        $where->{channel} = $opts{channel} if $opts{channel};
        
        my $count = $db->select($class->table, 'count(*)', $where)->array->[0];
        return $count || 0;
    }
    
    # Send attendance missing notification
    sub send_attendance_missing ($class, $db, $user_id, $event_data, %opts) {
        my $channel = $opts{channel} || 'email';
        
        my $subject = sprintf("Attendance Missing - %s", $event_data->{title} || 'Event');
        my $message = sprintf(
            "Hello,\n\nAttendance has not been recorded for the following event:\n\n" .
            "Event: %s\n" .
            "Time: %s\n" .
            "Location: %s\n\n" .
            "Please record attendance as soon as possible.\n\n" .
            "Thank you,\nRegistry System",
            $event_data->{title} || 'Untitled Event',
            $event_data->{start_time} || 'Unknown',
            $event_data->{location_name} || 'Unknown Location'
        );
        
        my $notification = $class->create($db, {
            user_id => $user_id,
            type => 'attendance_missing',
            channel => $channel,
            subject => $subject,
            message => $message,
            metadata => { event_id => $event_data->{id} }
        });
        
        # Send immediately
        $notification->send($db);
        
        return $notification;
    }
    
    # Send attendance reminder notification  
    sub send_attendance_reminder ($class, $db, $user_id, $event_data, %opts) {
        my $channel = $opts{channel} || 'email';
        
        my $subject = sprintf("Attendance Reminder - %s", $event_data->{title} || 'Event');
        my $message = sprintf(
            "Hello,\n\nThis is a reminder to record attendance for the following event:\n\n" .
            "Event: %s\n" .
            "Time: %s\n" .
            "Location: %s\n\n" .
            "Please record attendance when the event begins.\n\n" .
            "Thank you,\nRegistry System",
            $event_data->{title} || 'Untitled Event',
            $event_data->{start_time} || 'Unknown',
            $event_data->{location_name} || 'Unknown Location'
        );
        
        my $notification = $class->create($db, {
            user_id => $user_id,
            type => 'attendance_reminder',
            channel => $channel,
            subject => $subject,
            message => $message,
            metadata => { event_id => $event_data->{id} }
        });
        
        # Send immediately
        $notification->send($db);
        
        return $notification;
    }
    
    # Get related objects
    method user ($db) {
        require Registry::DAO::User;
        Registry::DAO::User->find($db, { id => $user_id });
    }
    
    # Helper methods
    method is_sent { defined $sent_at }
    method is_read { defined $read_at }
    method is_failed { defined $failed_at }
    method is_pending { !$self->is_sent && !$self->is_failed }
    
    method is_attendance_notification {
        $type eq 'attendance_missing' || $type eq 'attendance_reminder';
    }
    
    # Check if a reminder already exists for a specific event and user
    sub has_existing_reminder($class, $db, $user_id, $notification_type, $event_id) {
        my $result = $db->query(
            'SELECT id FROM notifications WHERE user_id = ? AND type = ? AND metadata->>? = ?',
            $user_id, $notification_type, 'event_id', $event_id
        );
        return $result->hash ? 1 : 0;
    }

    # Get recent notifications for admin dashboard
    sub get_recent_for_admin($class, $db, $limit, $type_filter) {
        my $sql = q{
            SELECT
                n.id,
                n.type,
                n.channel,
                n.subject,
                n.message,
                EXTRACT(EPOCH FROM n.sent_at)::bigint as sent_at,
                n.metadata,
                up.name as recipient_name,
                up.email as recipient_email
            FROM notifications n
            LEFT JOIN user_profiles up ON n.user_id = up.user_id
        };

        my @where_conditions;
        my @params;

        if ($type_filter eq 'attendance') {
            push @where_conditions, "n.type LIKE 'attendance%'";
        } elsif ($type_filter eq 'waitlist') {
            push @where_conditions, "n.type LIKE 'waitlist%'";
        } elsif ($type_filter eq 'message') {
            push @where_conditions, "n.type LIKE 'message%'";
        }

        if (@where_conditions) {
            $sql .= ' WHERE ' . join(' AND ', @where_conditions);
        }

        $sql .= ' ORDER BY n.created_at DESC LIMIT ?';
        push @params, $limit;

        return $db->query($sql, @params)->hashes->to_array;
    }

    # Build an SMTP transport pointed at Postmark when POSTMARK_SERVER_TOKEN
    # is present in the environment. Returns undef otherwise (including when
    # EMAIL_SENDER_TRANSPORT=Test is set, so tests fall back to the default
    # Email::Sender::Simple auto-discovery path and pick up the Test
    # transport unchanged).
    sub _postmark_transport () {
        return undef if ($ENV{EMAIL_SENDER_TRANSPORT} // '') eq 'Test';

        my $token = $ENV{POSTMARK_SERVER_TOKEN};
        return undef unless defined $token && length $token;

        return Email::Sender::Transport::SMTP->new({
            host          => 'smtp.postmarkapp.com',
            port          => 587,
            sasl_username => $token,
            sasl_password => $token,
            ssl           => 'starttls',
        });
    }

    # Queue exactly one enrollment_confirmation notification per ENROLMENT.
    # Idempotent across deliveries: the parent-return callback and the
    # payment_intent.succeeded webhook both call this for the same enrolment and
    # must produce one email between them.
    #
    # Keyed on enrollment_id, not on (user, session, child). That tuple was
    # unique for as long as a child could hold only one enrollment row per
    # session ever -- and it stopped being unique when re-enrolling after a drop
    # became supported. Nothing deletes the notification when an enrolment is
    # dropped, so the stale row silenced the confirmation for the enrolment the
    # family had just paid for. The confirmation is about an enrolment, so the
    # enrolment is what it is keyed on.
    #
    # Rows queued before this re-key carry no enrollment_id, so they no longer
    # silence anything and are not backfilled. Reaching that would need a
    # redelivery for a child who is already seated, and finalize_enrollment
    # skips those before it ever gets here -- and after a drop and re-enrol a
    # second confirmation is the correct outcome anyway.
    # Tell a tenant how domain verification turned out.
    #
    # The templates for both outcomes have existed in full since custom domains
    # shipped and nothing ever created either, so a tenant learned the result
    # only by revisiting the page (#21).
    #
    # Idempotent per (user, domain, type): the verification job polls every
    # fifteen minutes, and a tenant must not be told twice about one outcome.
    # Keyed on the type as well as the domain, so a domain that fails, is
    # corrected and then verifies produces one message of each rather than
    # silence on the good news.
    sub ensure_domain_outcome ( $class, $db, $args ) {
        $db = $db->db if $db isa Registry::DAO;

        my ( $user_id, $domain, $verified ) =
            @{$args}{qw( user_id domain verified )};
        return unless $user_id && $domain;

        my $type = $verified ? 'domain_verified' : 'domain_verification_failed';

        my $exists = $db->query(
            q{SELECT 1 FROM notifications
               WHERE user_id = ? AND type = ?
                 AND metadata->>'domain' = ?
               LIMIT 1},
            $user_id, $type, $domain
        )->rows;
        return if $exists;

        $class->create( $db, {
            user_id => $user_id,
            type    => $type,
            channel => 'email',
            subject => $verified
                ? "$domain is live"
                : "We could not verify $domain",
            message => $verified
                ? "Your custom domain is verified and serving."
                : "Your custom domain could not be verified.",
            metadata => {
                domain      => $domain,
                tenant_name => $args->{tenant_name},
                error       => $args->{error},
                retry_url   => $args->{retry_url},
            },
        } );
    }

    # Queue exactly one waitlist_joined notification per (user, session, child).
    #
    # #421: joining a waitlist sent nothing, so the confirmation page was the
    # only record and it closed with the tab. Idempotent for the same reason its
    # sibling is -- settlement can run twice, and a redelivered webhook must not
    # mean a second email.
    #
    # Position is deliberately NOT included. It moves as people ahead accept or
    # decline, and a parent told "you are 4th" reads any later movement as a
    # broken promise.
    sub ensure_waitlist_joined ( $class, $db, $args ) {
        $db = $db->db if $db isa Registry::DAO;

        my ( $user_id, $session_id, $child_id ) =
            @{$args}{qw( user_id session_id child_id )};
        return unless $user_id && $session_id;

        my $exists = $db->query(
            q{SELECT 1 FROM notifications
               WHERE user_id = ? AND type = 'waitlist_joined'
                 AND metadata->>'session_id' = ?
                 AND metadata->>'child_id' IS NOT DISTINCT FROM ?
               LIMIT 1},
            $user_id, $session_id, $child_id
        )->rows;
        return if $exists;

        require Registry::DAO::Session;
        my $session = Registry::DAO::Session->find( $db, { id => $session_id } )
            or return;

        my $location_name;
        my ($event) = $session->events($db);
        if ( $event && ( my $location_id = $event->location_id ) ) {
            require Registry::DAO::Location;
            if ( my $location = Registry::DAO::Location->find( $db, { id => $location_id } ) ) {
                $location_name = $location->name;
            }
        }

        my $child_name;
        if ($child_id) {
            my $row = $db->query(
                'SELECT child_name FROM family_members WHERE id = ?', $child_id )->hash;
            $child_name = $row && $row->{child_name};
        }

        $class->create( $db, {
            user_id  => $user_id,
            type     => 'waitlist_joined',
            channel  => 'email',
            subject  => 'You are on the waitlist: ' . $session->name,
            message  => 'We have added you to the waitlist.',
            metadata => {
                session_id      => $session_id,
                session_name    => $session->name,
                location_name   => $location_name,
                child_id        => $child_id,
                child_name      => $child_name,
                nothing_charged => $args->{nothing_charged} ? 1 : 0,
            },
        } );
    }

    sub ensure_enrollment_confirmation ( $class, $db, $args ) {
        $db = $db->db if $db isa Registry::DAO;

        my ( $user_id, $session_id, $child_id, $enrollment_id ) =
            @{$args}{qw( user_id session_id child_id enrollment_id )};
        return unless $user_id && $session_id;

        my $exists = $db->query(
            q{SELECT 1 FROM notifications
               WHERE user_id = ? AND type = 'enrollment_confirmation'
                 AND metadata->>'session_id' = ?
                 AND metadata->>'child_id' IS NOT DISTINCT FROM ?
                 AND metadata->>'enrollment_id' IS NOT DISTINCT FROM ?
               LIMIT 1},
            $user_id, $session_id, $child_id, $enrollment_id
        )->rows;
        return if $exists;

        require Registry::DAO::Session;
        my $session = Registry::DAO::Session->find( $db, { id => $session_id } )
            or return;

        my ($event) = $session->events($db);
        my $location_name;
        if ( $event && ( my $location_id = $event->location_id ) ) {
            require Registry::DAO::Location;
            if ( my $location = Registry::DAO::Location->find( $db, { id => $location_id } ) ) {
                $location_name = $location->name;
            }
        }

        $class->create( $db, {
            user_id  => $user_id,
            type     => 'enrollment_confirmation',
            channel  => 'email',
            subject  => 'Enrollment confirmed: ' . $session->name,
            message  => 'Your enrollment has been confirmed.',
            metadata => {
                session_id    => $session_id,
                session_name  => $session->name,
                first_day     => $session->start_date,
                last_day      => $session->end_date,
                location_name => $location_name,
                child_id      => $child_id,
                enrollment_id => $enrollment_id,
            },
        });
    }

}