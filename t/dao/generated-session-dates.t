#!/usr/bin/env perl
# ABOUTME: program-location-assignment's generate step makes one session resource per location, with its days.
# ABOUTME: Pricing is not its job: session-setup prices the resources.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw(can_ok diag done_testing is is_deeply like ok subtest)];
defer { done_testing };

use DateTime;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now join_tenant own_run_right );
use Registry::DAO;
use Registry::DAO::Location;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowSteps::GenerateEvents;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;

Test::Registry::Fixtures::create_tenant( $dao->db, {
    name => 'Date Range Studio', slug => 'date_range',
} );
$dao->db->query( 'SELECT clone_schema(?)', 'date_range' );
my $db = Registry::DAO->new( url => $test_db->uri, schema => 'date_range' )->db;

my $admin = Registry::DAO::User->create( $db, {
    username => 'clay_admin', name => 'Clay Admin',
    email => 'admin@clay.test', user_type => 'admin',
} );
# A member of the tenant, as an invited one is: an account, a membership and a copy here.
my $teacher = Registry::DAO::User->create( $dao->db, {
    username => 'clay_teacher', name => 'Clay Teacher',
    email => 'clay@test.local', user_type => 'staff',
} );
join_tenant( $dao, $teacher, 'staff', 'date_range' );
$dao->db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'date_range', $teacher->id );

my $n = 0;
sub location ($name) {
    $n++;
    return Registry::DAO::Location->create( $db, { time_zone => 'America/New_York',
        name => $name, slug => "loc-$n",
        address_info => { street_address => "$n Kiln Row", city => 'Orlando', state => 'FL', postal_code => '32801' },
        metadata => {},
    } );
}

my $workflow = Registry::DAO::Workflow->create( $db, {
    name => 'Assignment', slug => 'assignment', description => 'test',
} );
own_run_right( $db, $workflow );
my $step = Registry::DAO::WorkflowSteps::GenerateEvents->create( $db, {
    workflow_id => $workflow->id, slug => 'generate-events',
    class => 'Registry::DAO::WorkflowSteps::GenerateEvents', description => 'generate',
} );
$workflow->update( $db, { first_step => 'generate-events' }, { id => $workflow->id } );

# An admin's run with a price override on every location: the old step priced
# those, so a step that still did would show up in the counts.
sub generate ( $project, $start, @locations ) {
    my $run = $workflow->new_run($db);
    $run->update_data( $db, {
        project_id => $project->id, project_name => $project->name, project_description => 'clay',
        user_id => $admin->id, user => { id => $admin->id, role => 'admin' },
        configured_locations => [ map { {
            id => $_->id, name => $_->name, capacity => 12,
            schedule => { monday => '10:00', wednesday => '10:00' },
            pricing_override => 100,
        } } @locations ],
    } );
    my $result = $step->process( $db, {
        confirm_generation  => 1,
        generation_params   => { start_date => $start, duration_weeks => 3 },
        teacher_assignments => { map { $_->id => $teacher->id } @locations },
    }, $run );
    return ( $result, $run );
}

# A Monday a week or more out, derived so the fixture never expires (#368).
my ( $y, $m, $d ) = split /-/, days_from_now(7);
my $monday = DateTime->new( year => $y, month => $m, day => $d );
$monday->add( days => ( 8 - $monday->day_of_week ) % 7 );

subtest 'generate events makes one session resource per location' => sub {
    my $project = Registry::DAO::Project->create( $db, { name => 'Clay Club', status => 'published', metadata => {} } );
    my @locations = ( location('The Annex'), location('The Barn') );

    my ( $result, $run ) = generate( $project, $monday->ymd, @locations );
    ok !$result->{errors}, 'generation succeeded'
        or diag 'errors: ' . join '; ', ( $result->{errors} // [] )->@*;
    is $result->{next_step}, 'complete', 'and moves on to complete';

    my $sessions = Registry::DAO::Resource->sessions_of( $db, $project->id );
    is scalar @$sessions, 2, 'one session resource per location';

    my $made = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data->{created_sessions};
    is_deeply [ sort map { $_->{resource_id} // '' } @$made ], [ sort map { $_->id } @$sessions ],
        'the run records the sessions it made, for the complete page';

    # Three weeks of Monday and Wednesday from a Monday.
    my @want = map { $monday->clone->add( days => $_ )->ymd . ' 10:00' } ( 0, 2, 7, 9, 14, 16 );

    for my $session (@$sessions) {
        is $session->kind,     'finite', $session->name . ' is finite';
        is $session->capacity, 12,       'with the location\'s capacity';
        is_deeply $session->waitlist, { kind => 'none' }, 'and no waitlist, none having been set';

        my $days = $db->query( q{
            SELECT to_char(e.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD HH24:MI') AS local, e.teacher_id
              FROM events e JOIN locations l ON l.id = e.location_id
             WHERE e.session_resource_id = ? ORDER BY e.time
        }, $session->id )->hashes->to_array;
        is_deeply [ map { $_->{local} } @$days ], \@want, 'its days are the schedule\'s, at 10:00 local';
        is scalar( grep { $_->{teacher_id} eq $teacher->id } @$days ), 6, 'taught by the assigned teacher';
    }
};

subtest 'a generated session starts as a draft' => sub {
    my $project = Registry::DAO::Project->create( $db, { name => 'Draft Club', status => 'published', metadata => {} } );
    my ($result) = generate( $project, $monday->ymd, location('The Attic') );
    ok !$result->{errors}, 'generation succeeded';
    my ($session) = Registry::DAO::Resource->sessions_of( $db, $project->id )->@*;
    is_deeply [ map { $_->{status} } $db->select( 'events', ['status'], { session_resource_id => $session->id } )->hashes->@* ],
        [ ('draft') x 6 ], 'every day is a draft until an admin publishes the session';
};

subtest 'a malformed start time is refused' => sub {
    my $project = Registry::DAO::Project->create( $db, { name => 'Typo Club', status => 'published', metadata => {} } );
    my $where   = location('The Typo');
    my $before  = $db->query('SELECT count(*) FROM resources')->array->[0];
    for my $start ( '9am', '25:00', '09:60', '', { 1 => '10:00', 2 => 'noon' } ) {
        my $shown = ref $start ? 'a map with noon' : "'$start'";
        ok !eval {
            Registry::DAO::Resource->create_session( $db, {
                name => 'Typo', capacity => 5, project_id => $project->id, location_id => $where->id,
                teacher_id => $teacher->id, days => [ $monday->ymd, $monday->clone->add( days => 1 )->ymd ],
                start => $start, minutes => 60,
            } ); 1
        }, "$shown is refused";
        like $@, qr/start time/, 'saying it is the start time';
    }
    is $db->query('SELECT count(*) FROM resources')->array->[0], $before, 'and nothing is made';
};

subtest 'confirming generation twice makes the sessions once' => sub {
    my $project = Registry::DAO::Project->create( $db, { name => 'Twice Club', status => 'published', metadata => {} } );
    my ( $first, $run ) = generate( $project, $monday->ymd, location('The Twice') );
    ok !$first->{errors}, 'the first confirmation succeeded';
    my $again = $step->process( $db, {
        confirm_generation => 1, generation_params => { start_date => $monday->ymd, duration_weeks => 3 },
        teacher_assignments => {},
    }, $run );
    is $again->{next_step}, 'complete', 'the second goes on to complete';
    is scalar Registry::DAO::Resource->sessions_of( $db, $project->id )->@*, 1, 'there is still one session';
    is $db->query( q{SELECT count(*) FROM events WHERE project_id = ?}, $project->id )->array->[0], 6, 'with its six days once';
};

# A session's days each need a start time for their weekday.
subtest 'create_session refuses a weekday with no start time' => sub {
    my $project = Registry::DAO::Project->create( $db, { name => 'Gap Club', status => 'published', metadata => {} } );
    my $before  = $db->query('SELECT count(*) FROM resources')->array->[0];
    ok !eval {
        Registry::DAO::Resource->create_session( $db, {
            name => 'Gap', capacity => 5, project_id => $project->id, location_id => location('The Gap')->id,
            teacher_id => $teacher->id, days => [ $monday->ymd, $monday->clone->add( days => 1 )->ymd ],
            start => { 1 => '10:00' }, minutes => 60,
        } ); 1
    }, 'create_session dies';
    like $@, qr/no start time for weekday 2/, 'naming the weekday';
    is $db->query('SELECT count(*) FROM resources')->array->[0], $before, 'and nothing is made';
};

subtest 'generation prices nothing' => sub {
    my $project = Registry::DAO::Project->create( $db, { name => 'Glaze Club', status => 'published', metadata => {} } );
    my $count   = sub { map { $db->query("SELECT count(*) FROM $_")->array->[0] } qw( offers offer_versions offer_version_payment_plans ) };
    my @before  = $count->();

    my ($result) = generate( $project, $monday->ymd, location('The Loft') );
    ok !$result->{errors}, 'generation succeeded'
        or diag 'errors: ' . join '; ', ( $result->{errors} // [] )->@*;

    is_deeply [ $count->() ], \@before, 'and the offers, offer_versions and offer_version_payment_plans counts are unchanged';
};

subtest 'a location whose days start at different times gets each day its own time' => sub {
    my $project  = Registry::DAO::Project->create( $db, { name => 'Wheel Club', status => 'published', metadata => {} } );
    my $location = location('The Yard');
    my $run      = $workflow->new_run($db);
    $run->update_data( $db, {
        project_id => $project->id, project_name => $project->name, user_id => $admin->id,
        configured_locations => [
            { id => $location->id, name => $location->name, capacity => 5, schedule => { monday => '10:00', friday => '16:00' } },
        ],
    } );
    my $result = $step->process( $db, {
        confirm_generation => 1, generation_params => { start_date => $monday->ymd, duration_weeks => 2 },
    }, $run );
    ok !$result->{errors}, 'generation succeeded' or diag 'errors: ' . join '; ', ( $result->{errors} // [] )->@*;

    my ($session) = Registry::DAO::Resource->sessions_of( $db, $project->id )->@*;
    my $days = $db->query( q{
        SELECT to_char(e.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD HH24:MI') AS local
          FROM events e JOIN locations l ON l.id = e.location_id
         WHERE e.session_resource_id = ? ORDER BY e.time
    }, $session->id )->hashes->map( sub { $_->{local} } )->to_array;
    is_deeply $days, [ map { $monday->clone->add( days => $_->[0] )->ymd . " $_->[1]" } [ 0, '10:00' ], [ 4, '16:00' ], [ 7, '10:00' ], [ 11, '16:00' ] ],
        'Mondays at 10:00 and Fridays at 16:00, in one session';
};

# The seeded summer-camp type's standard times are { start, end }, no weekdays.
subtest 'a schedule with times but no weekdays runs every day of the weeks' => sub {
    my $project  = Registry::DAO::Project->create( $db, { name => 'Camp Clay', status => 'published', metadata => {} } );
    my $location = location('The Field');
    my $run      = $workflow->new_run($db);
    $run->update_data( $db, {
        project_id => $project->id, project_name => $project->name, user_id => $admin->id,
        configured_locations => [
            { id => $location->id, name => $location->name, capacity => 5, schedule => { start => '09:00', end => '16:00' } },
        ],
    } );
    my $result = $step->process( $db, {
        confirm_generation => 1, generation_params => { start_date => $monday->ymd, duration_weeks => 2 },
    }, $run );
    ok !$result->{errors}, 'generation succeeded' or diag 'errors: ' . join '; ', ( $result->{errors} // [] )->@*;

    my ($session) = Registry::DAO::Resource->sessions_of( $db, $project->id )->@*;
    my $days = $db->query( q{
        SELECT to_char(e.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD HH24:MI') AS local
          FROM events e JOIN locations l ON l.id = e.location_id
         WHERE e.session_resource_id = ? ORDER BY e.time
    }, $session->id )->hashes->map( sub { $_->{local} } )->to_array;
    is_deeply $days, [ map { $monday->clone->add( days => $_ )->ymd . ' 09:00' } 0 .. 13 ], 'fourteen days, each at 09:00';
};

subtest 'a teacher who is not a user here is refused with the form shown again' => sub {
    my $project  = Registry::DAO::Project->create( $db, { name => 'Kiln Club', status => 'published', metadata => {} } );
    my $location = location('The Kiln');
    my $run      = $workflow->new_run($db);
    $run->update_data( $db, {
        project_id => $project->id, project_name => $project->name, user_id => $admin->id,
        configured_locations => [ { id => $location->id, name => $location->name, capacity => 5, schedule => { monday => '10:00' } } ],
    } );
    my $result = $step->process( $db, {
        confirm_generation  => 1, generation_params => { start_date => $monday->ymd, duration_weeks => 1 },
        teacher_assignments => { $location->id => '00000000-0000-0000-0000-000000000000' },
    }, $run );
    is_deeply $result->{errors}, ['Choose a teacher from your staff and administrators'], 'the step stays and says whom to choose';
    ok $result->{data}{configured_locations}, 'with the form\'s data';
    is scalar Registry::DAO::Resource->sessions_of( $db, $project->id )->@*, 0, 'and nothing is made';
};

subtest 'a start that is not a date or weeks outside 1 to 52 are refused' => sub {
    my $location = location('The Porch');
    my $run      = $workflow->new_run($db);
    $run->update_data( $db, {
        project_id => 'x', project_name => 'x', user_id => $admin->id,
        configured_locations => [ { id => $location->id, name => $location->name, capacity => 5, schedule => { monday => '10:00' } } ],
    } );
    for my $params ( { start_date => '2027-02-30', duration_weeks => 1 }, { start_date => 'soon', duration_weeks => 1 },
        { start_date => $monday->ymd, duration_weeks => 53 }, { start_date => $monday->ymd, duration_weeks => 'many' } ) {
        my $result = $step->process( $db, { confirm_generation => 1, generation_params => $params }, $run );
        is_deeply $result->{errors}, ['Choose a start date and from 1 to 52 weeks'],
            "$params->{start_date} for $params->{duration_weeks} weeks is refused";
    }
};

subtest 'the generate step keeps its interface' => sub {
    can_ok( 'Registry::DAO::WorkflowSteps::GenerateEvents', $_ )
        for qw( day_name_to_offset prepare_data create_session_for_location );
};
