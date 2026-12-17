# ABOUTME: The family home's panels: bookings, upcoming events, recent attendance and messages, each an HTMX fragment.
# ABOUTME: Route-level authentication is handled by under() guards in Registry.pm
use 5.42.0;
use utf8;

use Object::Pad;
use Mojo::Promise;

class Registry::Controller::ParentDashboard :isa(Registry::Controller) {
    # Seconds the bookings panel waits for Stripe's pay links before showing the panel without them.
    our $PAY_LINK_WAIT = 3;

    # The bookings panel of the family home: a parent's children's bookings and
    # waiting places, or a student's own bookings, those they hold (ADR 008,
    # decision 10). A past due booking's pay link is Stripe's, asked for without
    # blocking the event loop, and only for bookings the viewer pays for; with
    # none past due nothing is asked.
    method bookings {
        my $user    = $self->stash('current_user');
        my $db      = $self->dao($self->stash('tenant'))->db;
        my $student = ( $user->{role} // '' ) eq 'student';

        require Registry::DAO::Family;
        my $owed = $student
            ? Registry::DAO::Family->held_past_due_invoice_ids($db, $user->{id})
            : Registry::DAO::Family->past_due_invoice_ids($db, $user->{id});
        return $self->_bookings($db, $user->{id}, $student, {}) unless @$owed;

        $self->render_later;
        $self->_pay_links_p($owed)->then(sub ($urls) { $self->_bookings($db, $user->{id}, $student, $urls) })
            ->catch(sub ($err) { $self->reply->exception($err) });
    }

    # The messages panel of the family home: the unread count and recent messages.
    method messages {
        my $user = $self->stash('current_user');
        my $db   = $self->dao($self->stash('tenant'))->db;

        require Registry::DAO::Message;
        $self->stash(
            recent_messages      => Registry::DAO::Message->get_recent_for_parent($db, $user->{id}, 5),
            unread_message_count => Registry::DAO::Message->get_unread_count($db, $user->{id}),
        );
        $self->render(template => 'parent_dashboard/messages', layout => undef);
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

        require Registry::DAO::Family;
        my $recent_attendance = Registry::DAO::Family->recent_attendance($dao->db, $user->{id}, $limit);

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

    method _bookings ($db, $user_id, $student, $pay_links) {
        require Registry::DAO::Family;
        my $dashboard = $student
            ? Registry::DAO::Family->holder_dashboard($db, $user_id, $pay_links)
            : Registry::DAO::Family->dashboard($db, $user_id, $pay_links);
        $self->stash(%$dashboard, student => $student);
        $self->render(template => 'parent_dashboard/bookings', layout => undef);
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
        return __PACKAGE__->links_within( $PAY_LINK_WAIT,
            { map { $_ => $stripe->retrieve_invoice_async($_) } @$invoice_ids },
            sub ( $id, $err ) { $self->app->log->warn("bookings panel: invoice $id not read: $err") } );
    }

    # A promise of { invoice id => pay link } from $lookups, { invoice id => promise of Stripe's
    # invoice }, for the invoices Stripe reports open. A slow Stripe must not hold the page:
    # whatever has settled by $wait seconds is returned, and the rest are left out.
    # $failed->($id, $error) is told of each lookup that fails.
    sub links_within ( $class, $wait, $lookups, $failed = sub { } ) {
        my %links;
        my @settled = map {
            my $id = $_;
            $lookups->{$id}->then(
                sub ($invoice) { $links{$id} = $invoice->{hosted_invoice_url}
                    if ( $invoice->{status} // '' ) eq 'open' && $invoice->{hosted_invoice_url} },
                sub ($err) { $failed->( $id, $err ) } );
        } keys %$lookups;
        return Mojo::Promise->race( Mojo::Promise->all(@settled), Mojo::Promise->timer($wait) )
            ->then( sub { +{%links} } );
    }
}
