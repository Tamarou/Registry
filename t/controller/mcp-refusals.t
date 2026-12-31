#!/usr/bin/env perl
# ABOUTME: Tests submit_step at /mcp where it must not do it: for whom, at what place, with what answers, and for the second time.
# ABOUTME: Each refusal says where the run stands or why there is none for them, and leaves every table as it was.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::Mojo;
use Test::More;
use Mojo::JSON qw( decode_json encode_json false true );
use POSIX ();
use Time::HiRes qw( sleep );
use Test::Registry::Conversation;
use Test::Registry::DB;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::Mojo;
use Test::Registry::Offers qw( offer_terms );
use Registry;
use Registry::DAO::Offer;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowRunStep;
use Registry::MCP::Stops;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
$ENV{DB_URL} = $test_db->uri;
my $talks = Test::Registry::Conversation->new( dao => $test_db->db );
my $db    = $talks->db;
my $here  = 'http://talks.localhost';

my $NONE     = 'There is no run of yours with this id here. run_status without a run lists those that you can go on with.';
my $DIED     = 'Something went wrong in Registry at this step. Ask run_status where the run stands.';
my $MOVED_ON = 'Nothing was submitted: these answers are for another step or state than the one at which the run stands now. Look at what is told here, and answer that if it is still needed.';
sub passed ($label) {
    return qq{Nothing was submitted: the run has passed the step "$label", and what was answered there cannot be changed from here. An earlier call may have given these answers already. }
        . 'To give others, the task has to be started again and this run left as it is. Check with the person before you go on.';
}
my $USE      = { 'registry.metering_events' => 1 };    # an answer is a use of the tool, and a sentence alone is none
my $NEW_TYPE = 'Create New Program Type';

sub run_of ($told) { return Registry::DAO::WorkflowRun->find( $db, { id => $told->{run} } ) }
sub made ($name) { return $db->query( 'SELECT count(*) FROM resources WHERE name = ?', $name )->array->[0] }

# A run at the sessions of a program, and what adds one.
sub at_sessions ($name) {
    my ( $program, $week ) = $talks->program($name);
    return ( $talks->submit( admin => $talks->start( admin => 'session-setup' ), $program ), $week );
}
sub at_type_details () { return $talks->submit( admin => $talks->start( admin => 'program-type-management' ), {}, option => $NEW_TYPE ) }

# That $told, the answer to what was not submitted, is where run_status says that the run stands, with $errors besides.
sub stands ( $told, $errors, $what ) {
    my $now = $talks->status( admin => $told );
    is_deeply { %$told, errors => undef }, { %$now, errors => undef, outcome => $told->{outcome} }, "$what: where the run stands is told";
    is_deeply $told->{errors}, $errors, 'and why nothing was submitted' if $errors;
}

subtest 'a run that is not yours is not there' => sub {
    my $mine = at_type_details();
    my $elsewhere = $talks->add_tenant('beside');
    $talks->grant( $elsewhere->{tenant}, 'program-type-management' );
    $talks->connect( neighbour => $elsewhere->{admin}, tenant => 'beside' );
    my $theirs = $talks->start( neighbour => 'program-type-management' );
    for my $of ( [ second => $mine, 'another person' ], [ admin => $theirs, 'another tenant' ], [ admin => { %$mine, run => '00000000-0000-4000-8000-000000000000' }, 'none' ],
        map { [ admin => { %$mine, run => $_ }, 'a malformed id' ] } '', 'x', "$mine->{run}\n", "$mine->{run}' OR true --" ) {
        my ( $who, $at, $what ) = @$of;
        is $talks->changes_nothing( $what, sub { $talks->refusal( $who, 'submit_step', $talks->answering( $at, { name => 'Stolen' } ) ) } ), $NONE, 'in the same words';
    }

    # Nor by the gate's words, for a workflow that they may not run either.
    my ($at) = at_sessions('Hidden week');
    $db->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'session-setup'});
    is $talks->changes_nothing( 'one of a workflow that is switched off', sub { $talks->refusal( second => 'submit_step', $talks->answering( $at, {} ) ) } ), $NONE, 'says the same';
    $db->query(q{UPDATE workflows SET disabled_at = NULL WHERE slug = 'session-setup'});
};

subtest 'who may not cannot' => sub {
    my ( $at, $week ) = at_sessions('Barred week');
    my $try = sub ( $what, $says, $who = 'admin', $of = $at ) {
        is $talks->changes_nothing( $what, sub { $talks->refusal( $who, 'submit_step', $talks->answering( $of, $week ) ) } ), $says, 'in a sentence';
    };
    my $plan = q{The task "session-setup" is not included in this tenant's plan, or has been switched off: http://%s.localhost/session-setup};
    $db->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'session-setup'});
    $try->( 'a workflow that is switched off', sprintf $plan, 'talks' );
    $db->query(q{UPDATE workflows SET disabled_at = NULL, roles = '{staff}' WHERE slug = 'session-setup'});
    $try->( 'one that is for others now', qq{There is no task "session-setup" that you can open here. list_workflows has those that there are. What you can open in Registry begins at $here/admin-dashboard} );
    $db->query(q{UPDATE workflows SET roles = '{admin}' WHERE slug = 'session-setup'});

    # A plan that ends between the start and the answer.
    my $members = $talks->add_tenant('lapsing');
    my $right   = $talks->grant( $members->{tenant}, 'session-setup' );
    $talks->connect( lapsing => $members->{admin}, tenant => 'lapsing' );
    my $begun = $talks->start( lapsing => 'session-setup' );
    $right->end( $test_db->db->db, 'expired', 'lapsed' );
    my $rows = sub { return $talks->db('lapsing')->query('SELECT (SELECT count(*) FROM workflow_run_steps), (SELECT data::text FROM workflow_runs)')->array };
    my $was  = $rows->();
    $try->( 'a plan that has lapsed', sprintf( $plan, 'lapsing' ), lapsing => $begun );
    is_deeply $rows->(), $was, 'nor there';

    for my $who (qw( reader staff )) {
        my $r = $talks->changes_nothing( $who, sub { $talks->call( $who, 'submit_step', $talks->answering( $at, $week ) ) } );
        is $talks->t->tx->res->code, 403, "$who: for the scope";
        my ($scope) = $talks->t->tx->res->headers->www_authenticate =~ /scope="([^"]*)"/;
        is_deeply [ sort split / /, $scope // '' ], [qw( registry:pages registry:read registry:write )], 'and all three are named';
    }

    for my $bad ( { run => 1 }, { state => 'x' }, { state => -1 }, { answers => [] }, { answers => 'x' }, { step => undef }, { tenant => 'registry' }, { option => 1 } ) {
        my $args = { $talks->answering( $at, {} )->%*, %$bad };
        delete $args->{step} if exists $args->{step} && !defined $args->{step};
        is $talks->changes_nothing( encode_json($bad), sub { $talks->call( admin => 'submit_step', $args ) } )->{error}{code}, -32602, 'is refused by the schema';
    }
    is $talks->submit( admin => $at, $week )->{outcome}, 'stayed', 'and the answers are still good for whoever may';
};

subtest 'an answer that does not fit changes nothing' => sub {
    my ( $at, $week ) = at_sessions('Unfit week');
    my $try = sub ( $what, $at, $answers, $outcome, $errors, %more ) {
        my $told = $talks->changes_nothing( $what, sub { $talks->submit( admin => $at, $answers, %more ) }, $USE );
        is $told->{outcome}, $outcome, "it is $outcome";
        stands( $told, $errors, $what );
        return $told;
    };
    my $told = $try->( 'an unknown field', $at, { %$week, colour => 'red' }, 'refused', undef );
    like $told->{errors}[0], qr/\AThe form has no field "colour"\.\z/, 'which is named';
    $told = $try->( 'a value that is no choice', $at, { %$week, waitlist => 'long' }, 'refused', undef );
    like $told->{errors}[0], qr/\A"long" is not a choice of "waitlist"\. Its choices are: "none" \(No waitlist\)/, 'with those that there are';
    $try->( 'no button', $at, { map { $_ => $week->{$_} } grep { $_ ne 'action' } keys %$week }, 'refused', ['Say which: Add this session, or Continue. That is "action" with "add", or "action" with "continue".'] );
    $try->( 'an option where there is none', $at, $week, 'refused', ['This step has no options: leave option out.'], option => 'Add' );

    my $list = $talks->start( admin => 'program-type-management' );
    my $has  = 'The options are: ' . join( ', ', map {"\"$_->{option}\""} $list->{options}->@* ) . '.';
    $try->( 'no option', $list, {}, 'refused', ["Say which option. $has"] );
    $try->( 'one that there is not', $list, {}, 'refused', [ 'There is no option "Remove". ' . $has ], option => 'Remove' );
    my $setup = $talks->start( admin => 'program-setup' );
    $try->( 'answers to an option that starts a task', $setup, { name => 'x' }, 'refused', ['This option starts the task "location-management", and takes no answers.'], option => 'location-management' );

    # A task that may not be started from there.
    $db->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'location-management'});
    $told = $talks->changes_nothing( 'a task that is switched off meanwhile', sub { $talks->submit( admin => $setup, {}, option => 'location-management' ) }, $USE );
    like $told->{errors}[0], qr/\AThere is no option "location-management"\./, 'is no option any more';
    $db->query(q{UPDATE workflows SET disabled_at = NULL WHERE slug = 'location-management'});
    $talks->with_class( 'location-management', 'list-or-create', 'Registry::DAO::WorkflowSteps::DayView', sub {
        $try->( 'a task that is closed at its first step', $setup, {}, 'refused',
            ["The task \"location-management\" cannot be started here, because it shows details of children, families or customers. It can be opened in Registry: $here/location-management"], option => 'location-management' );
    } );

    $try->( 'a step that is not the one', { %$at, step => 'offer-price' }, { price_cents => 5 }, 'waiting', [$MOVED_ON] );
    $try->( 'an earlier step, with the state of this one', { %$at, step => 'program' }, { program_mode => 'create' }, 'waiting', [ passed('Program') ] );
    $try->( 'no step at all', { %$at, step => 'nowhere' }, {}, 'waiting', [$MOVED_ON] );
    $try->( 'a state that is over', { %$at, state => $at->{state} - 1 }, $week, 'waiting', [$MOVED_ON] );
    $try->( 'with answers that do not fit either', { %$at, state => $at->{state} - 1 }, { nope => 1 }, 'waiting', [$MOVED_ON] );
    $try->( 'one that is yet to come', { %$at, state => $at->{state} + 1 }, $week, 'waiting', [$MOVED_ON] );

    # The browser went on.
    $talks->in_browser( admin => $at, $week )->status_is(200);
    $try->( 'a run that the browser added something to', $at, $week, 'waiting', [$MOVED_ON] );
    $talks->in_browser( admin => $at, { action => 'continue' } )->status_is(302);
    is $try->( 'one that it moved on', $at, $week, 'waiting', [ passed('Sessions') ] )->{step}, 'offer-basics', 'it waits further on';

    my $type = at_type_details();
    $try->( 'another choice from the list that a run began with', $list = { %$type, step => 'list-or-create', state => 1 }, {}, 'waiting', [ passed('Program type') ], option => $NEW_TYPE );
    $talks->in_browser( admin => $type, { name => 'Unfit Type' } )->status_is(302);
    my $over = ['Nothing was submitted: this is finished.'];
    $try->( 'one that rests on its last page', $type, { name => 'Unfit Type' }, 'finished', $over );
    my $done = $talks->submit( admin => at_type_details(), { name => 'Fit Type' } );
    $try->( 'one that is over', $done, {}, 'finished', $over );

    # The browser is faster while the page is written, which is after the state was looked at. For each reason that the runner has.
    my $faster = sub ( $what, $at, $answers, $moves, $outcome, %more ) {
        my $hook = $talks->app->hook( before_render => sub ( $c, $args ) {
            my $code = $moves // return;
            undef $moves;
            $code->();
        } );
        my $told = $talks->submit( admin => $at, $answers, %more );
        $talks->app->plugins->unsubscribe( before_render => $hook );
        is $told->{outcome}, $outcome, "$what: the outcome is $outcome";
        stands( $told, [$MOVED_ON], $what );
        return $told;
    };
    my $to = sub ( $at, $slug ) { return sub { $db->query( q{UPDATE workflow_runs r SET latest_step_id = (SELECT id FROM workflow_steps s WHERE s.workflow_id = r.workflow_id AND s.slug = ?) WHERE id = ?}, $slug, $at->{run} ) } };
    ( $at, $week ) = at_sessions('Added week');
    $faster->( 'the same answers', $at, $week, sub {
        my $runner = $talks->runner('admin');
        my $run = run_of($at);
        ok $runner->may_act_on($run), 'the browser sends them';
        is $runner->submit( $run, $run->next_step($db), $week, { page => undef } )->kind, 'stayed', 'and they are taken';
    }, 'waiting' );
    is made('Added week'), 1, 'only the browser made a session';
    ( $at, $week ) = at_sessions('Faster week');
    is $faster->( 'elsewhere', $at, $week, $to->( $at, 'sessions' ), 'waiting' )->{step}, 'offer-basics', 'the run went to another step';
    is made('Faster week'), 0, 'and no session is made';
    $type = at_type_details();
    $faster->( 'over', $type, { name => 'Faster Type' }, $to->( $type, 'complete' ), 'finished' );
    $type = at_type_details();
    $faster->( 'saved_before', $type, { name => 'Faster Type' }, $to->( $type, 'type-details' ), 'finished' );
    $type = $talks->start( admin => 'program-type-management' );
    $faster->( 'another_choice', $type, {}, $to->( $type, 'list-or-create' ), 'waiting', option => $NEW_TYPE );
    is $db->query(q{SELECT count(*) FROM program_types WHERE name = 'Faster Type'})->array->[0], 0, 'and no type is made';
};

# A page is written anew for each answer, so what a button does must be in the answer and not on the page alone.
subtest 'an answer that was agreed for one thing does no other' => sub {
    my $offer = Registry::DAO::Offer->create( $db, { name => 'Agreed offer' } );
    $offer->draft( $db, offer_terms( Test::Registry::Fixtures::create_resource( $db, { name => 'Agreed room', kind => 'finite', capacity => 5 } )->id ) )->publish($db);
    my $at = $talks->submit( admin => $talks->start( admin => 'offer-withdrawal' ), { offer => $offer->id } );
    is_deeply [ map { $_->{value} } $at->{fields}[0]{choices}->@* ], ['off_sale'], 'the offer can be taken off sale';
    $offer->take_off_sale($db);    # somebody else does, while the person says yes
    for my $agreed ( {}, { action => 'off_sale' } ) {
        my $told = $talks->submit( admin => $at, $agreed );
        is $told->{outcome}, 'refused', 'what was agreed is not to be done any more';
        like $told->{errors}[0], qr/Remove this offer/, '... and it says what the button does now';
        ok !defined Registry::DAO::Offer->find( $db, { id => $offer->id } )->removed_at, '... which is not done';
    }
    is $talks->submit( admin => $at, { action => 'remove' } )->{outcome}, 'finished', 'who says so removes it';
    ok defined Registry::DAO::Offer->find( $db, { id => $offer->id } )->removed_at, '... for good';
};

subtest 'the same call twice is done once' => sub {
    my ( $at, $week ) = at_sessions('Twice week');
    is $talks->submit( admin => $at, $week )->{outcome}, 'stayed', '"Add this session"';
    my $told = $talks->changes_nothing( 'the same again', sub { $talks->submit( admin => $at, $week ) }, $USE );
    stands( $told, [$MOVED_ON], 'the second' );
    like $told->{text}, qr/Twice week/, 'and shows that the first was done';
    is made('Twice week'), 1, 'one session';
    is scalar( grep { $_->step eq 'sessions' } Registry::DAO::WorkflowRunStep->of_run( $db, $at->{run} )->@* ), 1, 'and one row';

    my $type = at_type_details();
    $talks->submit( admin => $type, { name => 'Twice Type' } );
    $told = $talks->changes_nothing( 'the last answer again', sub { $talks->submit( admin => $type, { name => 'Twice Type' } ) }, $USE );
    is $told->{outcome}, 'finished', 'says that the run is finished';
};

subtest 'two calls at once are done once' => sub {
    my ( $at, $week ) = at_sessions('Both week');
    my $args = $talks->answering( $at, $week );

    # A call that got past the first would wait for this test, which waits for it: it gives up instead.
    $test_db->db->db->query( sprintf q{ALTER DATABASE %s SET lock_timeout = '20s'}, $test_db->db->db->dbh->quote_identifier( $test_db->db->db->dbh->{pg_db} ) );

    # The first is held up inside its step, by a lock on what it writes.
    my $watch = $test_db->db->connect_schema('talks');
    my $tx    = $db->begin;
    $db->query('LOCK TABLE talks.resources IN SHARE MODE');
    pipe my $read, my $write or die $!;
    my $pid = fork // die $!;
    if ( !$pid ) {
        forget_inherited_handles();
        Test::More->builder->$_( \my $unheard ) for qw( output failure_output );
        print {$write} encode_json( $talks->call( admin => 'submit_step', $args ) );
        close $write;
        POSIX::_exit(0);
    }
    close $write;
    my $waits;
    my $end = time + 30;
    until ( $waits = $watch->db->query(q{SELECT count(*) FROM pg_locks WHERE relation = 'talks.resources'::regclass AND NOT granted})->array->[0] or time > $end ) { sleep 0.05 }
    ok $waits, 'the first call is at work';
    is $talks->refusal( admin => 'submit_step', $args ), 'This run is being worked on. Ask run_status, then go on.', 'the second is told so';
    is $talks->status( admin => $at )->{state}, $at->{state}, 'run_status answers meanwhile';
    $tx->commit;
    my $first = decode_json( do { local $/; <$read> } );
    reap($pid);
    is $first->{result}{structuredContent}{outcome}, 'stayed', 'the first is done' or diag encode_json($first);
    is made('Both week'), 1, 'one session';
    is scalar( grep { $_->step eq 'sessions' } Registry::DAO::WorkflowRunStep->of_run( $db, $at->{run} )->@* ), 1, 'and one row';
    is $talks->submit( admin => $at, $week )->{errors}[0], $MOVED_ON, 'and a third call finds it done';
};

subtest 'each reason to stop' => sub {
    my %why = ( money => 'it charges money or pays it back', access => 'it gives somebody access', agreement => 'somebody agrees to terms there',
        people => 'it shows details of children, families or customers', 'not yet' => 'Registry has not opened it to connected apps' );
    my $is_stop = sub ( $told, $reason, $step ) {
        is_deeply [ @$told{qw( outcome step )} ], [ 'stopped', $step ], "$reason: it is stopped";
        is $told->{stop}{reason}, $reason, 'for that';
        like $told->{stop}{sentence}, qr/ is closed to connected apps, because \Q$why{$reason}\E\. .*open the link/, 'in a sentence';
        is $told->{stop}{link}, "$here/$told->{workflow}/$told->{run}/$step", 'with a link';
        ok !( grep { exists $told->{$_} } qw( text fields options button ) ), 'and nothing of the page';
    };
    my $answers = { name => 'Stopped', email => 'stopped@talks.test', user_type => 'staff' };
    my $at      = $talks->start( admin => 'user-creation' );
    for my $reason ( sort keys %why ) {
        local $Registry::MCP::Stops::BASE_STEP{'user-creation/info'} = $reason;
        $is_stop->( $talks->changes_nothing( "a step that is closed for $reason", sub { $talks->submit( admin => $at, $answers ) }, $USE ), $reason, 'info' );
    }
    my $stop = $talks->submit( admin => $at, $answers );
    $is_stop->( $stop, 'access', 'complete' );
    is run_of($stop)->data->{email}, 'stopped@talks.test', 'the answers to the step before it are saved';
    $is_stop->( $talks->changes_nothing( 'the step that makes the account', sub { $talks->submit( admin => $stop, { send_invitation => true } ) }, $USE ), 'access', 'complete' );
    is $test_db->db->db->query(q{SELECT count(*) FROM registry.user_profiles WHERE email = 'stopped@talks.test'})->array->[0], 0, 'and nobody has an account';
};

subtest 'a step that dies is told in a fixed sentence' => sub {
    my $at = at_type_details();
    $talks->logged;
    my $told = $talks->while_failing( 'talks.workflow_run_steps', q{NEW.outcome = 'moved'}, 'the kiln of Zoe is cold', sub { $talks->submit( admin => $at, { name => 'Cold Type' } ) } );
    is_deeply $told->{errors}, [$DIED], 'the sentence';
    is_deeply [ @$told{qw( outcome step )} ], [ 'waiting', 'type-details' ], 'and where the run stands';
    unlike $talks->t->tx->res->body, qr/kiln|Zoe|DBD|ERROR|\.pm|line \d/, 'nothing of the error is told';
    my @errors = $talks->errors;
    is scalar @errors, 1, 'one line of the log';
    like $errors[0], qr/\Aerror: mcp submit_step: the step type-details of run $at->{run} of program-type-management: .*the kiln of Zoe is cold/s, 'has it';

    # A page that dies before anything is sent.
    ( $at, my $week ) = at_sessions('Pageless week');
    $db->query('ALTER TABLE talks.projects RENAME TO out_of_reach');
    $told = $talks->changes_nothing( 'a form that cannot be written', sub { $talks->submit( admin => $at, $week ) }, $USE );
    $db->query('ALTER TABLE talks.out_of_reach RENAME TO projects');
    is_deeply $told->{errors}, [ 'Nothing was submitted.', $DIED ], 'nothing is submitted without it';

    $talks->submit( admin => at_type_details(), { name => 'Same Name' } );
    $at   = at_type_details();
    $told = $talks->submit( admin => $at, { name => 'Same Name' } );
    is $told->{outcome}, 'refused', 'a program type whose name is taken is refused';
    is_deeply $told->{errors}, ['Another program type has this name. Give this one its own.'], 'in words';
};

subtest 'answers count in the thirty a minute' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $t = Test::Mojo->new( Test::Registry::Mojo->new('Registry')->app );    # its own counters
    my ( $program, $week ) = $talks->program('Counted week');
    my $first = $talks->start( admin => 'session-setup', $t );
    my $at    = $talks->given( admin => 'submit_step', $talks->answering( $first, $program ), $t );
    $talks->given( admin => 'submit_step', $talks->answering( $first, $program ), $t ) for 1 .. 9;    # one that comes too late counts too
    $talks->given( admin => 'run_status', { run => $at->{run} }, $t ) for 1 .. 10;
    $talks->given( admin => 'read_page', { page => 'program-setup' }, $t ) for 1 .. 9;
    like $talks->changes_nothing( 'one more', sub { $talks->refusal( admin => 'submit_step', $talks->answering( $at, $week ), $t ) } ),
        qr/\AThat is more than 30 calls a minute for pages and tasks\. Please try again in [1-9]\d* seconds\.\z/, 'is refused in a sentence that says when';
    is made('Counted week'), 0, 'and submits nothing';
};

done_testing;
