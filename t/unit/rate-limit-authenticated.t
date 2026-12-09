#!/usr/bin/env perl
# ABOUTME: Tests that signed-in and token-bearing requests are rate-limited per person, not per address.
# ABOUTME: Unknown credentials and sign-in paths keep their per-address limits; every request is counted once.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as );
use Test::Registry::Connector qw( connector_tenant connected_client mcp );
use Digest::SHA qw( sha256_hex );
use Registry;
use Registry::DAO::ApiKey;
use Registry::DAO::OAuthToken;
use Registry::DAO::Tenant;
use Registry::Middleware::RateLimit;

local $ENV{REGISTRY_BASE_DOMAINS} = 'localhost';
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p  = connector_tenant( $dao, 'ratelim' );
my $db = $dao->connect_schema('ratelim')->db;
my $h  = 'ratelim.localhost';

my $GENERAL = $Registry::Middleware::RateLimit::GENERAL_LIMIT;
my $AUTH    = $Registry::Middleware::RateLimit::AUTH_LIMIT;
my $AUTHED  = $Registry::Middleware::RateLimit::AUTHENTICATED_LIMIT;
my $BAD     = $Registry::Middleware::RateLimit::BAD_CREDENTIAL_LIMIT;

# Counters are fixed windows from a key's first request; a loaded machine can take over a minute
# to spend a budget, and the window would reset under the test. Pin it far past the file's run time.
local $Registry::Middleware::RateLimit::WINDOW_SECONDS = 24 * 3600;

# Counters live on each app's limiter, so a fresh app is a fresh budget; no wall-clock waiting.
sub fresh () { my $t = Test::Registry::Mojo->new('Registry'); $t->ua->max_redirects(0); $t }

# Connections are made with the limiter off: /oauth/token is a ten-a-minute path.
my %tok;
{
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
    $tok{$_} = connected_client( fresh(), $h, $p->{$_} )->{access_token} for qw( admin staff finance_staff );
    $tok{revoked} = connected_client( fresh(), $h, $p->{admin} )->{access_token};
    my $row = Registry::DAO::OAuthToken->authenticate( $db, $tok{revoked}, $p->{tenant}->id );
    Registry::DAO::OAuthToken->revoke_grant( $db, $row->grant_id, $p->{admin}->id );
}
my ( $api_key, $expired_key ) = Registry::DAO::ApiKey->generate( $db, { user_id => $p->{staff}->id, name => 'old' } );
$api_key->update( $db, { expires_at => \q{now() - interval '1 minute'} } );

sub code_of ($t, $path, %h) { $t->ua->get( $path => { Host => $h, %h } )->res->code }
sub status_of ($t, $token) { mcp( $t, $h, $token, 'tools/list' ); $t->tx->res->code }
sub mcp_ok ($t, $token) { is status_of( $t, $token ), 200, 'mcp 200' }

subtest 'a token holder keeps going past the per-IP limit' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $t = fresh();
    my @bad = grep { status_of( $t, $tok{finance_staff} ) != 200 } 1 .. $GENERAL + 20;
    is scalar @bad, 0, 'every request from one address is served';
};

subtest 'two people behind one address have separate budgets' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $t = fresh();
    my @bad = grep { status_of( $t, $tok{admin} ) != 200 } 1 .. $AUTHED;
    is scalar @bad, 0, 'the admin spends the whole budget';
    mcp_ok( $t, $tok{staff} );
    mcp( $t, $h, $tok{admin}, 'tools/list' );
    is $t->tx->res->code, 429, 'the admin is over';
    ok $t->tx->res->headers->header('Retry-After'), 'with Retry-After';
};

subtest 'a signed-in browser session is counted against its person' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $t = fresh();
    authenticate_as( $t, $p->{admin} );
    my @bad = grep { code_of( $t, '/admin/connections' ) != 200 } 1 .. $GENERAL + 20;
    is scalar @bad, 0, 'served past the per-address limit';
};

subtest 'an expired or revoked token counts against its person, not the address' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $t = fresh();
    my @bad = grep { status_of( $t, $tok{revoked} ) != 401 } 1 .. $AUTHED;
    is scalar @bad, 0, 'a revoked token is refused 401 well past the bad-credential limit';
    is status_of( $t, $tok{admin} ), 429, 'and it spent its owner\'s budget';
    mcp_ok( $t, $tok{finance_staff} );    # same address, another person

    my $k = fresh();
    my @badk = grep { code_of( $k, '/admin/connections', Authorization => "Bearer $expired_key" ) != 401 } 1 .. $AUTHED;
    is scalar @badk, 0, 'an expired API key is refused 401 well past the bad-credential limit';
    is status_of( $k, $tok{staff} ), 429, 'and it spent its owner\'s budget';
    mcp_ok( $k, $tok{finance_staff} );
};

subtest 'unknown tokens are counted per address, and a good token from a spent address is refused' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $t = fresh();
    my @bad = grep { status_of( $t, 'roa_' . 'x' x 43 ) != 401 } 1 .. $BAD;
    is scalar @bad, 0, 'each unknown token is refused 401';
    is status_of( $t, $tok{finance_staff} ), 429, 'then even a good token from that address is refused';

    my $s = fresh();
    $s->get_ok('/');
    authenticate_as( $s, $p->{admin} );
    $s->get_ok( '/admin/connections' => { Host => $h } )->status_is(200);
    code_of( $s, '/admin/connections', Authorization => 'Bearer rk_' . 'y' x 43 ) for 1 .. $BAD;
    $s->get_ok( '/admin/connections' => { Host => $h } )->status_is(429);
};

subtest 'credential-issuing paths stay at 10 a minute per address, signed in or not' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $t = fresh();
    authenticate_as( $t, $p->{admin} );
    $t->get_ok('/admin/connections' => { Host => $h })->status_is(200);    # the session now carries the person
    my @bad = grep { $t->ua->post( '/oauth/token' => { Host => $h } => form => { grant_type => 'x' } )->res->code == 429 } 1 .. $AUTH;
    is scalar @bad, 0, 'ten are answered by the endpoint';
    $t->post_ok( '/oauth/token' => { Host => $h } => form => { grant_type => 'x' } )->status_is(429);
};

subtest 'anonymous requests keep the per-address limit' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $t = fresh();
    my @bad = grep { code_of( $t, '/health' ) != 200 } 1 .. $GENERAL;
    is scalar @bad, 0, 'each is counted once, so all of the budget is served';
    $t->get_ok('/health')->status_is(429);
};

# Small budgets: the limiter's limits are package variables, and the counters live on each fresh app.
sub with_limits ( %v ) {
    no strict 'refs';
    my @undo = map { my $n = "Registry::Middleware::RateLimit::$_"; my $old = $$n; $$n = $v{$_}; [ $n, $old ] } keys %v;
    return Scope::Guard->new( sub { ${ $_->[0] } = $_->[1] for @undo } );
}
{ package Scope::Guard; sub new ($c, $cb) { bless { cb => $cb }, $c } sub DESTROY ($s) { $s->{cb}->() } }

subtest 'credentialed requests have a per-address ceiling, whatever the token' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    local $ENV{MOJO_REVERSE_PROXY} = 1;    # so X-Forwarded-For names the peer, as behind Render
    my $g = with_limits( CREDENTIAL_IP_LIMIT => 6 );
    my $t = fresh();
    my %ip = ( 'X-Forwarded-For' => '203.0.113.5' );
    my @bad = grep { ( mcp( $t, $h, $tok{revoked}, 'tools/list', {}, \%ip ), $t->tx->res->code )[1] != 401 } 1 .. 6;
    is scalar @bad, 0, 'a revoked token is refused 401 up to the ceiling';
    mcp( $t, $h, $tok{revoked}, 'tools/list', {}, \%ip );
    is $t->tx->res->code, 429, 'then 429 at once';
    ok $t->tx->res->headers->header('Retry-After'), 'with Retry-After';
    mcp( $t, $h, $tok{admin}, 'tools/list', {}, { 'X-Forwarded-For' => '203.0.113.6' } );
    is $t->tx->res->code, 200, 'the same owner from another address is served';
};

subtest 'a non-OAuth bearer at /mcp is counted like any other credential' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $g = with_limits( BAD_CREDENTIAL_LIMIT => 4, AUTHENTICATED_LIMIT => 4 );
    my $t = fresh();
    my @bad = grep { status_of( $t, 'rk_live_' . 'z' x 43 ) != 401 } 1 .. 4;
    is scalar @bad, 0, 'an unknown key is refused 401';
    is status_of( $t, $tok{finance_staff} ), 429, 'and counted against the address';

    my $k = fresh();
    my @badk = grep { status_of( $k, $expired_key ) != 401 } 1 .. 4;
    is scalar @badk, 0, 'a known key is refused 401';
    is status_of( $k, $tok{staff} ), 429, 'and counted against its owner';
    is status_of( $k, $tok{finance_staff} ), 200, 'not against the address';
};

subtest 'a session over its person\'s budget gets 429, and another person on the address does not' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $g = with_limits( AUTHENTICATED_LIMIT => 5 );
    my $t = fresh();
    authenticate_as( $t, $p->{admin} );
    code_of( $t, '/admin/connections' );    # the first request is the one that signs the session in
    my @bad = grep { code_of( $t, '/admin/connections' ) != 200 } 1 .. 5;
    is scalar @bad, 0, 'five requests are served';
    is code_of( $t, '/admin/connections' ), 429, 'the sixth is refused';
    mcp_ok( $t, $tok{staff} );
};

subtest 'a post-auth 429 survives the canonical-domain redirect' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $g = with_limits( AUTHENTICATED_LIMIT => 2 );
    my $c = connector_tenant( $dao, 'canonrl' );
    Registry::DAO::Tenant->find( $dao->db, { slug => 'canonrl' } )->update_canonical_domain( $dao->db, 'canonrl.example' );
    my ( undef, $key ) = Registry::DAO::ApiKey->generate( $dao->connect_schema('canonrl')->db, { user_id => $c->{admin}->id, name => 'k' } );
    my $t = fresh();
    my %h = ( Host => 'canonrl.localhost', Authorization => "Bearer $key" );
    is $t->ua->get( '/admin/connections' => \%h )->res->code, 301, 'under the limit the redirect applies' for 1 .. 2;
    my $res = $t->ua->get( '/admin/connections' => \%h )->res;
    is $res->code, 429, 'over it, the 429 stands';
    ok $res->headers->header('Retry-After'), 'with Retry-After';
};

done_testing;
