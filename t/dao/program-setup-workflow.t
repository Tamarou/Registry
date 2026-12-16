#!/usr/bin/env perl
# ABOUTME: DAO-level tests for the program-setup orchestrator workflow.
# ABOUTME: The single 'overview' step summarises what's been set up so far.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( own_run_right );
use Test::Registry::Fixtures;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Registry;
use Registry::DAO::ProgramType;
use Registry::DAO::Project;
use Registry::DAO::Location;
use Registry::DAO::User;
use Mojo::JSON qw(encode_json);

my $tdb = Test::Registry::DB->new;
my $dao = $tdb->db;

my $tenant = Test::Registry::Fixtures::create_tenant($dao->db, {
    name => 'Orchestrator Tenant',
    slug => 'orchestrator',
});
$dao->db->query('SELECT clone_schema(?)', 'orchestrator');
$dao = Registry::DAO->new(url => $tdb->uri, schema => 'orchestrator');
my $db = $dao->db;

# Build a minimal workflow matching what we'll ship.
my $workflow = Registry::DAO::Workflow->create($db, {
    name        => 'Program Setup',
    slug        => 'program-setup',
    description => 'Orchestrator',
    first_step  => 'overview',
});
own_run_right( $db, $workflow );
$workflow->add_step($db, {
    slug        => 'overview',
    description => 'Setup checklist with callcc buttons',
    class       => 'Registry::DAO::WorkflowSteps::ProgramSetupOverview',
});

subtest 'overview reports empty state when nothing is set up' => sub {
    require_ok 'Registry::DAO::WorkflowSteps::ProgramSetupOverview';

    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'overview',
    });
    my $run  = $workflow->new_run($db);

    my $data = $step->prepare_template_data($db, $run);
    ok(defined $data->{checklist}, 'checklist returned');
    is(scalar @{$data->{checklist}}, 5, 'five checklist items');

    my %by_key = map { $_->{key} => $_ } @{$data->{checklist}};

    # 'payments' is Stripe Connect onboarding. Without it ready_to_publish lied:
    # it reported ready while set_session_status refused every priced session,
    # and the tenant had no way to see why.
    for my $key (qw(program_types locations programs sessions payments)) {
        ok($by_key{$key}, "has $key item");
        is($by_key{$key}{status}, 'todo', "$key starts todo");
    }
};

subtest 'overview reports done when pieces exist' => sub {
    # Seed the pieces.
    Registry::DAO::ProgramType->create($db, {
        name => 'After School', slug => 'after-school',
        config => encode_json({}),
    });

    my $user = Registry::DAO::User->create($db, {
        name => 'Admin', username => 'admin_orch',
        email => 'admin@orch.local', user_type => 'staff', password => 'x',
    });
    Registry::DAO::Location->create($db, { time_zone => 'America/New_York',
        name => 'Test Loc', address_info => {}, capacity => 10,
        contact_person_id => $user->id,
    });

    Registry::DAO::Project->create($db, {
        name => 'Art Program', slug => 'art-program',
        program_type_slug => 'after-school',
    });

    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'overview',
    });
    my $run  = $workflow->new_run($db);

    my $data = $step->prepare_template_data($db, $run);
    my %by_key = map { $_->{key} => $_ } @{$data->{checklist}};

    is($by_key{program_types}{status}, 'done', 'program_types marked done');
    is($by_key{locations}{status},     'done', 'locations marked done');
    is($by_key{programs}{status},      'done', 'programs marked done');
    is($by_key{sessions}{status},      'todo', 'sessions still todo');
    ok(!$by_key{pricing}, 'a price is an offer, so there is no pricing-plan item');
};

subtest 'overview process stays on page' => sub {
    # The overview step is read-only; all transitions happen via callcc
    # into sub-workflows.
    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'overview',
    });
    my $run  = $workflow->new_run($db);

    my $result = $step->process($db, {}, $run);
    ok($result->{stay}, 'stays on the overview step');
};

subtest 'each checklist item exposes a callcc target' => sub {
    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'overview',
    });
    my $run = $workflow->new_run($db);

    my $data = $step->prepare_template_data($db, $run);
    for my $item (@{$data->{checklist}}) {
        # Two shapes, one destination each: most items continue this workflow
        # via callcc, while payments is a plain screen outside it -- the tenant
        # leaves for Stripe and comes back, which a continuation cannot model.
        # Exactly one, because an item with neither is a dead button and an item
        # with both is ambiguous about where it goes.
        my $targets = ( $item->{callcc_target} ? 1 : 0 ) + ( $item->{href} ? 1 : 0 );
        is($targets, 1,
           "item '$item->{key}' has exactly one destination");
        ok($item->{label}, "item '$item->{key}' has a label");
    }
};

subtest 'every callcc target resolves to a real workflow' => sub {
    # Import the real workflow YAMLs so we can verify the orchestrator's
    # hardcoded sub-workflow slugs actually exist. If any slug is renamed
    # without updating the orchestrator, this fails in CI instead of
    # silently producing a dead button in the UI.
    use Mojo::Home;
    use YAML::XS qw(Load);

    my @files = Mojo::Home->new->child('workflows')
        ->list_tree->grep(qr/\.ya?ml$/)->each;
    for my $file (@files) {
        next if Load($file->slurp)->{draft};
        Registry::DAO::Workflow->from_yaml($dao, $file->slurp);
    }

    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'overview',
    });
    my $run  = $workflow->new_run($db);
    my $data = $step->prepare_template_data($db, $run);

    for my $item (@{$data->{checklist}}) {
        next unless $item->{callcc_target};
        my $wf = Registry::DAO::Workflow->find($db, {
            slug => $item->{callcc_target},
        });
        ok($wf, "callcc target '$item->{callcc_target}' exists")
            or diag("orchestrator item '$item->{key}' references a "
                  . "non-existent workflow '$item->{callcc_target}'");
    }

    # And the plain-screen items point at a workflow's page that exists, which
    # is the same guarantee for the other shape: a href nothing serves is the
    # dead button this subtest exists to catch.
    for my $item (@{$data->{checklist}}) {
        next unless $item->{href};
        my ($slug) = $item->{href} =~ m{\A/([a-z0-9-]+)\z};
        ok($slug && Registry::DAO::Workflow->find($db, { slug => $slug }),
           "href '$item->{href}' names a workflow that exists");
    }
};

done_testing();
