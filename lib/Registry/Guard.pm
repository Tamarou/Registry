# ABOUTME: Named guard predicates: who may reach a route, asked of an explicit requester and never rendering.
# ABOUTME: guarded('name') wraps one for an `under`, rendering today's refusal through require_guard on false.
use 5.42.0;

package Registry::Guard;

use Exporter 'import';
use Registry::DAO::Tenant;

use Registry::Refusal;

our @EXPORT_OK = qw( guarded has_role is_platform_admin is_operator request_on_platform );

# A requester is a hash: { user => the signed-in user's hash or undef, role => their role in the
# request's tenant (the membership's, ADR 005 ruling 4), tenant => the request tenant's slug }.
# Every predicate takes ($db, $requester) and answers 1 or 0. None reads a controller, a stash or
# a request, so a step or a landing page can ask with whatever requester it was handed.

sub _user_id ($requester) {
    my $user = ref $requester eq 'HASH' ? $requester->{user} : undef;
    return ref $user eq 'HASH' && defined $user->{id} && length $user->{id} ? $user->{id} : undef;
}

# Signed in, and holding one of @roles in the request's tenant.
sub has_role ( $db, $requester, @roles ) {
    return 0 unless defined _user_id($requester);
    my $role = $requester->{role};
    return 0 unless defined $role && length $role;
    return ( grep { defined && $_ eq $role } @roles ) ? 1 : 0;
}

# An admin member of the platform tenant. See Registry::DAO::Tenant::is_platform_admin.
sub is_platform_admin ( $db, $requester ) {
    my $id = _user_id($requester) // return 0;
    return Registry::DAO::Tenant->is_platform_admin( $db, $id ) ? 1 : 0;
}

# An admin of a tenant holding the operator right. Asked of the data, never of the platform's slug
# or id, so removing the platform's holding refuses even its owner. See
# Registry::DAO::Tenant::admin_of_holder.
sub is_operator ( $db, $requester ) {
    my $id = _user_id($requester) // return 0;
    return Registry::DAO::Tenant->admin_of_holder( $db, $id, 'operator' ) ? 1 : 0;
}

# Is the request's tenant the platform tenant row? Compared row to row, so a tenant whose slug or
# name imitates the platform's is not the platform; whatever chose the request's tenant (host,
# verified domain, an X-As-Tenant the membership check admitted) chose it before this is asked.
sub request_on_platform ( $db, $requester ) {
    my $slug = ref $requester eq 'HASH' ? $requester->{tenant} : undef;
    return 0 unless defined $slug && length $slug;
    my $tenant   = Registry::DAO::Tenant->find( $db, { slug => $slug } ) or return 0;
    my $platform = Registry::DAO::Tenant->platform($db)                 or return 0;
    return $tenant->id eq $platform->id ? 1 : 0;
}

our %GUARD = (
    signed_in          => sub ( $db, $r ) { defined _user_id($r) ? 1 : 0 },
    admin              => sub ( $db, $r ) { has_role( $db, $r, 'admin' ) },
    admin_or_staff     => sub ( $db, $r ) { has_role( $db, $r, 'admin', 'staff' ) },
    family_or_staff    => sub ( $db, $r ) { has_role( $db, $r, 'parent', 'student', 'admin', 'staff' ) },
    # A family's own pages: their bookings and messages, which no one else's role reaches. A student
    # is family, seeing only the bookings they hold and the messages addressed to them (ADR 008, decision 10).
    family => sub ( $db, $r ) { has_role( $db, $r, 'parent', 'student' ) },
    # The roles Registry::Controller::Messages serves: a family's inbox, staff's compose page.
    message_center => sub ( $db, $r ) { has_role( $db, $r, 'parent', 'student', 'admin', 'staff' ) },
    # Who may see money: an admin, or staff granted finances (Registry::DAO::Tenant::can_see_finances).
    finances => sub ( $db, $r ) {
        has_role( $db, $r, 'admin', 'staff' )
          && Registry::DAO::Tenant->can_see_finances( $db, $r->{tenant}, _user_id($r) ) ? 1 : 0;
    },
    platform_admin      => \&is_platform_admin,
    operator            => \&is_operator,
    request_on_platform => \&request_on_platform,
);

# The predicate named $name, or a death: an unknown name never admits.
sub predicate ($name) {
    die "No guard named '" . ( $name // '' ) . "'\n" unless defined $name && exists $GUARD{$name};
    return $GUARD{$name};
}

# An `under` callback for the guard $name: ->to( cb => guarded('admin') ). Dies here, at route
# setup, for a name with no predicate.
sub guarded ($name) {
    predicate($name);
    return sub ($c) { $c->require_guard($name) };
}

# Authority in the page (ADR 008, decision 3). A page is chosen by its workflow's slug and a step's
# class by the tenant's own row, which a tenant admin can author under any slug, so the run gate
# cannot protect a page whose authority is not the request tenant's own. Each such shipped
# template declares its guard on its first line (`page_requires`), and this list names the same
# guard for it, so a stored row that shadows the file without the declaration is still refused:
# the renderer asks this list before any listed template renders, and the run gate asks it of a
# slug before any of that slug's steps run. t/security/page-authority-declared.t holds every
# template here to its declaration, in the file and in every stored row.
our %PAGE_AUTHORITY = (
    # Signup makes a tenant on the platform, against the platform's signup places.
    ( map { ( "tenant-signup/$_" => 'request_on_platform' ) } qw( index _landing landing profile users review complete ) ),
    # The fee-refund exception reads and refunds another tenant's payment.
    ( map { ( "platform-fee-refund-exception/$_" => 'operator' ) } qw( find-payment confirm apply complete ) ),
    # The platform's own screens, each a page workflow keeping its old /platform route's guard.
    ( map { ( "platform-$_/index" => 'platform_admin' ) } qw( tenants runbook settings ) ),
    # The platform admin's home.
    'platform-dashboard/index' => 'platform_admin',
    ( map { ( "platform-$_/index" => 'operator' ) } qw( revenue usage ) ),
);

# The guard the template $name (as 'slug/step', no format or handler) declares, or undef.
sub page_authority ($name) {
    return defined $name ? $PAGE_AUTHORITY{$name} : undef;
}

# Every guard the shipped pages under the workflow slug $slug declare, sorted and distinct. A run
# of $slug renders only '$slug/...' templates, so these are what its requester must pass.
sub slug_authority ($slug) {
    return () unless defined $slug && length $slug;
    my %guard = map { $PAGE_AUTHORITY{$_} => 1 } grep { index( $_, "$slug/" ) == 0 } keys %PAGE_AUTHORITY;
    return sort keys %guard;
}

# undef when $requester passes the guard $name, else a Registry::Refusal (returned, not thrown).
# An unknown name or a missing requester refuses: absence is never read as admitted.
sub refusal ( $db, $requester, $name ) {
    $db = $db->db if $db isa Registry::DAO;
    my $predicate = defined $name ? $GUARD{$name} : undef;
    return Registry::Refusal->for_guard($name) unless $predicate && ref $requester eq 'HASH';
    return $predicate->( $db, $requester ) ? undef : Registry::Refusal->for_guard($name);
}

# The refusal a step class answers with before it fetches anything: as refusal(), and also
# refused when $requester's tenant is not the tenant whose schema $db is in, so a requester
# handed in for one tenant admits nothing in another's.
sub step_refusal ( $db, $requester, $name ) {
    my $tenant = ref $requester eq 'HASH' ? $requester->{tenant} : undef;
    return Registry::Refusal->for_guard($name)
        unless defined $tenant && $tenant eq Registry::DAO::Tenant->schema_slug($db);
    return refusal( $db, $requester, $name );
}

# The requester a step answers to when no request hands it one (a run's later steps, a job):
# the tenant whose schema $db is in, with nobody signed in. Taken from the schema, never from a
# run's data, which a request's params are merged into.
sub schema_requester ($db) {
    return { user => undef, role => undef, tenant => Registry::DAO::Tenant->schema_slug($db) };
}

# Dies with a Registry::Refusal unless the tenant whose schema $db is in passes the guard $name:
# what a step asks before it reads or writes, whichever workflow row composed it.
sub refuse_in_schema ( $db, $name ) {
    my $refusal = step_refusal( $db, schema_requester($db), $name );
    die $refusal if $refusal;
    return;
}

1;
