# ABOUTME: Controller for the family message center (parents and students) and staff message composition endpoints
# ABOUTME: Handles inbox display, message sending, marking as read, and recipient previews
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::Controller::Messages :isa(Registry::Controller) {
    use Mojo::JSON qw(decode_json);
    use DateTime;
    use DateTime::Format::Pg;
    use Registry::DAO::Message;

    # Show message center (inbox for the family, compose for staff)
    method index {
        my $user = $self->stash('current_user');
        return $self->render(status => 401, text => 'Unauthorized') unless $user;

        if ($self->_family($user)) {
            return $self->_parent_inbox($user);
        } elsif ($self->_staff($user)) {
            return $self->_staff_compose($user);
        } else {
            return $self->render_forbidden;
        }
    }

    # Admin and staff compose and manage messages; a teacher is staff (ADR 008).
    method _staff ($user) {
        my $role = $user->{role} // '';
        return $role =~ /\A(?:admin|staff)\z/;
    }

    # Parents and students read the messages addressed to them, and only those; neither composes
    # (ADR 008, decision 10).
    method _family ($user) {
        my $role = $user->{role} // '';
        return $role =~ /\A(?:parent|student)\z/;
    }

    # Parent inbox view
    method _parent_inbox ($user) {
        my $db = $self->dao($self->stash('tenant'))->db;
        my $page = $self->param('page') || 1;
        my $per_page = 20;
        my $offset = ($page - 1) * $per_page;

        # Get messages for parent
        my $messages = Registry::DAO::Message->get_messages_for_parent(
            $db, $user->{id},
            limit => $per_page,
            offset => $offset,
            message_type => $self->param('type'),
            unread_only => $self->param('unread')
        );

        # Get unread count
        my $unread_count = Registry::DAO::Message->get_unread_count($db, $user->{id});

        $self->stash(
            messages => $messages,
            unread_count => $unread_count,
            current_page => $page,
            total_pages => int((@$messages + $per_page - 1) / $per_page)
        );

        $self->render(template => 'messages/parent_inbox');
    }

    # Staff message composition view
    method _staff_compose ($user) {
        my $db = $self->dao($self->stash('tenant'))->db;

        # Programs, sessions and locations to address
        my $choices = Registry::DAO::Message->scope_choices($db);
        $self->stash( %$choices, scheduled => Registry::DAO::Message->get_scheduled_unsent($db),
            reaches => Registry::DAO::Message->reach_choices($db), reach_labels => \%Registry::DAO::Message::REACH_LABEL );

        $self->render(template => 'messages/compose');
    }

    # The id the compose form chose: each scope has its own field, so the others' empty ones are ignored.
    method _scope_id ($scope) {
        my %field = ( program => 'program_id', session => 'session_id', location => 'location_id', 'child-specific' => 'child_id' );
        return $self->param( $field{ $scope // '' } // 'scope_id' ) // $self->param('scope_id');
    }

    # The reach the sender chose, undef for the tenant's own; a reach wider than the tenant's
    # answers 400 and returns nothing.
    method _reach ($db) {
        my $reach = $self->param('reach');
        return ( 1, undef ) unless defined $reach && length $reach;
        return ( 1, $reach ) if grep { $_ eq $reach } Registry::DAO::Message->reach_choices($db)->@*;
        $self->render( json => { error => "message reach '$reach' is not one this tenant allows" }, status => 400 );
        return;
    }

    # The instant a posted time names, as Postgres reads it: ISO 8601 with a zone, as the page's script
    # sends it, since only the browser knows the sender's. Undef for anything else, or a time gone by.
    method _send_time ($posted) {
        return unless $posted =~ /\A(\d{4}-\d\d-\d\d)T(\d\d:\d\d:\d\d(?:\.\d+)?)(Z|[+-]\d\d:\d\d)\z/;
        my $at = eval { DateTime::Format::Pg->parse_timestamptz( "$1 $2" . ( $3 eq 'Z' ? '+00' : $3 ) ) } or return;
        return $at > DateTime->now ? DateTime::Format::Pg->format_timestamptz($at) : undef;
    }

    # Send a new message
    method create {
        my $user = $self->stash('current_user');
        return $self->render(status => 401, text => 'Unauthorized') unless $user;
        return $self->render_forbidden
            unless $self->_staff($user);

        my $db = $self->dao($self->stash('tenant'))->db;

        # Validate required fields
        my $subject = $self->param('subject');
        my $body = $self->param('body');
        my $message_type = $self->param('message_type');
        my $scope = $self->param('scope');
        my $scope_id = $self->_scope_id($scope);
        my $send_now = $self->param('send_now');
        my $posted_time = $self->param('scheduled_for');

        unless ($subject && $body && $message_type && $scope) {
            return $self->render(json => {
                error => 'Subject, body, message type, and scope are required'
            }, status => 400);
        }
        my $scheduled_for;
        if ( length( $posted_time // '' ) ) {
            $scheduled_for = $self->_send_time($posted_time)
                // return $self->render( json => { error => 'The time to send at must be in the future' }, status => 400 );
        }
        my ( $ok, $reach ) = $self->_reach($db) or return;

        try {
            # Get recipients based on scope, reaching whom the sender chose
            my $recipients = Registry::DAO::Message->recipients_for(
                $db, { scope => $scope, id => $scope_id, reach => $reach }
            );

            unless (@$recipients) {
                return $self->render(json => {
                    error => 'No recipients found for the selected scope'
                }, status => 400);
            }

            my @recipient_ids = map { $_->{id} } @$recipients;

            # Prepare message data
            my $message_data = {
                sender_id => $user->{id},
                subject => $subject,
                body => $body,
                message_type => $message_type,
                scope => $scope,
                scope_id => $scope_id || undef,
                scheduled_for => $scheduled_for,
            };

            # Send the message
            my $message = Registry::DAO::Message->send_message(
                $db, $message_data, \@recipient_ids,
                send_now => $send_now,
                recipient_type => 'parent'
            );

            # Return success response
            my $response = {
                success => 1,
                message_id => $message->id,
                recipients_count => scalar(@recipient_ids),
                sent_now => $send_now && !$scheduled_for ? 1 : 0
            };

            if ($self->accepts('', 'html')) {
                $self->flash( success => sprintf 'Message %s %d %s',
                    $scheduled_for ? 'scheduled for' : 'sent to', scalar @recipient_ids, @recipient_ids == 1 ? 'recipient' : 'recipients' );
                return $self->redirect_to('messages_index');
            } else {
                return $self->render(json => $response);
            }
        }
        catch ($e) {
            if ( builtin::blessed($e) && $e isa Registry::DAO::Message::OverAllowance ) {
                if ($self->accepts('', 'html')) {
                    $self->flash( error => $e->message, verify_url => '/admin/domains' );
                    return $self->redirect_to('messages_index');
                }
                return $self->render( json => { error => $e->message, verify_url => '/admin/domains' }, status => 422 );
            }
            if ($self->accepts('', 'html')) {
                $self->flash(error => "Failed to send message: $e");
                return $self->redirect_to('messages_index');
            } else {
                return $self->render(json => { error => "Failed to send message: $e" }, status => 500);
            }
        }
    }

    # Show a specific message
    method show {
        my $user = $self->stash('current_user');
        return $self->render(status => 401, text => 'Unauthorized') unless $user;

        my $message_id = $self->param('id');
        my $db = $self->dao($self->stash('tenant'))->db;

        # Get the message
        my $message = Registry::DAO::Message->find($db, { id => $message_id });
        return $self->render(status => 404, text => 'Message not found') unless $message;

        # Check if user has access to this message
        if ($self->_family($user)) {
            # Verify the reader is a recipient
            return $self->render_forbidden unless $message->is_sent_to($db, $user->{id});

            # Mark as read
            $message->mark_as_read($db, $user->{id});
        } elsif (!$self->_staff($user)) {
            return $self->render_forbidden;
        }

        # Get sender info
        my $sender = $message->sender($db);
        my $recipients = $message->recipients($db);

        $self->stash(
            message => $message,
            sender => $sender,
            recipients => $recipients
        );

        $self->render(template => 'messages/show');
    }

    # Cancel a scheduled message not yet sent
    method cancel {
        my $user = $self->stash('current_user');
        return $self->render(status => 401, text => 'Unauthorized') unless $user;
        return $self->render_forbidden
            unless $self->_staff($user);

        my $db = $self->dao($self->stash('tenant'))->db;
        my $message = Registry::DAO::Message->find($db, { id => $self->param('id') });
        return $self->render(status => 404, text => 'Message not found') unless $message;

        return $self->render(status => 409, text => 'This message has already been sent or cancelled.')
            unless $message->cancel($db);

        return $self->render(json => { success => 1 }) if ($self->req->headers->accept // '') =~ m{application/json};
        $self->flash(success => 'Scheduled message cancelled');
        return $self->redirect_to('messages_index');
    }

    # Mark message as read (AJAX endpoint)
    method mark_read {
        my $user = $self->stash('current_user');
        return $self->render(status => 401, text => 'Unauthorized') unless $user;
        return $self->render(status => 403, text => 'Forbidden')
            unless $self->_family($user);

        my $message_id = $self->param('id');
        my $db = $self->dao($self->stash('tenant'))->db;

        my $message = Registry::DAO::Message->find($db, { id => $message_id });
        return $self->render(status => 404, text => 'Message not found') unless $message;

        # Verify the reader is a recipient
        return $self->render(status => 403, text => 'Forbidden') unless $message->is_sent_to($db, $user->{id});

        # Mark as read
        $message->mark_as_read($db, $user->{id});

        $self->render(json => { success => 1 });
    }

    # Get recipients preview for a scope (AJAX endpoint)
    method preview_recipients {
        my $user = $self->stash('current_user');
        return $self->render(status => 401, text => 'Unauthorized') unless $user;
        return $self->render(status => 403, text => 'Forbidden')
            unless $self->_staff($user);

        my $scope = $self->param('scope');
        my $scope_id = $self->_scope_id($scope);
        my $db = $self->dao($self->stash('tenant'))->db;
        my ( $ok, $reach ) = $self->_reach($db) or return;

        my $recipients = Registry::DAO::Message->recipients_for(
            $db, { scope => $scope, id => $scope_id, reach => $reach }
        );

        $self->render(json => {
            count => scalar(@$recipients),
            recipients => $recipients
        });
    }

    # Get unread message count (AJAX endpoint)
    method unread_count {
        my $user = $self->stash('current_user');
        return $self->render(status => 401, text => 'Unauthorized') unless $user;
        return $self->render(status => 403, text => 'Forbidden')
            unless $self->_family($user);

        my $db = $self->dao($self->stash('tenant'))->db;
        my $count = Registry::DAO::Message->get_unread_count($db, $user->{id});

        $self->render(json => { unread_count => $count });
    }
}
