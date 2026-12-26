#!/usr/bin/env perl
# ABOUTME: Who may run a workflow is data on its row: roles or the public mark import from YAML and round-trip.
# ABOUTME: Covers copy_workflow, every refusal, and that rows carried forward by migrations agree with their YAML.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use YAML::XS qw(Load);
no warnings 'experimental::builtin';

use Registry::DAO;
use Test::Registry::DB;
use Mojo::Home;
use Mojo::Pg;
use App::Sqitch;
use Test::Registry::Postgres;
use File::Temp;
use Mojo::File;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;

sub workflow_yaml ( $slug, $head = '' ) {
    return "name: $slug\nslug: $slug\ndescription: fixture\n$head"
      . "steps:\n  - slug: only\n    description: x\n";
}

sub row ( $slug, $schema = 'registry' ) {
    $dao->db->query( qq{SELECT roles, public FROM "$schema".workflows WHERE slug = ?}, $slug )->hash;
}

subtest 'roles import onto the row and round-trip through to_yaml' => sub {
    my $workflow = Registry::DAO::Workflow->from_yaml( $dao,
        workflow_yaml( 'roles-flow', "roles:\n  - admin\n  - staff\n" ) );
    is_deeply row('roles-flow'), { roles => [qw(admin staff)], public => 0 }, 'the row holds the roles';
    is_deeply $workflow->roles, [qw(admin staff)], 'and the object reads them';

    my $back = Load( $workflow->to_yaml($dao) );
    is_deeply $back->{roles}, [qw(admin staff)], 'to_yaml emits the roles';
    ok !exists $back->{public}, 'and no public mark';
};

subtest 'the public mark imports with no roles and round-trips' => sub {
    my $workflow =
      Registry::DAO::Workflow->from_yaml( $dao, workflow_yaml( 'public-flow', "public: true\n" ) );
    is_deeply row('public-flow'), { roles => undef, public => 1 }, 'the row is public with no roles';

    my $back = Load( $workflow->to_yaml($dao) );
    ok builtin::is_bool( $back->{public} ) && $back->{public}, 'to_yaml emits public: true';
    ok !exists $back->{roles}, 'and no roles';
};

subtest 'copy_workflow carries roles and the public mark into a tenant schema' => sub {
    my $db = $dao->db;
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'Copy Target', 'copytarget' );
    $db->query( 'SELECT registry.clone_schema(?)', 'copytarget' );
    for my $slug (qw(roles-flow public-flow)) {
        my $id = $db->query( 'SELECT id FROM registry.workflows WHERE slug = ?', $slug )->array->[0];
        $db->query( 'SELECT registry.copy_workflow(?, ?)', 'copytarget', $id );
        is_deeply row( $slug, 'copytarget' ), row($slug), "$slug keeps its entry in the tenant's copy";
    }
};

# Each refusal goes through import_workflows, the path every import takes, so
# the error it reports is the one an operator reads.
sub import_one ( $slug, $head ) {
    my $dir  = File::Temp->newdir;
    my $file = Mojo::File->new("$dir/$slug.yml");
    $file->spew( workflow_yaml( $slug, $head ) );
    return ( $dao->import_workflows( [$file] ) // '', "$file" );
}

sub refused ( $slug, $head, $why ) {
    my ( $output, $file ) = import_one( $slug, $head );
    like $output, qr/Error importing workflow \Q$file\E: .*$why/, "$slug is refused naming $file";
    ok !row($slug), "and $slug stores no row";
}

subtest 'roles and public mark together rejected' => sub {
    refused( 'both-flow', "public: true\nroles: [admin]\n", 'both roles and the public mark' );
};

subtest 'unknown role name rejected' => sub {
    refused( 'typo-flow',  "roles: [admn]\n",              'unknown role admn' );
    refused( 'super-flow', "roles: [admin, superadmin]\n", 'unknown role superadmin' );
};

subtest 'empty roles list rejected' => sub {
    refused( 'empty-flow', "roles: []\n", 'roles must be a non-empty list' );
};

subtest 'non list roles rejected' => sub {
    refused( 'scalar-flow', "roles: admin\n",            'roles must be a non-empty list' );
    refused( 'hash-flow',   "roles:\n  admin: true\n",   'roles must be a non-empty list' );
};

subtest 'falsy public mark is not public' => sub {
    my %not_the_mark = ( 'zero-flow' => '0', 'no-flow' => 'no', 'string-flow' => '"false"' );
    for my $slug ( sort keys %not_the_mark ) {
        import_one( $slug, "public: $not_the_mark{$slug}\n" );
        is row($slug)->{public}, 0, "public: $not_the_mark{$slug} does not mark $slug public";
    }
};

# Truthy but not a YAML boolean: still not the mark.
subtest 'truthy non boolean public mark is not public' => sub {
    my %not_the_mark =
      ( 'one-flow' => '1', 'yes-flow' => 'yes', 'quoted-flow' => '"true"', 'capital-flow' => 'True' );
    for my $slug ( sort keys %not_the_mark ) {
        import_one( $slug, "public: $not_the_mark{$slug}\n" );
        is row($slug)->{public}, 0, "public: $not_the_mark{$slug} does not mark $slug public";
    }
};

# What each shipped YAML declares, as the row stores it.
sub declared ($y) {
    return { roles => $y->{roles}, public => builtin::is_bool( $y->{public} ) && $y->{public} ? 1 : 0 };
}

subtest 'every shipped workflow imports with the roles or public mark its YAML declares' => sub {
    my @files = grep { !Load( $_->slurp )->{draft} }
      Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml\z/)->each;
    ok @files, 'there are shipped workflows';
    $dao->import_workflows( \@files );

    for my $file (@files) {
        my $yaml = Load( $file->slurp );
        my $got  = row( $yaml->{slug} ) or do { fail "$yaml->{slug} imported"; next };
        is_deeply $got, declared($yaml), "$yaml->{slug} has exactly what its YAML declares";
    }
};


# Rows that existed before the data did, carried forward by migrations alone,
# as production's are: from_yaml never updates an existing row and tenant copies
# are written only at provisioning, so a YAML's roles or public mark reach a
# deployed database only through a migration. Its own database, deployed to the
# parent change, so the rows are written without the columns, then backfilled,
# then every later migration. A YAML whose entry changed with no migration to
# carry it fails here.
{
    my $change = 'workflow-roles-data';
    my $pg     = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;
    my $sqitch = App::Sqitch->new;
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$change^" );
    my $db = Mojo::Pg->new( $pg->uri )->db;
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'Backfill', 'backfilled' );
    $db->query( 'SELECT registry.clone_schema(?)', 'backfilled' );
    my %yaml = map { my $y = Load( $_->slurp ); ( $y->{slug} => $y ) }
      Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml\z/)->each;
    # What template-editor's YAML declared last, before retire-template-editor removed the workflow.
    $yaml{'template-editor'} = { slug => 'template-editor', roles => ['admin'] };
    for my $schema (qw(registry backfilled)) {
        $db->query( qq{INSERT INTO "$schema".workflows (name, slug) VALUES (?, ?)}, $_, $_ )
          for sort( keys %yaml ), 'unlisted-flow';
    }
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $change );

    my $entry = sub ( $schema, $slug ) {
        $db->query( qq{SELECT roles, public FROM "$schema".workflows WHERE slug = ?}, $slug )->hash;
    };

    # The slugs the backfill gave an entry. A workflow shipped after it never
    # had a row without one: import creates it from its YAML.
    my @known = grep { my $e = $entry->( registry => $_ ); $e->{roles} || $e->{public} } sort keys %yaml;

    subtest 'backfill does not public mark unlisted slugs' => sub {
        is_deeply $entry->( $_, 'unlisted-flow' ), { roles => undef, public => 0 },
          "$_.unlisted-flow has no entry" for qw(registry backfilled);
    };

    # Slugs a change after $refuses narrows, with the entry they had before it:
    # a studio's copies can only be checked before $refuses, so there they
    # still carry the earlier entry; the change itself is checked below.
    my %narrowed_later = (
        'template-editor'  => { roles => [qw(admin staff)], public => 0 },
        'workflow-creation' => { roles => [qw(admin staff)], public => 0 },
        'program-creation'  => { roles => [qw(admin staff)], public => 0 },
    );

    my $agrees = sub ( $before_later = 0, @schemas ) {
        ok @known, 'the backfill gave existing rows an entry';
        for my $schema (@schemas) {
            for my $slug (@known) {
                # Gone: a later migration cleared it so import rebuilds it from the YAML.
                my $got = $entry->( $schema, $slug ) or next;
                my $want = $before_later && $narrowed_later{$slug} || declared( $yaml{$slug} );
                is_deeply $got, $want, "$schema.$slug has what its YAML declares";
            }
        }
    };

    # workflow-run-entitlements refuses a studio holding copies (no offer
    # grants a studio run rights yet), so a studio's copies are carried
    # through every migration before it, and registry's through all of them.
    my $refuses = 'workflow-run-entitlements';
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$refuses^" );

    subtest 'after every migration a carried-forward row agrees with its shipped YAML' => sub {
        $agrees->( 1, qw( registry backfilled ) );
    };

    $db->query('DELETE FROM backfilled.workflows');

    # A studio copy made after $refuses, as provisioning makes them, still
    # carries the earlier entry until the change that narrows it.
    my $narrows = 'template-editor-admin-only';
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$narrows^" );
    $db->query( q{INSERT INTO backfilled.workflows (name, slug, roles) VALUES (?, ?, ?)},
        'template-editor', 'template-editor', [qw(admin staff)] );
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $narrows );

    # Checked here: a later change deletes the workflow.
    subtest "$narrows narrows registry's row and a studio's copy" => sub {
        is_deeply $entry->( $_ => 'template-editor' ), declared( $yaml{'template-editor'} ),
          "$_.template-editor has what its YAML declared" for qw(registry backfilled);
    };

    # The builder's output carried the builder's roles, admin and staff, and its
    # steps may be admin classes: each workflow a run of a builder recorded
    # must be narrowed with the builder itself. A studio's copy of the builder
    # is as wide as registry's was.
    my $builder = 'workflow-builder-admin-only';
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$builder^" );
    $db->query( q{INSERT INTO backfilled.workflows (name, slug, roles) VALUES (?, ?, ?)},
        'workflow-creation', 'workflow-creation', [qw(admin staff)] );
    for my $schema (qw(registry backfilled)) {
        $db->query( qq{UPDATE "$schema".workflows SET roles = ? WHERE slug = 'workflow-creation'}, [qw(admin staff)] );
        my ($authoring) = map { $_->{id} } $db->query(
            qq{INSERT INTO "$schema".workflows (name, slug, roles) VALUES ('Authoring', 'authoring-flow', ?) RETURNING id},
            [qw(admin staff)] )->hashes->each;
        $db->query(
            qq{INSERT INTO "$schema".workflow_steps (slug, workflow_id, class) VALUES ('create', ?, 'Registry::DAO::WorkflowSteps::CreateWorkflow')},
            $authoring );
        for my $slug (qw( built-flow other-flow )) {
            my ($id) = map { $_->{id} } $db->query(
                qq{INSERT INTO "$schema".workflows (name, slug, roles) VALUES (?, ?, ?) RETURNING id},
                $slug, $slug, [qw(admin staff)] )->hashes->each;
            $db->query( qq{INSERT INTO "$schema".workflow_runs (workflow_id, data) VALUES (?, ?::jsonb)},
                $authoring, qq({"workflow": "$id"}) ) if $slug eq 'built-flow';
        }
    }
    # program-creation was admin and staff until it narrowed to admin; a
    # studio's copy made before then is as wide as registry's was.
    my $programs = 'program-creation-admin-only';
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$programs^" );
    $db->query( q{INSERT INTO backfilled.workflows (name, slug, roles) VALUES (?, ?, ?)},
        'program-creation', 'program-creation', [qw(admin staff)] );

    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri );

    subtest "$programs narrows a studio's copy too" => sub {
        is_deeply $entry->( backfilled => 'program-creation' ), declared( $yaml{'program-creation'} ),
          'backfilled.program-creation has what its YAML declares';
    };

    subtest "$builder narrows a studio's copy too" => sub {
        is_deeply $entry->( backfilled => 'workflow-creation' ), declared( $yaml{'workflow-creation'} ),
          'backfilled.workflow-creation has what its YAML declares';
    };

    subtest "$builder narrows every workflow the builder made" => sub {
        for my $schema (qw(registry backfilled)) {
            is_deeply $entry->( $schema => 'built-flow' )->{roles}, ['admin'], "$schema.built-flow is admin only";
            is_deeply $entry->( $schema => 'other-flow' )->{roles}, [qw(admin staff)],
              "$schema.other-flow, no builder run named it, is untouched";
        }
    };

    subtest 'after every migration a carried-forward registry row agrees with its shipped YAML' => sub {
        $agrees->( 0, 'registry' );
    };

    # The handle goes before the server does, or its DESTROY talks to a dead one.
    undef $db;
}

done_testing;
