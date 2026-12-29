#!/usr/bin/env perl
# ABOUTME: Where the days of a session stand beside its name they are said once, and where they do not its name says them.
# ABOUTME: One session is made by program-location-assignment, whose name has its days, and one is named by hand in session-setup.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use DateTime;
use Test::Registry::AdminData qw( family_with_child );
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as days_from_now import_all_workflows join_tenant );
use Test::Registry::Mojo;
use Test::Registry::Sessions qw( add_cart_line book_child cart_run make_session session_offer );
use Registry;
use Registry::DAO::AdminDashboard;
use Registry::DAO::Event;
use Registry::DAO::Family;
use Registry::DAO::ProgramCatalog;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

# Tomorrow and the days after it, so that the family's coming days have one.
my ( $y, $m, $d ) = split /-/, days_from_now(1);
my $first = DateTime->new( year => $y, month => $m, day => $d );
my $day   = sub ($n) { $first->clone->add( days => $n )->ymd };
my %RANGE = ( generated => $day->(0) . ' to ' . $day->(7), 'one day' => $day->(3), 'by hand' => $day->(0) . ' to ' . $day->(1) );
my %TITLE = ( generated => 'Kite Club at Kite Hall', 'one day' => 'Kite Club at Kite Hall', 'by hand' => 'Morning Kites' );

my $project  = Registry::DAO::Project->create( $db, { name => 'Kite Club', status => 'published', metadata => {} } );
my $location = Test::Registry::Fixtures::create_location( $db, { name => 'Kite Hall', slug => 'kite-hall' } );
my $teacher  = Test::Registry::Fixtures::create_user( $db, { username => 'once_teacher' } );
my $step     = Registry::DAO::Workflow->find( $db, { slug => 'program-location-assignment' } )->get_step( $db, { slug => 'generate-events' } );

# The step's own session of the weekday that is $n days from tomorrow, for so many weeks.
sub generated ( $n, $weeks ) {
    my $made = $step->create_session_for_location( $db, { project_id => $project->id, project_name => $project->name },
        { id => $location->id, name => $location->name, capacity => 9, schedule => { lc $first->clone->add( days => $n )->day_name => '10:00' } },
        { start_date => $day->($n), duration_weeks => $weeks }, $teacher->id );
    die $made->{error} if $made->{error};
    return Registry::DAO::Resource->find( $db, { id => $made->{resource_id} } )->set_session_published( $db, 1 );
}
my %session = (
    generated => generated( 0, 2 ),
    'one day' => generated( 3, 1 ),
    'by hand' => scalar make_session( $db, name => 'Morning Kites', project_id => $project->id, location_id => $location->id, days => [ $day->(0), $day->(1) ] ),
);
my %version = map { $_ => session_offer( $db, $session{$_} ) } sort keys %session;
my ( $payer, $child ) = family_with_child( $db, parent_name => 'Pat Payer', parent_email => 'pat@once.test', child_name => 'Robin' );

subtest 'a name that has the days in it, and one that has none' => sub {
    is $session{generated}->name, "Kite Club at Kite Hall, $RANGE{generated}", 'the generated one says its days';
    is $session{'one day'}->name, "Kite Club at Kite Hall, $RANGE{'one day'}", 'and a single day once';
    is $session{'by hand'}->name, 'Morning Kites', 'the one named by hand is called what was typed';
    is $session{$_}->name_with_days($db), "$TITLE{$_}, $RANGE{$_}", "$_: with its days they read alike" for sort keys %session;
};

subtest 'the storefront' => sub {
    my %shown = map { $_->{resource_id} => $_->{name} } Registry::DAO::ProgramCatalog::_sessions_on_sale($db)->@*;
    is $shown{ $session{$_}->id }, $TITLE{$_}, "$_: the name is without its days, which stand below" for sort keys %session;
};

subtest 'the cart' => sub {
    my ( $run, $cart ) = cart_run( $dao, $payer->id, $child->id );
    my %shown = map { $_->{id} => $_->{name} } $cart->prepare_template_data( $db, $run )->{children}[0]{sessions}->@*;
    is $shown{ $session{$_}->id }, "$TITLE{$_}, $RANGE{$_}", "$_: the choice says its days" for sort keys %session;

    my $result = add_cart_line( $db, $run, $cart, family_member_id => $child->id, resource_id => $session{'by hand'}->id, choice => $version{'by hand'}->id . '/pay' );
    ok !$result->{errors}, 'a line is taken' or diag explain $result->{errors};
    my $now = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } );
    is_deeply [ map { $_->{session} } $cart->prepare_template_data( $db, $now )->{lines}->@* ], ["Morning Kites, $RANGE{'by hand'}"], 'and so does the line';
};

# The page after paying and the mail are made of these words.
subtest 'the confirmation' => sub {
    my $complete = Registry::DAO::Workflow->find( $db, { slug => 'session-checkout' } )->get_ordered_steps($db);
    my ($step)   = grep { $_->can('line_words') } map { Registry::DAO::WorkflowStep->find( $db, { id => $_->{id} } ) } @$complete;
    for my $which ( sort keys %session ) {
        my $words = $step->line_words( $db, { family_member_id => $child->id, offer_version_id => $version{$which}->id, resource_id => $session{$which}->id, kind => 'full' } );
        is $words->{session}, $TITLE{$which}, "$which: the name is without its days";
        like $words->{dates}, qr/\A\Q$RANGE{$which}\E, from \d\d:\d\d \(/, 'which are said beside it';
    }
};

subtest 'the family home and the admin dashboard' => sub {
    my %booking = map { book_child( $db, $session{$_}, $version{$_}, $payer->id, $child->id )->id => $_ } sort keys %session;
    my @booked  = map { $_->{bookings}->@* } Registry::DAO::Family->dashboard( $db, $payer->id )->{children}->@*;
    is_deeply [ sort map { $_->{session} } @booked ], [ sort values %TITLE ], 'each booking has the name alone, with its days beside it';

    my %coming = map { $_->{session_name} => 1 } Registry::DAO::Event->get_upcoming_for_parent( $db, $payer->id )->@*;
    is_deeply [ sort keys %coming ], [ 'Kite Club at Kite Hall', 'Morning Kites' ], 'so has each coming day';
    my %day_list = map { $_->{session_name} => 1 } Registry::DAO::Event->get_events_for_date( $db, $day->(0) )->@*;
    is_deeply [ sort keys %day_list ], [ 'Kite Club at Kite Hall', 'Morning Kites' ], "and the admin's list of a day";

    my ($program) = grep { $_->{program_id} eq $project->id } Registry::DAO::AdminDashboard->program_overview( $db, 'all' )->@*;
    my %listed = map { $_->{id} => $_ } $program->{sessions}->@*;
    for my $which ( sort keys %session ) {
        my $row = $listed{ $session{$which}->id };
        is $row->{title}, $TITLE{$which}, "$which: the overview has the name alone";
        is $row->{name}, $session{$which}->name, 'and the whole one, for a list without days';
    }
};

# One that starts with another at the same hour, and ends later. Staff take attendance from this list.
subtest 'the list of a day tells sessions apart by their last day' => sub {
    my $longer = generated( 0, 3 );
    my $admin  = Test::Registry::Fixtures::create_user( $dao, { username => 'once_admin', name => 'Once Admin', email => 'admin@once.test', user_type => 'admin' } );
    join_tenant( $dao, $admin, 'admin' );
    $db->query( 'UPDATE events SET teacher_id = ? WHERE session_resource_id = ?', $admin->id, $longer->id );
    my $words = sub ($who) {
        my $t = Test::Registry::Mojo->new('Registry');
        authenticate_as( $t, $who );
        my $page = $t->get_ok( '/admin/dashboard/todays_events?date=' . $day->(0) )->status_is(200)->tx->res->dom;
        return [ sort map { s/\s+/ /gr } $page->find('.item-main')->map('all_text')->each ];
    };
    my @club = grep {/Kite Club at Kite Hall/} $words->($admin)->@*;
    is scalar @club, 2, 'both are listed';
    like $club[0], qr/until \Q@{[ $day->(7) ]}\E/,  'the shorter has its last day';
    like $club[1], qr/until \Q@{[ $day->(14) ]}\E/, 'and the longer its own';
    like $_, qr/until \d{4}-\d\d-\d\d/, 'so has one named by hand' for grep {/Morning Kites/} $words->($admin)->@*;

    my $staff = Test::Registry::Fixtures::create_user( $dao, { username => 'once_staff', name => 'Once Staff', email => 'staff@once.test', user_type => 'staff' } );
    join_tenant( $dao, $staff, 'staff' );
    $db->query( 'UPDATE events SET teacher_id = ? WHERE session_resource_id IN (?, ?)', $staff->id, $longer->id, $session{generated}->id );
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $staff );
    my $week = $t->get_ok('/admin/dashboard/todays_events')->status_is(200)->tx->res->dom->at('#week-ahead');
    my $said = $week ? $week->all_text : '';
    like $said, qr/until \Q$_\E/, "the week ahead has the one until $_" for $day->(7), $day->(14);
};

done_testing;
