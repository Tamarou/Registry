#!/usr/bin/env perl
# ABOUTME: Running the attendance_check job queues its next run, and the run driver takes its workflow to the end.
# ABOUTME: Real Minion on real Postgres, through Minion's own worker; nothing here takes a test-mode branch.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(defer);
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Mojo::File qw(path);
use YAML::XS qw(Load);
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $t       = Test::Registry::Mojo->new('Registry');
my $app     = $t->app;
my $minion  = $app->minion;
my $mdb     = $minion->backend->pg->db;

$app->log->level('fatal');
$app->import_workflows;    # attendance_check runs the attendance-check workflow

sub queued ($task) { $minion->jobs( { tasks => [$task], states => ['inactive'] } ) }

$minion->reset( { all => 1 } );
$mdb->query(q{DELETE FROM registry.workflow_runs WHERE workflow_id IN
    (SELECT id FROM registry.workflows WHERE slug = 'attendance-check')});

my $id = $minion->enqueue('attendance_check');
$minion->perform_jobs_in_foreground( { id => $id } );

subtest 'the check queues its next run' => sub {
    is $minion->job($id)->info->{state}, 'finished', 'the check finished';
    is queued('attendance_check')->total, 1, 'one next attendance_check is queued';
    my $next = queued('attendance_check')->next;
    cmp_ok abs( $next->{delayed} - $next->{created} - 60 ), '<', 2, 'a minute out';
    is $minion->jobs( { tasks => ['workflow_executor'] } )->total, 0, 'nothing is queued for the retired executor';
};

subtest 'the run driver takes the run to its last step' => sub {
    my $runs = $mdb->query(q{SELECT r.data, s.slug AS stopped_at FROM registry.workflow_runs r
        JOIN registry.workflows w ON w.id = r.workflow_id
        LEFT JOIN registry.workflow_steps s ON s.id = r.latest_step_id
        WHERE w.slug = 'attendance-check'})->expand->hashes;
    is $runs->size, 1, 'the check started one run';
    my $last = Load( path('workflows/attendance-check.yml')->slurp )->{steps}[-1]{slug};
    is $runs->[0]{stopped_at}, $last, "which completed at its last step, $last";
    ok !exists $runs->[0]{data}{workflow_context}, 'and holds no job context';
    ok scalar( grep { $_ eq 'registry' } @{ $runs->[0]{data}{tenant_schemas} // [] } ),
        'it walked the platform tenant';
};

subtest 'the old executor and its command are gone' => sub {
    ok !eval { require Registry::Job::WorkflowExecutor; 1 }, 'Registry::Job::WorkflowExecutor is deleted';
    ok !eval { require Registry::Command::workflow_job; 1 }, 'the workflow_job command is deleted';
};

# A check that keeps failing is the sweep's to retry, not an admin's to finish
# by hand: each run is a fresh one, so an alert per run would mail every
# registry admin each minute.
subtest 'a check that keeps failing alerts no admin, logs, and keeps its chain' => sub {
    my $admin = Registry::DAO::User->create( $test_db->db->db, {
        username => "ac_admin_$$", email => "ac_admin_$$\@test.example",
        name => 'AC Admin', user_type => 'admin' } );

    # A real failure in the first step: the database refuses its tenant list.
    $mdb->query(q{CREATE FUNCTION public.refuse_tenant_list() RETURNS trigger LANGUAGE plpgsql
        AS $$BEGIN RAISE EXCEPTION 'tenant list refused'; END$$});
    $mdb->query(q{CREATE TRIGGER refuse_tenant_list BEFORE UPDATE ON registry.workflow_runs
        FOR EACH ROW WHEN (NEW.data ->> 'tenant_schemas' IS NOT NULL)
        EXECUTE FUNCTION public.refuse_tenant_list()});
    defer { $mdb->query('DROP FUNCTION public.refuse_tenant_list() CASCADE') }

    my @errors;
    $app->log->unsubscribe('message')->level('error');
    $app->log->on( message => sub ( $, $level, @lines ) { push @errors, "@lines" if $level eq 'error' } );

    $minion->reset( { all => 1 } );
    my $first = $minion->enqueue('attendance_check');
    $minion->perform_jobs_in_foreground( { id => $first } );
    my $second = queued('attendance_check')->next->{id};
    $mdb->query( q{UPDATE minion_jobs SET delayed = now() WHERE id = ?}, $second );
    $minion->perform_jobs_in_foreground( { id => $second } );

    is $minion->job($_)->info->{state}, 'failed', "check $_ failed" for $first, $second;
    is $mdb->select( 'registry.notifications', 'count(*)', { user_id => $admin->id } )->array->[0], 0,
        'no admin was alerted';
    is scalar( grep { /process-tenants/ && /an error of the database/ } @errors ), 2,
        'each failure was logged with its step and the kind of its error';
    is scalar( grep {/tenant list refused/} @errors ), 0, 'and not its words, which can hold what was typed';
    is $mdb->query( q{SELECT count(*) FROM registry.workflow_runs WHERE data->'__driver'->>'error' LIKE '%tenant list refused%'} )->array->[0], 2,
        'which are on the run';
    is queued('attendance_check')->total, 1, 'the next check is still queued';
};

done_testing;
