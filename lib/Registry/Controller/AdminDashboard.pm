# ABOUTME: Controller for admin-facing dashboard pages and management endpoints
# ABOUTME: Route-level authentication is handled by under() guards in Registry.pm
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::Controller::AdminDashboard :isa(Registry::Controller) {
    use DateTime;
    use List::Util qw(sum max);
    use JSON qw(encode_json);

    # Program overview data (HTMX endpoint)
    method program_overview () {
        my $dao = $self->dao($self->stash('tenant'));
        my $time_range = $self->param('range') || 'current'; # current, upcoming, all

        require Registry::DAO::Project;
        my $programs = Registry::DAO::Project->get_program_overview($dao->db, $time_range);

        $self->stash(programs => $programs, time_range => $time_range);
        $self->render(template => 'admin-dashboard/program_overview', layout => undef);
    }

    # Today's events with attendance (HTMX endpoint)
    method todays_events () {
        my $dao = $self->dao($self->stash('tenant'));
        my $date = $self->param('date') || DateTime->now->ymd; # YYYY-MM-DD format

        require Registry::DAO::Event;
        my $events = Registry::DAO::Event->get_events_for_date($dao->db, $date);

        $self->stash(events => $events, selected_date => $date);
        $self->render(template => 'admin-dashboard/todays_events', layout => undef);
    }

    # Waitlist management data (HTMX endpoint)
    method waitlist_management () {
        my $dao = $self->dao($self->stash('tenant'));
        my $status_filter = $self->param('status') || 'all'; # all, waiting, offered, urgent

        require Registry::DAO::Waitlist;
        my $waitlist_data = Registry::DAO::Waitlist->get_waitlist_management_data($dao->db, $status_filter);

        $self->stash(waitlist_data => $waitlist_data, status_filter => $status_filter);
        $self->render(template => 'admin-dashboard/waitlist_management', layout => undef);
    }

    # What families still owe on instalment plans (HTMX endpoint).
    #
    # Morgan's half of keep_and_flag: a failed instalment does not cost a child
    # their place, so the debt has to be somewhere she will see it. Without this
    # the policy is just "do nothing", and the money quietly goes uncollected.
    method outstanding_instalments () {
        my $dao = $self->dao($self->stash('tenant'));

        require Registry::DAO::Payment;
        my $owed = Registry::DAO::Payment->outstanding_instalments( $dao->db );

        my $failed = scalar grep { $_->{status} eq 'failed' } @$owed;
        my $total  = 0;
        $total += $_->{amount_cents} for @$owed;

        $self->stash(
            instalments   => $owed,
            failed_count  => $failed,
            owed_cents    => $total,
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

    # Enrollment trends data for charts (JSON endpoint)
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
            my $data = Registry::DAO::AdminDashboard->get_export_data($dao->db, $export_type);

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

    # Drop request management (HTMX endpoint)
    method pending_drop_requests () {
        my $dao = $self->dao($self->stash('tenant'));
        my $status_filter = $self->param('status') || 'pending'; # pending, approved, denied, all

        require Registry::DAO::DropRequest;
        my $drop_requests = Registry::DAO::DropRequest->get_detailed_requests($dao->db, $status_filter);

        $self->stash(drop_requests => $drop_requests, status_filter => $status_filter);
        $self->render(template => 'admin-dashboard/pending_drop_requests', layout => undef);
    }

    # Get pending transfer requests (HTMX endpoint)
    method pending_transfer_requests () {
        my $dao = $self->dao($self->stash('tenant'));
        my $status_filter = $self->param('status') || 'pending';

        require Registry::DAO::TransferRequest;
        my $transfer_requests = Registry::DAO::TransferRequest->get_detailed_requests($dao->db, $status_filter);

        $self->stash(transfer_requests => $transfer_requests, status_filter => $status_filter);
        $self->render(template => 'admin-dashboard/pending_transfer_requests', layout => undef);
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
            return $self->render(json => { error => "Failed to send message: $e" }, status => 500);
        }
    }

    # Parse recipient scope for bulk messaging
    method _parse_recipient_scope ($scope_param) {
        if ($scope_param eq 'tenant-wide') {
            return ('tenant-wide', undef);
        } elsif ($scope_param =~ /^program_(\d+)$/) {
            return ('program', $1);
        } elsif ($scope_param =~ /^session_(\d+)$/) {
            return ('session', $1);
        } elsif ($scope_param =~ /^location_(\d+)$/) {
            return ('location', $1);
        }

        return ('tenant-wide', undef); # Default fallback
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

    # Toggle publish state on a session.
    method edit_session () {
        my $dao = $self->dao( $self->stash('tenant') );
        require Registry::DAO::Session;
        require Registry::DAO::Enrollment;
        require Registry::DAO::PricingPlan;

        my $session =
          Registry::DAO::Session->find( $dao->db, { id => $self->stash('id') } );
        unless ($session) {
            $self->flash( error => 'That session no longer exists.' );
            return $self->redirect_to('admin_dashboard');
        }

        my $plans = Registry::DAO::PricingPlan->get_pricing_plans( $dao->db, $session->id );
        my ($current) = grep { !defined $_->superseded_at } @{ $plans || [] };

        # The enrolled count is shown, not just enforced. The floor on capacity
        # is the reason an edit gets refused, so the operator should be able to
        # see it before trying.
        return $self->render(
            template => 'admin-dashboard/edit_session',
            session  => $session,
            enrolled => Registry::DAO::Enrollment->count_for_session( $dao->db, $session->id ),
            price_cents => $current ? $current->amount_cents : undef,
            can_set_price => ( $self->tenant_role // '' ) eq 'admin',
        );
    }

    method update_session () {
        my $dao = $self->dao( $self->stash('tenant') );
        require Registry::DAO::Session;

        my $session =
          Registry::DAO::Session->find( $dao->db, { id => $self->stash('id') } );
        # A 404, not a redirect: an id from another tenant's schema is simply
        # not a session here, and saying so is all a write to it should get.
        return $self->reply->not_found unless $session;

        # Only fields actually submitted are passed through, so apply_settings
        # leaves the rest alone. An empty string means "not given" for capacity
        # and price; the waitlist checkbox is absent when unticked, which is
        # what makes it a real toggle rather than a one-way switch.
        #
        # Staff run a session (capacity, the waitlist) but only a tenant admin
        # publishes its price, so a staff price is dropped rather than applied.
        my $can_set_price = ( $self->tenant_role // '' ) eq 'admin';
        my $price_refused =
          !$can_set_price && defined $self->param('price_cents');

        my %changes;
        for my $field ( 'capacity', $can_set_price ? 'price_cents' : () ) {
            my $value = $self->param($field);
            $changes{$field} = $value if defined $value && $value ne '';
        }
        $changes{waitlist_enabled} = $self->param('waitlist_enabled') ? 1 : 0;

        try {
            $session->apply_settings( $dao->db, \%changes );
            $self->flash( success => sprintf( '%s updated.', $session->name )
                  . ( $price_refused ? ' Prices are set by admins, so the price was not changed.' : '' ) );
        }
        catch ($e) {
            # Shown verbatim: the capacity refusal names the enrolled count,
            # which is the number the operator needs in order to choose again.
            my $why = $e;
            $why =~ s/ at \S+ line \d+\.?\s*\z//;
            $self->flash( error => $why );
            return $self->redirect_to( 'admin_session_edit', id => $session->id );
        }

        return $self->redirect_to( 'admin_session_edit', id => $session->id );
    }

    method set_session_status () {
        my $id     = $self->stash('id');
        my $status = $self->param('status') // '';

        unless (_valid_status($status)) {
            return $self->render(
                json   => { error => "invalid status: $status" },
                status => 400,
            );
        }

        my $dao = $self->dao($self->stash('tenant'));
        require Registry::DAO::Session;
        my $session = Registry::DAO::Session->find($dao->db, { id => $id });
        return $self->render(json => { error => 'not found' }, status => 404)
            unless $session;

        # Publishing a session requires its parent program to be published
        # first (spec rule: program publishes before any sessions).
        if ($status eq 'published') {
            # Every programme, not an arbitrary one. A session gathers events
            # and each event carries its own project, so a session can span
            # several; publishing it lists meetings from all of them, and a
            # draft programme must not reach a parent through a sibling that
            # happens to be published (#404).
            my $programs = $session->projects($dao->db);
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

            # A priced session must not be listed until the tenant can actually
            # take money for it.
            #
            # WorkflowSteps/Payment.pm:166 already refuses to charge unless the
            # tenant is stripe_connect_ready -- but that is the checkout, so the
            # first person to discover an organisation cannot take payment is a
            # PARENT, told to "contact the program organizer". The same line,
            # drawn here, is one the tenant can still act on.
            #
            # Free sessions are untouched: Payment.pm gates on total > 0 and so
            # does this. Publishing a free programme with no Connect account is
            # a legitimate thing to do.
            my $plans = $session->pricing_plans($dao->db) // [];
            if ( grep { $_->amount_cents > 0 } @$plans ) {
                require Registry::DAO::Tenant;
                my $row = $dao->db->query(
                    'SELECT * FROM registry.tenants WHERE slug = ?',
                    $self->tenant )->hash;
                my $tenant = $row ? Registry::DAO::Tenant->new(%$row) : undef;

                unless ( $tenant && $tenant->stripe_connect_ready ) {
                    # Name the door. This refusal used to describe a step with
                    # nowhere to take it -- there was no onboarding screen and
                    # no code that could create a Connect account at all (#439),
                    # so the line was a dead end for every tenant, forever.
                    return $self->render(
                        json => {
                            error => 'this organization must finish Stripe Connect '
                                   . 'onboarding before publishing a paid session',
                            action_url   => $self->url_for('admin_billing')->to_string,
                            action_label => 'Set up payments',
                        },
                        status => 409,
                    );
                }
            }
        }

        $session->update($dao->db, { status => $status });

        return $self->render(json => {
            id     => $id,
            status => $status,
        });
    }

    sub _valid_status ($status) {
        return $status eq 'draft'
            || $status eq 'published'
            || $status eq 'closed';
    }
}
