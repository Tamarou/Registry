#!/usr/bin/env perl
# ABOUTME: A first step that dies surfaces as an error: the run is not advanced past it and no step is invented.
# ABOUTME: Starting a workflow whose first step is missing fails the same way, rather than creating one.

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;

use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );

sub step_slugs ($workflow) { [ sort map { $_->{slug} } $workflow->get_ordered_steps( $dao->db )->@* ] }

subtest 'a first step that dies does not advance the run' => sub {
    my $wf = Registry::DAO::Workflow->create( $dao->db,
        { name => 'Dying First', slug => 'dying-first', first_step => 'boom', public => 1 } );
    # CreateWorkflow dies on a run that names no workflow.
    my $boom = Registry::DAO::WorkflowStep->create( $dao->db,
        { workflow_id => $wf->id, slug => 'boom', class => 'Registry::DAO::WorkflowSteps::CreateWorkflow' } );
    Registry::DAO::WorkflowStep->create( $dao->db,
        { workflow_id => $wf->id, slug => 'after', depends_on => $boom->id, class => 'Registry::DAO::WorkflowStep' } );

    $t->post_ok('/dying-first')->status_is( 500, 'the failure is an error, not a redirect to step two' );

    my $run = $wf->latest_run( $dao->db );
    is $run->latest_step( $dao->db ), undef, 'the run is not marked as past the first step';
    is $run->next_step( $dao->db )->slug, 'boom', 'it is still waiting at the first step';
    is_deeply step_slugs($wf), [ 'after', 'boom' ], 'and no step was made up';
};

subtest 'a workflow with no first step does not get one made' => sub {
    my $wf = Registry::DAO::Workflow->create( $dao->db,
        { name => 'Headless', slug => 'headless', first_step => 'missing', public => 1 } );

    $t->post_ok('/headless')->status_is( 500, 'starting it fails' );
    is_deeply step_slugs($wf), [], 'no first step was created';
};

done_testing;
