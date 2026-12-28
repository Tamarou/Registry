#!/usr/bin/env perl
# ABOUTME: A workflow's requires_holding names a registry resource the running tenant must hold: imported from YAML, read by find, round-tripped.
# ABOUTME: Import refuses a malformed value or one naming no resource; an absent one copies to a tenant as NULL.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use YAML::XS qw(Load);
use Mojo::File qw(path);

use Registry::DAO;
use Registry::DAO::Workflow;
use Test::Registry::DB;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;

sub workflow_yaml ( $slug, $head = '' ) {
    return "name: $slug\nslug: $slug\ndescription: fixture\nroles: [admin]\n$head"
      . "steps:\n  - slug: only\n    description: x\n";
}

sub stored ( $slug, $schema = 'registry' ) {
    $dao->db->query( qq{SELECT requires_holding FROM "$schema".workflows WHERE slug = ?}, $slug )->array;
}

subtest 'from_yaml stores requires_holding and find returns it' => sub {
    my $workflow = Registry::DAO::Workflow->from_yaml( $dao,
        workflow_yaml( 'held-flow', "requires_holding: operator\n" ) );
    is $workflow->requires_holding, 'operator', 'the imported object reads it';
    is_deeply stored('held-flow'), ['operator'], 'the row holds it';

    my $found = $dao->find( 'Registry::DAO::Workflow', { slug => 'held-flow' } );
    is $found->requires_holding, 'operator', 'find returns it';

    is Load( $found->to_yaml($dao) )->{requires_holding}, 'operator', 'to_yaml emits it';
};

subtest 'from_yaml refuses a resource that does not exist' => sub {
    eval { Registry::DAO::Workflow->from_yaml( $dao, workflow_yaml( 'ghost-flow', "requires_holding: no-such-right\n" ) ) };
    like $@, qr/^ghost-flow: requires_holding names no resource: no-such-right/, 'refused, naming the workflow and the value';
    ok !$dao->find( 'Registry::DAO::Workflow', { slug => 'ghost-flow' } ), 'and nothing is stored';
};

subtest 'from_yaml refuses malformed requires_holding' => sub {
    my %bad = (
        empty      => qq{requires_holding: ''\n},
        null       => qq{requires_holding: ~\n},
        list       => qq{requires_holding: [operator]\n},
        hash       => qq{requires_holding: { name: operator }\n},
        case_shift => qq{requires_holding: Operator\n},
    );
    for my $kind ( sort keys %bad ) {
        my $slug = "bad-$kind-flow" =~ tr/_/-/r;
        eval { Registry::DAO::Workflow->from_yaml( $dao, workflow_yaml( $slug, $bad{$kind} ) ) };
        like $@, qr/^\Q$slug\E: requires_holding /, "$kind is refused, naming the workflow";
        ok !$dao->find( 'Registry::DAO::Workflow', { slug => $slug } ), "and $kind stores nothing";
    }
};

subtest 'absent requires_holding copies as NULL' => sub {
    my $workflow = Registry::DAO::Workflow->from_yaml( $dao, workflow_yaml('plain-flow') );
    is $workflow->requires_holding, undef, 'an absent key reads as no requirement';
    is_deeply stored('plain-flow'), [undef], 'and is stored as NULL';

    my $db = $dao->db;
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'Holding Copy', 'holdingcopy' );
    $db->query( 'SELECT registry.clone_schema(?)', 'holdingcopy' );
    for my $slug (qw(plain-flow held-flow)) {
        my $id = $db->query( 'SELECT id FROM registry.workflows WHERE slug = ?', $slug )->array->[0];
        $db->query( 'SELECT registry.copy_workflow(?, ?)', 'holdingcopy', $id );
    }
    is_deeply stored( 'plain-flow', 'holdingcopy' ), [undef], "the tenant's copy is NULL, not the empty string";
    is_deeply stored( 'held-flow',  'holdingcopy' ), ['operator'], 'a requirement is carried into the copy';

    my $copy = $dao->connect_schema('holdingcopy')->find( 'Registry::DAO::Workflow', { slug => 'plain-flow' } );
    ok !defined $copy->requires_holding, "the tenant's copy reads as no requirement";
};

subtest 'the shipped fee-refund exception requires operator' => sub {
    my $yaml = path('workflows/platform-fee-refund-exception.yml')->slurp;
    is Load($yaml)->{requires_holding}, 'operator', 'its YAML declares it';
};

done_testing;
