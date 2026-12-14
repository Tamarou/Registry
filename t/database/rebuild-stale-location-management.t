#!/usr/bin/env perl
# ABOUTME: rebuild-stale-location-management removes a location-management stored before its YAML grew to four steps.
# ABOUTME: After it, retire-stale-workflows deploys, and workflow import rebuilds location-management from its YAML.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::Pg;
use Registry::DAO;
use experimental 'signatures';

my $CHANGE = 'rebuild-stale-location-management';
my $STALE  = 'Registry::DAO::WorkflowSteps::CreateLocationWithAddress';
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

# The shape production had: the one-step location-management stored before the
# YAML grew to four steps, which `workflow import` never revisits, with a run.
sub stale_location_management ($schema) {
    my $w = $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description) VALUES ('Location Management', 'location-management', 'd') RETURNING id} )->array->[0];
    my $step = $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, class) VALUES (?, 'location-details', ?) RETURNING id}, $w, $STALE )->array->[0];
    $db->query( qq{INSERT INTO "$schema".workflow_runs (workflow_id, latest_step_id) VALUES (?, ?)}, $w, $step );
    return $w;
}

$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Studio', 'loc_studio')} );
$db->query( q{SELECT registry.clone_schema(?)}, 'loc_studio' );
stale_location_management($_) for qw( registry loc_studio );

$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE );

for my $schema (qw( registry loc_studio )) {
    is $db->query( qq{SELECT count(*) FROM "$schema".workflows WHERE slug = 'location-management'} )->array->[0], 0,
        "$schema: the stale location-management is gone";
    is $db->query( qq{SELECT count(*) FROM "$schema".workflow_steps WHERE class = ?}, $STALE )->array->[0], 0,
        "$schema: no step names CreateLocationWithAddress";
}

ok eval { $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', 'retire-stale-workflows' ); 1 },
    'retire-stale-workflows now deploys past its guard' or diag $@;

subtest 'workflow import rebuilds location-management from its YAML' => sub {
    my $dao = Registry::DAO->new( url => $pg->uri );
    $dao->import_workflows( ['workflows/location-management.yaml'] );
    my $classes = $db->query( q{SELECT s.class FROM registry.workflow_steps s JOIN registry.workflows w ON w.id = s.workflow_id
                                 WHERE w.slug = 'location-management' ORDER BY s.created_at} )->arrays->flatten->to_array;
    # One transaction creates them all, so created_at ties; compare the set.
    is_deeply [ sort @$classes ], [ sort( ( map {"Registry::DAO::WorkflowSteps::$_"} qw( LocationList LocationDetails LocationContact ) ), q{Registry::DAO::WorkflowStep} ) ],
        q{the YAML's steps};
    is scalar(@$classes), 4, 'four steps, as the YAML has' or diag explain $classes;
};

ok eval { $sqitch->run( 'sqitch', 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ); 1 }, 'this change verifies' or diag $@;

done_testing;
