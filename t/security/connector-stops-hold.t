#!/usr/bin/env perl
# ABOUTME: What an app does for a person ends before a closed step: one passed over inside a submit, and one that a job would run.
# ABOUTME: It loses no answer that was saved, never holds up the browser, and for the browser nothing is different.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use Mojo::Promise;
use Object::Pad;
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( import_all_workflows join_tenant );
use Test::Registry::Mojo;
use Registry::DAO::Notification;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowRunStep;
use Registry::DAO::WorkflowStep;
use Registry::Job::ContinueWorkflowRun;
use Registry::WorkflowRunner;

# An open step that has nothing to ask and gives what $DOES gives: no shipped open step refuses when it is passed over.
class Test::PassedOver :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'open';
    our $DOES;
    method nothing_to_ask ( $db, $run ) { return 1 }
    method process ( $db, $data, $run = undef ) { return $DOES->() }
}

# The same of a class that does not say what it is to an app.
class Test::SaysNothing :isa(Test::PassedOver) { }

# A stored step may only name a shipped class, so a run gives its steps as these: a run in which $as{slug} is the class.
class Test::RunWith :isa(Registry::DAO::WorkflowRun) {
    field %as;
    method with ( $slug, $class ) { $as{$slug} = $class; return $self }
    method next_step ($db) {
        my $step  = $self->SUPER::next_step($db) or return;
        my $class = $as{ $step->slug }           or return $step;
        return $class->new( ( map { $_ => $step->$_ } qw( id slug workflow_id description ) ), class => $class );
    }
}

my $APP    = 'c1c1c1c1-2222-4333-8444-555555555555';
my $REFUND = 'Registry::DAO::WorkflowSteps::ApplyRefundPolicy';
my $NOTHING_ASKED = 'Registry::DAO::WorkflowSteps::MissedPaymentPolicy';    # open, and here it has nothing to ask
my $PLAIN  = 'Registry::DAO::WorkflowStep';
my $TASK   = 'continue_workflow_run';
my $NO_PAGE = { page => undef };

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
my $app    = Test::Registry::Mojo->new('Registry')->app;
my $minion = $app->minion;

my $user = Test::Registry::Fixtures::create_user( $dao, { username => 'ada', name => 'Ada', email => 'ada@stops.test', user_type => 'admin' } );
join_tenant( $dao, $user, 'admin' );
my $ada = { ( map { $_ => $user->$_ } qw( id username name email user_type ) ), role => 'admin' };

my sub runner_of (%more) { return Registry::WorkflowRunner->new( app => $app, dao => $dao, tenant => 'registry', user => $ada, started_by => 'staff', %more ) }
my sub workflow_named ($slug) { return Registry::DAO::Workflow->find( $db, { slug => $slug } ) }
my sub reload ($run) { return Registry::DAO::WorkflowRun->find( $db, { id => $run->id } ) }
my sub rows_of ($run) { return Registry::DAO::WorkflowRunStep->of_run( $db, $run->id )->@* }
my sub recorded ($run) { return [ map { join ' ', $_->step, $_->outcome } rows_of($run) ] }
my sub last_of ($run) { my $row = ( rows_of($run) )[-1]; return [ $row->step => $row->outcome ] }
my sub at ($run) { my $next = reload($run)->next_step($db); return $next && $next->slug }

# No shipped workflow has an open step before a closed one that has nothing to ask, so the last step of this one gets a class.
my sub last_step_is ($class) {
    $db->update( 'workflow_steps', { class => $class }, { workflow_id => workflow_named('program-type-management')->id, slug => 'complete' } );
    return;
}

# A run of it that waits at type-details, and the answers that this step takes.
my sub at_details (%data) {
    my $workflow = workflow_named('program-type-management');
    my $run      = $workflow->new_run( $db, { started_by => 'staff' } );
    $run->update_data( $db, { user => $ada, %data } );
    $run->process( $db, $workflow->first_step($db), { action => 'new' } );
    is at($run), 'type-details', 'the run waits at type-details';
    return reload($run);
}
my sub with_last ( $class, $slug = 'complete' ) { return Test::RunWith->find( $db, { id => at_details()->id } )->with( $slug => $class ) }
my $made = 0;
my sub answers () { return { name => 'Camp ' . ++$made, description => 'Days outside' } }

# Submits $run's next step for an app, or for the browser with client_id => undef.
my sub submit ( $run, $answers, %more ) {
    my $runner = runner_of( client_id => $APP, %more );
    $runner->may_act_on( $run, [ $run->id ] ) or die 'the run is not hers';
    return $runner->submit( $run, $run->next_step($db), $answers, $NO_PAGE );
}

# What the log gets while $code runs, and what $code gives.
my sub logged ($code) {
    my ( $log, @lines ) = ( $app->log );
    my @was = ( $log->level, $log->handle );
    open my $nowhere, '>', \my $kept or die $!;
    $log->level('error')->handle($nowhere);
    my $cb    = $log->on( message => sub ( $log, $level, @said ) { push @lines, "@said" } );
    my $given = eval { $code->() };
    my $why   = $@;
    $log->unsubscribe( message => $cb )->level( $was[0] )->handle( $was[1] );
    return ( $given, \@lines, $why );
}

# The jobs of $run that wait or are at work, oldest first, and one of them carried out.
my sub jobs_of ( $run, @states ) {
    return sort { $a->{id} <=> $b->{id} }
        $minion->backend->list_jobs( 0, 100, { tasks => [$TASK], notes => [ $run->id ], states => [ @states ? @states : qw( inactive active ) ] } )->{jobs}->@*;
}
my sub perform ($id) { $minion->perform_jobs( { id => $id } ); return $minion->job($id)->info }
my sub enqueue ( $run, %opt ) { return Registry::Job::ContinueWorkflowRun->enqueue( $minion, 'registry', $run->id, %opt ) }
my sub clear_jobs ($run) { $minion->job( $_->{id} )->remove for jobs_of($run); return }

subtest 'a closed step is not passed over' => sub {
    last_step_is($REFUND);
    my $run    = at_details( refund_refused => 'no' );
    my $result = submit( $run, answers() );
    is $result->kind, 'stopped', 'an open step whose follower is closed and has nothing to ask';
    is $result->stop, 'people';
    is $result->step->slug, 'complete', 'the run waits at the closed one';
    is $result->not_passed, undef, 'which is no failure';
    is_deeply last_of($run), [ 'type-details' => 'moved' ], 'the closed step was not processed';
    is_deeply [ map { $_->client_id } ( rows_of($run) )[ -1 ] ], [$APP], 'the row names the app';
    is_deeply [ map { $_->person_id } ( rows_of($run) )[ -1 ] ], [ $ada->{id} ], 'and the person';

    my $before = reload($run)->data;
    $result = submit( reload($run), { user_id => 'x', planted => 1 } );
    is_deeply [ $result->kind, $result->stop, $result->step->slug ], [ 'stopped', 'people', 'complete' ], 'the closed step itself, submitted';
    is_deeply reload($run)->data, $before, 'leaves the data as it is';
    is_deeply last_of($run), [ 'type-details' => 'moved' ], 'and is not processed';

    # A closed step that asks something is where the run stands too.
    $run    = at_details();
    $result = submit( $run, answers() );
    is_deeply [ $result->kind, $result->stop ], [ 'stopped', 'people' ], 'a closed follower that has something to ask';

    # A class that says nothing, though what it extends is open.
    last_step_is($PLAIN);
    local $Test::PassedOver::DOES = sub { die 'it was run' };
    $run    = with_last('Test::SaysNothing');
    $result = submit( $run, answers() );
    is_deeply [ $result->kind, $result->stop ], [ 'stopped', 'not yet' ], 'a class that does not say what it is';
    is_deeply last_of($run), [ 'type-details' => 'moved' ], 'is not processed';

    # A step that refuses and lets the run move on.
    last_step_is($REFUND);
    $Test::PassedOver::DOES = sub { return { step_outcome => 'refused' } };
    for my $by ( $APP, undef ) {
        $run = with_last( 'Test::PassedOver', 'type-details' );
        $run->update_data( $db, { refund_refused => 'no' } );
        $result = submit( $run, answers(), client_id => $by );
        is_deeply [ $result->kind, $result->stop ], [ 'refused', undef ], ( $by ? 'an app' : 'the browser' ) . ' is told of a refusal, and of no stop in its place';
        is_deeply last_of($run), $by ? [ 'type-details' => 'refused' ] : [ complete => 'moved' ], $by ? 'and passes over nothing' : 'and goes on, as before';
    }

    # begin.
    my $runner = runner_of( client_id => $APP );
    my $refund = $runner->create_run( workflow_named('entitlement-refund') );
    $before = reload($refund)->data;
    $result = $runner->begin( $refund, { sent => { entitlement_id => 'x' }, is_form => 1 } );
    is_deeply [ $result->kind, $result->stop, $result->step->slug ], [ 'stopped', 'people', 'choose' ], 'begin at a closed step';
    is_deeply recorded($refund), [], 'processes nothing';
    is_deeply reload($refund)->data, $before, 'and stores nothing';

    # revise, at a closed step that lets an earlier one be answered again.
    my sub waits_at ( $slug, $before, $at ) {
        my $workflow = workflow_named($slug);
        my $run      = $workflow->new_run( $db, { started_by => 'staff' } );
        $db->update( 'workflow_runs', { latest_step_id => $workflow->get_step( $db, { slug => $before } )->id }, { id => $run->id } );
        $run = reload($run);
        is at($run), $at, "a run of $slug waits at $at";
        return $run;
    }
    my sub revise ( $run, $slug, $answers, %by ) {
        my $runner = runner_of( client_id => $APP, %by );
        $runner->may_act_on( $run, [ $run->id ] ) or die 'the run is not hers';
        return $runner->revise( $run, $run->next_step($db), $slug, $answers, $NO_PAGE );
    }
    my $signup = waits_at( 'tenant-signup', 'users', 'review' );
    $before = reload($signup)->data;
    $result = revise( $signup, 'profile', { name => 'Pottery' } );
    is_deeply [ $result->kind, $result->stop, $result->step->slug ], [ 'stopped', 'not yet', 'profile' ], 'revise of a closed step';
    is_deeply [ recorded($signup), reload($signup)->data ], [ [], $before ], 'processes and stores nothing';
    is revise( $signup, 'profile', {}, client_id => undef )->kind, 'stayed', 'the browser revises it';

    my $place = waits_at( 'location-management', 'location-details', 'select-contact' );
    $result = revise( $place, 'location-details', { name => '' } );
    is_deeply [ $result->kind, $result->stop ], [ 'refused', undef ], 'an open step is revised, though the run stands at a closed one';
};

subtest 'what the next step refuses is told after the save' => sub {
    last_step_is($PLAIN);
    my %refusal = (
        'with errors'            => { stay => 1, errors => ['The kiln is full'] },
        'with errors of a field' => { errors => [ { field => 'kiln', message => 'The kiln is full' } ] },
        'as a validation'        => { _validation_errors => [ { field => 'kiln', message => 'The kiln is full' } ] },
        'on its own page'        => { stay => 1, template_data => { errors => ['The kiln is full'] } },
    );
    for my $how ( sort keys %refusal ) {
        local $Test::PassedOver::DOES = sub { return { $refusal{$how}->%* } };
        my $run    = with_last('Test::PassedOver');
        my $result = submit( $run, answers() );
        is $result->kind, 'moved', "$how: what came of the answers";
        is_deeply $result->not_passed, { step => 'complete', errors => ['The kiln is full'] }, 'and why the next was not passed';
        is_deeply [ $result->errors ], [], 'which is not said of the answers';
        is $result->step->slug, 'complete', 'the run waits there';
        is reload($run)->data->{created_type_slug}, 'camp-' . $made, 'and the answers are stored';
        is_deeply [ recorded($run)->@[ -2, -1 ] ], [ 'type-details moved', 'complete refused' ], 'it was asked once';
    }

    local $Test::PassedOver::DOES = sub { return { stay => 1 } };
    is submit( with_last('Test::PassedOver'), answers() )->not_passed, undef, 'one that stays and refuses nothing has nothing to tell';

    local $Test::PassedOver::DOES = sub { return { errors => ['The kiln is full'] } };
    my $result = submit( with_last('Test::PassedOver'), answers(), client_id => undef );
    is_deeply [ $result->kind, $result->not_passed ], [ 'moved', undef ], 'the browser is told nothing, as before: it shows the step';
};

subtest 'a next step that dies loses no answer' => sub {
    last_step_is($PLAIN);
    local $Test::PassedOver::DOES = sub { die 'no room for Zoe Typed' };
    my $run = with_last('Test::PassedOver');
    my ( $result, $log, $why ) = logged( sub { submit( $run, answers() ) } );
    is $why, '', 'an app gets an answer';
    is $result->kind, 'moved', 'that says what came of the answers';
    is_deeply $result->not_passed, { step => 'complete', errors => ['The next step could not be carried out now. Your answers were saved.'] }, 'and a fixed sentence';
    is scalar @$log, 1, 'one line in the log';
    like $log->[0], qr/step complete of run @{[ $run->id ]} died.*: an error, whose words are not logged at \S+connector-stops-hold\.t line \d+\z/, 'has the step, the run, and the kind and place of the error';
    unlike $log->[0], qr/Zoe/, 'and not its words, which can hold what somebody typed';
    is reload($run)->data->{created_type_slug}, 'camp-' . $made, 'the answers are stored';
    is_deeply last_of($run), [ complete => 'failed' ], 'and the record says that it failed';

    $Test::PassedOver::DOES = sub { $db->query(q{SELECT 'Zoe Typed'::uuid}) };
    ( undef, $log ) = logged( sub { submit( with_last('Test::PassedOver'), answers() ) } );
    like $log->[0], qr/: an error of the database.*, whose words are not logged/, 'one of the database is named as that';
    unlike $log->[0], qr/Zoe/, 'without its words';

    $Test::PassedOver::DOES = sub { die "the kiln is cold\n" };
    $run = with_last('Test::PassedOver');
    ( $result, $log, $why ) = logged( sub { submit( $run, answers(), client_id => undef ) } );
    is_deeply [ $result, $why ], [ undef, "the kiln is cold\n" ], 'in a browser it dies of the same, as before';
    is reload($run)->data->{created_type_slug}, 'camp-' . $made, 'with the answers stored there too';

    # The step that was answered is another matter: nothing was saved.
    $run = with_last( 'Test::PassedOver', 'type-details' );
    ( $result, $log, $why ) = logged( sub { submit( $run, answers() ) } );
    is $why, "the kiln is cold\n", 'a step that dies of the answers themselves is no answer for an app either';
};

subtest 'nor does a job run it' => sub {
    last_step_is($REFUND);
    my $run = at_details( refund_refused => 'no' );
    submit( $run, answers() );
    runner_of( client_id => $APP )->drive_later($run);
    my ($job) = jobs_of($run);
    is_deeply $job->{args}, [ { tenant => 'registry', run_id => $run->id, client_id => $APP } ], 'the job knows the app';
    my $info = perform( $job->{id} );
    is_deeply $info->{result}, { run_id => $run->id, stopped_at => 'complete', reason => 'needs_person' }, 'nor by the job';
    is $info->{state}, 'finished', 'which is over';
    is_deeply last_of($run), [ 'type-details' => 'moved' ], 'and processed nothing';

    # An open step before it is taken.
    $run  = at_details( refund_refused => 'no', name => 'By a job' );
    $info = perform( enqueue( $run, client_id => $APP ) );
    is_deeply $info->{result}, { run_id => $run->id, stopped_at => 'complete', reason => 'needs_person' }, 'a job of an app that stands before an open step';
    is_deeply last_of($run), [ 'type-details' => 'moved' ], 'takes that one and no more';
    is_deeply [ map { [ $_->job, $_->client_id ] } ( rows_of($run) )[-1] ], [ [ $TASK, $APP ] ], 'and the row names both';

    # What waits for an admin stays in sight.
    $run->update_data( $db, { __driver => { state => 'halted', step => 'complete', error => 'x' } } );
    perform( enqueue( $run, client_id => $APP ) );
    is reload($run)->data->{__driver}{state}, 'halted', 'a halt is not cleared by a job that may do nothing';

    # A change that was refused and paid late.
    my $workflow = workflow_named('entitlement-change');
    for my $ended ( { change_refused => 'no room' }, { change_declined => '' } ) {
        my $change = $workflow->new_run( $db, { started_by => 'staff' } );
        $db->update( 'workflow_runs', { latest_step_id => $workflow->get_step( $db, { slug => 'done' } )->id }, { id => $change->id } );
        $change = reload($change);
        $change->update_data( $db, $ended );
        ok $change->completed($db), 'a run that is over';
        my $before = $change->data;
        is_deeply perform( enqueue( $change, client_id => $APP ) )->{result}, { run_id => $change->id, stopped_at => 'complete-change', reason => 'needs_person' },
            'its late payment is not settled for an app';
        is_deeply [ recorded($change), reload($change)->data ], [ [], $before ], 'and nothing is changed';
        is_deeply perform( enqueue($change) )->{result}, { run_id => $change->id, stopped_at => 'done', reason => 'completed' }, 'for anybody else it is looked at';
    }

    # Arguments that name no app are not taken for nobody's.
    $run = at_details( refund_refused => 'no' );
    for my $bad ( '', undef, 'app', { '!=' => 1 } ) {
        my $id = $minion->enqueue( $TASK => [ { tenant => 'registry', run_id => $run->id, client_id => $bad } ] );
        like perform($id)->{result}, qr/client_id is not a UUID/, 'a client_id that is none fails';
        ok !eval { runner_of( client_id => $bad ); 1 }, 'and makes no runner' if defined $bad;
    }
    is_deeply last_of($run), [ 'list-or-create' => 'moved' ], 'and nothing was processed';
};

subtest 'a browser is not held up by the job of an app' => sub {
    last_step_is($REFUND);
    my $BY_APP = [$APP];
    my sub waiting ($run) { return [ map { $_->{args}[0]{client_id} } jobs_of( $run, 'inactive' ) ] }
    my sub before_closed () {
        my $run = at_details( refund_refused => 'no' );
        submit( $run, answers() );
        return $run;
    }
    for my $now ( 0, 1 ) {
        my $what = $now ? 'with now' : 'without now';
        my $run  = before_closed();
        enqueue( $run, client_id => $APP );
        is_deeply waiting($run), $BY_APP, "$what: the job of an app waits";
        is enqueue( $run, client_id => $APP, now => $now ), ( jobs_of($run) )[0]{id}, 'and is enough for the app';
        my $id = enqueue( $run, now => $now );
        is_deeply waiting($run), [undef], 'then the browser queues the run: one job waits, without an app';
        is $id, ( jobs_of($run) )[0]{id}, 'the one it was given';
        ok !exists $minion->job($id)->args->[0]{client_id}, 'whose arguments are what they were before';
        is_deeply perform($id)->{result}, { run_id => $run->id, stopped_at => 'complete', reason => 'completed' }, 'it goes past the closed step';

        # While the job of the app is at work.
        $run = before_closed();
        my $worker = $minion->worker->register;
        my $busy   = $worker->dequeue( 0, { id => enqueue( $run, client_id => $APP ) } );
        $id = enqueue( $run, now => $now );
        is_deeply [ map { $_->{id} } jobs_of( $run, 'inactive' ) ], [$id], "$what: a job is added while one of an app is at work";
        is_deeply [ map { $_->{id} } jobs_of( $run, 'active' ) ], [ $busy->id ], 'which stays';
        $busy->finish;
        $worker->unregister;
        is perform($id)->{result}{reason}, 'completed', 'and it goes past the closed step';

        # An app that queues at the same moment.
        $run = before_closed();
        my $guard = $minion->guard( 'continue_workflow_run:' . $run->id . ':app', 30 );
        ok enqueue( $run, now => $now ), "$what: an app that is about to queue turns nobody away";
        is enqueue( $run, client_id => $APP ), undef, 'but another of its own';
        undef $guard;
        clear_jobs($run);

        # The other way round.
        $run = before_closed();
        $id  = $minion->enqueue( $TASK => [ { tenant => 'registry', run_id => $run->id } ], { attempts => 10, delay => 600, notes => { $run->id => 1 } } );
        my $was = $minion->job($id)->info;
        is enqueue( $run, client_id => $APP, now => $now ), $id, "$what: an app finds the job of the browser waiting";
        is_deeply waiting($run), [undef], 'and adds none';
        is_deeply [ $minion->job($id)->info->@{qw( delayed retries )} ], [ $was->@{qw( delayed retries )} ], 'and leaves it as it is';
        clear_jobs($run);
    }
};

subtest 'a browser goes on as before' => sub {
    last_step_is($REFUND);
    my $run    = at_details( refund_refused => 'no' );
    my $result = submit( $run, answers(), client_id => undef );
    is_deeply [ $result->kind, $result->stop, $result->not_passed ], [ 'finished', undef, undef ], 'the same run, submitted by the browser, goes on';
    is_deeply [ recorded($run)->@[ -2, -1 ] ], [ 'type-details moved', 'complete moved' ], 'through the closed step';
    is_deeply [ map { $_->client_id } rows_of($run) ], [ undef, undef, undef ], 'and no row names an app';

    $run = at_details( refund_refused => 'no', name => 'In the browser' );
    is_deeply perform( enqueue($run) )->{result}, { run_id => $run->id, stopped_at => 'complete', reason => 'completed' }, 'so does a job without an app';

    # Its last page is shown and not submitted.
    last_step_is($PLAIN);
    $run    = at_details();
    $result = submit( $run, answers(), client_id => undef );
    is_deeply [ $result->kind, $result->step->slug ], [ 'moved', 'complete' ], 'the run rests on its last page';
    ok $run->rests($db), 'as it did';

    # The person goes on with a run of an app that was stopped.
    last_step_is($REFUND);
    $run = at_details();
    is submit( $run, answers() )->kind, 'stopped', 'a run that an app left at a closed step';
    $run->update_data( $db, { refund_refused => 'no' } );
    is submit( $run, {}, client_id => undef )->kind, 'finished', 'is finished in the browser';
};

subtest 'a run closes on its last page' => sub {
    last_step_is($PLAIN);

    # Another run waits for this one.
    my $runner = runner_of( client_id => $APP );
    my $waits  = $runner->create_run( workflow_named('program-setup') );
    my $run    = $runner->create_run( workflow_named('program-type-management'), { continuation_id => $waits->id } );
    $runner->begin( $run, { sent => { action => 'new' }, is_form => 1 } );
    my $result = submit( $run, answers() );
    is_deeply [ $result->kind, $result->step ], [ 'finished', undef ], 'a run of an app is over when only its last page is left';
    ok reload($run)->completed($db), 'and complete';
    is_deeply last_of($run), [ complete => 'moved' ], 'its last page has a row';
    is $result->parent->{run}->id, $waits->id, 'and the run that waited is named';

    # session-setup, from its first answer to its last.
    my $site  = Test::Registry::Fixtures::create_location( $db, { name => 'Camp field', slug => 'camp-field' } );
    my $setup = $runner->create_run( workflow_named('session-setup') );
    $runner->begin( $setup, { sent => {}, is_form => 1 } );
    my %week = ( name => 'Week 1', first_day => '2027-06-07', last_day => '2027-06-11', weekdays => [ 1 .. 5 ],
        start => '09:00', minutes => 420, capacity => 12, waitlist => 'none', teacher_id => $ada->{id} );
    my @answers = (
        { program_mode => 'create', program_name => 'Camp', location_id => $site->id },
        { action       => 'add', %week },
        { action       => 'continue' },
        sub { { offer_name => 'Week', resource_ids => $db->query(q{SELECT id FROM resources WHERE name = 'Week 1'})->array->[0] } },
        { price_cents => 30000, currency => 'USD', units_per_acceptance => 1, per_booking_cap => 1 },
        { sibling     => 'none' },
        { one_time    => 'offered' },
        { instalments => 'declined' },
        { refund      => 'full_until_cutoff', cutoff_hours => 72, approval => 'required' },
        { change      => 'window', window_hours => 48, fee_cents => 0, targets => 'same_program', price_difference => 'charge_and_refund', approval => 'required' },
        { use         => 'optional_attendance' },
        { expiry      => 'end_of_occurrence' },
        { action      => 'publish' },
    );
    for my $given (@answers) {
        $result = submit( $setup, ref $given eq 'CODE' ? $given->() : $given );
        is_deeply [ [ $result->errors ], $result->stop, $result->not_passed ], [ [], undef, undef ], 'the answers to ' . ( split / /, recorded($setup)->[-1] )[0] . ' are taken';
    }
    is $result->kind, 'finished', 'session-setup, published by an app, is finished';
    ok reload($setup)->completed($db), 'and complete';
    is_deeply [ recorded($setup)->@[ -2, -1 ] ], [ 'publish moved', 'complete moved' ], 'by its last page';
    is scalar( grep { $_ eq 'missed-payment-policy moved' } recorded($setup)->@* ), 1, 'and an open step with nothing to ask was passed over';

    # A workflow of one step.
    $run    = $runner->create_run( workflow_named('program-setup') );
    $result = $runner->begin( $run, { sent => {}, is_form => 1 } );
    is scalar( rows_of($run) ), 1, 'the only step of a workflow is processed when the run begins, and not again';

    # A first step after which only the last page is left.
    my $of_two = workflow_named('in-studio-schedule');
    my sub of_two_is ( $slug, $class ) { $db->update( 'workflow_steps', { class => $class }, { workflow_id => $of_two->id, slug => $slug } ); return }
    my sub begun (%more) {
        my $by = runner_of( client_id => $APP, %more );
        $run = $by->create_run($of_two);
        return $by->begin( $run, { sent => { action => 'new' }, is_form => 1 } );
    }
    of_two_is( schedule => 'Registry::DAO::WorkflowSteps::ProgramTypeList' );
    is begun()->kind, 'finished', 'a run that is answered by its start is closed too';
    is_deeply recorded($run), [ 'schedule moved', 'complete moved' ], 'by its last page';
    is begun( client_id => undef )->kind, 'moved', 'but not for the browser';

    # A start passes over nothing, as in the browser, and stops all the same.
    of_two_is( complete => $NOTHING_ASKED );
    is begun()->kind, 'moved', 'a start passes over no step that has nothing to ask';
    of_two_is( complete => $REFUND );
    $result = begun();
    is_deeply [ $result->kind, $result->stop, $result->step->slug ], [ 'stopped', 'people', 'complete' ], 'and says when the next one is closed';

    # A last page that is closed.
    my $refund = workflow_named('entitlement-refund');
    $db->update( 'workflow_steps', { class => $NOTHING_ASKED }, { workflow_id => $refund->id, slug => 'apply' } );
    $run = $refund->new_run( $db, { started_by => 'staff' } );
    $db->update( 'workflow_runs', { latest_step_id => $refund->get_step( $db, { slug => 'await-approval' } )->id }, { id => $run->id } );
    $run    = reload($run);
    $result = submit( $run, {} );
    ok $run->rests($db), 'only the last page is left';
    is_deeply [ $result->kind, $result->stop, $result->step->slug ], [ 'stopped', 'people', 'done' ], 'and it is closed';
    is_deeply recorded($run), ['apply moved'], 'so it is not submitted';
};

done_testing;
