# ABOUTME: Test helpers for the Claude connector: ageing a rotation without sleeping, and a tenant with one member of each kind.
# ABOUTME: Test-only, so nothing here reaches lib/.
use 5.42.0;
use warnings;

package Test::Registry::Connector;

use Digest::SHA qw( sha256_hex );
use Exporter 'import';
use Mojo::Pg;
use Registry::DAO;
use Registry::DAO::OAuthToken;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Test::Registry::Helpers qw( join_tenant );

our @EXPORT_OK = qw( rotated_seconds_ago connector_tenant );

# Sets the refresh token's rotated_at to now() - $seconds, in the caller's transaction,
# so the DAO's own now() comparison sees exactly that age.
sub rotated_seconds_ago ( $db, $refresh_plaintext, $seconds ) {
    my $token = Registry::DAO::OAuthToken->find( $db, { token_hash => sha256_hex($refresh_plaintext) } )
        or die 'rotated_seconds_ago: no such token';
    $token->update( $db, { rotated_at => \[ q{now() - interval '1 second' * ?}, $seconds ] } );
}

# A provisioned tenant $slug with an admin, a staff member, a staff member who may
# see finances, and a parent. Each has a registry account, a membership here and a
# copy in the tenant's schema, as an invited member has. The first argument is a
# Registry::DAO or a Mojo::Pg::Database; the grant runs on the tenant's own handle.
sub connector_tenant ( $dao, $slug ) {
    my ( $db, $tenant_db );
    if ( $dao isa Registry::DAO ) {
        ( $db, $tenant_db ) = ( $dao->db, undef );
    }
    else {    # a Mojo::Pg::Database
        $db = $dao;
        my $pg = $db->pg;
        my $scoped = Mojo::Pg->new->dsn( $pg->dsn )->username( $pg->username )->password( $pg->password )
            ->search_path( [ $slug, 'public' ] );
        $tenant_db = $scoped->db;
        $tenant_db->{registry_pg} = $scoped;    # the handle owns its Mojo::Pg
    }
    Registry::DAO::Tenant->provision( $db, { name => "Connector $slug", slug => $slug, users => [] } );
    my %member;
    for my $role (qw( admin staff finance_staff parent )) {
        my $type = $role eq 'finance_staff' ? 'staff' : $role;
        my $user = Registry::DAO::User->create( $db, {
            username => "${slug}_$role", name => "\u$role", user_type => $type,
            email => "${slug}_$role\@connector.test",
        } );
        join_tenant( $db, $user, $type, $slug );
        $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $user->id );
        $member{$role} = $user;
    }
    $tenant_db //= $dao->connect_schema($slug)->db;
    $member{finance_staff}->set_finances( $tenant_db, 1, $member{admin} );
    return { tenant => Registry::DAO::Tenant->find( $db, { slug => $slug } ), %member };
}

1;
