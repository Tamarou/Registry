use 5.42.0;
use lib          qw(lib t/lib);
use experimental qw(defer builtin);
use Test::More import => [qw( done_testing ok is like is_deeply fail note subtest)];
defer { done_testing };

use Mojo::Home;
use Registry::DAO;
use Test::Registry::DB;
use YAML::XS;

my $test_db = Test::Registry::DB->new();
my $dao = $test_db->db;

{
    # basic yaml serialization
    my $workflow = $dao->create(
        Workflow => {
            slug        => 'test',
            name        => 'Test Workflow',
            description => 'A test workflow',
        }
    );

    my $template = $dao->create(
        Template => {
            name    => 'Test Template',
            slug    => 'test-template',
            content => '<form>Test content</form>',
        }
    );

    $workflow->add_step(
        $dao,
        {
            slug        => 'step-one',
            template_id => $template->id,
            description => 'A test step',
        }
    );

    my $yaml = $workflow->to_yaml($dao);
    my $data = Load($yaml);

    is $data->{name}, 'Test Workflow', 'workflow name serialized correctly';
    is $data->{description}, 'A test workflow',
      'description serialized correctly';

    is $data->{steps}[0]{slug}, 'step-one', 'step slug serialized correctly';
    ok !exists $data->{steps}[0]{template},
      'no template key is exported: a page is found by its workflow and step slugs';
}

{    # round trip serialization
    my $input_yaml = <<'END_YAML';
name: Round Trip Test
slug: round-trip-test
description: Testing round trip serialization
steps:
  - slug: step-one
    description: A test step
    class: Registry::DAO::WorkflowStep
END_YAML

    # Create workflow from YAML
    my $workflow = Registry::DAO::Workflow->from_yaml( $dao, $input_yaml );

    # Now serialize it back
    my $output_yaml = $workflow->to_yaml( $dao->db );

    # Load both YAMLs for comparison
    my $input_data  = Load($input_yaml);
    my $output_data = Load($output_yaml);
    
    # If first_step is missing from original but present in output, remove it for comparison
    if (!exists $input_data->{first_step} && exists $output_data->{first_step}) {
        delete $output_data->{first_step};
    }

    is_deeply $output_data, $input_data, 'round trip preserves YAML structure';
}

{    # error handling
    eval { Registry::DAO::Workflow->from_yaml( $dao->db, "invalid: yaml: [" ) };
    like $@, qr/YAML::XS::Load Error:/, 'invalid YAML throws error';

    eval { Registry::DAO::Workflow->from_yaml( $dao->db, "name: Test\n" ) };
    like $@, qr/Missing required field/, 'missing required fields throws error';
}

# `public: true` declares, in the workflow's own file, that anyone may walk
# into it; the gate reads it from the stored row (t/dao/workflow-roles-data.t).
subtest 'a workflow with the public mark imports' => sub {
    my $yaml = <<~'YAML';
        name: Marked Public
        slug: marked-public
        description: carries the public mark
        public: true
        steps:
          - slug: only
            description: the only step
        YAML
    my $workflow = eval { Registry::DAO::Workflow->from_yaml( $dao, $yaml ) };
    is $@, '', 'the import does not die';
    is $workflow && $workflow->slug, 'marked-public', 'and the workflow is stored';
};

subtest 'exporting a public workflow keeps the public mark' => sub {
    my $workflow = Registry::DAO::Workflow->from_yaml( $dao, <<~'YAML' );
        name: Exported Public
        slug: exported-public
        description: exported with its mark
        public: true
        steps:
          - slug: only
            description: the only step
        YAML
    my $exported = Load( $workflow->to_yaml( $dao->db ) );
    ok $exported->{public}, 'the export carries public: true';
};

# A YAML step's `metadata` survives export: home resolution and background
# workflows declare it in the file, and an export that dropped it would
# lose them.
subtest 'round trip keeps step metadata' => sub {
    my $input = <<~'YAML';
        name: Metadata Round Trip
        slug: metadata-round-trip
        description: step metadata survives export
        steps:
          - slug: landing
            description: the landing step
            class: Registry::DAO::WorkflowStep
            metadata:
              home_for:
                - admin
                - staff
              home_rank: 10
          - slug: plain
            description: a step with no metadata
            class: Registry::DAO::WorkflowStep
        YAML
    my $workflow = Registry::DAO::Workflow->from_yaml( $dao, $input );
    my $output   = Load( $workflow->to_yaml( $dao->db ) );
    delete $output->{first_step};
    is_deeply $output, Load($input), 'the export matches the file';
    ok !exists $output->{steps}[1]{metadata},
      'a step with no metadata gains no key';
};

subtest 'metadata keeps its types' => sub {
    my $input = <<~'YAML';
        name: Metadata Types
        slug: metadata-types
        description: metadata keeps numbers, booleans and unicode
        steps:
          - slug: nine
            description: ranked nine
            class: Registry::DAO::WorkflowStep
            metadata:
              home_rank: 9
              pinned: true
              hidden: false
              label: "Caf\u00e9 \u2615 tenant"
          - slug: ten
            description: ranked ten
            class: Registry::DAO::WorkflowStep
            metadata:
              home_rank: 10
        YAML
    my $workflow = Registry::DAO::Workflow->from_yaml( $dao, $input );

    my $types = $dao->db->query(
        q{SELECT jsonb_typeof(metadata->'home_rank') AS rank,
                 jsonb_typeof(metadata->'pinned') AS pinned
            FROM workflow_steps
           WHERE workflow_id = ? AND slug = 'nine'}, $workflow->id
    )->hash;
    is $types->{rank},   'number',  'home_rank is a jsonb number';
    is $types->{pinned}, 'boolean', 'pinned is a jsonb boolean';

    my $order = $dao->db->query(
        q{SELECT slug FROM workflow_steps
           WHERE workflow_id = ? ORDER BY metadata->'home_rank'}, $workflow->id
    )->arrays->map( sub { $_->[0] } )->to_array;
    is_deeply $order, [qw(nine ten)], '9 sorts before 10';

    my $output = Load( $workflow->to_yaml( $dao->db ) );
    my $meta   = $output->{steps}[0]{metadata};
    is $meta->{home_rank}, 9, 'the rank exports as 9';
    ok builtin::is_bool( $meta->{pinned} ) && $meta->{pinned},
      'pinned exports as a YAML true';
    ok builtin::is_bool( $meta->{hidden} ) && !$meta->{hidden},
      'hidden exports as a YAML false';
    is $meta->{label}, "Caf\x{e9} \x{2615} tenant", 'the unicode label round-trips';
    delete $output->{first_step};
    is_deeply $output, Load($input), 'the export matches the file';
};

{
    # Import templates
    my @templates =
      Mojo::Home->new->child('templates')->list_tree->grep(qr/\.html\.ep$/)
      ->each;

    for (@templates) {
        Registry::DAO::Template->import_from_file( $dao, $_ );
    }

    # Import schemas/outcome definitions
    my @schemas =
      Mojo::Home->new->child('schemas')->list->grep(qr/\.json$/)->each;

    for my $file (@schemas) {
        try {
            my $outcome = Registry::DAO::OutcomeDefinition->import_from_file( $dao, $file );
            note "Imported schema " . $outcome->name if $outcome;
            
            # Verify the schema is in the database
            my ($check) = Registry::DAO::OutcomeDefinition->find($dao->db, { name => $outcome->name });
            if ($check) {
                note "Verified schema '" . $check->name . "' in database with ID " . $check->id;
            } else {
                warn "Failed to find schema '" . $outcome->name . "' in database after import";
            }
        }
        catch ($e) {
            warn "Error importing schema: $e";
        }
    }

    my @files =
      Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
    for my $file (@files) {
        my $yaml = $file->slurp;
        if ( Load($yaml)->{draft} ) {
            note "Skipping draft workflow $file";
            next;
        }
        try {
            # Check outcome definitions in the YAML if any
            my $data = Load($yaml);
            for my $step (@{$data->{steps} || []}) {
                if (my $outcome_name = $step->{'outcome-definition'}) {
                    my ($check) = Registry::DAO::OutcomeDefinition->find($dao->db, { name => $outcome_name });
                    if ($check) {
                        note "Found outcome definition for step: $outcome_name (ID: " . $check->id . ")";
                    } else {
                        warn "YAML references outcome definition '$outcome_name' but it's not in the database";
                    }
                }
            }
            
            my $workflow = Registry::DAO::Workflow->from_yaml( $dao, $yaml );
            # Special handling for class field - we need to handle cases where original YAML doesn't have it
            my $original = Load($yaml);
            my $from_db = Load($workflow->to_yaml($dao));
            
            # If class is missing from original but present in from_db, remove it for comparison
            for my $i (0..$#{$original->{steps} || []}) {
            if (!exists $original->{steps}[$i]{class} && exists $from_db->{steps}[$i]{class}) {
            delete $from_db->{steps}[$i]{class};
            }
            }
    
    # If first_step is missing from original but present in from_db, remove it for comparison
    if (!exists $original->{first_step} && exists $from_db->{first_step}) {
        delete $from_db->{first_step};
    }

            is_deeply $from_db, $original, "able to round trip $file";
        }
        catch ($e) {
            fail "Unable to round trip $file: $e";
        }
    }
}
