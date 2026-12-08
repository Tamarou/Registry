#!/usr/bin/env perl
# ABOUTME: Tests the enrollment_trends, waitlists and upcoming_events MCP tools over the real endpoint.
# ABOUTME: Real waiting, offered and expiring entries, a studio-signup entry, events in two zones near local midnight, and no names in any answer.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant connected_client mcp );
use Test::Registry::Fixtures;
use Test::Registry::AdminData qw( family_with_child paid_booking );
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Mojo::JSON;
use Registry;
use Registry::MCP;
use Registry::DAO::AdminDashboard;
use Registry::DAO::Event;
use Registry::DAO::Resource;
use Registry::DAO::WaitlistEntry;
use Registry::PriceOps::Hold;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p  = connector_tenant( $dao, 'actp' );
my $db = $dao->connect_schema('actp')->db;
my $h  = 'actp.localhost';
my $QUEUE = { kind => 'queue', offer_hold_hours => 24 };
sub json ($d) { Mojo::JSON::decode_json( Mojo::JSON::encode_json($d) ) }

my $made = 0;
sub in_line ( $session, $state = 'waiting', $hours = undef ) {
    my ( $pay, $kid ) = family_with_child( $db, child_name => "Zorbo Quillfeather $$ " . ++$made, parent_name => 'Pernilla Brack' );
    my $entry = Registry::DAO::WaitlistEntry->join( $db, { resource_id => $session->id, family_member_id => $kid->id, payer_user_id => $pay->id } );
    return $entry unless $state eq 'offered';
    my $wf  = $db->insert( 'workflows', { slug => "act-$made", name => "Act $made" }, { returning => 'id' } )->hash->{id};
    my $run = $db->insert( 'workflow_runs', { workflow_id => $wf }, { returning => 'id' } )->hash->{id};
    my $hold = Registry::PriceOps::Hold->place( $db, { resource_id => $session->id, units => 1, workflow_run_id => $run,
        expires_at => \[ q{clock_timestamp() + make_interval(hours => ?)}, $hours ] } );
    return $entry->offer( $db, $hold->id, $run );
}

# Two sessions with lines: one with two waiting and two offered (one offer ending in 12 hours, one in 72), one with a single child waiting.
my $one = make_session( $db, name => 'Wait One', capacity => 6, waitlist => $QUEUE );
my $two = make_session( $db, name => 'Wait Two', capacity => 6, waitlist => $QUEUE );
in_line($one) for 1 .. 2;
in_line( $one, 'offered', 12 );
in_line( $one, 'offered', 72 );
in_line($two);
# A child who left is not in any line.
in_line($two)->leave($db);
my $one_program = $db->query( q{SELECT p.name FROM events e JOIN projects p ON p.id = e.project_id WHERE e.session_resource_id = ? LIMIT 1}, $one->id )->hash->{name};

# Bookings, so the trends have something to count.
my $paid  = make_session( $db, name => 'Paid Probe', capacity => 4 );
my $offer = session_offer( $db, $paid, price_cents => 1000 );
for my $i ( 1 .. 2 ) { my ( $pay, $kid ) = family_with_child($db); book_child( $db, $paid, $offer, $pay->id, $kid->id ) }

# Events: a New York class with a booked child; Auckland classes at 23:50 today and 00:10 tomorrow, local.
my $teacher = Test::Registry::Fixtures::create_user( $db, { username => 'act-teacher' } );
sub event_at ( $project, $loc, $days, $time, %o ) {
    my $tz = $db->query( q{SELECT time_zone FROM locations WHERE id = ?}, $loc->id )->array->[0];
    return $db->insert( 'events', { project_id => $project->id, teacher_id => $teacher->id, location_id => $loc->id, duration => 30,
        capacity => $o{capacity} // 3, status => 'published',
        time => \[ q{(((now() AT TIME ZONE ?)::date + ?::int + ?::time) AT TIME ZONE ?)}, $tz, $days, $time, $tz ] }, { returning => 'id' } )->hash->{id};
}
my $ny  = Test::Registry::Fixtures::create_location( $db, { name => 'Act NY room', slug => 'act-ny-room', time_zone => 'America/New_York' } );
my $akl = Test::Registry::Fixtures::create_location( $db, { name => 'Act Auckland room', slug => 'act-akl-room', time_zone => 'Pacific/Auckland' } );
my $klass = Test::Registry::Fixtures::create_project( $db, { name => 'Act Class', slug => 'act-class' } );
my $occ   = Registry::DAO::Resource->for_occurrence( $db, event_at( $klass, $ny, 3, '15:00', capacity => 4 ) );
my ( $cpay, $ckid ) = family_with_child($db);
book_child( $db, $occ, session_offer( $db, $occ ), $cpay->id, $ckid->id );
for my $c ( [ 'Act Auckland Today', 0, '23:50' ], [ 'Act Auckland Tomorrow', 1, '00:10' ] ) {
    my $proj = Test::Registry::Fixtures::create_project( $db, { name => $c->[0], slug => lc( $c->[0] =~ s/ /-/gr ) } );
    Registry::DAO::Resource->for_occurrence( $db, event_at( $proj, $akl, $c->[1], $c->[2] ) );
}
my $akl_today = $db->query( q{SELECT (now() AT TIME ZONE 'Pacific/Auckland')::date::text} )->array->[0];
sub ny_day ( $n ) { $db->query( q{SELECT ((now() AT TIME ZONE 'America/New_York')::date + ?::int)::text}, $n )->array->[0] }
sub plus ( $date, $n ) { $db->query( q{SELECT (?::date + ?::int)::text}, $date, $n )->array->[0] }

my $m = Test::Registry::Mojo->new('Registry');
$m->ua->max_redirects(0);
my $buf = '';
open my $fh, '>', \$buf or die $!;
$m->app->log->handle($fh)->level('info');
my $at = connected_client( Test::Registry::Mojo->new('Registry'), $h, $p->{staff} )->{access_token};
sub tool ( $name, $args = {} ) { mcp( $m, $h, $at, 'tools/call', { name => $name, arguments => $args } )->{result} }

subtest 'enrollment_trends matches the dashboard chart' => sub {
    for my $period (qw( week month quarter )) {
        my $r = tool( 'enrollment_trends', { period => $period } );
        ok !$r->{isError}, "$period answered" or diag explain $r;
        is_deeply $r->{structuredContent}, json( Registry::DAO::AdminDashboard->get_enrollment_trends( $db, $period ) ), "$period is the chart's data";
    }
    is_deeply [ ( tool( "enrollment_trends", { period => "week" } )->{structuredContent} // {} )->{data}->@* ], [ 3 ], "the three bookings made";
    is mcp( $m, $h, $at, 'tools/call', { name => 'enrollment_trends', arguments => { period => 'year' } } )->{error}{message}, 'Invalid arguments', 'an unknown period is refused';
};

subtest 'waitlists counts waiting and offered children by session, with no names' => sub {
    my $r = tool('waitlists');
    ok !$r->{isError}, 'answered' or diag explain $r;
    my $w = $r->{structuredContent}{waitlists};
    is_deeply $w, [
        { program_name => $one_program, resource_id => $one->id, session_name => 'Wait One', waiting => 2, offered => 2, expiring_soon => 1 },
        { program_name => $w->[1]{program_name}, resource_id => $two->id, session_name => 'Wait Two', waiting => 1, offered => 0, expiring_soon => 0 },
    ], 'each queued session, the longest line first, with its offers and those ending soon' or diag explain $w;
    is_deeply $w, json( Registry::DAO::AdminDashboard->waitlist_counts($db) ), 'it is the DAO\'s counts';
    unlike Mojo::JSON::encode_json($r), qr/Zorbo|Quillfeather|Pernilla|Brack|dash-parent|test\.example|child_name|email/i, 'no child or parent name or email in it';
};

subtest 'studio-signup waitlist entries are not counted' => sub {
    my $signup = Registry::DAO::Resource->find( $dao->db, { name => 'new studio signup' } );
    ok $signup, 'registry has the studio signup resource';
    my $reg = $dao->db;
    my $entry = Registry::DAO::WaitlistEntry->join_signup( $reg, { resource_id => $signup->id, name => 'Sigrid Signup', email => 'sigrid@signup.test', studio_name => 'Sigrid Studio' } );
    ok $entry, 'a signup entry waits, with a name and an email and no family member';
    is_deeply Registry::DAO::AdminDashboard->waitlist_counts($reg), [], 'it is not counted';
    is_deeply Registry::DAO::AdminDashboard->get_waitlist_summary($reg), [], 'nor in the dashboard summary';
    my $kids = make_session( $reg, name => 'Registry Wait', capacity => 3, waitlist => $QUEUE );
    my ( $pay, $kid ) = family_with_child($reg);
    Registry::DAO::WaitlistEntry->join( $reg, { resource_id => $kids->id, family_member_id => $kid->id, payer_user_id => $pay->id } );
    is_deeply [ map { [ @$_{qw( session_name waiting offered )} ] } Registry::DAO::AdminDashboard->waitlist_counts($reg)->@* ], [ [ 'Registry Wait', 1, 0 ] ],
        'a child in line beside it is the only one counted';
};

subtest 'the dashboard waitlist summary is unchanged' => sub {
    # What get_waitlist_summary answered on these fixtures before it read waitlist_counts.
    is_deeply Registry::DAO::AdminDashboard->get_waitlist_summary($db), [
        { session_name => 'Wait One', total_waiting => 4, offers_pending => 2, expiring_soon => 1 },
        { session_name => 'Wait Two', total_waiting => 1, offers_pending => 0, expiring_soon => 0 },
    ], 'the same rows and keys';
};

subtest 'get_events_for_date is unchanged' => sub {
    # The whole structure it answered at the parent commit on these fixtures, key for key.
    my $want = sub ( $program, %v ) {
        my $row = $db->query( q{SELECT e.id AS event_id, EXTRACT(EPOCH FROM e.time)::bigint AS start_time FROM events e JOIN projects p ON p.id = e.project_id WHERE p.name = ?}, $program )->hash;
        return +{ event_id => $row->{event_id}, start_time => $row->{start_time}, end_time => $row->{start_time} + 1800, event_name => undef,
                  attendance_taken => 0, present_count => 0, absent_count => 0, has_register => 0, enrolled_count => 0, attendance_status => 'no_register', %v };
    };
    my $akl_name = $db->query( q{SELECT r.name FROM resources r JOIN events e ON e.id = r.event_id JOIN projects p ON p.id = e.project_id WHERE p.name = 'Act Auckland Today'} )->hash->{name};
    my %day = (
        ny_day(3)  => [ $want->( 'Act Class', local_start => '3:00 PM', local_end => '3:30 PM', time_zone => 'America/New_York', capacity => 4,
                            session_name => $occ->name, program_name => 'Act Class', location_name => 'Act NY room', enrolled_count => 1 ) ],
        $akl_today => [ $want->( 'Act Auckland Today', local_start => '11:50 PM', local_end => '12:20 AM', time_zone => 'Pacific/Auckland', capacity => 3,
                            session_name => $akl_name, program_name => 'Act Auckland Today', location_name => 'Act Auckland room' ) ],
    );
    is_deeply json( Registry::DAO::Event->get_events_for_date( $db, $_ ) ), json( $day{$_} ), "$_: every key and value" for sort keys %day;
    is_deeply Registry::DAO::Event->get_events_for_date( $db, '2001-01-01' ), [], 'a day with no events is empty';
};

subtest 'upcoming_events lists events in range with filled seats against capacity, in local dates' => sub {
    my $r = tool( 'upcoming_events', { from => $akl_today, to => plus( $akl_today, 1 ) } );
    ok !$r->{isError}, 'answered' or diag explain $r;
    my %by = map { ( $_->{program_name} => $_ ) } $r->{structuredContent}{events}->@*;
    is_deeply [ @{ $by{'Act Auckland Today'} }{qw( local_date local_start local_end time_zone location_name capacity filled )} ],
        [ $akl_today, '11:50 PM', '12:20 AM', 'Pacific/Auckland', 'Act Auckland room', 3, 0 ], 'the 23:50 event is on Auckland\'s date today';
    is_deeply [ @{ $by{'Act Auckland Tomorrow'} }{qw( local_date local_start )} ], [ plus( $akl_today, 1 ), '12:10 AM' ], 'the 00:10 one on its tomorrow';
    my $only = tool( 'upcoming_events', { from => $akl_today, to => $akl_today } )->{structuredContent}{events};
    is_deeply [ map { $_->{program_name} } @$only ], ['Act Auckland Today'], 'a one-day range is that local date, ends included';
    my $ny = tool( 'upcoming_events', { from => ny_day(3), to => ny_day(3) } )->{structuredContent}{events};
    my ($c) = grep { $_->{program_name} eq 'Act Class' } @$ny;
    is_deeply [ @$c{qw( local_date local_start capacity filled )} ], [ ny_day(3), '3:00 PM', 4, 1 ], 'filled seats against capacity';
    is_deeply [ sort keys %$c ], [ sort qw( event_id local_date local_start local_end time_zone event_name session_name program_name location_name capacity filled ) ], 'with just those keys';
    is_deeply $r->{structuredContent}{events}, json( Registry::DAO::Event->in_range( $db, $akl_today, plus( $akl_today, 1 ) ) ), 'it is the DAO\'s range';
    my $dates = [ map { $_->{local_date} } $r->{structuredContent}{events}->@* ];
    is_deeply $dates, [ sort @$dates ], 'in date order';
    unlike Mojo::JSON::encode_json($r), qr/Zorbo|Quillfeather|Pernilla|dash-parent|test\.example/i, 'no name or email';
};

subtest 'an over-long event range is a tool error' => sub {
    $buf = '';
    my $from = ny_day(0);
    for my $case ( [ 'over 92 days', $from, plus( $from, 92 ), 'The range may cover at most 92 days.' ],
                   [ 'from after to', plus( $from, 5 ), $from, 'from must not be after to.' ],
                   [ 'not a real date', '2026-02-30', '2026-03-01', 'from and to must be real dates, YYYY-MM-DD.' ] ) {
        my ( $name, $f, $t, $text ) = @$case;
        my $r = tool( 'upcoming_events', { from => $f, to => $t } );
        ok $r->{isError}, "$name: an error result";
        is $r->{content}[0]{text}, $text, "$name: with its sentence";
        ok !$r->{structuredContent}, "$name: and no data";
    }
    ok !tool( 'upcoming_events', { from => $from, to => plus( $from, 91 ) } )->{isError}, 'exactly 92 days is allowed';
    is mcp( $m, $h, $at, 'tools/call', { name => 'upcoming_events', arguments => { from => $from } } )->{error}{message}, 'Invalid arguments', 'both dates are needed';
    like $buf, qr/tool=upcoming_events .*outcome=refused/, 'logged as refused';
    unlike $buf, qr/\Q$from\E|2026-02-30/, 'with no date in the log';
};

done_testing;
