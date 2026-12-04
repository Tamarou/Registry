# ABOUTME: Controller for parent-facing dashboard pages and family management endpoints
# ABOUTME: Route-level authentication is handled by under() guards in Registry.pm
use 5.42.0;
use utf8;

use Object::Pad;
use Mojo::Promise;

class Registry::Controller::ParentDashboard :isa(Registry::Controller) {
    # Seconds the dashboard waits for Stripe's pay links before showing the page without them.
    our $PAY_LINK_WAIT = 3;


    # Main parent dashboard. A past due booking's pay link is Stripe's, asked
    # for without blocking the event loop; with none past due nothing is asked.
    method index {
        my $user = $self->stash('current_user');
        my $db   = $self->dao($self->stash('tenant'))->db;

        require Registry::DAO::Family;
        my $owed = Registry::DAO::Family->past_due_invoice_ids($db, $user->{id});
        return $self->_show($db, $user->{id}, {}) unless @$owed;

        $self->render_later;
        $self->_pay_links_p($owed)->then(sub ($urls) { $self->_show($db, $user->{id}, $urls) })
            ->catch(sub ($err) { $self->reply->exception($err) });
    }

    # Get upcoming events calendar (HTMX endpoint)
    method upcoming_events {
        my $user = $self->stash('current_user');
        my $dao = $self->dao($self->stash('tenant'));
        my $days = $self->param('days') || 7; # Default to next 7 days

        require Registry::DAO::Event;
        my $upcoming_events = Registry::DAO::Event->get_upcoming_for_parent($dao->db, $user->{id}, $days);

        $self->stash(upcoming_events => $upcoming_events);
        $self->render(template => 'parent_dashboard/upcoming_events', layout => undef);
    }

    # Get recent attendance (HTMX endpoint)
    method recent_attendance {
        my $user = $self->stash('current_user');
        my $dao = $self->dao($self->stash('tenant'));
        my $limit = $self->param('limit') || 10;

        require Registry::DAO::Attendance;
        my $recent_attendance = Registry::DAO::Attendance->get_recent_for_parent($dao->db, $user->{id}, $limit);

        $self->stash(recent_attendance => $recent_attendance);
        $self->render(template => 'parent_dashboard/recent_attendance', layout => undef);
    }

    # Get unread messages count (HTMX endpoint)
    method unread_messages_count {
        my $user = $self->stash('current_user');
        my $dao = $self->dao($self->stash('tenant'));

        require Registry::DAO::Message;
        my $unread_count = Registry::DAO::Message->get_unread_count($dao->db, $user->{id});

        $self->render(json => { unread_count => $unread_count });
    }

    # Private helper methods

    method _show ($db, $parent_id, $pay_links) {
        $self->stash(%{ $self->_get_dashboard_data($db, $parent_id, $pay_links) });
        $self->render(template => 'parent_dashboard/index');
    }

    # A promise of { invoice id => pay link } for the invoices Stripe still
    # reports open. Stripe is the record, so a link it does not give, or a
    # tenant that has no Stripe account, leaves the booking showing none.
    method _pay_links_p ($invoice_ids) {
        require Registry::DAO::Tenant;
        require Registry::Service::Stripe;
        my $tenant = Registry::DAO::Tenant->find($self->dao('registry')->db, { slug => $self->tenant });
        my $stripe = eval { Registry::Service::Stripe->from_env->for_account($tenant->stripe_connect_account_id) }
            or return Mojo::Promise->resolve({});
        # A slow Stripe must not hold the page: whatever has come back by the deadline is shown,
        # and the rest read "use the pay link in the email".
        my %links;
        my @lookups = map {
            my $id = $_;
            $stripe->retrieve_invoice_async($id)->then(
                sub ($invoice) { $links{$id} = $invoice->{hosted_invoice_url}
                    if ( $invoice->{status} // '' ) eq 'open' && $invoice->{hosted_invoice_url} },
                sub ($err) { $self->app->log->warn("parent dashboard: invoice $id not read: $err") } );
        } @$invoice_ids;
        return Mojo::Promise->race( Mojo::Promise->all(@lookups), Mojo::Promise->timer($PAY_LINK_WAIT) )
            ->then( sub { +{%links} } );
    }

    # Get all dashboard data
    method _get_dashboard_data ($db, $parent_id, $pay_links = {}) {
        require Registry::DAO::Family;
        require Registry::DAO::Event;
        require Registry::DAO::Attendance;
        require Registry::DAO::Message;

        return {
            %{ Registry::DAO::Family->dashboard($db, $parent_id, $pay_links) },
            upcoming_events => Registry::DAO::Event->get_upcoming_for_parent($db, $parent_id, 7),
            recent_attendance => Registry::DAO::Attendance->get_recent_for_parent($db, $parent_id, 5),
            recent_messages => Registry::DAO::Message->get_recent_for_parent($db, $parent_id, 5),
            unread_message_count => Registry::DAO::Message->get_unread_count($db, $parent_id),
        };
    }
}
