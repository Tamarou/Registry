#!/usr/bin/env perl
# ABOUTME: Tests that each successful MCP tool call is one use on the unpriced connector_tool_calls meter, held by the host's tenant.
# ABOUTME: A refusal, a failure, an unknown or hidden tool, a 401 and tools/list record nothing; every call goes through the real server.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::JSON qw( decode_json );
use Mojo::Promise;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant connected_client mcp );
use Test::Registry::Metering qw( events_for );
use Registry;
use Registry::MCP;
use Registry::MCP::Tools;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p     = connector_tenant( $dao, 'meterp' );
my $other = connector_tenant( $dao, 'meterother' );
my $db    = $dao->db;
my $h     = 'meterp.localhost';

my $server = Registry::MCP->server;
Registry::MCP::Tools::tool( $server, name => 'revenue_summary', description => 'test stand-in', code => sub ( $args, $x ) { { money => 1 } } )
    unless grep { $_->name eq 'revenue_summary' } $server->tools->@*;
Registry::MCP::Tools::tool( $server, name => 'boom', description => 'dies', code => sub ( $args, $x ) { die "no\n" } );

# Tools that answer with a promise: later() says what it comes to.
my $later;
sub later () { return Mojo::Promise->timer( 0.05 => 1 )->then( sub ($one) { return $later->() } ) }
Registry::MCP::Tools::tool( $server, name => 'later', description => 'answers later', code => sub ( $args, $x ) { return later() } );
Registry::MCP::Tools::tool( $server, name => 'later_change', description => 'changes something later', changes => 1, code => sub ( $args, $x ) { return later() } );

my $m = Test::Registry::Mojo->new('Registry');
$m->ua->max_redirects(0);
$m->app->log->level('fatal');
sub connect_as ( $user, $host = $h ) { connected_client( Test::Registry::Mojo->new('Registry'), $host, $user ) }
sub call ( $host, $at, @rest ) { mcp( $m, $host, $at, @rest ) }
sub uses () { events_for( $db, meter_key => 'connector_tool_calls' ) }
sub tenant_overview ( $host, $at ) { call( $host, $at, 'tools/call', { name => 'tenant_overview', arguments => {} } ) }

my $admin_at = connect_as( $p->{admin} )->{access_token};
my $staff_at = connect_as( $p->{staff} )->{access_token};
my $other_at = connect_as( $other->{admin}, 'meterother.localhost' )->{access_token};

subtest 'a tool call records exactly one use, labelled with the tool' => sub {
    my $r = tenant_overview( $h, $admin_at );
    ok $r->{result}, 'the call answered';
    my @e = uses()->@*;
    is scalar @e, 1, 'one use';
    is $e[0]{labels}{tool}, 'tenant_overview', 'labelled with the tool';
    is $e[0]{holder_tenant_id}, $p->{tenant}->id, 'held by the host\'s tenant';
    is $e[0]{reason}, 'no_entitlement', 'ungranted, so never billable';
    is $e[0]{resource_name}, 'claude connector', 'of the connector resource';
    is $e[0]{source_kind}, 'mcp_tool_call', 'from a tool call';
};

subtest 'a bad token or another tenant\'s token records none' => sub {
    my $before = scalar uses()->@*;
    tenant_overview( $h, 'roa_notatoken' );
    is $m->tx->res->code, 401, 'a made-up token';
    tenant_overview( $h, undef );
    is $m->tx->res->code, 401, 'no token';
    tenant_overview( $h, $other_at );
    is $m->tx->res->code, 401, 'another tenant\'s token here';
    tenant_overview( 'meterother.localhost', $admin_at );
    is $m->tx->res->code, 401, 'this tenant\'s token there';
    is scalar uses()->@*, $before, 'nothing recorded';
};

subtest 'a refused or failing call records none' => sub {
    my $before = scalar uses()->@*;
    my $hidden = call( $h, $staff_at, 'tools/call', { name => 'revenue_summary', arguments => {} } );
    like $hidden->{error}{message}, qr/not found/, 'a money tool is hidden from plain staff';
    my $unknown = call( $h, $admin_at, 'tools/call', { name => 'no_such_tool', arguments => {} } );
    ok $unknown->{error}, 'an unknown tool is an error';
    my $boom = call( $h, $admin_at, 'tools/call', { name => 'boom', arguments => {} } );
    is $boom->{error}{message}, 'Internal error', 'a tool that dies fails';
    is scalar uses()->@*, $before, 'none of them recorded';
};

subtest 'a ledger that cannot take the use fails the call like any tool failure, recording nothing' => sub {
    my $before = scalar uses()->@*;
    $db->query( q{CREATE FUNCTION public.refuse_use() RETURNS trigger AS $t$ BEGIN RAISE EXCEPTION 'ledger closed'; END $t$ LANGUAGE plpgsql} );
    $db->query( q{CREATE TRIGGER refuse_use BEFORE INSERT ON registry.metering_events FOR EACH ROW EXECUTE FUNCTION public.refuse_use()} );
    my $r = tenant_overview( $h, $admin_at );
    $db->query('DROP TRIGGER refuse_use ON registry.metering_events');
    $db->query('DROP FUNCTION public.refuse_use()');
    is $r->{error}{message}, 'Internal error', 'the SDK\'s fixed answer';
    unlike $m->tx->res->body, qr/ledger closed|metering/, 'with nothing of the cause';
    is scalar uses()->@*, $before, 'and no use';
};

subtest 'a promise is logged and metered when it settles' => sub {
    my ( @logged, $before, $event );

    # An answer that comes later is sent as an event.
    my $listen = $m->ua->on( start => sub ( $ua, $tx ) { $tx->res->content->on( sse => sub ( $content, $sent = undef ) { $event = $sent->{text} if $sent } ) } );
    my $cb = $m->app->log->on( message => sub ( $log, $level, @lines ) { push @logged, "$level: @lines" } );
    my @was = ( $m->app->log->level, $m->app->log->handle );
    open my $nowhere, '>', \my $kept or die $!;
    $m->app->log->level('info')->handle($nowhere);
    my $ask = sub ( $tool, $code ) {
        ( $before, $event, @logged ) = ( scalar uses()->@*, undef );
        $later = $code;
        call( $h, $admin_at, 'tools/call', { name => $tool, arguments => {} } );
        my $r = decode_json( $event // '{}' );
        return ( $r, uses()->@* - $before, join "\n", @logged );
    };

    for my $tool (qw( later later_change )) {
        my ( $r, $uses, $log ) = $ask->( $tool, sub () { is scalar uses()->@*, $before, 'nothing is recorded before it settles'; return { done => 1 } } );
        is_deeply $r->{result}{structuredContent}, { done => 1 }, "$tool: what it comes to is the answer";
        is $uses, 1, 'which is one use';
        like $log, qr/mcp tool=$tool .* outcome=ok/, 'and logged';

        ( $r, $uses, $log ) = $ask->( $tool, sub () { return { content => [ { type => 'text', text => 'Not now.' } ], isError => 1 } } );
        is $r->{result}{content}[0]{text}, 'Not now.', 'a refusal is passed on';
        is $uses, 0, 'and is no use';
        like $log, qr/outcome=refused/, 'but logged';

        ( $r, $uses, $log ) = $ask->( $tool, sub () { die "the kiln is cold\n" } );
        is $r->{error}{message}, 'Internal error', 'a promise that is rejected is a failure';
        is $uses, 0, 'and no use';
        like $log, qr/outcome=error/, 'and logged as one';
        unlike $log . $event, qr/kiln/, 'without its words';
    }

    $db->query( q{CREATE FUNCTION public.refuse_use() RETURNS trigger AS $t$ BEGIN RAISE EXCEPTION 'ledger closed'; END $t$ LANGUAGE plpgsql} );
    $db->query( q{CREATE TRIGGER refuse_use BEFORE INSERT ON registry.metering_events FOR EACH ROW EXECUTE FUNCTION public.refuse_use()} );
    my ( $read, undef, $read_log )       = $ask->( later        => sub () { return { done => 1 } } );
    my ( $change, undef, $change_log ) = $ask->( later_change => sub () { return { done => 1 } } );
    $db->query('DROP TRIGGER refuse_use ON registry.metering_events');
    $db->query('DROP FUNCTION public.refuse_use()');
    is $read->{error}{message}, 'Internal error', 'a use that cannot be metered fails a tool that reads';
    is_deeply $change->{result}{structuredContent}, { done => 1 }, 'and not one that may have changed something';
    like $change_log, qr/^error: mcp later_change: this use could not be metered: .*ledger closed/m, 'the log says so';
    unlike $event, qr/ledger/, 'and the answer does not';
    $m->ua->unsubscribe( start => $listen );
    $m->app->log->unsubscribe( message => $cb )->level( $was[0] )->handle( $was[1] );
};

subtest 'tools/list records none' => sub {
    my $before = scalar uses()->@*;
    ok call( $h, $admin_at, 'tools/list' )->{result}{tools}, 'listed';
    is scalar uses()->@*, $before, 'nothing recorded';
};

subtest 'a request sent twice is two calls, each recorded once' => sub {
    my $before = uses();
    tenant_overview( $h, $admin_at ) for 1, 2;
    my @new = uses()->@[ scalar @$before .. $#{ uses() } ];
    is scalar @new, 2, 'two uses';
    isnt $new[0]{source_id}, $new[1]{source_id}, 'with distinct source ids';
    like $_->{source_id}, qr/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/, 'each a v4 uuid' for @new;
};

done_testing;
