#!/usr/bin/env perl
# ABOUTME: Tests POST /oauth/revoke (RFC 7009): any token of a grant ends the whole grant, and unknown tokens are answered 200.
# ABOUTME: Driven through the real route; a client can revoke only its own tokens.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Connector qw( connector_tenant connected_client );
use Registry::DAO::OAuthToken;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p = connector_tenant( $dao, 'sacp' );
connector_tenant( $dao, 'othertenant' );
my $db  = $dao->connect_schema('sacp')->db;
my $tid = $p->{tenant}->id;
my $h   = { Host => 'sacp.localhost' };
my $anon = Test::Mojo->new('Registry');

sub connect_one { connected_client( Test::Registry::Mojo->new('Registry'), 'sacp.localhost', $p->{admin} ) }
sub revoke ( $token, $client_id ) { $anon->post_ok( '/oauth/revoke' => $h => form => { token => $token, client_id => $client_id } ) }
sub works ($access) { Registry::DAO::OAuthToken->authenticate( $db, $access, $tid ) ? 1 : 0 }
sub live { $db->query('SELECT count(*) FROM oauth_tokens WHERE revoked_at IS NULL')->array->[0] }
sub refresh_status ($c) {
    $anon->post_ok( '/oauth/token' => $h => form => { grant_type => 'refresh_token', refresh_token => $c->{refresh_token}, client_id => $c->{client_id} } );
    $anon->tx->res->code;
}

subtest 'revoking the refresh token ends the grant' => sub {
    my $c = connect_one();
    revoke( $c->{refresh_token}, $c->{client_id} )->status_is(200)->content_is('')->header_is( 'Cache-Control' => 'no-store' )->header_is( Pragma => 'no-cache' );
    ok !works( $c->{access_token} ), 'the access token is dead too';
    is refresh_status($c), 400, 'and the refresh token no longer rotates';
};

subtest 'revoking the access token ends the grant' => sub {
    my $c = connect_one();
    revoke( $c->{access_token}, $c->{client_id} )->status_is(200)->content_is('');
    ok !works( $c->{access_token} ), 'the access token is dead';
    is refresh_status($c), 400, 'and so is the refresh token';
};

subtest 'an unknown token is answered 200 and changes nothing' => sub {
    my $c      = connect_one();
    my $before = live();
    revoke( 'roa_' . 'x' x 43, $c->{client_id} )->status_is(200)->content_is('');
    $anon->post_ok( '/oauth/revoke' => $h => form => { client_id => $c->{client_id} } )->status_is(200)->content_is('');
    is live(), $before, 'nothing was revoked';
    revoke( $c->{access_token}, '00000000-0000-0000-0000-000000000000' )->status_is(401)->json_is( '/error' => 'invalid_client' );
    revoke( $c->{access_token}, 'not-a-uuid' )->status_is(401)->json_is( '/error' => 'invalid_client' );
    ok works( $c->{access_token} ), 'an unknown client revoked nothing';
};

subtest 'another client cannot revoke the token' => sub {
    my $c     = connect_one();
    my $other = connect_one();
    revoke( $c->{access_token}, $other->{client_id} )->status_is(200)->content_is('');
    ok works( $c->{access_token} ), 'the token still works';
    is refresh_status($c), 200, 'and still rotates';
};

subtest 'a revoke at another tenant\'s host changes nothing' => sub {
    my $c = connect_one();
    $anon->post_ok( '/oauth/revoke' => { Host => 'othertenant.localhost' } => form => { token => $c->{access_token}, client_id => $c->{client_id} } )
      ->status_is(401)->json_is( '/error' => 'invalid_client' );
    ok works( $c->{access_token} ), 'the token is still live';
};

subtest 'the revoke endpoint needs no CSRF, but only at its exact path' => sub {
    my $plain = Test::Mojo->new('Registry');
    $plain->post_ok( '/oauth/revoke' => $h => form => { token => 'x', client_id => '00000000-0000-0000-0000-000000000000' } )->status_is(401);
    $plain->post_ok( $_ => $h => form => { token => 'x' } )->status_is( 403, "needs a token: $_" )
      for '/oauth/revoke/', '/oauth/%72evoke';
};

done_testing;
