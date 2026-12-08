# ABOUTME: Test helpers for the Claude connector: ageing a rotation without sleeping, and a tenant with one member of each kind.
# ABOUTME: Test-only, so nothing here reaches lib/.
use 5.42.0;
use warnings;

package Test::Registry::Connector;

use Digest::SHA qw( sha256 sha256_hex );
use MIME::Base64 qw( encode_base64url );
use Mojo::URL;
use Exporter 'import';
use Mojo::Pg;
use MCP::Constants qw( PROTOCOL_VERSION META_PROTOCOL_VERSION META_CLIENT_CAPABILITIES );
use Registry::DAO;
use Registry::DAO::OAuthToken;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Test::Registry::Helpers qw( authenticate_as join_tenant );

our @EXPORT_OK = qw( rotated_seconds_ago connector_tenant connected_client authorize_code s256 mcp );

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

sub s256 ($verifier) { encode_base64url( sha256($verifier) ) }

# Approves a connection on the consent screen as the person $t is signed in as; returns the code from the redirect.
sub authorize_code ( $t, $host, $client_id, $redirect_uri, $verifier ) {
    $t->ua->max_redirects(0);
    $t->post_ok( '/oauth/authorize' => { Host => $host } => form => {
        response_type => 'code', client_id => $client_id, redirect_uri => $redirect_uri,
        code_challenge => s256($verifier), code_challenge_method => 'S256', decision => 'approve',
    } )->status_is(302);
    return Mojo::URL->new( $t->tx->res->headers->location )->query->param('code');
}

# Registers a client at $host, signs $user in on $t, approves and exchanges, all through the real endpoints.
sub connected_client ( $t, $host, $user ) {
    my $cb = 'https://claude.ai/api/mcp/auth_callback';
    $t->post_ok( '/oauth/register' => { Host => $host } => json => { client_name => 'Claude', redirect_uris => [$cb] } )->status_is(201);
    my $client_id = $t->tx->res->json('/client_id');
    authenticate_as( $t, $user );
    my $verifier = 'v' x 43;
    my $code     = authorize_code( $t, $host, $client_id, $cb, $verifier );
    $t->post_ok( '/oauth/token' => { Host => $host } => form => {
        grant_type => 'authorization_code', code => $code, redirect_uri => $cb, client_id => $client_id, code_verifier => $verifier,
    } )->status_is(200);
    return { client_id => $client_id, redirect_uri => $cb, map { $_ => $t->tx->res->json("/$_") } qw( access_token refresh_token ) };
}

# One current-revision JSON-RPC request to /mcp on $host with $token, as the SDK's routing headers and _meta require.
# Returns the decoded body whatever the status; the caller reads $t->tx->res->code.
sub mcp ( $t, $host, $token, $method, $params = {}, $extra = {} ) {
    my %headers = (
        Host => $host, 'MCP-Protocol-Version' => PROTOCOL_VERSION, 'Mcp-Method' => $method,
        ( defined $token ? ( Authorization => "Bearer $token" ) : () ),
        ( $params->{name} ? ( 'Mcp-Name' => $params->{name} ) : () ), %$extra,
    );
    my $body = {
        jsonrpc => '2.0', id => 1, method => $method,
        params => { %$params, _meta => { META_PROTOCOL_VERSION() => PROTOCOL_VERSION, META_CLIENT_CAPABILITIES() => {} } },
    };
    $t->post_ok( '/mcp' => \%headers => json => $body );
    return $t->tx->res->json;
}

1;
