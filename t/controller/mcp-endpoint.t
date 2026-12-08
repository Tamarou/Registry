#!/usr/bin/env perl
# ABOUTME: Tests POST /mcp: the bearer path, the 401 challenge, tenant and host binding, and the tenant_overview tool.
# ABOUTME: Connections are made through the real OAuth endpoints, and every call goes through the real MCP server.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as join_tenant );
use Test::Registry::Connector qw( connector_tenant connected_client mcp );
use Digest::SHA qw( sha256_hex );
use Mojo::JSON qw( decode_json encode_json );
use Registry;
use Registry::MCP;
use Registry::DAO::AdminDashboard;
use Registry::DAO::ApiKey;
use Registry::DAO::OAuthToken;
use Registry::DAO::TenantDomain;
use Registry::DAO::User;
use Registry::DAO::WaitlistEntry;
use Registry::MCP::Tools;
use DateTime;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking );

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p      = connector_tenant( $dao, 'sacp' );
my $other  = connector_tenant( $dao, 'othertenant' );
my $dom    = connector_tenant( $dao, 'domained' );
my $db     = $dao->connect_schema('sacp')->db;
my $odb    = $dao->connect_schema('othertenant')->db;
my $h      = 'sacp.localhost';
my $today  = DateTime->now( time_zone => 'America/New_York' )->ymd;

# sacp holds a program, an active enrollment, a waiting child and an event today; othertenant holds other counts.
{
    my $session = make_session( $db, time_zone => 'America/New_York', days => [$today], capacity => 1, waitlist => { kind => 'queue', offer_hold_hours => 24 } );
    my $version = session_offer( $db, $session );
    my ( $parent, $child ) = family_with_child( $db, child_name => 'Overview Kid' );
    paid_booking( $db, $session, $version, $parent, $child, 25000, ends_at => '2099-01-01T00:00:00Z' );
    my ( $wp, $wc ) = family_with_child( $db, child_name => 'Waiting Kid' );
    Registry::DAO::WaitlistEntry->join( $db, { resource_id => $session->id, family_member_id => $wc->id, payer_user_id => $wp->id } );
    make_session( $odb, time_zone => 'America/New_York', days => [ $today, "2027-06-08" ] ) for 1 .. 2;
}
my $canon  = 'http://sacp.localhost/.well-known/oauth-protected-resource';

# revenue_summary is real; this stand-in only covers it should the real one ever be absent (the real tool is what the filter is tested on).
my $server = Registry::MCP->server;
Registry::MCP::Tools::tool( $server, name => 'revenue_summary', description => 'test stand-in', code => sub ( $args, $x ) { { money => 1 } } )
    unless grep { $_->name eq 'revenue_summary' } $server->tools->@*;

my $m = Test::Registry::Mojo->new('Registry');
$m->ua->max_redirects(0);
my $buf = '';
sub capture ($code) {
    $buf = '';
    open my $fh, '>', \$buf or die $!;
    $m->app->log->handle($fh)->level('info');
    $code->();
    $m->app->log->level('fatal');
    return $buf;
}
sub connect_as ( $user, $host = $h ) { connected_client( Test::Registry::Mojo->new('Registry'), $host, $user ) }
sub call ( $host, $at, @rest ) { mcp( $m, $host, $at, @rest ) }
sub code ()        { $m->tx->res->code }
sub structured ($r) { $r->{result}{structuredContent} }
sub names ($r)      { [ sort map { $_->{name} } $r->{result}{tools}->@* ] }
sub tenant_overview ( $host, $at ) { call( $host, $at, 'tools/call', { name => 'tenant_overview', arguments => {} } ) }

my $admin_at   = connect_as( $p->{admin} )->{access_token};
my $staff_at   = connect_as( $p->{staff} )->{access_token};
my $finance_at = connect_as( $p->{finance_staff} )->{access_token};

subtest 'no token: 401 pointing at the canonical protected-resource document' => sub {
    $m->post_ok( '/mcp' => { Host => $h } => json => {} )->status_is(401)
      ->header_like( 'WWW-Authenticate' => qr/^Bearer resource_metadata="\Q$canon\E"/ );
};

subtest 'on a non-canonical host the 401 points at the canonical host' => sub {
    my $c   = connect_as( $dom->{admin}, 'domained.localhost' );
    my $db2 = $dao->db;
    $db2->insert( 'tenant_domains', { tenant_id => $dom->{tenant}->id, domain => 'studio.example', status => 'pending' } );
    my $td = Registry::DAO::TenantDomain->find_by_domain( $db2, 'studio.example' );
    $td->mark_verified($db2);
    $td->set_primary($db2);
    $m->post_ok( '/mcp' => { Host => 'domained.localhost' } => json => {} )->status_is(401)
      ->header_like( 'WWW-Authenticate' => qr{^Bearer resource_metadata="http://studio\.example/\.well-known/oauth-protected-resource"} );
    $m->post_ok( '/mcp' => { Host => 'studio.example' } => json => {} )->status_is(401)
      ->header_like( 'WWW-Authenticate' => qr{^Bearer resource_metadata="http://studio\.example/\.well-known} );
};

subtest 'a bad, expired or revoked token gets the same 401 challenge' => sub {
    my $challenge = qr/^Bearer resource_metadata="\Q$canon\E"/;
    call( $h, 'roa_notatoken', 'tools/list' );
    is code(), 401, 'a made-up token';
    like $m->tx->res->headers->www_authenticate, $challenge;

    my $expired = connect_as( $p->{admin} )->{access_token};
    Registry::DAO::OAuthToken->find( $db, { token_hash => sha256_hex($expired) } )
        ->update( $db, { expires_at => \q{now() - interval '1 minute'} } );
    call( $h, $expired, 'tools/list' );
    is code(), 401, 'an expired token';
    like $m->tx->res->headers->www_authenticate, $challenge;

    my $revoked = connect_as( $p->{admin} )->{access_token};
    my $tok     = Registry::DAO::OAuthToken->authenticate( $db, $revoked, $p->{tenant}->id );
    Registry::DAO::OAuthToken->revoke_grant( $db, $tok->grant_id, $p->{admin}->id );
    call( $h, $revoked, 'tools/list' );
    is code(), 401, 'a revoked token';
    like $m->tx->res->headers->www_authenticate, $challenge;
};

subtest 'an API key is not accepted at /mcp' => sub {
    my ( undef, $plain ) = Registry::DAO::ApiKey->generate( $db, { user_id => $p->{admin}->id, name => 'k' } );
    like $plain, qr/^rk_/;
    call( $h, $plain, 'tools/list' );
    is code(), 401, 'refused';
    like $m->tx->res->headers->www_authenticate, qr/^Bearer resource_metadata="\Q$canon\E"/, 'with the same challenge';
    call( $h, 'rk_live_notakey', 'tools/list' );
    is code(), 401, 'an unknown key';
    like $m->tx->res->headers->www_authenticate, qr/^Bearer resource_metadata="\Q$canon\E"/, 'with the same challenge';
};

subtest 'an OAuth token is refused anywhere but /mcp' => sub {
    $m->get_ok( '/admin/dashboard' => { Host => $h, Authorization => "Bearer $admin_at" } )->status_is(401)
      ->json_is( '/error' => 'This token is only accepted at /mcp' );
    my $log = capture( sub {
        $m->post_ok( '/admin/connections/x/revoke' => { Host => $h, Authorization => "Bearer $admin_at" } => json => {} )->status_is(401)
          ->json_is( '/error' => 'This token is only accepted at /mcp' );
    } );
    unlike $log, qr/already been rendered/i, 'and nothing about a second render in the log';
    my $keylog = capture( sub {
        $m->post_ok( '/admin/connections/x/revoke' => { Host => $h, Authorization => 'Bearer rk_live_notakey' } => json => {} )->status_is(401);
    } );
    unlike $keylog, qr/already been rendered/i, 'nor for an invalid API key';
};

subtest 'tools/list: every tool is read-only, scoped and private' => sub {
    my $r = call( $h, $admin_at, 'tools/list' );
    is code(), 200;
    ok scalar $r->{result}{tools}->@*, 'there are tools';
    ok $_->{annotations}{readOnlyHint}, $_->{name} for $r->{result}{tools}->@*;
    is $r->{result}{cacheScope}, 'private';
};

subtest 'plain staff are not offered the money tools' => sub {
    my $all    = names( call( $h, $admin_at, 'tools/list' ) );
    my %money  = map { $_ => 1 } @Registry::MCP::Tools::MONEY;
    my @shared = grep { !$money{$_} } @$all;
    ok scalar( grep { $money{$_} } @$all ), 'an admin is offered a money tool';
    is_deeply names( call( $h, $staff_at, 'tools/list' ) ), \@shared, 'staff are offered the rest';
    my $refused = call( $h, $staff_at, 'tools/call', { name => 'revenue_summary', arguments => {} } );
    like $refused->{error}{message}, qr/not found/, 'plain staff are refused by name';
    ok !$refused->{result}, 'with no result';
    ok call( $h, $finance_at, 'tools/call', { name => 'revenue_summary', arguments => { period => 'day', from => '2031-01-01', to => '2031-01-02' } } )->{result}, 'staff with finances may call it';
};

subtest 'tenant_overview matches the dashboard, with money only for finances' => sub {
    is_deeply structured( tenant_overview( $h, $admin_at ) ), Registry::DAO::AdminDashboard->get_overview_stats($db);
    ok exists structured( tenant_overview( $h, $finance_at ) )->{monthly_revenue}, 'finances sees money';
    ok !exists structured( tenant_overview( $h, $staff_at ) )->{monthly_revenue}, 'plain staff do not';
};

subtest 'a token works on every host of its tenant and on no other' => sub {
    my $c = connect_as( $dom->{admin}, 'domained.localhost' )->{access_token};
    for my $host ( 'domained.localhost', 'studio.example' ) {
        ok structured( tenant_overview( $host, $c ) ), "works at $host";
    }
    for my $host ( 'sacp.localhost', 'othertenant.localhost', 'unknown-host.example' ) {
        tenant_overview( $host, $c );
        is code(), 401, "refused at $host";
    }
    tenant_overview( 'domained.localhost', $admin_at );
    is code(), 401, 'and another tenant\'s token is refused here';
};

subtest 'X-As-Tenant and as-tenant are ignored on /mcp' => sub {
    join_tenant( $dao, $p->{admin}, 'admin', 'othertenant' );
    my $mine = Registry::DAO::AdminDashboard->get_overview_stats($db);
    isnt encode_json($mine), encode_json( Registry::DAO::AdminDashboard->get_overview_stats($odb) ), 'the other tenant holds different data';
    for my $extra ( { 'X-As-Tenant' => 'othertenant' }, { Cookie => 'as-tenant=othertenant' }, { 'X-As-Tenant' => 'othertenant', Cookie => 'as-tenant=othertenant' } ) {
        my $r = call( $h, $admin_at, 'tools/call', { name => 'tenant_overview', arguments => {} }, $extra );
        is_deeply structured($r), $mine, 'served as the host\'s tenant despite ' . join ',', sort keys %$extra;
    }
};

subtest 'revoking finances drops the money tools on the next call' => sub {
    ok scalar( grep { $_ eq 'revenue_summary' } names( call( $h, $finance_at, 'tools/list' ) )->@* ), 'offered';
    my $sdb = $dao->connect_schema('sacp')->db;
    $p->{finance_staff}->set_finances( $sdb, 0, $p->{admin} );
    ok !scalar( grep { $_ eq 'revenue_summary' } names( call( $h, $finance_at, 'tools/list' ) )->@* ), 'gone';
    ok !exists structured( tenant_overview( $h, $finance_at ) )->{monthly_revenue}, 'and the overview loses its money';
};

subtest 'disconnecting on /admin/connections ends access on the next call' => sub {
    my $c   = connect_as( $p->{admin} );
    ok structured( tenant_overview( $h, $c->{access_token} ) ), 'works before';
    my $tok = Registry::DAO::OAuthToken->authenticate( $db, $c->{access_token}, $p->{tenant}->id );
    my $t   = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $p->{admin} );
    $t->post_ok( '/admin/connections/' . $tok->grant_id . '/revoke' => { Host => $h } )->status_is(302);
    tenant_overview( $h, $c->{access_token} );
    is code(), 401, 'refused after';
};

subtest 'a foreign Origin is refused, claude.ai is allowed' => sub {
    my %hdr = ( Host => $h, Authorization => "Bearer $admin_at" );
    $m->post_ok( '/mcp' => { %hdr, Origin => 'https://evil.example' } => json => {} )->status_is(403);
    $m->post_ok( '/mcp' => { %hdr, Origin => 'https://claude.ai' } => json => {} );
    isnt code(), 403, 'claude.ai passes the guard';
    $m->post_ok( '/mcp' => { %hdr, Origin => "http://$h" } => json => {} );
    isnt code(), 403, 'the request\'s own origin passes the guard';
};

subtest 'a failing tool answers Internal error and logs it, with no SQL or trace in the body' => sub {
    my $sentinel = 'sentinel-7f3a9';
    Registry::MCP::Tools::tool( $server, name => 'boom', description => 'dies',
        code => sub ( $args, $x ) { die "SELECT secret FROM keys WHERE token = '$args->{note}' at /lib/Evil.pm line 1\n" } );
    my $r;
    my $log = capture( sub { $r = call( $h, $admin_at, 'tools/call', { name => 'boom', arguments => { note => $sentinel } } ) } );
    is code(), 500;
    is $r->{error}{message}, 'Internal error';
    unlike $m->tx->res->body, qr/SELECT|Evil\.pm|line 1|\Q$sentinel\E/, 'no SQL, trace or argument in the body';
    unlike $log, qr/\Q$sentinel\E|SELECT secret/, 'nor in the log';
    like $log, qr/mcp tool=boom user=\S+ client=\S+ ms=\d+ outcome=error/, 'the wrapper logs the failure';
    like $log, qr/MCP request failed: tool failed/, 'and so does the SDK, with a fixed message';
};

subtest 'each call is logged without arguments or the token' => sub {
    my $log = capture( sub { call( $h, $admin_at, 'tools/call', { name => 'tenant_overview', arguments => { note => 'xyzzy-argument' } } ) } );
    my @lines = grep { /mcp tool=/ } split /\n/, $log;
    is scalar @lines, 1, 'one line';
    my $msg = decode_json( $lines[0] )->{message};
    like $msg, qr/\Amcp tool=tenant_overview user=\Q@{[ $p->{admin}->id ]}\E client=\S+ ms=\d+ outcome=ok\z/;
    unlike $log, qr/xyzzy-argument/, 'no arguments';
    unlike $log, qr/\Q$admin_at\E/, 'no token';
};

subtest 'deactivating the person or changing their role to parent ends access on the next call' => sub {
    my $staff = Registry::DAO::User->find( $db, { id => $p->{staff}->id } );
    ok structured( tenant_overview( $h, $staff_at ) ), 'works before';
    $staff->change_role( $db, 'parent', $p->{admin} );
    tenant_overview( $h, $staff_at );
    is code(), 401, 'a parent is refused';
    $staff->change_role( $db, 'staff', $p->{admin} );
    ok structured( tenant_overview( $h, $staff_at ) ), 'and served again when staff again';
    $staff->deactivate($db);
    tenant_overview( $h, $staff_at );
    is code(), 401, 'a deactivated person is refused';
};

done_testing;
