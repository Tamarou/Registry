# ABOUTME: Morgan (program administrator) user journey test for program management.
# ABOUTME: Creates programs via the program-creation workflow and manages them via DAO calls.
use 5.42.0;
use lib          qw(lib t/lib);
use experimental qw(defer);

use Test::Registry::Mojo;
use Mojo::Home;
use Test::More import => [qw( done_testing is is_deeply ok )];
defer { done_testing };

use Registry::DAO           qw(Workflow);
use Test::Registry::DB      ();
use Test::Registry::Sessions qw(make_session);
use Registry::DAO::Resource;
use Registry::DAO::ProgramType;
use Test::Registry::Helpers qw(
  authenticate_as
  workflow_url
  workflow_run_step_url
  workflow_process_step_url
);
use Test::Registry::Fixtures;
use Test::Registry::SoloVersion qw(accept_solo);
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

# Morgan runs her own tenant, so she is its admin: program creation admits
# admins alone. These journeys drove the builders with nobody signed in and
# passed -- they passed BECAUSE the routes were open, which is what the
# /:workflow guard closes. On the platform's own schema an admin is the
# platform admin, so Morgan works on a tenant holding Solo, on its host.
my $tenant = Test::Registry::Fixtures::create_tenant( $dao, { name => 'Morgan Programs', slug => 'morgan_programs' } );
accept_solo( $dao, $tenant );
my $acting_user = $dao->create(
    User => {
        username  => 'morgan_manager',
        name      => 'Acting User',
        email     => 'morgan_manager\@test.local',
        user_type => 'admin',
    }
);
$tenant->add_user( $dao->db, $acting_user, 0, 'admin' );
$dao->db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $tenant->slug, $acting_user->id );
$dao = $dao->schema( $tenant->slug );

# The tenant's own program type, the one Morgan picks.
Registry::DAO::ProgramType->create( $dao->db,
    { slug => 'afterschool', name => 'After School Program', config => { session_pattern => 'weekly_for_x_weeks' } } );

{    # Journey: Create a new educational program via the program-creation workflow
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->on( start => sub ( $ua, $tx ) { $tx->req->headers->host( $tenant->slug . '.localhost' ) } );
    authenticate_as( $t, $acting_user );

    my ($workflow) =
      $dao->find( Workflow => { slug => 'program-creation' } );
    ok $workflow, 'program-creation workflow found';

    # A GET starts the run and shows the first step
    $t->get_ok( workflow_url($workflow) )->status_is(200);
    my $run = $workflow->latest_run( $dao->db );
    ok $run, 'workflow run created for program creation';

    my @steps = (
        { program_type_slug => 'afterschool' },
        {
            name        => 'STEM Explorers',
            description => 'Hands-on science and technology activities',
        },
        {
            min_age                  => 6,
            max_age                  => 12,
            pattern_type             => 'weekly',
            duration_weeks           => 8,
            sessions_per_week        => 1,
            session_duration_minutes => 60,
            default_start_time       => '15:00',
        },
        { confirm => 1 },
    );
    for my $form (@steps) {
        ($run) = $dao->find( WorkflowRun => { id => $run->id } );
        my $step = $run->next_step( $dao->db );
        $t->post_ok( workflow_process_step_url( $workflow, $run, $step ) => form => $form )->status_is(302);
    }

    ($run) = $dao->find( WorkflowRun => { id => $run->id } );
    $t->post_ok( workflow_process_step_url( $workflow, $run, $run->next_step( $dao->db ) ) => form => {} )
      ->status_is(302)->header_is( Location => '/admin-dashboard', 'the finished run sends Morgan home' );

    # Verify the program (project) was created in the database
    my ($project) = $dao->find( Project => { name => 'STEM Explorers' } );
    ok $project, 'program created in database';
    is $project->name,  'STEM Explorers',                     'program name is correct';
    is $project->notes, 'Hands-on science and technology activities',
      'program notes are correct';

    # Verify the run is complete
    ($run) = $dao->find( WorkflowRun => { id => $run->id } );
    ok $run->completed( $dao->db ), 'workflow run completed';
}

{    # Journey: Update an existing program's notes via DAO
    my ($project) = $dao->find( Project => { name => 'STEM Explorers' } );
    ok $project, 'program found for update';

    $project->update(
        $dao->db,
        { notes => 'Updated: focus on robotics added for fall semester' }
    );

    my ($updated) = $dao->find( Project => { id => $project->id } );
    is $updated->notes, 'Updated: focus on robotics added for fall semester',
      'program notes updated correctly';
}

{    # Journey: Assign a teacher to a session linked to the program
    my ($project) = $dao->find( Project => { name => 'STEM Explorers' } );

    my $teacher = $dao->create(
        User => {
            username  => 'alex.teacher',
            user_type => 'staff',
        }
    );
    ok $teacher, 'teacher account created';
    is $teacher->user_type, 'staff', 'teacher has staff role';

    my $session = make_session( $dao->db,
        name       => 'STEM Explorers - Fall',
        project_id => $project->id,
        teacher_id => $teacher->id,
    );
    ok $session, 'session created for program';

    my @teachers = map { $_->{teacher_id} } $dao->db->query(
        'SELECT DISTINCT teacher_id FROM events WHERE session_resource_id = ?', $session->id )->hashes->each;
    is_deeply \@teachers, [ $teacher->id ], 'teacher assigned to the session\'s days';
    is $dao->find( User => { id => $teachers[0] } )->username, 'alex.teacher',
      'assigned teacher username is correct';
    is $session->name, 'STEM Explorers - Fall',
      'assigned session name is correct';
}

{    # Journey: Set the session's seats and waitlist
    my $session = Registry::DAO::Resource->find( $dao->db, { name => 'STEM Explorers - Fall' } );
    ok $session, 'session found for settings update';

    $session->update_session_settings( $dao->db,
        { capacity => 18, waitlist => { kind => 'queue', offer_hold_hours => 24 } } );

    my $updated = Registry::DAO::Resource->find( $dao->db, { id => $session->id } );
    is $updated->capacity, 18, 'session capacity is 18';
    is $updated->waitlist->{kind}, 'queue', 'session keeps a waitlist';
    is $updated->waitlist->{offer_hold_hours}, 24, 'offers are held for 24 hours';
}
