#!/usr/bin/env perl
# ABOUTME: Tests the capacity_and_pricing MCP tool over the real endpoint: seats for everyone, prices and potentials for finances only.
# ABOUTME: Real sessions, a class occurrence and offers in two currencies; bad through dates are tool errors and no argument reaches the log.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant connected_client mcp );
use Test::Registry::Fixtures;
use Test::Registry::Metering qw( events_for );
use Test::Registry::Sessions qw( make_session session_offer );
use Mojo::JSON;
use Time::Piece ();
use Registry;
use Registry::MCP;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p  = connector_tenant( $dao, 'capp' );
my $db = $dao->connect_schema('capp')->db;
my $h  = 'capp.localhost';
# The studio's zone is one whose date is not the server's (the process's TZ): Honolulu or Kiritimati, whichever differs.
# Both dates come from one query on one instant, so a change of day cannot fall between them; if neither differs, the last is used.
my ( $FAR, $differs );
for my $zone (qw( Pacific/Honolulu Pacific/Kiritimati )) {
    my ( $there, $epoch ) = $db->query( q{SELECT (now() AT TIME ZONE ?)::date::text, extract(epoch FROM now())::bigint}, $zone )->array->@*;
    $FAR = $zone;
    last if $differs = $there ne Time::Piece::localtime($epoch)->ymd;
}
sub day ( $n ) { $db->query( q{SELECT ((now() AT TIME ZONE ?)::date + ?::int)::text}, $FAR, $n )->array->[0] }
ok $differs, 'the studio\'s date is not the server\'s';

# A session with a dollar price, a euro price and a sibling price, and a class occurrence.
my $s = make_session( $db, time_zone => $FAR, days => [ map { day($_) } 10, 11 ], capacity => 5, name => 'Capacity Probe' );
my $usd = session_offer( $db, $s, price_cents => 30000 );
my $eur = session_offer( $db, $s, price_cents => 25000, currency => 'eur' );
my $sib = session_offer( $db, $s, price_cents => 27000, conditions => [ { kind => 'family_holds_entitlement' } ] );
my $late = make_session( $db, time_zone => $FAR, days => [ day(200) ], capacity => 5 );
session_offer( $db, $late );

my $m = Test::Registry::Mojo->new('Registry');
$m->ua->max_redirects(0);
my $buf = '';
open my $fh, '>', \$buf or die $!;
$m->app->log->handle($fh)->level('info');
sub connect_as ($user) { connected_client( Test::Registry::Mojo->new('Registry'), $h, $user )->{access_token} }
my $admin_at = connect_as( $p->{admin} );
my $staff_at = connect_as( $p->{staff} );
sub tool ( $at, $args = {} ) { mcp( $m, $h, $at, 'tools/call', { name => 'capacity_and_pricing', arguments => $args } ) }
sub uses () { scalar events_for( $db, meter_key => 'connector_tool_calls' )->@* }
sub mine ( $r ) { ( grep { $_->{resource_id} eq $s->id } $r->{structuredContent}{resources}->@* )[0] }

subtest 'finances see seats, prices and potentials, by default 90 days ahead' => sub {
    my $r = tool($admin_at)->{result};
    ok !$r->{isError}, 'answered' or diag explain $r;
    my $row = mine($r);
    is_deeply [ @$row{qw( name kind capacity open_seats first_day )} ], [ 'Capacity Probe', 'session', 5, 5, day(10) ], 'the session';
    my %by = map { ( $_->{offer_version_id} => $_ ) } $row->{prices}->@*;
    is_deeply [ @{ $by{ $usd->id } }{qw( currency price_cents potential_cents conditional )} ], [ 'USD', 30000, 150000, 0 ], 'dollars';
    is_deeply [ @{ $by{ $eur->id } }{qw( currency price_cents potential_cents )} ], [ 'EUR', 25000, 125000 ], 'euros, apart';
    is_deeply [ @{ $by{ $sib->id } }{qw( conditional conditions )} ], [ 1, ['family_holds_entitlement'] ], 'the sibling price is conditional';
    ok !( grep { $_->{resource_id} eq $late->id } $r->{structuredContent}{resources}->@* ), 'a session 200 days out is beyond the default';
};

subtest 'through widens or narrows the window' => sub {
    my $far = tool( $admin_at, { through => day(250) } )->{result}{structuredContent}{resources};
    ok( ( grep { $_->{resource_id} eq $late->id } @$far ), 'a session within a later through is listed' );
    my $near = tool( $admin_at, { through => day(10) } )->{result}{structuredContent}{resources};
    ok( ( grep { $_->{resource_id} eq $s->id } @$near ), 'through itself is inside' );
    my $short = tool( $admin_at, { through => day(9) } )->{result}{structuredContent}{resources};
    ok( !( grep { $_->{resource_id} eq $s->id } @$short ), 'a first day after through is not' );
};

subtest 'plain staff get seats without prices or potentials' => sub {
    my $r = tool($staff_at)->{result};
    ok !$r->{isError}, 'answered' or diag explain $r;
    my $row = mine($r);
    is_deeply [ @$row{qw( capacity open_seats )} ], [ 5, 5 ], 'seats and capacity stay';
    ok !exists $row->{prices}, 'no prices key';
    unlike Mojo::JSON::encode_json($r), qr/price|potential|cents|currency|conditional/i, 'no price or potential field anywhere';
};

subtest 'a through date over a year ahead is a tool error' => sub {
    my $before = uses();
    $buf = '';
    for my $bad ( [ day(-1), qr/before today/ ], [ day(367), qr/366/ ], [ '2031-02-30', qr/real date/ ] ) {
        my $r = tool( $admin_at, { through => $bad->[0] } )->{result};
        ok $r->{isError}, "$bad->[0] is an error result";
        like $r->{content}[0]{text}, $bad->[1], 'with a sentence';
        ok !$r->{structuredContent}, 'and no data';
    }
    ok !tool( $admin_at, { through => day(366) } )->{result}{isError}, '366 days ahead is allowed';
    ok !tool( $admin_at, { through => day(0) } )->{result}{isError}, 'and the studio\'s own today, though it is not UTC\'s';
    is uses(), $before + 2, 'the refusals recorded no use';
    like $buf, qr/tool=capacity_and_pricing .*outcome=refused/, 'logged as refused';
    unlike $buf, qr/\Q$_\E/, "with $_ not in the log" for day(-1), day(367), '2031-02-30';
};

subtest 'a malformed date is refused by the schema' => sub {
    for my $through ( '2031/01/01', 'tomorrow', 5 ) {
        is tool( $admin_at, { through => $through } )->{error}{message}, 'Invalid arguments', "'$through' is invalid";
    }
};

subtest 'the description says what potential is and who a conditional price is for' => sub {
    my ($d) = grep { $_->{name} eq 'capacity_and_pricing' } mcp( $m, $h, $staff_at, 'tools/list' )->{result}{tools}->@*;
    ok $d, 'plain staff are offered it';
    like $d->{description}, qr/possible money, not a projection/, 'potentials are possible money';
    like $d->{description}, qr/sibling.*early-bird.*only to some buyers/s, 'conditional prices apply to some buyers';
};

done_testing;
