#!/usr/bin/env perl
# ABOUTME: Tests the two OAuth metadata documents each tenant publishes for the Claude connector.
# ABOUTME: They name the tenant's own canonical host, are never redirected, and cannot be moved by as-tenant.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as );
use Test::Registry::Connector qw( connector_tenant );
use Registry::DAO::TenantDomain;

local $ENV{REGISTRY_BASE_DOMAINS} = 'localhost';
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $sacp  = connector_tenant( $dao, 'sacp' );
my $other = connector_tenant( $dao, 'othertenant' );
my $host  = { Host => 'sacp.localhost' };

my $t = Test::Mojo->new('Registry');
$t->ua->max_redirects(0);

subtest 'the protected-resource document names the tenant\'s canonical host' => sub {
    $t->get_ok( '/.well-known/oauth-protected-resource' => $host )->status_is(200)
      ->json_is( '/resource' => 'http://sacp.localhost/mcp' )
      ->json_is( '/authorization_servers/0' => 'http://sacp.localhost' )
      ->json_is( '/scopes_supported' => ['registry:read'] )
      ->json_is( '/bearer_methods_supported' => ['header'] )
      ->header_is( 'Access-Control-Allow-Origin' => '*' )->header_is( 'Cache-Control' => 'no-store' );
    $t->get_ok( '/.well-known/oauth-protected-resource/mcp' => $host )->status_is(200)
      ->json_is( '/resource' => 'http://sacp.localhost/mcp' );
};

subtest 'the authorization-server document offers S256 only' => sub {
    $t->get_ok( '/.well-known/oauth-authorization-server' => $host )->status_is(200)
      ->json_is( '/code_challenge_methods_supported' => ['S256'] )
      ->json_is( '/issuer' => 'http://sacp.localhost' )
      ->json_is( '/authorization_endpoint' => 'http://sacp.localhost/oauth/authorize' )
      ->json_is( '/token_endpoint' => 'http://sacp.localhost/oauth/token' )
      ->json_is( '/registration_endpoint' => 'http://sacp.localhost/oauth/register' )
      ->json_is( '/revocation_endpoint' => 'http://sacp.localhost/oauth/revoke' )
      ->json_is( '/token_endpoint_auth_methods_supported' => ['none'] )
      ->json_is( '/grant_types_supported' => [qw( authorization_code refresh_token )] )
      ->header_is( 'Access-Control-Allow-Origin' => '*' )->header_is( 'Cache-Control' => 'no-store' );
};

subtest 'the origin carries the request\'s Host port' => sub {
    $t->get_ok( '/.well-known/oauth-authorization-server' => { Host => 'sacp.localhost:3000' } )->status_is(200)
      ->json_is( '/issuer' => 'http://sacp.localhost:3000' );
};

subtest 'a verified custom domain is the canonical host' => sub {
    my $db = $dao->db;
    $db->insert( 'tenant_domains', { tenant_id => $sacp->{tenant}->id, domain => 'studio.example', status => 'pending' } );
    my $td = Registry::DAO::TenantDomain->find_by_domain( $db, 'studio.example' );
    $td->mark_verified($db);
    $td->set_primary($db);
    $t->get_ok( '/.well-known/oauth-protected-resource' => { Host => 'studio.example' } )->status_is(200)
      ->json_is( '/resource' => 'http://studio.example/mcp' )
      ->json_is( '/authorization_servers/0' => 'http://studio.example' );
};

subtest 'metadata on a non-canonical host names the canonical one and is not redirected' => sub {
    $t->get_ok( '/.well-known/oauth-authorization-server' => $host )->status_is(200)
      ->json_is( '/issuer' => 'http://studio.example' );
    $t->get_ok( '/.well-known/oauth-protected-resource' => $host )->status_is(200)
      ->json_is( '/resource' => 'http://studio.example/mcp' );
};

subtest 'as-tenant cookie cannot move the metadata to another tenant' => sub {
    # The other studio's own admin is a member there, so acting as it is permitted elsewhere.
    my $as = Test::Mojo->new('Registry');
    $as->ua->max_redirects(0);
    authenticate_as( $as, $other->{admin} );
    $as->get_ok( '/.well-known/oauth-authorization-server' => { %$host, Cookie => 'as-tenant=othertenant' } )
      ->status_is(200)->json_is( '/issuer' => 'http://studio.example' );
    $as->get_ok( '/.well-known/oauth-protected-resource' => { %$host, 'X-As-Tenant' => 'othertenant' } )
      ->status_is(200)->json_is( '/resource' => 'http://studio.example/mcp' );
};

done_testing;
