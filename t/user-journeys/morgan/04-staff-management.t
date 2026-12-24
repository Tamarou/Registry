# ABOUTME: Morgan (program administrator) user journey test for staff management.
# ABOUTME: Creates staff accounts via the user-creation workflow and assigns them to sessions.
use 5.42.0;
use lib          qw(lib t/lib);
use experimental qw(defer);

use Test::Registry::Mojo;
use Mojo::Home;
use Test::More import => [qw( done_testing is ok )];
defer { done_testing };

use Registry::DAO           qw(Workflow);
use Test::Registry::Sessions qw(make_session);
use Test::Registry::DB      ();
use Test::Registry::Helpers qw(
  authenticate_as
  workflow_url
  workflow_run_step_url
  workflow_process_step_url
);
use Test::Registry::Helpers qw(join_tenant);
use YAML::XS qw(Load);

my $test_db = Test::Registry::DB->new();
my $dao     = $test_db->db;

$ENV{DB_URL} = $test_db->uri;

# Import all non-draft workflows
my @files =
  Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
for my $file (@files) {
    next if Load( $file->slurp )->{draft};
    Workflow->from_yaml( $dao, $file->slurp );
}

# Prerequisite session to assign staff to: two days, whose teacher is who is assigned to them
my $location = $dao->create( Location => { time_zone => 'America/New_York', name => 'School Gym' } );
my $project  = $dao->create( Project  => { name => 'Robotics Club' } );
my $session  = make_session( $dao->db, name => 'Robotics Fall 2024',
    project_id => $project->id, location_id => $location->id,
    days => [qw( 2027-06-07 2027-06-08 )] );
my @days     = $session->session_days( $dao->db )->@*;

# Assigns $teacher to a day: the day's event names its teacher.
sub assign_day ( $day, $teacher ) {
    return $dao->db->update( 'events', { teacher_id => $teacher->id }, { id => $day->{id} } )->rows;
}

# The teachers of a session are those its days are assigned.
sub session_teachers () {
    return map { $dao->find( User => { id => $_ } ) }
        sort map { $_->[0] } $dao->db->query(
            'SELECT DISTINCT teacher_id FROM events WHERE session_resource_id = ?', $session->id )->arrays->each;
}

# Morgan manages staff, so she is staff herself. This journey ran with no
# signed-in user at all.
my $acting_user = $dao->create(
    User => {
        username  => 'morgan_staffing',
        name      => 'Acting User',
        email     => 'morgan_staffing\@test.local',
        user_type => 'staff',
    }
);

{    # Journey: Create a teacher account via the user-creation workflow
    my $t = Test::Registry::Mojo->new('Registry');
    join_tenant( $dao, $acting_user );
    authenticate_as( $t, $acting_user );

    my ($workflow) = $dao->find( Workflow => { slug => 'user-creation' } );
    ok $workflow, 'user-creation workflow found';

    # Start the workflow run
    my $next_url =
      $t->get_ok( workflow_url($workflow) )->status_is(200)
      ->element_exists('form[action="/user-creation"]')
      ->tx->res->dom->at('form[action]')->{action};

    $next_url =
      $t->post_ok( $next_url => form => {} )->status_is(302)
      ->header_like( Location => qr/info$/ )->tx->res->headers->location;

    my $run = $workflow->latest_run( $dao->db );
    ok $run, 'workflow run created for staff account';

    # Fill in user info
    $next_url =
      $t->get_ok($next_url)->status_is(200)
      ->element_exists('form[action]')
      ->element_exists('input[name="email"]')
      ->tx->res->dom->at('form[action]')->{action};

    # user_type is chosen on this form, and choosing it is the whole point of the
    # journey: without it the account takes the column default and Morgan's
    # "teacher account" is a parent. The walk once posted no account type,
    # and the assertion below only checked that a row existed.
    $next_url = $t->post_ok(
        $next_url => form => {
            name     => 'Alex Instructor',
            email     => 'alex.instructor@test.com',
            user_type => 'staff',
        }
    )->status_is(302)->header_like( Location => qr/complete$/ )
      ->tx->res->headers->location;

    # Complete the user creation
    $next_url =
      $t->get_ok($next_url)->status_is(200)
      ->element_exists('form[action]')
      ->tx->res->dom->at('form[action]')->{action};

    $t->post_ok( $next_url => form => {} )->status_is(302)->header_is( Location => '/admin-dashboard', 'the finished run sends Morgan home' );

    ($run) = $dao->find( WorkflowRun => { id => $run->id } );
    ok $run->completed( $dao->db ), 'workflow run is completed';

    my ($user) = $dao->find( User => { username => 'alex.instructor' } );
    ok $user, 'teacher account created in database';
    is $user->username, 'alex.instructor', 'teacher username is correct';
    is $user->user_type, 'staff',
      'and it is a staff account -- which is what makes it a teacher';

    # Verify the run stored the user id
    ok $run->data->{id}, 'run data contains user id';
    is $run->data->{id}, $user->id, 'run data user id matches created user';
}

{    # Journey: Assign the teacher to a session via its days
    my ($user) = $dao->find( User => { username => 'alex.instructor' } );
    ok $user, 'teacher found for session assignment';

    my $assigned = 0;
    for my $day (@days) {
        $assigned += assign_day( $day, $user );
    }
    is $assigned, scalar @days, 'teacher assigned to every day of the session';

    # Verify the session now lists this teacher
    my @teachers = session_teachers();
    is scalar @teachers, 1, 'session has one teacher';
    is $teachers[0]->username, 'alex.instructor',
      'session teacher username is correct';
}

{    # Journey: the role Morgan chose is the role the account has.
     #
     # This block used to call $user->update($dao->db, { user_type => 'staff' })
     # and then assert the row said 'staff' -- the test patching the column and
     # grading its own patch, under the heading "Set role-based permissions".
     # It passed whatever the product did, and it hid the defect above: the
     # workflow walk never sent user_type, so the account it had just created
     # through the screens was a parent, and this patch quietly corrected it.
     #
     # The role is chosen on the form now, so there is nothing left to set. What
     # remains untested is changing a role AFTER creation, which no screen or
     # route offers at all -- see #424.
    my ($user) = $dao->find( User => { username => 'alex.instructor' } );
    is $user->user_type, 'staff',
      'the account is still staff, with nothing having patched it';
}

{    # Journey: Create a second teacher and verify both are assigned to sessions
    my $t = Test::Registry::Mojo->new('Registry');
    join_tenant( $dao, $acting_user );
    authenticate_as( $t, $acting_user );

    my ($workflow) = $dao->find( Workflow => { slug => 'user-creation' } );

    my $next_url =
      $t->get_ok( workflow_url($workflow) )->status_is(200)
      ->tx->res->dom->at('form[action]')->{action};

    $next_url =
      $t->post_ok( $next_url => form => {} )->status_is(302)
      ->tx->res->headers->location;

    $next_url =
      $t->get_ok($next_url)->status_is(200)
      ->element_exists('form[action]')
      ->tx->res->dom->at('form[action]')->{action};

    $next_url = $t->post_ok(
        $next_url => form => {
            name     => 'Sarah Instructor',
            email     => 'sarah.instructor@test.com',
            user_type => 'staff',
        }
    )->status_is(302)->tx->res->headers->location;

    $next_url =
      $t->get_ok($next_url)->status_is(200)
      ->element_exists('form[action]')
      ->tx->res->dom->at('form[action]')->{action};

    $t->post_ok( $next_url => form => {} )->status_is(302)->header_is( Location => '/admin-dashboard', 'the finished run sends Morgan home' );

    my ($sarah) = $dao->find( User => { username => 'sarah.instructor' } );
    ok $sarah, 'second teacher account created';
    is $sarah->user_type, 'staff', 'and she is staff too';

    # Assign the second teacher to the same session
    is assign_day( $days[1], $sarah ), 1, 'second teacher takes the second day';

    # Verify both teachers are assigned
    my @teachers = session_teachers();
    is scalar @teachers, 2, 'session now has two teachers';

    my %teacher_names = map { $_->username => 1 } @teachers;
    ok $teacher_names{'alex.instructor'}, 'alex is assigned to session';
    ok $teacher_names{'sarah.instructor'}, 'sarah is assigned to session';
}
