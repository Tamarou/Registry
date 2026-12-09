#!/usr/bin/env perl
# ABOUTME: A sweep whose child process is killed while its worker lives still gets exactly one next run.
# ABOUTME: Real Minion on real Postgres: a worker forks the sweep, the child is killed, the parent reaps it.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;

my $test_db = Test::Registry::DB->new;
my $t       = Test::Registry::Mojo->new('Registry');
my $app     = $t->app;
my $minion  = $app->minion;
my $mdb     = $minion->backend->pg->db;

$app->log->level('fatal');

sub queued ($task) { $minion->jobs( { tasks => [$task], states => ['inactive'] } )->total }

# Replacing expire_entitlements on this shared Minion instance is intentional:
# the test owns the instance and nothing else here runs that sweep.
# The task body is the one thing replaced: it is killed the way the OOM killer
# would, before it can queue its own successor.
$minion->add_task( expire_entitlements => sub ( $job, @ ) { kill KILL => $$ } );

# Work one sweep the way `minion worker` does: the worker forks it and reaps it.
sub work_one ($task) {
    $mdb->query( q{UPDATE minion_jobs SET delayed = now() WHERE task = ? AND state = 'inactive'}, $task );
    my $worker = $minion->worker->register;
    my $job    = $worker->dequeue( 0, { tasks => [$task] } ) or die "no $task job";
    $job->start;
    1 until $job->is_finished;
    $worker->unregister;
    return $job;
}

subtest 'a killed sweep child leaves one next run' => sub {
    $minion->reset( { all => 1 } );
    $app->setup_recurring_jobs;
    is queued('expire_entitlements'), 1, 'seeded once';

    my $job = work_one('expire_entitlements');
    my $info = $job->info;
    is $info->{state}, 'failed', 'the sweep failed';
    like $info->{result}, qr/terminated unexpectedly/, 'because its child was killed';
    is queued('expire_entitlements'), 1, 'exactly one next run is queued';
};

subtest 'a sweep that finished or failed itself keeps one chain' => sub {
    $minion->reset( { all => 1 } );
    Registry::Job::Recurring->add_task( $app, 'expire_entitlements', sub ( $job, @ ) { die "boom\n" } );
    Registry::Job::Recurring->enqueue_next( $app, 'expire_entitlements' );
    work_one('expire_entitlements');
    is queued('expire_entitlements'), 1, 'one next run after a sweep that died on its own';
};

done_testing;
