# ABOUTME: Single-step admin dashboard workflow step with section-aware data loading.
# ABOUTME: Loads full dashboard or individual sections based on params; stays on page.
use 5.42.0;
use Object::Pad;
use JSON::PP ();    # JSON::PP::true below; nothing else is sure to load it

require Registry::DAO::WorkflowStep;

class Registry::DAO::WorkflowSteps::AdminDashboardOverview :isa(Registry::DAO::WorkflowStep) {

method process ($db, $data, $run = undef) {
    # Dashboard is read-only; all POSTs stay on the same page.
    # Decisions (refund and change approvals) are made in the entitlement-decision workflow.
    return { stay => 1 };
}

method prepare_template_data ($db, $run, $params = {}) {
    my $section = $params->{section};
    my $data    = $run->data || {};
    my $slug    = $data->{__tenant_slug};
    my $user_id = $data->{user_id} // ( $data->{user} || {} )->{id};

    # Decided before the section branch, so a reload cannot skip it.
    require Registry::DAO::Tenant;
    my $finances = defined $slug && defined $user_id && Registry::DAO::Tenant->can_see_finances( $db, $slug, $user_id ) ? 1 : 0;

    # If a specific section is requested, load only that section's data
    if ($section) {
        return $self->_load_section($db, $section, $params, $finances);
    }

    # Full page load: get everything, and the home's menu from this step's
    # metadata for home/_menu (which asks the run gate of each entry).
    my $bulk = $self->_bulk_allowance( $db, $slug );
    my $menu = $self->metadata->{menu};
    return {
        %{ $self->_load_full_dashboard($db, $finances) },
        menu             => ref $menu eq 'ARRAY' ? $menu : [],
        can_see_finances => $finances,
        payments_blocked => $self->_payments_blocked( $db, $slug ),
        ( $bulk ? ( bulk_allowance => $bulk ) : () ),
    };
}

# { used, units } of the tenant's bulk-email allowance, or undef while none applies
# (no grant that limits it, or a verified domain lifts it). Queued and scheduled
# mail counts, as it does where compose refuses.
method _bulk_allowance ( $db, $tenant_slug ) {
    return undef unless defined $tenant_slug && length $tenant_slug;
    require Registry::DAO::MeteringEvent;

    my $tenant = $db->query( 'SELECT id FROM registry.tenants WHERE slug = ?', $tenant_slug )->array // return undef;
    my $grant  = Registry::DAO::MeteringEvent->entitlement_for( $db, $tenant->[0], 'email sending' ) // return undef;
    return Registry::DAO::MeteringEvent->allowance( $db, $grant, 'email sending', { bulk => JSON::PP::true } );
}

# Whether this tenant has published something it cannot be paid for.
#
# The publish gate refuses a priced session while the tenant is not Connect
# ready, and the checkout refuses the charge -- but a Connect account can stop
# working after publication (Stripe restricting an account does exactly that),
# and then the first person to find out is a parent at checkout who has no reason
# to tell anybody. #410 settled that the gate stays, so the tenant has to be told
# here, where they can act on it.
#
# Conditional on actually having a priced published session, deliberately. A
# tenant running free programmes needs no Connect account, and the publish gate
# lets them publish without one -- warning them would be nagging about a setup
# step they do not need.
method _payments_blocked ( $db, $tenant_slug ) {
    return undef unless defined $tenant_slug && length $tenant_slug;

    require Registry::DAO::Tenant;

    # registry-qualified: this runs on the tenant's own schema, where
    # clone_schema has left an empty copy of `tenants`.
    my $row = $db->query(
        'SELECT * FROM registry.tenants WHERE slug = ?', $tenant_slug )->hash;
    my $tenant = $row ? Registry::DAO::Tenant->new(%$row) : undef;
    return undef if $tenant && $tenant->stripe_connect_ready;

    # A published session (every day published) that a published, current offer version prices above zero.
    my $priced = $db->query( q{
        SELECT COUNT(*)
          FROM resources r
         WHERE EXISTS (SELECT 1 FROM events ev WHERE ev.session_resource_id = r.id)
           AND NOT EXISTS (SELECT 1 FROM events ev WHERE ev.session_resource_id = r.id AND ev.status <> 'published')
           AND EXISTS (SELECT 1 FROM offer_versions v
                        WHERE v.published_at IS NOT NULL AND v.superseded_at IS NULL AND v.price_cents > 0
                          AND ( v.resource_id = r.id
                                OR r.id IN (SELECT s.resource_id FROM offer_version_resources s WHERE s.offer_version_id = v.id) ))
    } )->array->[0] // 0;

    return undef unless $priced;

    return {
        sessions     => 0 + $priced,
        action_url   => '/offer-publishing',
        action_label => 'Set up payments',
    };
}

method _load_full_dashboard ($db, $finances) {
    require Registry::DAO::AdminDashboard;

    # Load overview stats directly (simple aggregate queries, unlikely to fail)
    my $overview_stats = eval { Registry::DAO::AdminDashboard->get_overview_stats($db) } || {};
    delete $overview_stats->{monthly_revenue} unless $finances;

    # Load each section independently so one failure doesn't block the page
    my $programs      = eval { $self->_load_section($db, 'program_overview', {}, $finances)->{programs} } || [];
    my $waitlist_data = eval { $self->_load_section($db, 'waitlist_management', {})->{waitlist_data} } || [];
    my $pending_requests = eval { Registry::DAO::AdminDashboard->pending_requests($db) } || [];
    my $notifications = eval { $self->_load_section($db, 'recent_notifications', {})->{notifications} } || [];
    my $enrollment_alerts = eval { Registry::DAO::AdminDashboard->get_enrollment_alerts($db) } || [];
    my $waitlist_summary  = eval { Registry::DAO::AdminDashboard->get_waitlist_summary($db) } || [];

    return {
        overview_stats    => $overview_stats,
        enrollment_alerts => $enrollment_alerts,
        waitlist_summary  => $waitlist_summary,
        programs          => $programs,
        program_summary   => $programs,   # alias for bulk message modal
        time_range        => 'current',
        waitlist_data     => $waitlist_data,
        pending_requests  => $pending_requests,
        status_filter     => 'all',
        notifications     => $notifications,
        type_filter       => 'all',
    };
}

method _load_section ($db, $section, $params, $finances = 0) {
    if ($section eq 'program_overview') {
        require Registry::DAO::AdminDashboard;
        my $range = $params->{range} || 'current';
        return {
            programs   => eval { Registry::DAO::AdminDashboard->program_overview($db, $range, finances => $finances) } || [],
            time_range => $range,
            _section   => 'program_overview',
        };
    }
    elsif ($section eq 'todays_events') {
        require Registry::DAO::Event;
        my $date = $params->{date} || DateTime->now->ymd;
        return {
            events        => eval { Registry::DAO::Event->get_events_for_date($db, $date) } || [],
            selected_date => $date,
            _section      => 'todays_events',
        };
    }
    elsif ($section eq 'waitlist_management') {
        require Registry::DAO::AdminDashboard;
        my $status = $params->{status} || 'all';
        return {
            waitlist_data => eval { Registry::DAO::AdminDashboard->waitlist($db, $status) } || [],
            status_filter => $status,
            _section      => 'waitlist_management',
        };
    }
    elsif ($section eq 'recent_notifications') {
        require Registry::DAO::Notification;
        my $type   = $params->{type}  || 'all';
        my $limit  = $params->{limit} || 10;
        return {
            notifications => eval { Registry::DAO::Notification->get_recent_for_admin($db, $limit, $type) } || [],
            type_filter   => $type,
            _section      => 'recent_notifications',
        };
    }
    elsif ($section eq 'pending_requests') {
        require Registry::DAO::AdminDashboard;
        return {
            pending_requests => eval { Registry::DAO::AdminDashboard->pending_requests($db) } || [],
            _section         => 'pending_requests',
        };
    }

    # Unknown section -- return full dashboard
    return { %{ $self->_load_full_dashboard($db, $finances) }, can_see_finances => $finances };
}

}
