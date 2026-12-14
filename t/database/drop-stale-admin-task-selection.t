#!/usr/bin/env perl
# ABOUTME: drop-stale-admin-task-selection removes the admin dashboard's leftover step naming the deleted AdminTaskSelection class.
# ABOUTME: Runs resting on it move to the workflow's first step, in registry and every tenant schema; other steps are untouched.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE = 'drop-stale-admin-task-selection';
my $STALE  = 'Registry::DAO::WorkflowSteps::AdminTaskSelection';
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

# The shape production had: the YAML's one step, and the old second step that
# `workflow import` never removes because it leaves an existing workflow alone.
sub stale_dashboard ($schema) {
    my $w = $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description) VALUES ('Admin Dashboard', 'admin-dashboard', 'd') RETURNING id} )->array->[0];
    my $overview = $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, class) VALUES (?, 'dashboard-overview', 'Registry::DAO::WorkflowSteps::AdminDashboardOverview') RETURNING id}, $w )->array->[0];
    my $stale = $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, class, depends_on) VALUES (?, 'task-selection', ?, ?) RETURNING id}, $w, $STALE, $overview )->array->[0];
    my $run = $db->query( qq{INSERT INTO "$schema".workflow_runs (workflow_id, latest_step_id) VALUES (?, ?) RETURNING id}, $w, $stale )->array->[0];
    return { workflow => $w, overview => $overview, run => $run };
}

$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Studio', 'stale_studio')} );
$db->query( q{SELECT registry.clone_schema(?)}, 'stale_studio' );
my %made = map { $_ => stale_dashboard($_) } qw( registry stale_studio );

$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE );

for my $schema ( sort keys %made ) {
    subtest "$schema: the stale step is gone and the dashboard is whole" => sub {
        is $db->query( qq{SELECT count(*) FROM "$schema".workflow_steps WHERE class = ?}, $STALE )->array->[0], 0,
            'no step names the deleted class';
        is $db->query( qq{SELECT count(*) FROM "$schema".workflow_steps WHERE workflow_id = ?}, $made{$schema}{workflow} )->array->[0], 1,
            'the dashboard keeps its one step';
        is $db->query( qq{SELECT latest_step_id FROM "$schema".workflow_runs WHERE id = ?}, $made{$schema}{run} )->array->[0],
            $made{$schema}{overview}, 'a run resting on the stale step moves to the first step';
    };
}

subtest q{verify passes and revert is a no-op} => sub {
    ok eval { $sqitch->run( q{sqitch}, q{verify}, q{-t}, $pg->uri, q{--from}, $CHANGE, q{--to}, $CHANGE ); 1 }, q{this change verifies} or diag $@;
    ok eval { $sqitch->run( q{sqitch}, q{revert}, q{-y}, q{-t}, $pg->uri, q{--to}, "$CHANGE^" ); 1 }, q{and reverts} or diag $@;
};

done_testing;
