# ABOUTME: Controller for admin-facing dashboard pages and management endpoints
# ABOUTME: Route-level authentication is handled by under() guards in Registry.pm
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::Controller::AdminDashboard :isa(Registry::Controller) {
    use DateTime;
    use List::Util qw(sum max);
    use Mojo::JSON qw(encode_json);

    # Whether the signed-in member may see money: an admin, or staff granted finances.
    method _can_see_finances () {
        require Registry::DAO::Tenant;
        return Registry::DAO::Tenant->can_see_finances( $self->dao('registry')->db, $self->tenant, $self->stash('current_user')->{id} ) ? 1 : 0;
    }

    # Program overview data (HTMX endpoint)
    method program_overview () {
        my $dao = $self->dao($self->stash('tenant'));
        my $time_range = $self->param('range') || 'current'; # current, upcoming, all

        require Registry::DAO::AdminDashboard;
        my $programs = Registry::DAO::AdminDashboard->program_overview($dao->db, $time_range, finances => $self->_can_see_finances);

        $self->stash(programs => $programs, time_range => $time_range);
        $self->render(template => 'admin-dashboard/program_overview', layout => undef);
    }

    # The day's events with attendance (HTMX endpoint). An admin sees every event on the date;
    # staff see their own, and their own for the week after it, as the teacher page showed them.
    method todays_events () {
        my $dao = $self->dao($self->stash('tenant'));
        # YYYY-MM-DD; anything that is not a calendar date asks for today.
        my $day = eval {
            my ( $y, $m, $d ) = ( $self->param('date') // '' ) =~ /\A(\d{4})-(\d\d)-(\d\d)\z/ or die;
            DateTime->new( year => $y, month => $m, day => $d );
        } // DateTime->now;
        my $date = $day->ymd;

        require Registry::DAO::Event;
        my %own   = $self->has_role('admin') ? () : ( teacher_id => $self->stash('current_user')->{id} );
        my $events = Registry::DAO::Event->get_events_for_date( $dao->db, $date, %own );
        my $week   = %own
            ? Registry::DAO::Event->get_events_for_date( $dao->db, $day->clone->add( days => 1 )->ymd,
                %own, to => $day->clone->add( days => 7 )->ymd )
            : undef;

        $self->stash( events => $events, selected_date => $date, week_ahead => $week );
        $self->render(template => 'admin-dashboard/todays_events', layout => undef);
    }

    # The home's messages panel (HTMX endpoint): the signed-in member's own unread count and most
    # recent messages in this tenant.
    method messages () {
        require Registry::DAO::Message;
        my $summary = Registry::DAO::Message->inbox_summary( $self->dao( $self->stash('tenant') )->db,
            $self->stash('current_user')->{id} );
        $self->render( template => 'admin-dashboard/messages', layout => undef, %$summary );
    }

    # Waitlist management data (HTMX endpoint)
    method waitlist_management () {
        my $dao = $self->dao($self->stash('tenant'));
        my $status_filter = $self->param('status') || 'all'; # all, waiting, offered, urgent

        require Registry::DAO::AdminDashboard;
        my $waitlist_data = Registry::DAO::AdminDashboard->waitlist($dao->db, $status_filter);

        $self->stash(waitlist_data => $waitlist_data, status_filter => $status_filter);
        $self->render(template => 'admin-dashboard/waitlist_management', layout => undef);
    }

    # What families still owe on instalment plans (HTMX endpoint).
    #
    # Morgan's half of keep_and_flag: a failed instalment does not cost a child
    # their place, so the debt has to be somewhere she will see it. Without this
    # the policy is just "do nothing", and the money quietly goes uncollected.
    method outstanding_instalments () {
        return $self->render( text => 'Forbidden', status => 403 ) unless $self->_can_see_finances;
        my $dao = $self->dao($self->stash('tenant'));

        require Registry::DAO::AdminDashboard;
        my $owed = Registry::DAO::AdminDashboard->outstanding_instalments( $dao->db );

        # A total for each currency, of everything owed and not only the rows listed: cents of different currencies are never added.
        my ( %total, $failed );
        for my $g ( Registry::DAO::AdminDashboard->owed_instalment_totals( $dao->db )->@* ) {
            $total{ $g->{currency} } += $g->{cents};
            $failed += $g->{failed_count};
        }

        $self->stash(
            instalments   => $owed,
            failed_count  => $failed,
            owed          => [ map { { currency => $_, cents => $total{$_} } } sort keys %total ],
        );
        $self->render( template => 'admin-dashboard/outstanding_instalments', layout => undef );
    }

    # Recent notifications (HTMX endpoint)
    method recent_notifications () {
        my $dao = $self->dao($self->stash('tenant'));
        my $limit = $self->param('limit') || 10;
        my $type_filter = $self->param('type') || 'all'; # all, attendance, waitlist, message

        require Registry::DAO::Notification;
        my $notifications = Registry::DAO::Notification->get_recent_for_admin($dao->db, $limit, $type_filter);

        $self->stash(notifications => $notifications, type_filter => $type_filter);
        $self->render(template => 'admin-dashboard/recent_notifications', layout => undef);
    }

    # Booking trends data for charts (JSON endpoint)
    method enrollment_trends () {
        my $dao = $self->dao($self->stash('tenant'));
        my $period = $self->param('period') || 'month'; # week, month, quarter

        require Registry::DAO::AdminDashboard;
        my $trends_data = Registry::DAO::AdminDashboard->get_enrollment_trends($dao->db, $period);

        $self->render(json => $trends_data);
    }

    # Export data
    method export_data () {
        my $dao = $self->dao($self->stash('tenant'));
        my $export_type = $self->param('type') || 'enrollments'; # enrollments, attendance, waitlist

        # `?format=` is what the dashboard's export links carry, and Mojolicious
        # no longer lets it take part in content negotiation -- it wants
        # `?_format=`. So respond_to fell through to its `any` branch, rendered
        # with the default handler, and answered text/html: a link promising a
        # spreadsheet returned a web page. With a 200, which is all any test
        # asked about.
        #
        # Both spellings are honoured, and the handler is named outright rather
        # than inferred from a negotiation that no longer sees the parameter.
        my $format = $self->param('format')
          || $self->param('_format')
          || $self->stash('format')
          || 'csv';
        $format = 'csv' unless $format eq 'json';

        try {
            require Registry::DAO::AdminDashboard;
            my $data = Registry::DAO::AdminDashboard->get_export_data($dao->db, $export_type, finances => $self->_can_see_finances);

            # Determine if we should use streaming based on data size
            my $record_count = @$data;
            my $use_streaming = $record_count > 1000; # Stream for datasets > 1000 records

            # Set content disposition header for downloads
            $self->res->headers->content_disposition("attachment; filename=\"${export_type}.${format}\"");

            # For streaming large datasets, set appropriate headers
            if ($use_streaming && $format eq 'csv') {
                $self->res->headers->content_type('text/csv; charset=utf-8');
                $self->res->headers->transfer_encoding('chunked');
            }

            if ( $format eq 'json' ) {
                return $self->render( json => $data );
            }

            $self->res->headers->content_type('text/csv; charset=utf-8')
                unless $use_streaming;

            return $self->render(
                handler    => 'csv',
                csv        => $data,
                stream     => $use_streaming,
                chunk_size => 500,    # Process 500 records per chunk
            );
        }
        catch ($e) {
            $self->flash(error => "Export failed: $e");
            return $self->redirect_to('admin_dashboard');
        }
    }

    # The refund and change requests waiting for an admin (HTMX endpoint), each linking to its decision.
    method pending_requests () {
        my $dao = $self->dao($self->stash('tenant'));

        require Registry::DAO::AdminDashboard;
        $self->stash(pending_requests => Registry::DAO::AdminDashboard->pending_requests($dao->db));
        $self->render(template => 'admin-dashboard/pending_requests', layout => undef);
    }

    # Quick action: Send bulk message
    method send_bulk_message () {
        my $user = $self->stash('current_user');
        my $dao = $self->dao($self->stash('tenant'));
        my $recipient_scope = $self->param('scope'); # program_id, session_id, tenant-wide
        my $subject = $self->param('subject');
        my $message = $self->param('message');
        my $message_type = $self->param('message_type') || 'announcement';

        unless ($subject && $message && $recipient_scope) {
            return $self->render(json => { error => 'Subject, message, and scope are required' }, status => 400);
        }

        try {
            require Registry::DAO::Message;

            # Determine scope and scope_id
            my ($scope, $scope_id) = $self->_parse_recipient_scope($recipient_scope);

            # Get recipients
            my $recipients = Registry::DAO::Message->recipients_for($dao->db, { scope => $scope, id => $scope_id });

            unless (@$recipients) {
                return $self->render(json => { error => 'No recipients found for selected scope' }, status => 400);
            }

            my @recipient_ids = map { $_->{id} } @$recipients;

            # Send message
            my $sent_message = Registry::DAO::Message->send_message($dao->db, {
                sender_id => $user->{id},
                subject => $subject,
                body => $message,
                message_type => $message_type,
                scope => $scope,
                scope_id => $scope_id
            }, \@recipient_ids, send_now => 1);

            return $self->render(json => {
                success => 1,
                message_id => $sent_message->id,
                recipients_count => scalar(@recipient_ids)
            });
        }
        catch ($e) {
            return $self->render( json => { error => $e->message, verify_url => '/admin/domains' }, status => 422 )
                if builtin::blessed($e) && $e isa Registry::DAO::Message::OverAllowance;
            return $self->render(json => { error => "Failed to send message: $e" }, status => 500);
        }
    }

    # Parse recipient scope for bulk messaging
    # Anything unrecognised is (undef, undef), which reaches nobody: never fall back to everyone.
    method _parse_recipient_scope ($scope_param) {
        return ('tenant-wide', undef) if $scope_param eq 'tenant-wide';
        my $uuid = qr/[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}/i;
        return ($1, $2) if $scope_param =~ /\A(program|session|location)_($uuid)\z/;
        return (undef, undef);
    }

    # Toggle publish state on a program. Body param `status` must be one
    # of draft/published/closed (same enum as the DB CHECK constraint).
    method set_program_status () {
        my $id     = $self->stash('id');
        my $status = $self->param('status') // '';

        unless (_valid_status($status)) {
            return $self->render(
                json   => { error => "invalid status: $status" },
                status => 400,
            );
        }

        my $dao = $self->dao($self->stash('tenant'));
        require Registry::DAO::Project;
        my $program = Registry::DAO::Project->find($dao->db, { id => $id });
        return $self->render(json => { error => 'not found' }, status => 404)
            unless $program;

        $program->update($dao->db, { status => $status });

        return $self->render(json => {
            id     => $id,
            status => $status,
        });
    }

    # The session resource :id names, or nothing: a resource without days is no session.
    method _session_resource () {
        require Registry::DAO::Resource;
        my $id = $self->stash('id');
        return undef unless $id =~ /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;
        my $db = $self->dao( $self->stash('tenant') )->db;
        my $session = Registry::DAO::Resource->find( $db, { id => $id } );
        return $session && $session->is_session($db) ? $session : undef;
    }

    method edit_session () {
        my $db      = $self->dao( $self->stash('tenant') )->db;
        my $session = $self->_session_resource or return $self->reply->not_found;

        # The held count is shown, not just enforced. The floor on capacity is
        # the reason an edit gets refused, so the operator should be able to
        # see it before trying.
        return $self->render(
            template => 'admin-dashboard/edit_session',
            session  => $session,
            held     => $session->committed_units($db),
        );
    }

    method update_session () {
        my $db      = $self->dao( $self->stash('tenant') )->db;
        # A 404, not a redirect: an id from another tenant's schema is simply
        # not a session here, and saying so is all a write to it should get.
        my $session = $self->_session_resource or return $self->reply->not_found;

        # An empty capacity means "not given". So is an absent waitlist field;
        # the form sends a hidden 0 beside its checkbox, so an unticked box
        # still arrives as 0 and turns the waitlist off.
        my %changes;
        my $capacity = $self->param('capacity');
        $changes{capacity} = $capacity if defined $capacity && $capacity ne '';
        my $waitlist = $self->param('waitlist_enabled');
        $changes{waitlist} = $waitlist
            ? { kind => 'queue', offer_hold_hours => $self->param('offer_hold_hours') }
            : { kind => 'none' }
            if defined $waitlist;

        try {
            $session->update_session_settings( $db, \%changes );
            $self->flash( success => sprintf( '%s updated.', $session->name ) );
        }
        catch ($e) {
            # Shown verbatim: the capacity refusal names the held seats, which
            # is the number the operator needs in order to choose again.
            my $why = $e;
            $why =~ s/ at \S+ line \d+\.?\s*\z//;
            $self->flash( error => $why );
        }

        return $self->redirect_to( 'admin_session_edit', id => $session->id );
    }

    # Publish or withdraw a session: all of its days at once.
    method set_session_status () {
        my $status = $self->param('status') // '';

        # A session is listed or it is not; 'closed' is a program's word.
        unless ( $status eq 'draft' || $status eq 'published' ) {
            return $self->render(
                json   => { error => "invalid status: $status" },
                status => 400,
            );
        }

        my $dao = $self->dao($self->stash('tenant'));
        my $db  = $dao->db;
        my $session = $self->_session_resource;
        return $self->render(json => { error => 'not found' }, status => 404)
            unless $session;

        # Publishing a session requires its parent program to be published
        # first (spec rule: program publishes before any sessions).
        if ($status eq 'published') {
            # Every programme, not an arbitrary one. A session's days each
            # carry their own project, so a session can span several;
            # publishing it lists meetings from all of them, and a draft
            # programme must not reach a parent through a sibling that
            # happens to be published (#404).
            my $programs = $session->session_projects($db);
            my @unpublished =
                grep { $_->status ne 'published' } $programs->@*;

            if ( !$programs->@* || @unpublished ) {
                # Name the blocker: "parent program must be published first"
                # told an operator nothing about WHICH one when there is more
                # than one.
                my $detail = @unpublished
                    ? join( ', ', map { $_->name } @unpublished )
                    : 'the session has no programme';
                return $self->render(
                    json   => {
                        error => 'parent program must be published first',
                        unpublished_programs => $detail,
                    },
                    status => 409,
                );
            }

            # A session sold for money must not be listed until the tenant can
            # actually take it. WorkflowSteps/Payment.pm refuses to charge
            # unless the tenant is stripe_connect_ready -- but that is the
            # checkout, so the first person to discover an organisation cannot
            # take payment is a PARENT. The same line, drawn here, is one the
            # tenant can still act on. A free session is untouched: publishing
            # one with no Connect account is a legitimate thing to do.
            if ( $session->is_priced($db) ) {
                require Registry::DAO::Tenant;
                my $tenant = Registry::DAO::Tenant->find( $db, { slug => $self->tenant } );

                unless ( $tenant && $tenant->stripe_connect_ready ) {
                    # Name the door: the onboarding screen is the payments page (#439).
                    return $self->render(
                        json => {
                            error => 'this organization must finish Stripe Connect '
                                   . 'onboarding before publishing a paid session',
                            action_url   => '/offer-publishing',
                            action_label => 'Set up payments',
                        },
                        status => 409,
                    );
                }
            }
        }

        $session->set_session_published( $db, $status eq 'published' );

        return $self->render(json => {
            id     => $session->id,
            status => $status,
        });
    }

    sub _valid_status ($status) {
        return $status eq 'draft'
            || $status eq 'published'
            || $status eq 'closed';
    }
}
