#!/usr/bin/env perl
# ABOUTME: Smoke test for admin program setup workflows and the dashboard's view of a new session.
# ABOUTME: Exercises each program-setup step's process() method end-to-end to find breakage.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( join_tenant own_run_right );
use Test::Registry::Fixtures;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Registry::DAO::User;
use Registry::DAO::Project;
use Registry::DAO::ProgramType;
use Registry::DAO::Location;
use Registry::DAO::AdminDashboard;
use Test::Registry::Sessions ();
use Mojo::JSON qw(encode_json decode_json);

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;

# Create test tenant and set up schema
my $tenant = Test::Registry::Fixtures::create_tenant($dao->db, {
    name => 'Smoke Test Tenant',
    slug => 'smoke_test_admin',
});
$dao->db->query('SELECT clone_schema(?)', 'smoke_test_admin');

# Switch to tenant schema
my $platform = $dao;
$dao = Registry::DAO->new(url => $test_db->uri, schema => 'smoke_test_admin');
my $db = $dao->db;

# -- Seed data ---------------------------------------------------------------

# A member of the tenant, as an invited one is: an account, a membership and a copy here.
my $admin = Registry::DAO::User->create($platform->db, {
    name     => 'Victoria Admin',
    username => 'victoria',
    email    => 'victoria@example.com',
    user_type => 'staff',
});
join_tenant( $platform, $admin, 'staff', 'smoke_test_admin' );
$platform->db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'smoke_test_admin', $admin->id );

my $program_type = Registry::DAO::ProgramType->create($db, {
    name   => 'After School Program',
    slug   => 'after-school',
    config => encode_json({
        description      => 'After-school enrichment',
        default_capacity => 15,
        session_pattern  => 'weekly',
    }),
});

my $location = Registry::DAO::Location->create($db, { time_zone => 'America/New_York',
    name         => 'Dr Phillips Elementary',
    address_info => {
        street_address => '123 School Rd',
        city           => 'Orlando',
        state          => 'FL',
        postal_code    => '32819',
    },
    capacity => 20,
    metadata => {},
});

# -- 1. Program Creation Workflow ---------------------------------------------

subtest 'Program Creation: ProgramTypeSelection step' => sub {
    require Registry::DAO::WorkflowSteps::ProgramTypeSelection;

    my $workflow = Registry::DAO::Workflow->create($db, {
        name       => 'Program Creation Smoke',
        slug       => 'program_creation_smoke',
        description => 'Smoke test',
        first_step => 'program-type-selection',
    });
    own_run_right( $db, $workflow );

    $workflow->add_step($db, { slug => 'program-type-selection', description => 'Select type',
        class => 'Registry::DAO::WorkflowSteps::ProgramTypeSelection' });
    $workflow->add_step($db, { slug => 'curriculum-details', description => 'Curriculum',
        class => 'Registry::DAO::WorkflowSteps::CurriculumDetails' });
    $workflow->add_step($db, { slug => 'requirements-and-patterns', description => 'Requirements',
        class => 'Registry::DAO::WorkflowSteps::RequirementsAndPatterns' });
    $workflow->add_step($db, { slug => 'review-and-create', description => 'Review',
        class => 'Registry::DAO::WorkflowSteps::ReviewAndCreate' });
    $workflow->add_step($db, { slug => 'complete', description => 'Done',
        class => 'Registry::DAO::WorkflowStep' });

    my $run  = $workflow->new_run($db);
    my $step = Registry::DAO::WorkflowSteps::ProgramTypeSelection->find($db, {
        workflow_id => $workflow->id,
        slug        => 'program-type-selection',
    });
    ok($step, 'ProgramTypeSelection step found');

    # Test prepare_template_data
    my $template_data = eval { $step->prepare_template_data($db, $run) };
    ok(!$@, 'prepare_template_data does not crash') or diag("Error: $@");
    ok($template_data->{program_types}, 'template data includes program_types');

    # Test process with no selection (should stay)
    my $result = eval { $step->process($db, {}, $run) };
    ok(!$@, 'process with empty data does not crash') or diag("Error: $@");
    ok($result->{stay}, 'stays on step with no selection');

    # Test process with valid selection
    $result = eval { $step->process($db, { program_type_slug => 'after-school' }, $run) };
    ok(!$@, 'process with valid selection does not crash') or diag("Error: $@");
    is($result->{program_type_slug}, 'after-school', 'returns selected slug');

    # Merge result into run data for next steps
    $run->update_data($db, $result);
};

subtest 'Program Creation: CurriculumDetails step' => sub {
    require Registry::DAO::WorkflowSteps::CurriculumDetails;

    # Reuse the workflow from previous subtest by finding the run
    my $workflow = Registry::DAO::Workflow->find($db, { slug => 'program_creation_smoke' });
    my $run = $workflow->latest_run($db);
    my $step = Registry::DAO::WorkflowSteps::CurriculumDetails->find($db, {
        workflow_id => $workflow->id,
        slug        => 'curriculum-details',
    });
    ok($step, 'CurriculumDetails step found');

    # Test validation - missing required fields
    my $result = eval { $step->process($db, {}, $run) };
    ok(!$@, 'process with empty data does not crash') or diag("Error: $@");
    ok($result->{errors}, 'returns errors for missing fields');

    # Test with valid data
    $result = eval {
        $step->process($db, {
            name        => 'Art Adventures',
            description => 'A creative after-school art program',
            learning_objectives => 'Color theory, mixed media',
        }, $run);
    };
    ok(!$@, 'process with valid data does not crash') or diag("Error: $@");
    ok($result->{curriculum}, 'returns curriculum data');
    is($result->{curriculum}{name}, 'Art Adventures', 'curriculum name correct');

    $run->update_data($db, $result);
};

subtest 'Program Creation: RequirementsAndPatterns step' => sub {
    require Registry::DAO::WorkflowSteps::RequirementsAndPatterns;

    my $workflow = Registry::DAO::Workflow->find($db, { slug => 'program_creation_smoke' });
    my $run = $workflow->latest_run($db);
    my $step = Registry::DAO::WorkflowSteps::RequirementsAndPatterns->find($db, {
        workflow_id => $workflow->id,
        slug        => 'requirements-and-patterns',
    });
    ok($step, 'RequirementsAndPatterns step found');

    # Test with no data (should stay)
    my $result = eval { $step->process($db, {}, $run) };
    ok(!$@, 'process with empty data does not crash') or diag("Error: $@");
    ok($result->{stay}, 'stays when no min_age submitted');

    # Test with valid data
    $result = eval {
        $step->process($db, {
            min_age                  => 5,
            max_age                  => 12,
            min_grade                => 'K',
            max_grade                => '6',
            duration_weeks           => 10,
            sessions_per_week        => 2,
            session_duration_minutes => 90,
        }, $run);
    };
    ok(!$@, 'process with valid data does not crash') or diag("Error: $@");
    ok($result->{requirements}, 'returns requirements');
    ok($result->{schedule_pattern}, 'returns schedule_pattern');

    # Test validation - min > max age
    $result = eval { $step->process($db, { min_age => 12, max_age => 5 }, $run) };
    ok(!$@, 'process with invalid age range does not crash') or diag("Error: $@");
    ok($result->{errors}, 'returns errors for invalid age range');

    $run->update_data($db, {
        requirements     => $result->{requirements} // { min_age => 5, max_age => 12 },
        schedule_pattern => $result->{schedule_pattern} // { duration_weeks => 10 },
    });
};

subtest 'Program Creation: ReviewAndCreate step' => sub {
    require Registry::DAO::WorkflowSteps::ReviewAndCreate;

    my $workflow = Registry::DAO::Workflow->find($db, { slug => 'program_creation_smoke' });
    my $run = $workflow->latest_run($db);
    my $step = Registry::DAO::WorkflowSteps::ReviewAndCreate->find($db, {
        workflow_id => $workflow->id,
        slug        => 'review-and-create',
    });
    ok($step, 'ReviewAndCreate step found');

    # Test prepare_template_data
    my $template_data = eval { $step->prepare_template_data($db, $run) };
    ok(!$@, 'prepare_template_data does not crash') or diag("Error: $@");

    # Test without confirmation (should stay)
    my $result = eval { $step->process($db, {}, $run) };
    ok(!$@, 'process without confirm does not crash') or diag("Error: $@");
    ok($result->{stay}, 'stays without confirmation');

    # Test with confirmation - creates the project
    $result = eval { $step->process($db, { confirm => 1 }, $run) };
    ok(!$@, 'process with confirm does not crash') or diag("Error: $@");
    ok($result->{created_project_id}, 'project was created') or diag(explain($result));

    # Verify project exists in database
    if ($result->{created_project_id}) {
        my $project = Registry::DAO::Project->find($db, { id => $result->{created_project_id} });
        ok($project, 'project exists in database');
        is($project->name, 'Art Adventures', 'project has correct name');
    }
};

# -- 2. Program Location Assignment Workflow ----------------------------------

subtest 'Location Assignment: SelectProgram step' => sub {
    require Registry::DAO::WorkflowSteps::SelectProgram;

    my $workflow = Registry::DAO::Workflow->create($db, {
        name        => 'Location Assignment Smoke',
        slug        => 'location_assignment_smoke',
        description => 'Smoke test',
        first_step  => 'select-program',
    });
    own_run_right( $db, $workflow );

    $workflow->add_step($db, { slug => 'select-program', description => 'Select program',
        class => 'Registry::DAO::WorkflowSteps::SelectProgram' });
    $workflow->add_step($db, { slug => 'choose-locations', description => 'Choose locations',
        class => 'Registry::DAO::WorkflowSteps::ChooseLocations' });
    $workflow->add_step($db, { slug => 'configure-location', description => 'Configure',
        class => 'Registry::DAO::WorkflowSteps::ConfigureLocation' });
    $workflow->add_step($db, { slug => 'generate-events', description => 'Generate',
        class => 'Registry::DAO::WorkflowSteps::GenerateEvents' });
    $workflow->add_step($db, { slug => 'complete', description => 'Done',
        class => 'Registry::DAO::WorkflowStep' });

    my $run  = $workflow->new_run($db);
    my $step = Registry::DAO::WorkflowSteps::SelectProgram->find($db, {
        workflow_id => $workflow->id,
        slug        => 'select-program',
    });
    ok($step, 'SelectProgram step found');

    # Test prepare_data - calls Project->list() which may not exist
    my $data = eval { $step->prepare_data($db) };
    ok(!$@, 'prepare_data does not crash (Project->list)') or diag("Error: $@");

    # Create a project directly for this test in case ReviewAndCreate failed
    my $project = Registry::DAO::Project->find($db, { name => 'Art Adventures' });
    unless ($project) {
        $project = Registry::DAO::Project->create($db, {
            name              => 'Smoke Test Program',
            program_type_slug => 'after-school',
            notes             => 'Created for smoke test',
        });
    }
    ok($project, 'test project exists');

    # Test process with project selection - calls Project->new(...)->load()
    my $result = eval { $step->process($db, { project_id => $project->id }, $run) };
    ok(!$@, 'process with project_id does not crash (Project->load)') or diag("Error: $@");

    if ($result && !$@) {
        is($result->{next_step}, 'choose-locations', 'advances to choose-locations');
    }
};

subtest 'Location Assignment: ChooseLocations step' => sub {
    require Registry::DAO::WorkflowSteps::ChooseLocations;

    my $workflow = Registry::DAO::Workflow->find($db, { slug => 'location_assignment_smoke' });
    my $run  = $workflow->latest_run($db);
    my $step = Registry::DAO::WorkflowSteps::ChooseLocations->find($db, {
        workflow_id => $workflow->id,
        slug        => 'choose-locations',
    });
    ok($step, 'ChooseLocations step found');

    # Test prepare_data - calls Location->list() which does not exist
    my $data = eval { $step->prepare_data($db, $run) };
    ok(!$@, 'prepare_data does not crash (Location->list)') or diag("Error: $@");

    # Test process with location selection - calls Location->new(...)->load()
    my $result = eval {
        $step->process($db, { location_ids => [$location->id] }, $run);
    };
    ok(!$@, 'process with location_ids does not crash (Location->load)') or diag("Error: $@");

    if (!$@) {
        is($result->{next_step}, 'configure-location', 'advances to configure-location');
    }
};

subtest 'Location Assignment: ConfigureLocation step' => sub {
    require Registry::DAO::WorkflowSteps::ConfigureLocation;

    my $workflow = Registry::DAO::Workflow->find($db, { slug => 'location_assignment_smoke' });
    my $run  = $workflow->latest_run($db);
    my $step = Registry::DAO::WorkflowSteps::ConfigureLocation->find($db, {
        workflow_id => $workflow->id,
        slug        => 'configure-location',
    });
    ok($step, 'ConfigureLocation step found');

    # Ensure run data has selected_locations from previous step
    my $selected = $run->data->{selected_locations};
    unless ($selected && @$selected) {
        fail('run has selected_locations data - previous step failed');
        return;
    }
    pass('run has selected_locations data');

    my $location_id = $selected->[0]{id};

    # Test process with configuration
    my $result = eval {
        $step->process($db, {
            location_configs => {
                $location_id => {
                    capacity => 20,
                    schedule => { tuesday => '15:30', thursday => '15:30' },
                    notes    => 'Main art room',
                },
            },
        }, $run);
    };
    ok(!$@, 'process with config does not crash') or diag("Error: $@");

    if (!$@) {
        is($result->{next_step}, 'generate-events', 'advances to generate-events');
    }
};

subtest 'Location Assignment: GenerateEvents step' => sub {
    require Registry::DAO::WorkflowSteps::GenerateEvents;

    my $workflow = Registry::DAO::Workflow->find($db, { slug => 'location_assignment_smoke' });
    my $run  = $workflow->latest_run($db);
    my $step = Registry::DAO::WorkflowSteps::GenerateEvents->find($db, {
        workflow_id => $workflow->id,
        slug        => 'generate-events',
    });
    ok($step, 'GenerateEvents step found');

    # Ensure run data has configured_locations
    my $configured = $run->data->{configured_locations};
    unless ($configured && @$configured) {
        fail('run has configured_locations data - previous step failed');
        return;
    }
    pass('run has configured_locations data');

    # Test prepare_data
    my $data = eval { $step->prepare_data($db, $run) };
    ok(!$@, 'prepare_data does not crash') or diag("Error: $@");

    # Test event generation
    # Note: events.teacher_id is NOT NULL, so a teacher must be assigned
    my $start_epoch = time() + 86400 * 7; # one week from now
    my $location_id = $configured->[0]{id};
    my $result = eval {
        $step->process($db, {
            confirm_generation  => 1,
            generation_params   => {
                start_date     => $start_epoch,
                duration_weeks => 4,
            },
            teacher_assignments => {
                $location_id => $admin->id,
            },
        }, $run);
    };
    ok(!$@, 'process with generation params does not crash') or diag("Error: $@");

    if ($result && $result->{errors}) {
        fail('GenerateEvents returned errors: ' . join('; ', @{$result->{errors}}));
    }
    elsif ($result && $result->{next_step} && $result->{next_step} ne $step->id) {
        is($result->{next_step}, 'complete', 'advances to complete');

        # Verify DB side effects: a session resource and its days (two days
        # per week for four weeks = 8 events) actually got written with the
        # correct shape.
        my $session_count = $db->query(
            'SELECT COUNT(*) FROM resources WHERE name LIKE ?',
            '%Dr Phillips Elementary%'
        )->array->[0];
        is($session_count, 1, 'session resource written');

        my $event_count = $db->query(
            'SELECT COUNT(*) FROM events WHERE location_id = ? AND teacher_id = ?',
            $location->id, $admin->id
        )->array->[0];
        is($event_count, 8, '8 events written (2 days/week x 4 weeks)');

        # Events should have the correct teacher, location, and project.
        my $sample_event = $db->query(
            'SELECT teacher_id, location_id, project_id, status FROM events
             WHERE location_id = ? LIMIT 1',
            $location->id
        )->hash;
        is($sample_event->{teacher_id},  $admin->id,    'event has teacher_id');
        is($sample_event->{location_id}, $location->id, 'event has location_id');
        ok($sample_event->{project_id}, 'event has project_id');
    }
    else {
        fail('GenerateEvents did not advance');
    }
};

# -- 3. What the dashboard reads from a session set up on the new model ------

subtest 'A session made on the resource model shows on the dashboard' => sub {
    my $made    = Test::Registry::Fixtures::create_project( $db, { name => 'Smoke Session Program', slug => 'smoke-session-program' } );
    my $session = Test::Registry::Sessions::make_session( $db, project_id => $made->id, days => [qw( 2027-06-07 2027-06-08 )] );
    my $program = Registry::DAO::AdminDashboard->program_overview( $db, 'all' );
    my ($found) = map { $_->{sessions}->@* } grep { $_->{program_id} eq $made->id } @$program;
    ok $found, 'the program lists the session';
    is $found->{name},      $session->name, 'by name';
    is $found->{first_day}, '2027-06-07',   'from its first day';
    is $found->{last_day},  '2027-06-08',   'to its last';
    is $found->{held},      0,              'with no seat held yet';
};

done_testing();
