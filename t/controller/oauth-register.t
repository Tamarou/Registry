#!/usr/bin/env perl
# ABOUTME: Tests dynamic client registration (RFC 7591) at /oauth/register, driven through the real route.
# ABOUTME: Clients are public and per tenant, registration needs no CSRF token, and refusals are RFC 7591 JSON.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant );
use Registry::DAO::OAuthClient;

local $ENV{REGISTRY_BASE_DOMAINS} = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;    # one client address makes more than 10 registrations here
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
connector_tenant( $dao, 'sacp' );
connector_tenant( $dao, 'othertenant' );
my $h  = { Host => 'sacp.localhost' };
my $cb = 'https://claude.ai/api/mcp/auth_callback';

my $t = Test::Mojo->new('Registry');
sub register ( $meta = {}, $headers = $h ) {
    $t->post_ok( '/oauth/register' => $headers => json =>
          { client_name => 'Claude', redirect_uris => [$cb], %$meta } );
}

subtest 'registration returns a public client' => sub {
    register( { token_endpoint_auth_method => 'client_secret_post' } )->status_is(201)
      ->json_is( '/token_endpoint_auth_method' => 'none' )->json_has('/client_id')->json_hasnt('/client_secret')
      ->json_is( '/redirect_uris' => [$cb] )->json_is( '/client_name' => 'Claude' );
};

subtest 'registration works in production mode, loopback redirect included' => sub {
    $t->app->mode('production');
    register( { redirect_uris => ['http://127.0.0.1:53682/callback'] } )->status_is(201)
      ->json_is( '/redirect_uris' => ['http://127.0.0.1:53682/callback'] );
    register( { redirect_uris => ['http://claude.example/cb'] } )->status_is(400)
      ->json_is( '/error' => 'invalid_redirect_uri' );
    $t->app->mode('development');
};

subtest 'registration needs no CSRF token' => sub {
    my $plain = Test::Mojo->new('Registry');    # no session, no token
    $plain->post_ok( '/oauth/register' => $h => json => { client_name => 'Claude', redirect_uris => [$cb] } )
      ->status_is(201);
};

subtest 'other POSTs still need a CSRF token' => sub {
    my $plain = Test::Mojo->new('Registry');
    $plain->post_ok( '/auth/magic/request' => $h )->status_is(403);
    $plain->post_ok( $_ => $h => json => { client_name => 'Claude', redirect_uris => [$cb] } )->status_is( 403, "refused: $_" )
        for '/OAuth/register', '/oauth/%72egister', '/oauth/register/';
};

subtest 'invalid redirect uris are refused with invalid_redirect_uri' => sub {
    for my $bad ( 'https://claude.ai/cb#frag', 'https://user:pw@claude.ai/cb', 'javascript:alert(1)', 'http://evil.example/cb' ) {
        register( { redirect_uris => [$bad] } )->status_is( 400, "refused: $bad" )
          ->json_is( '/error' => 'invalid_redirect_uri' )->json_has('/error_description');
    }
    register( { redirect_uris => [] } )->status_is(400)->json_is( '/error' => 'invalid_redirect_uri' );
};

subtest 'invalid client metadata is refused with invalid_client_metadata, never a 500' => sub {
    register( { client_name => 'x' x 10_000 } )->status_is(400)->json_is( '/error' => 'invalid_client_metadata' );
    register( { grant_types => ['password'] } )->status_is(400)->json_is( '/error' => 'invalid_client_metadata' );
    $t->post_ok( '/oauth/register' => { %$h, 'Content-Type' => 'application/json' } => '{not json' )->status_is(400)
      ->json_is( '/error' => 'invalid_client_metadata' );
    $t->post_ok( '/oauth/register' => $h => json => [1] )->status_is(400)
      ->json_is( '/error' => 'invalid_client_metadata' );
};

subtest 'a client registered at one tenant does not exist at another' => sub {
    register()->status_is(201);
    my $id = $t->tx->res->json('/client_id');
    ok( Registry::DAO::OAuthClient->find_client( $dao->connect_schema('sacp')->db, $id ), 'found where it registered' );
    ok( !Registry::DAO::OAuthClient->find_client( $dao->connect_schema('othertenant')->db, $id ), 'absent elsewhere' );
};

subtest 'registration is limited to the login tier' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $limited = Test::Mojo->new('Registry');
    my $go = sub { $limited->post_ok( '/oauth/register' => $h =>
          json => { client_name => 'Claude', redirect_uris => [$cb] } ) };
    $go->()->status_is(201) for 1 .. 10;
    $go->()->status_is(429);
};

subtest 'an encoded spelling of a limited path is limited too' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $limited = Test::Mojo->new('Registry');
    $limited->post_ok( '/oauth/%72egister' => $h => json => {} ) for 1 .. 10;    # refused by CSRF, still counted
    $limited->post_ok( '/oauth/%72egister' => $h => json => {} )->status_is(429);
};

subtest 'a body over 64 KiB is refused before it is parsed' => sub {
    register( { client_name => 'Claude', pad => 'x' x 70_000 } )->status_is(400)
      ->json_is( '/error' => 'invalid_client_metadata' );
    $t->post_ok( '/oauth/register' => $h => json => [1] )->status_is(400)
      ->json_is( '/error_description' => 'The body must be a JSON object.' );
    $t->post_ok( '/oauth/register' => { %$h, 'Content-Type' => 'application/json' } => '{not json' )->status_is(400)
      ->json_is( '/error_description' => 'The body must be a JSON object.' );
};

done_testing;
