# ABOUTME: The continue_workflow_run job is safe to retry and to run twice at once: one driver per run,
# ABOUTME: each failure recorded on the run under __driver, and the last failed attempt marks it halted.
# The step that fails is CreateWorkflow: it dies on a run that names no workflow,
# and creates one workflow when it does. No gateway is involved.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::DB;
use Test::Registry::Helpers qw( own_run_right );
use Test::Registry::Mojo;
use Mojo::Pg;
use POSIX ();
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Project;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::OutcomeDefinition;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;

my $admin = Registry::DAO::User->create( $dao->db, {
    username => "cwrr_admin_$$", email => "cwrr_admin_$$\@test.example",
    name => 'CWRR Admin', user_type => 'admin' } );

my $slug = "cwrr_$$";
Registry::DAO::Tenant->provision( $dao->db, {
    name => "CWRR $$", slug => $slug, users => [$admin] } );
my $adb = $dao->connect_schema($slug)->db;

my $t      = Test::Registry::Mojo->new('Registry');
my $minion = $t->app->minion;

sub requiring ( $db, $field ) {
    Registry::DAO::OutcomeDefinition->create( $db, {
        name   => "needs $field $$ " . rand,
        schema => { fields => [ { id => $field, type => 'text', required => 1 } ] },
    } )->id;
}

# step-1 -> step-2 (needs only_once) -> CreateWorkflow -> step-4.
my $wf_n = 0;
sub payment_workflow ($db = $adb) {
    $wf_n++;
    my $wf = Registry::DAO::Workflow->create( $db, {
        name => "CWRR $wf_n", slug => "cwrr-$wf_n-$$", description => 'retry test' } );
    own_run_right( $db, $wf );
    $wf->add_step( $db, { slug => 'step-1', class => 'Registry::DAO::WorkflowStep' } );
    $wf->add_step( $db, { slug => 'step-2', class => 'Registry::DAO::WorkflowStep',
                          outcome_definition_id => requiring( $db, 'only_once' ) } );
    $wf->add_step( $db, { slug => 'payment', class => 'Registry::DAO::WorkflowSteps::CreateWorkflow' } );
    $wf->add_step( $db, { slug => 'step-4', class => 'Registry::DAO::WorkflowStep' } );
    return $wf;
}

sub parked_run ( $wf, $data ) {
    my $run = $wf->new_run( $adb, {} );
    $run->process( $adb, $wf->first_step($adb), { only_once => 1, %$data } );
    return $run;
}

sub reload ($run) { Registry::DAO::WorkflowRun->find( $adb, { id => $run->id } ) }
sub at ($run)     { reload($run)->latest_step($adb)->slug }

sub workflows_named ($name) {
    $adb->query( 'SELECT count(*) FROM workflows WHERE name = ?', $name )->array->[0];
}

sub enqueue ($run) {
    $minion->enqueue( continue_workflow_run => [ { tenant => $slug, run_id => $run->id } ],
                      { attempts => 3 } );
}

# Performs a job and each of its retries straight away, not after Minion's backoff.
sub retry_at_once ($id) {
    my $backoff = $minion->backoff;
    $minion->backoff( sub ($retries, $task = undef) {0} );
    $minion->perform_jobs( { id => $id } );
    $minion->backoff($backoff);
}

# As retry_at_once, in this process, so what the job logs is read here.
sub retry_in_foreground ($id) {
    my $backoff = $minion->backoff;
    $minion->backoff( sub ($retries, $task = undef) {0} );
    $minion->perform_jobs_in_foreground( { id => $id } );
    $minion->backoff($backoff);
}

# CreateWorkflow dies on a run that names no workflow.
my %dies_at_payment = ( unrelated => 'x' );

subtest 'non-final failure does not halt run' => sub {
    my $run = parked_run( payment_workflow(), \%dies_at_payment );
    my $id  = enqueue($run);

    $minion->perform_jobs( { id => $id } );    # the default backoff delays the retry

    my $info = $minion->job($id)->info;
    is $info->{retries}, 1, 'the failed first attempt is queued for a retry';
    my $driver = reload($run)->data->{__driver};
    is $driver->{step}, 'payment', 'the failure names the failing step';
    is $driver->{attempt}, 1, 'and the attempt';
    like $driver->{error}, qr/Missing required field: name/, 'and the error';
    ok $driver->{at}, 'and when';
    ok !exists $driver->{state}, 'but the run is not halted';
    is at($run), 'step-2', 'the run is parked at the last persisted step';
};

subtest 'exhausted attempts mark run halted' => sub {
    my $run = parked_run( payment_workflow(), \%dies_at_payment );
    my $id  = enqueue($run);

    retry_at_once($id);

    my $info = $minion->job($id)->info;
    is $info->{state}, 'failed', 'the job failed';
    is $info->{retries}, 2, 'on its third attempt';
    my $driver = reload($run)->data->{__driver};
    is $driver->{state}, 'halted', 'the run is marked halted';
    is $driver->{step}, 'payment', 'at the failing step';
    is $driver->{attempt}, 3, 'on the last attempt';
    like $driver->{error}, qr/Missing required field: name/, 'with its error';
    is at($run), 'step-2', 'latest_step_id is unchanged';
};

sub halt_alerts ($run) {
    $adb->query( q{SELECT count(*) FROM notifications WHERE metadata->>'workflow_run_id' = ?}, $run->id )
        ->array->[0];
}

subtest 'halted run alerts tenant admins' => sub {
    my $retried = parked_run( payment_workflow(), \%dies_at_payment );
    $minion->perform_jobs( { id => enqueue($retried) } );
    is halt_alerts($retried), 0, 'a failed attempt with retries left alerts nobody';
    $adb->query( q{UPDATE minion_jobs SET delayed = now() WHERE args->0->>'run_id' = ?}, $retried->id );
    $minion->perform_jobs( { id => $adb->query( q{SELECT id FROM minion_jobs WHERE args->0->>'run_id' = ?}, $retried->id )->array->[0] } );
    is halt_alerts($retried), 0, 'nor does the second of three';
    ok !exists reload($retried)->data->{__driver}{state}, 'and the run is not halted yet';

    my $run = parked_run( payment_workflow(), \%dies_at_payment );
    retry_at_once( enqueue($run) );
    is reload($run)->data->{__driver}{state}, 'halted', 'the last attempt halts the run';
    is halt_alerts($run), 1, "and only that one alerts the tenant's admin";
    my $note = $adb->query( q{SELECT subject, message FROM notifications WHERE metadata->>'workflow_run_id' = ?},
        $run->id )->hash;
    like $note->{message}, qr/\Q@{[ $run->id ]}\E.*payment|payment.*\Q@{[ $run->id ]}\E/s,
        'naming the run and the step it halted at';
};

subtest 'job arguments cannot turn the halt alert off' => sub {
    my $run = parked_run( payment_workflow(), \%dies_at_payment );
    retry_at_once( $minion->enqueue( continue_workflow_run =>
        [ { tenant => $slug, run_id => $run->id }, alert_admins => 0 ], { attempts => 3 } ) );
    is reload($run)->data->{__driver}{state}, 'halted', 'the last attempt halts the run';
    ok halt_alerts($run) >= 1, "and still alerts the tenant's admins";
};

subtest 'a failing alert keeps the step error, and a halt nobody can be told of is logged' => sub {
    my @logged;
    $t->app->log->unsubscribe('message')->level('error');    # fatal under test; the halts are read here, not printed
    $t->app->log->on( message => sub ( $log, $level, @lines ) { push @logged, "$level: @lines" } );

    # A real failure of the alert itself: the database refuses a halt notification.
    $adb->query( q{ALTER TABLE notifications ADD CONSTRAINT cwrr_refuses_alerts CHECK (metadata->>'workflow_run_id' IS NULL) NOT VALID} );
    my $run = parked_run( payment_workflow(), \%dies_at_payment );
    my $id  = enqueue($run);
    retry_in_foreground($id);
    $adb->query('ALTER TABLE notifications DROP CONSTRAINT cwrr_refuses_alerts');
    my $result = $minion->job($id)->info->{result};
    like $result, qr/Missing required field: name/, "the job fails with the step's own error";
    unlike $result, qr/cwrr_refuses_alerts/, 'not the alert\'s';
    is reload($run)->data->{__driver}{state}, 'halted', 'and the run is halted';
    my $id_of_run = $run->id;
    ok scalar( grep {/could not alert.*an error of the database/} @logged ), 'the alert that failed is logged, as what kind of error' or diag explain \@logged;
    ok scalar( grep {/run $id_of_run stopped at step payment after 3 attempts: an error, .*at \S+\.pm line \d+/} @logged ), 'and the halt, with its step, run and place';
    ok !grep( {/cwrr_refuses_alerts|Failing row|Missing required field/} @logged ), 'without the words of either, which could quote a person';

    # No active admin: nobody is told, so the halt is logged.
    @logged = ();
    $adb->query( q{UPDATE users SET deactivated_at = now() WHERE user_type = 'admin'} );
    my $quiet = parked_run( payment_workflow(), \%dies_at_payment );
    retry_in_foreground( enqueue($quiet) );
    $adb->query( q{UPDATE users SET deactivated_at = NULL WHERE user_type = 'admin'} );
    is halt_alerts($quiet), 0, 'no one is told';
    ok scalar( grep { /\Q@{[ $quiet->id ]}\E/ && /error/ } @logged ), 'so the halt is logged against the run';
};

subtest 'halted run resumes at halted step' => sub {
    my $run = parked_run( payment_workflow(), \%dies_at_payment );
    my $id  = enqueue($run);
    retry_at_once($id);
    is reload($run)->data->{__driver}{state}, 'halted', 'setup: the run is halted';

    # An admin fixes what the step died on. Step 2 would now refuse to run again.
    $adb->query( q{UPDATE workflow_runs SET data = data - 'only_once' || ?::jsonb WHERE id = ?},
                 Mojo::JSON::encode_json( { name => "Resumed $$", slug => "resumed-$$", steps => [ { slug => 'only' } ] } ), $run->id );

    my $again = enqueue($run);
    $minion->perform_jobs( { id => $again } );

    my $info = $minion->job($again)->info;
    is_deeply $info->{result},
        { run_id => $run->id, stopped_at => 'step-4', reason => 'completed' },
        'the run went on from the failed step to its end, not back through step 2'
        or diag explain $info->{result};
    ok !defined reload($run)->data->{__driver}, 'and is no longer marked halted';
};

# --- two drivers at once -------------------------------------------------------

my $watch = Mojo::Pg->new( $test_db->uri )->db;

# The backends waiting on a lock, with who they wait on. Polled, not slept on.
# A backend counts as blocked a moment before it says on what, so one is not
# returned until it has.
sub waiting_until ( $want, $why ) {
    for ( 1 .. 1000 ) {
        my $rows = $watch->query( q{
            SELECT pid, wait_event, pg_blocking_pids(pid) AS blockers FROM pg_stat_activity
             WHERE cardinality(pg_blocking_pids(pid)) > 0 AND wait_event IS NOT NULL ORDER BY pid } )->hashes->to_array;
        return $rows if $want->($rows);
        $watch->query('SELECT pg_sleep(0.01)');
    }
    die "timed out waiting for $why\n";
}

sub perform_in_child ($id) {
    my $pid = fork // die "fork: $!";
    return $pid if $pid;
    forget_inherited_handles();
    $minion->perform_jobs( { id => $id } );
    POSIX::_exit(0);
}

subtest 'concurrent drivers run a step once' => sub {
    my $run    = parked_run( payment_workflow(), { name => "Once $$", slug => "once-$$", steps => [ { slug => 'only' } ] } );
    my ( $j1, $j2 ) = ( enqueue($run), enqueue($run) );

    # Hold the run's row so the first driver stops at the run.
    my $tx = $adb->begin;
    $adb->query( 'SELECT 1 FROM workflow_runs WHERE id = ? FOR UPDATE', $run->id );
    my $me = $adb->pid;

    my $c1    = perform_in_child($j1);
    my ($one) = map { $_->{pid} }
        @{ waiting_until( sub ($r) { @$r == 1 }, 'the first driver to reach the run row' ) };

    my $c2   = perform_in_child($j2);
    my $rows = waiting_until( sub ($r) { @$r == 2 }, 'the second driver to wait' );
    my ($two) = grep { $_->{pid} != $one } @$rows;
    is_deeply [ $two->@{qw(wait_event blockers)} ], [ 'advisory', [$one] ],
        'the second driver waits on the first for the run, not inside a step of its own';

    $tx->commit;
    reap($_) for $c1, $c2;

    is $minion->job($_)->info->{state}, 'finished', "job $_ finished"
        or diag explain $minion->job($_)->info->{result} for $j1, $j2;
    is workflows_named("Once $$"), 1, 'the step ran once';
    is at($run), 'step-4', 'and the run completed';
};

# --- the client cannot write __driver -------------------------------------------

subtest 'client driver key is stripped' => sub {
    my $rdb = $dao->db;
    my $wf  = Registry::DAO::Workflow->create( $rdb, {
        name => 'Driver key', slug => "driver-key-$$", description => 'passthrough', public => 1 } );
    own_run_right( $rdb, $wf );
    $wf->add_step( $rdb, { slug => 'landing',  class => 'Registry::DAO::WorkflowStep' } );
    $wf->add_step( $rdb, { slug => 'complete', class => 'Registry::DAO::WorkflowStep' } );

    my %planted = ( __driver => 'x', '__driver[state]' => 'halted', kept => 'yes' );

    $t->post_ok( "/driver-key-$$" => form => \%planted )->status_is(302);
    my ($run_id) = $t->tx->res->headers->location =~ m{/driver-key-$$/([^/]+)/};
    my $data = Registry::DAO::WorkflowRun->find( $rdb, { id => $run_id } )->data;
    ok !exists $data->{__driver}, 'not on the first step';
    is $data->{kept}, 'yes', 'while the rest of the form is kept';

    $t->post_ok( "/driver-key-$$/$run_id/complete" => form => \%planted )->status_is(302)->header_is( Location => '/', 'nobody signed in, so the finished run goes to /' );
    $data = Registry::DAO::WorkflowRun->find( $rdb, { id => $run_id } )->data;
    ok !exists $data->{__driver}, 'nor on a later step';
};

done_testing;
