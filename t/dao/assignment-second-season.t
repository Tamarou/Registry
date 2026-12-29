#!/usr/bin/env perl
# ABOUTME: A program can be assigned to one place again with other days or times, on the platform and in a tenant, and names differ.
# ABOUTME: The same days at the same times are refused in words, and a place that is chosen twice in one form counts once.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use DateTime;
use Mojo::JSON qw( decode_json encode_json );
use POSIX ();
use Test::More;
use Test::Registry::Connector qw( connector_tenant );
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::Helpers qw( days_from_now import_all_workflows join_tenant );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::AdminDashboard;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
import_all_workflows($dao);
my $platform_admin = Test::Registry::Fixtures::create_user( $dao, { username => 'season_admin', name => 'Season Admin', email => 'season@own.test', user_type => 'admin' } );
join_tenant( $dao, $platform_admin, 'admin' );
my $members = connector_tenant( $dao, 'sacp' );
import_all_workflows( $dao->connect_schema('sacp'), rights => 0 );
accept_solo( $dao, $members->{tenant} );

# The platform's schema wants every resource's name once, and a tenant's does not.
my %in = (
    platform => { db => $dao->db,                         admin => $platform_admin },
    tenant   => { db => $dao->connect_schema('sacp')->db, admin => $members->{admin} },
);

# A Monday some weeks ahead, and the days after it.
my ( $y, $m, $d ) = split /-/, days_from_now(7);
my $monday = DateTime->new( year => $y, month => $m, day => $d );
$monday->add( days => ( 8 - $monday->day_of_week ) % 7 );
my $day = sub ($n) { $monday->clone->add( days => $n )->ymd };

# A run that has the program and these places, and what gives it the form of the last step, on any handle.
sub configured ( $where, $project, $location_ids, $schedule, $start, $weeks ) {
    my $db  = $where->{db};
    my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'program-location-assignment' } );
    my $run = $workflow->new_run( $db, { data => { project_id => $project->id, project_name => $project->name, user => { id => $where->{admin}->id, role => 'admin' } } } );
    my $answer = sub ( $slug, $form ) { $workflow->get_step( $db, { slug => $slug } )->process( $db, $form, $run ) };
    $answer->( 'choose-locations', { location_ids => $location_ids } );
    $answer->( 'configure-location', { map {
        my $id = $_;
        ( "location_configs[$id][capacity]" => 8, map { ( "location_configs[$id][schedule][$_]" => $schedule->{$_} ) } keys %$schedule )
    } @$location_ids } );
    my $last = $workflow->get_step( $db, { slug => 'generate-events' } );
    return sub ($on) {
        return $last->process( $on, { confirm_generation => 1, 'generation_params[start_date]' => $start, 'generation_params[duration_weeks]' => $weeks }, $run );
    };
}

# Assigns the program to these places. Gives what the last step says.
sub assign ( $where, @how ) { return configured( $where, @how )->( $where->{db} ) }

for my $which ( sort keys %in ) {
    my $where = $in{$which};
    my $db    = $where->{db};
    my %place = map { $_ => Test::Registry::Fixtures::create_location( $db, { name => "$_ Hall", slug => lc "$_-hall" } ) } qw( Kite Robot );
    my $names = sub ($project) { [ map { $_->name } Registry::DAO::Resource->sessions_of( $db, $project->id )->@* ] };

    subtest "$which: every other season is made and has a name of its own" => sub {
        my $project = Registry::DAO::Project->create( $db, { name => 'Kite Club', status => 'published', metadata => {} } );
        my $here    = [ $place{Kite}->id ];
        my %mw      = ( monday => '10:00', friday => '10:00' );
        my @seasons = (
            [ 'the first',                              \%mw,                                                        $day->(0),  2 ],
            [ 'one that starts later',                  \%mw,                                                        $day->(70), 2 ],
            [ 'one that overlaps it',                   \%mw,                                                        $day->(7),  2 ],
            [ 'one from the same day that is longer',   \%mw,                                                        $day->(0),  3 ],
            [ 'one with a day more between the same',   { %mw, wednesday => '10:00' },                                $day->(0),  2 ],
            [ 'one on the same days at another time',   { monday => '15:30', friday => '15:30' },                     $day->(0),  2 ],
            [ 'one with another time on one day',       { monday => '10:00', friday => '9:00' },                      $day->(0),  2 ],
        );
        for my $season (@seasons) {
            my ( $what, @how ) = @$season;
            my $said = assign( $where, $project, $here, @how );
            is_deeply $said, { next_step => 'complete' }, "$what is made" or diag explain $said->{errors};
        }
        my %named = map { $_ => 1 } $names->($project)->@*;
        is scalar keys %named, scalar @seasons, 'each has another name' or diag explain [ sort keys %named ];
        ok $named{ "Kite Club at Kite Hall, " . $day->(0) . ' to ' . $day->(11) }, 'which says the first day and the last';
        ok $named{ 'Kite Club at Kite Hall (Mon 10:00, Wed 10:00, Fri 10:00), ' . $day->(0) . ' to ' . $day->(11) }, 'and the week too, where those are taken';

        for my $season (@seasons) {
            my ( $what, $week, $start, $weeks ) = @$season;
            my $refused = assign( $where, $project, $here, $week, $start, $weeks );
            like $refused->{errors}[0] // 'no error',
                qr/\AKite Club already has a session at Kite Hall on the same days at the same times: Kite Club at Kite Hall.*, \S+ to \S+\. It is a draft/, "$what again is refused";
        }
        my $same = assign( $where, $project, $here, { monday => '10:00', friday => '10:00' }, $day->(-2), 2 );
        my $there = "Kite Club already has a session at Kite Hall on the same days at the same times: Kite Club at Kite Hall, ${\$day->(0)} to ${\$day->(11)}.";
        is_deeply $same->{errors}, ["$there It is a draft, so families do not see it. An administrator can price it in session setup and publish it on the admin dashboard, where Program Overview shows it under Upcoming."],
            'also when it is asked from a day on which nothing is, and the sentence says that it is a draft';
        my ($first) = grep { $_->name eq 'Kite Club at Kite Hall, ' . $day->(0) . ' to ' . $day->(11) } Registry::DAO::Resource->sessions_of( $db, $project->id )->@*;
        $first->set_session_published( $db, 1 );
        is_deeply assign( $where, $project, $here, $seasons[0]->@[ 1 .. 3 ] )->{errors}, ["$there It is published. Choose other dates."], 'or that it is published';
        is scalar $names->($project)->@*, scalar @seasons, 'and nothing was made';

        # One that was named by hand in session setup, of which one day is not published.
        Registry::DAO::Resource->create_session( $db, { name => 'Dawn Kites', capacity => 5, project_id => $project->id, location_id => $place{Kite}->id,
            teacher_id => $where->{admin}->id, days => [ $day->(1), $day->(8) ], start => '06:00', minutes => 30 } );
        my @dawn = ( { tuesday => '06:00' }, $day->(0), 2 );
        like assign( $where, $project, $here, @dawn )->{errors}[0], qr/times: Dawn Kites, \S+ to \S+\. It is published\. Choose other dates\.\z/, 'one named by hand is named so';
        $db->query( q{UPDATE events SET status = 'draft' WHERE id = (SELECT e.id FROM events e JOIN resources r ON r.id = e.session_resource_id WHERE r.name = 'Dawn Kites' LIMIT 1)} );
        like assign( $where, $project, $here, @dawn )->{errors}[0], qr/It is a draft/, 'and is a draft as the dashboard has it, when a day is one';
    };

    subtest "$which: a draft is where the sentence says" => sub {
        my $project = Registry::DAO::Project->create( $db, { name => 'Old Club', status => 'published', metadata => {} } );
        my %daily   = map { $_ => '10:00' } qw( monday tuesday wednesday thursday friday saturday sunday );
        for my $case ( [ Upcoming => 7, 1 ], [ Current => -7, 3 ], [ All => -30, 1 ] ) {
            my ( $under, $from, $weeks ) = @$case;
            my @how = ( $where, $project, [ $place{Kite}->id ], \%daily, days_from_now($from), $weeks );
            is assign(@how)->{next_step}, 'complete', "one that begins in $from days";
            like assign(@how)->{errors}[0], qr/shows it under $under\.\z/, "is under $under";
            my ($listed) = grep { $_->{program_id} eq $project->id } Registry::DAO::AdminDashboard->program_overview( $db, lc $under )->@*;
            ok scalar( grep { $_->{first_day} eq days_from_now($from) } $listed->{sessions}->@* ), 'and the dashboard has it there';
        }
    };

    subtest "$which: a refusal for one place makes none" => sub {
        my $project = Registry::DAO::Project->create( $db, { name => 'Robot Club', status => 'published', metadata => {} } );
        my @how     = ( { tuesday => '10:00' }, $day->(0), 2 );
        is assign( $where, $project, [ $place{Robot}->id ], @how )->{next_step}, 'complete', 'one place';
        like assign( $where, $project, [ map { $place{$_}->id } qw( Kite Robot ) ], @how )->{errors}[0], qr/at Robot Hall/, 'then both, of which one has it';
        is scalar $names->($project)->@*, 1, 'the other got none';
    };

    subtest "$which: a place chosen twice counts once" => sub {
        my $project = Registry::DAO::Project->create( $db, { name => 'Twice Club', status => 'published', metadata => {} } );
        my $said = assign( $where, $project, [ ( $place{Kite}->id ) x 2 ], { tuesday => '10:00' }, $day->(0), 1 );
        is $said->{next_step}, 'complete', 'the form is accepted' or diag explain $said->{errors};
        is_deeply $names->($project), [ 'Twice Club at Kite Hall, ' . $day->(1) ], 'and makes one session, whose name has its only day';
    };
}

# Two admins at once, each on a connection of their own: the first has made the session and has not committed. Both runs
# are there before, because a run that begins waits for other reasons.
subtest 'two at the same moment make it once' => sub {
    my $where   = $in{tenant};
    my $db      = $where->{db};
    my $project = Registry::DAO::Project->create( $db, { name => 'Race Club', status => 'published', metadata => {} } );
    my $here    = Test::Registry::Fixtures::create_location( $db, { name => 'Race Hall', slug => 'race-hall' } );
    my ( $one, $other ) = map { configured( $where, $project, [ $here->id ], { tuesday => '10:00' }, $day->(0), 2 ) } 1, 2;

    pipe( my $reads, my $writes ) or die "pipe: $!";
    my $first = $dao->connect_schema('sacp')->db;
    my $tx    = $first->begin;
    is $one->($first)->{next_step}, 'complete', 'the first makes it';
    my $holder = $first->query('SELECT pg_backend_pid()')->array->[0];

    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        close $reads;
        forget_inherited_handles();
        my $own  = Registry::DAO->new( url => $test_db->uri, schema => 'sacp' )->db;
        my $said = eval { $other->($own) } // { died => "$@" };
        print $writes encode_json( { map { $_ => $said->{$_} } grep { defined $said->{$_} } qw( next_step errors died ) } );
        close $writes;
        POSIX::_exit(0);
    }
    close $writes;
    my ( $waits, $ended, $deadline ) = ( 0, 0, time + 30 );
    until ( $waits || $ended || time > $deadline ) {
        select undef, undef, undef, 0.05;
        $waits = $db->query( 'SELECT count(*) FROM pg_stat_activity WHERE ? = ANY (pg_blocking_pids(pid))', $holder )->array->[0];
        $ended = waitpid( $pid, POSIX::WNOHANG() );
    }
    ok $waits, 'the second waits for the first';
    $tx->commit;
    reap($pid) unless $ended;
    my $said = decode_json( do { local $/; readline $reads } || '{"died":"it wrote nothing"}' );
    like $said->{errors}[0] // $said->{died} // 'it made one too', qr/\ARace Club already has a session at Race Hall/, 'and is then refused';
    is scalar Registry::DAO::Resource->sessions_of( $db, $project->id )->@*, 1, 'there is one';
};

done_testing;
