# ABOUTME: Single-step admin dashboard workflow step with section-aware data loading.
# ABOUTME: Loads the full dashboard, or one named section (an unknown one is not found); stays on page.
use 5.42.0;
use Object::Pad;
use JSON::PP ();    # JSON::PP::true below; nothing else is sure to load it

require Registry::DAO::WorkflowStep;

class Registry::DAO::WorkflowSteps::AdminDashboardOverview :isa(Registry::DAO::WorkflowStep) {
use constant CONNECTOR => 'open';    # its templates hold the people on it in private_details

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

    # Full page load: get everything. The home's menu is the shell's, which
    # reads it from this step's metadata for whoever is viewing.
    my $bulk = $self->_bulk_allowance( $db, $slug );
    return {
        %{ $self->_load_full_dashboard($db, $finances) },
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

# What $read gives, or $empty when it dies: one broken panel must not take the page with it.
# $failed->{$name} is then set, and the page says so. The log gets the panel, the SQLSTATE and
# the place. The words of the error can hold what somebody typed, so they are logged only
# when the query itself is wrong (class 42): then they name a table, a column or a type.
method _panel ( $db, $failed, $name, $empty, $read ) {
    my $got = eval { $read->() };
    return $got // $empty unless $@;
    my $state   = $db->dbh->state;
    my ($why)   = $state =~ /\A42/ ? "$@" =~ /\A([^\n]*)/ : 'the reason is not logged, as it may hold what was typed';
    my ($where) = "$@" =~ /( at \S+ line [0-9]+)\.?\s*\z/;
    warn "admin dashboard: $name could not be read (" . ( $state ? "SQLSTATE $state" : 'no error of the database' ) . "): $why" . ( $where // '' ) . "\n";
    $failed->{$name} = 1;
    return $empty;
}

method _load_full_dashboard ($db, $finances) {
    require Registry::DAO::AdminDashboard;

    my $failed = {};
    my $overview_stats = $self->_panel( $db, $failed, 'overview', {}, sub { Registry::DAO::AdminDashboard->get_overview_stats($db) } );
    delete $overview_stats->{monthly_revenue} unless $finances;

    my $programs          = $self->_load_section($db, 'program_overview', {}, $finances, $failed)->{programs};
    my $waitlist_data     = $self->_load_section($db, 'waitlist_management', {}, $finances, $failed)->{waitlist_data};
    my $pending_requests  = $self->_load_section($db, 'pending_requests', {}, $finances, $failed)->{pending_requests};
    my $notifications     = $self->_load_section($db, 'recent_notifications', {}, $finances, $failed)->{notifications};
    my $enrollment_alerts = $self->_panel( $db, $failed, 'enrollment alerts', [], sub { Registry::DAO::AdminDashboard->get_enrollment_alerts($db) } );
    my $waitlist_summary  = $self->_panel( $db, $failed, 'waitlist summary', [], sub { Registry::DAO::AdminDashboard->get_waitlist_summary($db) } );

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
        not_loaded        => $failed,
    };
}

method _load_section ($db, $section, $params, $finances = 0, $failed = {}) {
    if ($section eq 'program_overview') {
        require Registry::DAO::AdminDashboard;
        my $range = $params->{range} || 'current';
        return {
            programs   => $self->_panel( $db, $failed, 'programs', [],
                sub { Registry::DAO::AdminDashboard->program_overview($db, $range, finances => $finances) } ),
            time_range => $range,
            _section   => 'program_overview',
            not_loaded => $failed,
        };
    }
    elsif ($section eq 'waitlist_management') {
        require Registry::DAO::AdminDashboard;
        my $status = $params->{status} || 'all';
        return {
            waitlist_data => $self->_panel( $db, $failed, 'waitlist', [], sub { Registry::DAO::AdminDashboard->waitlist($db, $status) } ),
            status_filter => $status,
            _section      => 'waitlist_management',
            not_loaded => $failed,
        };
    }
    elsif ($section eq 'recent_notifications') {
        require Registry::DAO::Notification;
        my $type   = $params->{type}  || 'all';
        my $limit  = $params->{limit} || 10;
        return {
            notifications => $self->_panel( $db, $failed, 'recent notifications', [],
                sub { Registry::DAO::Notification->get_recent_for_admin($db, $limit, $type) } ),
            type_filter   => $type,
            _section      => 'recent_notifications',
            not_loaded => $failed,
        };
    }
    elsif ($section eq 'pending_requests') {
        require Registry::DAO::AdminDashboard;
        return {
            pending_requests => $self->_panel( $db, $failed, 'pending requests', [], sub { Registry::DAO::AdminDashboard->pending_requests($db) } ),
            _section         => 'pending_requests',
            not_loaded => $failed,
        };
    }

    # An unknown section is not found: the whole dashboard would land in the
    # requesting panel's target.
    return { _not_found => 1 };
}

}
