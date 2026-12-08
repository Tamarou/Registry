#!/usr/bin/env perl
# ABOUTME: Tests the outstanding_instalments and booked_revenue MCP tools over the real endpoint: owed money by due month and program.
# ABOUTME: Real instalment schedules in two currencies; the totals match the dashboard panel, no personal data is returned, finances only.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use List::Util qw( sum0 );
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant connected_client mcp );
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking instalment_row );
use Mojo::JSON;
use Registry;
use Registry::MCP;
use Registry::DAO::AdminDashboard;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p  = connector_tenant( $dao, 'owedp' );
my $db = $dao->connect_schema('owedp')->db;
my $h  = 'owedp.localhost';

# Two programs, a euro booking and a booking with no event, each owing instalments.
my %prog;
sub booking ( $name, $tz, $cur = undef ) {
    my $project = Test::Registry::Fixtures::create_project( $db, { name => "Program $name", slug => lc "owed-$name" } );
    my $s = make_session( $db, time_zone => $tz, project_id => $project->id );
    my ( $parent, $child ) = family_with_child( $db, parent_name => "Owing Parent $name", child_name => "Owing Child $name" );
    my ($e) = paid_booking( $db, $s, session_offer( $db, $s ), $parent, $child, 10000, ends_at => '2099-01-01T00:00:00Z' );
    $prog{$name} = "Program $name";
    return ( $e, $parent );
}
sub owe ( $e, $parent, $seq, $status, $due, $cents, $cur = undef ) {
    my $row = instalment_row( $db, $e, $parent, $seq, $status, due => $due, cents => $cents );
    $db->update( 'payments', { currency => $cur }, { id => $row->id } ) if $cur;
}
my ( $ea, $pa ) = booking( 'Alpha', 'America/Chicago' );
my ( $eb, $pb ) = booking( 'Beta',  'Pacific/Auckland' );
my ( $x, $px ) = booking( 'Nowhere', 'America/Chicago' );
$db->delete( 'entitlement_units', { entitlement_id => $x->id } );
owe( $ea, $pa, 1, 'completed', '2020-01-01', 111 );
owe( $ea, $pa, 2, 'pending',   '2020-02-10', 4000 );    # past due
owe( $ea, $pa, 3, 'pending',   '2098-02-10', 2500 );
owe( $eb, $pb, 1, 'failed',    '2098-03-01', 700 );
owe( $eb, $pb, 2, 'cancelled', '2098-03-01', 333 );
owe( $eb, $pb, 3, 'pending',   '2098-02-15', 900, 'eur' );
owe( $x, $px, 1, 'pending',   '2098-02-20', 600 );

my $m = Test::Registry::Mojo->new('Registry');
$m->ua->max_redirects(0);
sub connect_as ($user) { connected_client( Test::Registry::Mojo->new('Registry'), $h, $user )->{access_token} }
my $admin_at = connect_as( $p->{admin} );
my $staff_at = connect_as( $p->{staff} );
sub tool ( $at, $name ) { mcp( $m, $h, $at, 'tools/call', { name => $name, arguments => {} } ) }
sub money ( $cur, $cents ) { { currency => $cur, cents => $cents } }

subtest 'outstanding_instalments totals by due month and currency, with counts' => sub {
    my $r = tool( $admin_at, 'outstanding_instalments' )->{result};
    ok !$r->{isError}, 'answered' or diag explain $r;
    is_deeply $r->{structuredContent}, { by_due_month => [
        { due_month => '2020-02', owed => [ money( USD => 4000 ) ], count => 1, past_due => [ money( USD => 4000 ) ], past_due_count => 1 },
        { due_month => '2098-02', owed => [ money( EUR => 900 ), money( USD => 3100 ) ], count => 3, past_due => [], past_due_count => 0 },
        { due_month => '2098-03', owed => [ money( USD => 700 ) ], count => 1, past_due => [ money( USD => 700 ) ], past_due_count => 1 },
    ] }, 'paid and cancelled left out, a failed one past due, currencies kept apart' or diag explain $r->{structuredContent};
};

subtest 'booked_revenue groups the same money by program and due month' => sub {
    my $r  = tool( $admin_at, 'booked_revenue' )->{result}{structuredContent};
    my %by = map { ( $_->{program_name} => $_ ) } $r->{by_program}->@*;
    is_deeply [ sort keys %by ], [ sort 'Unscheduled', @prog{qw( Alpha Beta )} ], 'each program, and the booking with no event as Unscheduled';
    is_deeply $by{ $prog{Alpha} }{owed}, [ money( USD => 6500 ) ], 'Alpha owes both its open instalments';
    is_deeply $by{ $prog{Beta} }{owed}, [ money( EUR => 900 ), money( USD => 700 ) ], 'Beta in two currencies';
    is_deeply $by{Unscheduled}{by_due_month}, [ { due_month => '2098-02', owed => [ money( USD => 600 ) ], count => 1 } ], 'Unscheduled by month';
    is $by{Unscheduled}{program_id}, undef, 'with no program id';
    my %tot;
    $tot{ $_->{currency} } += $_->{cents} for map { $_->{owed}->@* } $r->{by_program}->@*;
    my %all;
    $all{ $_->{currency} } += $_->{cents} for map { $_->{owed}->@* } tool( $admin_at, 'outstanding_instalments' )->{result}{structuredContent}{by_due_month}->@*;
    is_deeply \%tot, \%all, 'the per-program totals equal the overall totals';
    my %panel;
    $panel{ $_->{currency} } += $_->{amount_cents} for Registry::DAO::AdminDashboard->outstanding_instalments( $db, limit => 1e6 )->@*;
    is_deeply \%all, \%panel, 'and the outstanding instalments panel\'s';
    my ($d) = grep { $_->{name} eq 'booked_revenue' } mcp( $m, $h, $admin_at, 'tools/list' )->{result}{tools}->@*;
    like $d->{description}, qr/not yet collected/, 'the description says it is owed, not collected';
    like $d->{description}, qr/revenue_summary/, 'and never overlaps revenue_summary';
    like $d->{description}, qr/capacity_and_pricing/, 'and that potential is not booked';
};

subtest 'a real program named Unscheduled stays apart from the bookings with no event' => sub {
    my $project = Test::Registry::Fixtures::create_project( $db, { name => 'Unscheduled', slug => 'unscheduled-real' } );
    my $s = make_session( $db, project_id => $project->id );
    my ( $parent, $child ) = family_with_child($db);
    my ($e) = paid_booking( $db, $s, session_offer( $db, $s ), $parent, $child, 10000, ends_at => '2099-01-01T00:00:00Z' );
    owe( $e, $parent, 1, 'pending', '2098-02-20', 50 );
    my @groups = grep { $_->{program_name} eq 'Unscheduled' } tool( $admin_at, 'booked_revenue' )->{result}{structuredContent}{by_program}->@*;
    is scalar @groups, 2, 'two groups';
    is_deeply [ sort { ( $a // '' ) cmp( $b // '' ) } map { $_->{program_id} } @groups ], [ undef, $project->id ], 'one with the real id, one with none';
    my ($real) = grep { defined $_->{program_id} } @groups;
    is_deeply $real->{owed}, [ money( USD => 50 ) ], 'the real one has only its own money';
};

subtest 'no personal data appears in either tool' => sub {
    for my $t (qw( outstanding_instalments booked_revenue )) {
        my $json = Mojo::JSON::encode_json( tool( $admin_at, $t )->{result} );
        unlike $json, qr/Owing (?:Parent|Child)|\@test\.example|payer|child|email/i, "$t carries no name, email or child";
    }
};

subtest 'neither tool is offered to plain staff' => sub {
    for my $t (qw( outstanding_instalments booked_revenue )) {
        my $r = tool( $staff_at, $t );
        like $r->{error}{message}, qr/not found/, "$t is not found";
        ok !$r->{result}, 'and no result';
    }
};

done_testing;
