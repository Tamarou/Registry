#!/usr/bin/env perl
# ABOUTME: Tests the revenue_summary MCP tool over the real endpoint: it agrees with the dashboard, refuses bad ranges, and is for finances only.
# ABOUTME: Real settled payments and refunds in two time zones; a refusal is no metered use and no argument reaches the log.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use List::Util qw(sum0);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant connected_client mcp );
use Test::Registry::Metering qw( events_for );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking refund_of );
use DateTime;
use Registry;
use Registry::MCP;
use Registry::DAO::AdminDashboard;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p  = connector_tenant( $dao, 'revp' );
my $db = $dao->connect_schema('revp')->db;
my $h  = 'revp.localhost';

# Settled money in two zones: one this month, one last month, a refund, and a euro payment.
my $today = DateTime->now( time_zone => 'America/Chicago' );
my @made;
for my $spec ( [ 'America/Chicago', 4000, undef ], [ 'Pacific/Auckland', 2500, undef ], [ 'America/Chicago', 900, 'eur' ] ) {
    my ( $tz, $cents, $cur ) = @$spec;
    my $s = make_session( $db, time_zone => $tz, capacity => 20 );
    my ( $parent, $child ) = family_with_child($db);
    push @made, [ paid_booking( $db, $s, session_offer( $db, $s ), $parent, $child, $cents, ends_at => '2099-01-01T00:00:00Z', ( $cur ? ( currency => $cur ) : () ) ) ];
}
refund_of( $db, $made[0][0], $made[0][1], 1000 );
# A payment from last month, outside every range asked for below.
{
    my $s = make_session( $db, time_zone => 'America/Chicago', capacity => 20 );
    my ( $parent, $child ) = family_with_child($db);
    paid_booking( $db, $s, session_offer( $db, $s ), $parent, $child, 77700, ends_at => '2099-01-01T00:00:00Z',
        completed_at => $today->clone->truncate( to => 'month' )->set_time_zone('UTC')->subtract( days => 3 )->iso8601 . 'Z' );
}

my $m = Test::Registry::Mojo->new('Registry');
$m->ua->max_redirects(0);
my $buf = '';
open my $fh, '>', \$buf or die $!;
$m->app->log->handle($fh)->level('info');
sub connect_as ($user) { connected_client( Test::Registry::Mojo->new('Registry'), $h, $user )->{access_token} }
my $admin_at   = connect_as( $p->{admin} );
my $staff_at   = connect_as( $p->{staff} );
my $finance_at = connect_as( $p->{finance_staff} );
sub tool ( $at, $args ) { mcp( $m, $h, $at, 'tools/call', { name => 'revenue_summary', arguments => $args } ) }
sub uses () { scalar events_for( $db, meter_key => 'connector_tool_calls' )->@* }
my $first = $today->clone->truncate( to => 'month' )->ymd;
my $end   = $today->clone->add( days => 2 )->ymd;    # past the Auckland date too

# The dollars collected in all of $periods. On the last day of a month it is the next one in Auckland already.
sub dollars ($periods) { return sum0 map { $_->{cents} } grep { $_->{currency} eq 'USD' } map { $_->{collected}->@* } @$periods }

subtest 'revenue_summary\'s current month agrees with the dashboard' => sub {
    my $r = tool( $admin_at, { period => 'month', from => $first, to => $end } )->{result};
    ok !$r->{isError}, 'answered' or diag explain $r;
    my %net;
    $net{ $_->{currency} } += $_->{cents} for map { $_->{net}->@* } $r->{structuredContent}{periods}->@*;
    is_deeply [ map { { currency => $_, cents => $net{$_} } } sort keys %net ],
        Registry::DAO::AdminDashboard->get_overview_stats($db)->{monthly_revenue}, 'the same money';
    is_deeply [ @{$r->{structuredContent}}{qw( period from to )} ], [ 'month', $first, $end ], 'and it echoes the request';
    is dollars( $r->{structuredContent}{periods} ), 4000 + 2500, 'collected is this month only, apart from refunds, and not last month\'s payment';
};

subtest 'a range starting mid-period returns only the money from that date on, and says so' => sub {
    my ($tool) = grep { $_->{name} eq 'revenue_summary' } mcp( $m, $h, $admin_at, 'tools/list' )->{result}{tools}->@*;
    like $tool->{description}, qr/first and last periods include only movements on dates inside from.to, so they may be partial/, 'the description says so';
    my $r = tool( $admin_at, { period => 'month', from => '2031-03-10', to => '2031-03-31' } )->{result}{structuredContent};
    is_deeply $r->{periods}, [], 'nothing in March 2031 yet';
    my $day = DateTime->now( time_zone => 'America/Chicago' );
    my $r2  = tool( $admin_at, { period => 'month', from => $day->ymd, to => $end } )->{result}{structuredContent};
    is dollars( $r2->{periods} ), 4000 + 2500, 'a month from today keeps today\'s payments';
    my $r3 = tool( $admin_at, { period => 'month', from => $day->clone->add( days => 1 )->ymd, to => $end } )->{result}{structuredContent};
    ok !grep( { $_->{currency} eq 'USD' && $_->{cents} == 4000 } map { $_->{collected}->@* } $r3->{periods}->@* ), 'from tomorrow leaves today\'s Chicago payment out';
};

subtest 'a reversed or over-long range is a tool error with a sentence' => sub {
    my $before = uses();
    $buf = '';
    for my $bad ( [ '2031-05-02', '2031-05-01', qr/after/ ], [ '2031-01-01', '2033-01-01', qr/731/ ], [ '2031-02-30', '2031-03-01', qr/real dates/ ] ) {
        my $r = tool( $admin_at, { period => 'day', from => $bad->[0], to => $bad->[1] } )->{result};
        ok $r->{isError}, "$bad->[0]..$bad->[1] is an error result";
        like $r->{content}[0]{text}, $bad->[2], 'with a sentence';
        ok !$r->{structuredContent}, 'and no data';
    }
    my $ok = tool( $admin_at, { period => 'day', from => '2031-01-01', to => '2032-12-31' } )->{result};
    ok !$ok->{isError}, '731 days exactly is allowed';
    is uses(), $before + 1, 'the refusals recorded no use; the allowed call recorded one';
    like $buf, qr/tool=revenue_summary .*outcome=refused/, 'logged as refused';
    unlike $buf, qr/2031-0|2033/, 'with no argument value in the log';
};

subtest 'a malformed date is refused by the schema' => sub {
    for my $args ( { period => 'day', from => '2031/01/01', to => '2031-01-02' }, { period => 'day', from => '2031-01-01', to => 'tomorrow' },
                   { period => 'year', from => '2031-01-01', to => '2031-01-02' }, { period => 'day', from => '2031-01-01' } ) {
        my $r = tool( $admin_at, $args );
        is $r->{error}{message}, 'Invalid arguments', 'Invalid arguments';
    }
};

subtest 'staff with finances may call it, plain staff may not' => sub {
    my $args = { period => 'month', from => $first, to => $end };
    ok tool( $finance_at, $args )->{result}{structuredContent}, 'finances may';
    my $r = tool( $staff_at, $args );
    like $r->{error}{message}, qr/not found/, 'plain staff get not found';
    ok !$r->{result}, 'and no result';
};

done_testing;
