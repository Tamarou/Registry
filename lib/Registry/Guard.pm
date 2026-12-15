# ABOUTME: Named guard predicates: who may reach a route, asked of an explicit requester and never rendering.
# ABOUTME: guarded('name') wraps one for an `under`, rendering today's refusal through require_guard on false.
use 5.42.0;

package Registry::Guard;

use Exporter 'import';
use Registry::DAO::Tenant;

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
    parent_admin_staff => sub ( $db, $r ) { has_role( $db, $r, 'parent', 'admin', 'staff' ) },
    # The roles Registry::Controller::Messages serves: a parent's inbox, staff's compose page.
    message_center => sub ( $db, $r ) { has_role( $db, $r, 'parent', 'admin', 'staff', 'instructor' ) },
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

1;
