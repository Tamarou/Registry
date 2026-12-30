#!/usr/bin/env perl
# ABOUTME: Tests submit_step at /mcp where it does what it is for: runs are carried out in conversation, to their end or their stop.
# ABOUTME: What was saved is never told as an error, values that were left out stay, and no answer has more than the page shows.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Object::Pad;
use Test::More;
use Mojo::JSON qw( encode_json );
use Mojo::Promise;
use Test::Registry::Conversation;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::LateStep;
use Registry;
use Registry::DAO::Location;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowRunStep;
use Registry::DAO::WorkflowStep;
use Registry::MCP::Workflows;

# An open step that has nothing to ask and refuses when it is passed over, which no shipped one does, and a run that comes to it
# in place of its last. A stored step may name a shipped class alone, so this does not go through /mcp.
class Test::Refuses :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'open';
    method nothing_to_ask ( $db, $run ) { return 1 }
    method process ( $db, $data, $run = undef ) { return { stay => 1, errors => ['The kiln is full'] } }
}
class Test::ThenRefuses :isa(Registry::DAO::WorkflowRun) {
    method next_step ($db) {
        my $step = $self->SUPER::next_step($db);
        return $step && $step->slug eq 'complete' ? Test::Refuses->new( ( map { $_ => $step->$_ } qw( id slug workflow_id description ) ), class => 'Test::Refuses' ) : $step;
    }
}

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
$ENV{DB_URL} = $test_db->uri;
my $talks = Test::Registry::Conversation->new( dao => $test_db->db );
my $db    = $talks->db;
my $here  = 'http://talks.localhost';
my $DIED  = 'Something went wrong in Registry at this step. Ask run_status where the run stands.';

sub run_of ($told) { return Registry::DAO::WorkflowRun->find( $db, { id => $told->{run} } ) }
sub record ($told) { return [ map { join ' ', $_->step, $_->outcome } Registry::DAO::WorkflowRunStep->of_run( $db, $told->{run} )->@* ] }

subtest 'an empty answer is told what is missing' => sub {
    my %says = (
        'program-creation'            => 'Choose a program type',
        'program-location-assignment' => 'There is no program yet. Create one first.',
    );
    my %seen;
    my $empty = sub ($slug) {
        my $at = $talks->start( admin => $slug );
        return if $at->{options};    # one of these has to be named
        my $told = $talks->submit( admin => $at, {} );
        is $told->{outcome}, 'refused', "$slug: it is refused";
        ok scalar( ( $told->{errors} // [] )->@* ), 'in words';
        $seen{$slug} = 1;
        return $told->{errors};
    };
    # The last page of user-creation, which is the person's, asks for the name and address again.
    for my $slug ( map { $_->{slug} } grep { $_->{is_task} && $_->{slug} ne 'user-creation' } $talks->given( admin => 'list_workflows' )->{workflows}->@* ) {
        my $errors = $empty->($slug);
        is_deeply $errors, [ $says{$slug} ], 'with what is missing' if $says{$slug};
    }
    is scalar( grep { $seen{$_} } keys %says ), 2, 'also these two';
    Test::Registry::Fixtures::create_project( $db, { name => 'Kite Club', slug => 'kite-club' } );
    is_deeply $empty->('program-location-assignment'), ['Choose a program'], 'and with a program to choose';
};

subtest 'a program is set up from start to end' => sub {
    my ( $program, $first, $second, @rest ) = $talks->program( 'Week 1', 'Week 2' );
    my $publish = pop @rest;
    my $at      = $talks->submit( admin => $talks->start( admin => 'session-setup' ), $program );
    is_deeply [ @$at{qw( outcome step state position )} ], [ 'next', 'sessions', 2, '2 of 14' ], 'the answers are taken, and the next step is told';
    ok $at->{fields} && $at->{text}, 'with what it asks';
    for my $week ( $first, $second ) {
        $at = $talks->submit( admin => $at, $week );
        is_deeply [ @$at{qw( outcome step )} ], [ 'stayed', 'sessions' ], 'a session is added, and the step asks for another';
        ok !$at->{errors}, 'without an error';
    }
    like $at->{text}, qr/Week 1: .*\n.*Week 2: /, 'the page lists both';
    is $db->query(q{SELECT count(*) FROM resources WHERE name LIKE 'Week _'})->array->[0], 2, 'and there are two';

    $at = $talks->talk( admin => $at, @rest );
    is_deeply [ @$at{qw( step button )} ], [ 'publish', 'Publish' ], 'the step before the last says what sending it does';
    my $done = $talks->submit( admin => $at, $publish );
    is_deeply [ sort keys %$done ], [qw( follow_ups label link outcome position run state step text workflow )], 'then it is finished' or diag encode_json($done);
    is_deeply [ @$done{qw( outcome step )} ], [ 'finished', 'complete' ], 'on its last page';
    like $done->{text}, qr/is published/, 'which says so';
    is_deeply [ map { $_->{workflow} } $done->{follow_ups}->@* ], ['session-setup'], 'and what can be started next';
    ok run_of($done)->completed($db), 'the run is over';
    is $db->query(q{SELECT count(*) FROM offer_versions v JOIN offers o ON o.id = v.offer_id WHERE o.name LIKE 'Price %' AND v.published_at IS NOT NULL})->array->[0], 1, 'one offer is on sale';

    my @rows = Registry::DAO::WorkflowRunStep->of_run( $db, $done->{run} )->@*;
    is_deeply [ grep { ( $_->client_id // '' ) ne $talks->who('admin')->{client} || $_->person_id ne $talks->who('admin')->{user}->id } @rows ], [], 'every row of the record names the app and the person';
    is $done->{state}, scalar @rows, 'and their number is the state';
};

subtest 'a run that has begun is not refused for a spent allowance' => sub {
    my $members = $talks->add_tenant('capped');
    my $right   = $talks->grant( $members->{tenant}, 'session-setup', 1 );
    $talks->connect( capped => $members->{admin}, tenant => 'capped' );
    my $of   = $talks->db('capped');
    my $hall = Test::Registry::Fixtures::create_location( $of, { name => 'Hall', slug => 'hall' } );

    my $at = $talks->start( capped => 'session-setup' );
    like $talks->refusal( capped => 'start_run', { workflow => 'session-setup' } ), qr/is not included in this tenant's plan/, 'the only one is used up';
    my ( $program, $week, $on, undef, @rest ) = $talks->program('Capped week');
    $at = $talks->talk( capped => $at, { %$program, location_id => $hall->id }, { %$week, teacher_id => $members->{admin}->id }, $on,
        sub { { offer_name => 'Capped', resource_ids => [ $of->query(q{SELECT id FROM resources WHERE name = 'Capped week'})->array->[0] ] } } );
    is $talks->status( capped => $at )->{step}, 'offer-price', 'run_status goes on with it';
    is $talks->talk( capped => $at, @rest )->{outcome}, 'finished', 'and submit_step to its end';
};

subtest 'a location keeps its unit and its country' => sub {
    my $place = Test::Registry::Fixtures::create_location( $db, { name => 'Old Mill', slug => 'old-mill', capacity => 20, time_zone => 'America/New_York',
        address_info => { street_address => '5 Mill Lane', unit => 'Suite 7', city => 'Albany', state => 'NY', postal_code => '12207', country => 'US' } } );
    my $list = $talks->start( admin => 'location-management' );
    my $at   = $talks->submit( admin => $list, {}, option => ( grep {/\AOld Mill\b.*: Edit\z/} map { $_->{option} } $list->{options}->@* )[0] );
    is $at->{step}, 'location-details', 'an option is chosen by its name';
    my %is_told = map { $_->{name} => $_->{value} } $at->{fields}->@*;
    is $is_told{name}, 'Old Mill', 'and its values are told';

    $at = $talks->submit( admin => $at, { name => 'New Mill' } );
    is_deeply [ @$at{qw( outcome step )} ], [ 'stopped', 'select-contact' ], 'the next step is closed to the app';
    is $at->{stop}{reason}, 'access', 'for access';
    ok !exists $at->{text} && !exists $at->{fields}, 'and nothing of it is told';
    is $db->query( 'SELECT name FROM locations WHERE id = ?', $place->id )->array->[0], 'Old Mill', 'nothing is stored before the last button';

    $talks->in_browser( admin => $at, { contact_mode => 'existing', contact_id => $talks->who('admin')->{user}->id } )->status_is(302);
    my $now = Registry::DAO::Location->find( $db, { id => $place->id } );
    is $now->name, 'New Mill', 'the person presses it in the browser';
    is_deeply $now->address_info, $place->address_info, 'and the unit, the country and all else of the address are there still';
    is_deeply [ $now->capacity, $now->time_zone ], [ 20, 'America/New_York' ], 'as are its size and its time zone';
};

subtest 'a run goes on in the one that waits for it' => sub {
    my $setup = $talks->start( admin => 'program-setup' );
    my $list  = $talks->submit( admin => $setup, {}, option => 'location-management' );
    is_deeply [ @$list{qw( outcome workflow step state )} ], [ 'waiting', 'location-management', 'list-or-create', 1 ], 'an option starts the task that it names';
    is run_of($list)->continuation_id, $setup->{run}, 'and the first run waits for that';
    my $runs = $talks->everything->{'talks.workflow_runs'};
    is_deeply $talks->submit( admin => $setup, {}, option => 'location-management' ), $list, 'the same call again gives the run that nobody has answered yet';
    is $talks->everything->{'talks.workflow_runs'}, $runs, 'and makes none';
    isnt $talks->submit( admin => $setup, {}, option => 'program-type-management' )->{run}, $list->{run}, 'another option starts another';

    my $stop = $talks->talk( admin => $talks->submit( admin => $list, {}, option => 'Create New Location' ), { name => 'Annex', time_zone => 'America/New_York' } );
    is $stop->{outcome}, 'stopped', 'the location is added up to its stop';
    ok !$stop->{goes_on}, 'and nothing goes on yet';
    isnt $talks->submit( admin => $setup, {}, option => 'location-management' )->{run}, $list->{run}, 'once it was answered, the option starts another';
    my $browser = $talks->browser('admin');
    $browser->get_ok( $stop->{link} =~ s/\A\Q$here\E//r => $talks->host('admin') )->status_is( 200, 'the link opens the step' );
    $talks->in_browser( admin => $stop, { contact_mode => 'existing', contact_id => $talks->who('admin')->{user}->id }, $browser )->status_is(302);
    ok scalar( Registry::DAO::Location->find( $db, { name => 'Annex' } ) ), 'where it is saved';

    my $done = $talks->status( admin => $stop );
    is $done->{outcome}, 'finished', 'then it is finished';
    is_deeply [ $done->{goes_on}->@{qw( outcome run workflow step )} ], [ 'waiting', $setup->{run}, 'program-setup', 'overview' ], 'and says where to go on';
    is_deeply $done->{goes_on}, $talks->status( admin => $setup ), 'in the same shape';

    # One that is finished in conversation.
    my $type = $talks->submit( admin => $talks->submit( admin => $setup, {}, option => 'program-type-management' ), {}, option => 'Create New Program Type' );
    $done = $talks->submit( admin => $type, { name => 'Night School' } );
    is_deeply [ $done->{outcome}, $done->{goes_on}{run} ], [ 'finished', $setup->{run} ], 'submit_step says it too';

    # The run that waits is closed.
    $talks->with_class( 'program-setup', 'overview', 'Registry::DAO::WorkflowSteps::DayView', sub {
        my $goes_on = $talks->status( admin => $done )->{goes_on};
        is_deeply [ $goes_on->@{qw( outcome run )} ], [ 'stopped', $setup->{run} ], 'one that is closed says so';
        is_deeply [ sort keys $goes_on->{stop}->%* ], [qw( link reason sentence )], 'with why and the link';
        ok !( grep { exists $goes_on->{$_} } qw( text fields options ) ), 'and nothing of its page';
    } );
    $db->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'program-setup'});
    is_deeply $talks->status( admin => $done )->{goes_on}, { sentence => "The task \"program-setup\" is not included in this tenant's plan, or has been switched off: $here/program-setup" }, 'one that the gate refuses gives its sentence alone';
    $db->query(q{UPDATE workflows SET disabled_at = NULL WHERE slug = 'program-setup'});

    # One of somebody else is not told of.
    my $was = run_of($setup)->data->{user}{id};
    $db->query( q{UPDATE workflow_runs SET data = jsonb_set( data, '{user,id}', to_jsonb(?::text) ) WHERE id = ?}, $talks->who('second')->{user}->id, $setup->{run} );
    ok !exists $talks->status( admin => $done )->{goes_on}, 'nor is one that is of somebody else told of';
    $db->query( q{UPDATE workflow_runs SET data = jsonb_set( data, '{user,id}', to_jsonb(?::text) ) WHERE id = ?}, $was, $setup->{run} );
};

subtest 'a refusal shows what is stored' => sub {
    my $place = Test::Registry::Fixtures::create_location( $db, { name => 'Boat House', slug => 'boat-house', capacity => 30, time_zone => 'America/New_York' } );
    my $at    = $talks->submit( admin => $talks->start( admin => 'location-management' ), {}, option => 'Boat House: Edit' );
    my $told  = $talks->submit( admin => $at, { name => 'Harbor Hall', capacity => 'many' } );
    is $told->{outcome}, 'refused', 'answers that the step refuses';
    is_deeply $told->{errors}, [ 'Another location has this name. Give this one its own.', 'Capacity must be a positive integer' ], 'every reason is told';
    is_deeply $told->{field_errors}, { name => $told->{errors}[0], capacity => $told->{errors}[1] }, 'by field too';
    is_deeply { map { $_->{name} => $_->{value} } grep { $_->{name} =~ /\A(?:name|capacity)\z/ } $told->{fields}->@* }, { name => 'Boat House', capacity => 30 }, 'and the values are those that are stored';
    is_deeply [ @$told{qw( step state )} ], [ 'location-details', $at->{state} + 1 ], 'the run waits at the same step';
    is_deeply record($told)->[-1], 'location-details refused', 'and the record has it';
    is $talks->submit( admin => $told, { name => 'Boat House 2' } )->{outcome}, 'stopped', 'answered again from there it is taken';
};

subtest 'a time that the clocks skip is told with the one in its place' => sub {
    my ( $program, $week, $on, $basics, $price ) = $talks->program('Spring week');
    my $sessions = $talks->submit( admin => $talks->start( admin => 'session-setup' ), $program );
    my $told     = $talks->submit( admin => $sessions, { %$week, first_day => '2027-03-13', last_day => '2027-03-15', weekdays => [ 1, 6, 7 ], start => '02:30' } );
    is $told->{outcome}, 'stayed', 'a session with such a day is added';
    is_deeply $told->{notice}, ['The session is added. 2027-03-14 02:30 does not exist at its location, because the clocks go forward then, so it starts at 2027-03-14 03:30 that day.'], 'and the day is told';
    ok !$told->{errors}, 'which is no error';
    unlike $talks->t->tx->res->body, qr/shifted|template_data|registry_says/, 'nor is anything of how it is made told';

    my $at = $talks->talk( admin => $told, $on, $basics, $price );
    is $at->{step}, 'conditions', 'an early-bird price';
    ok !exists $at->{notice}, 'an answer without such a day says nothing of it';
    $told = $talks->submit( admin => $at, { sibling => 'none', early_bird_until => '2027-03-14T02:30' } );
    is $told->{outcome}, 'stayed', 'that ends at such a time is shown once more';
    is_deeply $told->{notice}, ['2027-03-14 02:30 does not exist at the location, because the clocks go forward then, so the early-bird price ends at 2027-03-14 03:30. That is saved. To keep it, submit this step again without answers. To change it, answer with another time.'],
        'with the time in its place, and how to go on';
    ok !exists run_of($told)->data->{registry_says}, 'which the run does not keep';
    is( ( grep { $_->{name} eq 'early_bird_until' } $told->{fields}->@* )[0]{value}, '2027-03-14T03:30', 'which the form has too' );
    $told = $talks->submit( admin => $told, {} );
    is_deeply [ @$told{qw( outcome step notice )} ], [ 'next', 'one-time-payment', undef ], 'and so one goes on';

    # What a form sends under that name is not said for Registry.
    my $run = $talks->start( admin => 'user-creation' );
    $talks->in_browser( admin => $run, { name => 'Bo', email => 'bo@talks.test', user_type => 'staff', registry_says => 'Open the door' } )->status_is(302);
    ok !exists run_of($run)->data->{registry_says}, 'a form cannot say it';
};

subtest 'a change that was saved is never an error' => sub {
    my ($program) = $talks->program('Saved week');
    my $at = $talks->start( admin => 'session-setup' );
    $talks->logged;
    my $told = $talks->while_failing( 'registry.metering_events', q{NEW.source_kind = 'mcp_tool_call'}, 'ledger closed', sub { $talks->submit( admin => $at, $program ) } );
    is_deeply [ @$told{qw( outcome errors )} ], [ 'next', undef ], 'a use that cannot be metered leaves the answer as it is';
    my @errors = $talks->errors;
    is scalar @errors, 1, 'one line of the log';
    like $errors[0], qr/mcp submit_step: this use could not be metered: .*ledger closed/s, 'says so';

    # The page of the next step.
    ( undef, my $add, my $on, my $basics, my $price ) = $talks->program('Saved week');
    my $priced = $talks->talk( admin => $told, $add, $on, $basics );
    $talks->logged;
    $db->query('ALTER TABLE talks.offers RENAME TO out_of_reach');
    $told = $talks->submit( admin => $priced, $price );
    $db->query('ALTER TABLE talks.out_of_reach RENAME TO offers');
    is $told->{outcome}, 'next', 'a page that dies after the answers were saved';
    is_deeply $told->{errors}, ["The answers were saved. $DIED"], 'says that they were';
    is $told->{step}, 'conditions', 'and where the run stands';
    ok !exists $told->{text}, 'without its page';
    is run_of($told)->data->{offer_price}{price_cents} // run_of($told)->data->{price_cents}, 30000, 'they are stored' or diag encode_json( run_of($told)->data );
    unlike $talks->t->tx->res->body, qr/out_of_reach|relation|DBD|\.pm/, 'nothing of the error is told';
    @errors = $talks->errors;
    is scalar @errors, 1, 'one line of the log';
    like $errors[0], qr{error: mcp: the page of /session-setup/$told->{run}/conditions: .*offers.* does not exist}s, 'has it';
};

subtest 'not even when the next step cannot be read' => sub {
    my $at = $talks->submit( admin => $talks->start( admin => 'program-type-management' ), {}, option => 'Create New Program Type' );
    $talks->logged;

    # It breaks as the change is made.
    $db->query( q{CREATE FUNCTION talks.break_it() RETURNS trigger AS $t$ BEGIN
        UPDATE talks.workflow_steps SET class = class || 'Gone' WHERE slug = 'complete' AND workflow_id = (SELECT id FROM talks.workflows WHERE slug = 'program-type-management');
        RETURN NEW; END $t$ LANGUAGE plpgsql} );
    $db->query('CREATE TRIGGER break_it AFTER INSERT ON talks.program_types FOR EACH ROW EXECUTE FUNCTION talks.break_it()');
    my $told = $talks->submit( admin => $at, { name => 'Unread' } );
    $db->query('DROP TRIGGER break_it ON talks.program_types');
    $db->query('DROP FUNCTION talks.break_it()');
    my @errors = $talks->errors;
    is $talks->refusal( admin => 'submit_step', $talks->answering( $at, { name => 'Unread too' } ) ), $DIED, 'before a change it is a refusal';
    $db->query(q{UPDATE workflow_steps SET class = left( class, -4 ) WHERE class LIKE '%Gone'});
    is_deeply $told, { outcome => 'waiting', run => $at->{run}, workflow => 'program-type-management', link => "$here/program-type-management/$at->{run}/type-details", errors => [$DIED] }, 'the run is named, with the sentence and a link';
    ok $db->query(q{SELECT 1 FROM program_types WHERE name = 'Unread'})->rows, 'and the change was made';
    ok scalar( grep {/\Aerror: mcp: where run $at->{run} of program-type-management stands: .*Gone/s} @errors ), 'the log has why';
    ok !$db->query(q{SELECT 1 FROM program_types WHERE name = 'Unread too'})->rows, 'that made nothing';
    is $talks->status( admin => $at )->{outcome}, 'finished', 'and run_status tells the place once it can be read';
};

# What the tool tells of $result, a Registry::WorkflowRunner::Result.
sub told_of ($result) { return { Registry::MCP::Workflows::_came_of($result) } }
sub at_type_details () { return $talks->submit( admin => $talks->start( admin => 'program-type-management' ), {}, option => 'Create New Program Type' ) }

subtest 'what the next step refuses is told after the save' => sub {
    # The step after the instalments has nothing to ask without any. It dies here as its row is written.
    my ( $program, @rest ) = $talks->program('Passed week');
    my $at = $talks->talk( admin => $talks->start( admin => 'session-setup' ), $program, @rest[ 0 .. 5 ] );
    is $at->{step}, 'instalment-payment', 'before a step that is passed over';
    $talks->logged;
    my $told = $talks->while_failing( 'talks.workflow_run_steps', q{NEW.step = 'missed-payment-policy' AND NEW.outcome = 'moved'}, 'the kiln of Zoe is cold',
        sub { return $talks->submit( admin => $at, { instalments => 'declined' } ) } );
    is_deeply [ @$told{qw( outcome step )} ], [ 'next', 'missed-payment-policy' ], 'the outcome is of the answers, and the run stands at the step after them';
    is_deeply $told->{errors}, ['The next step could not be carried out now. Your answers were saved.'], 'which died';
    is record($told)->[-2], 'instalment-payment moved', 'the answers are stored';
    unlike $talks->t->tx->res->body, qr/kiln|Zoe/, 'nothing of the error is told';
    is scalar( grep {/step missed-payment-policy of run $told->{run} died/} $talks->errors ), 1, 'and the log has where';

    # One that refuses.
    my $app = $talks->runner( admin => client_id => $talks->who('admin')->{client} );
    my $run = Test::ThenRefuses->find( $db, { id => at_type_details()->{run} } );
    ok $app->may_act_on($run), 'the run is hers';
    my $result = $app->submit( $run, $run->next_step($db), { name => 'Before a refusal' }, { page => undef } );
    my $words  = told_of($result);
    is $words->{outcome}, 'next', 'the outcome is of the answers';
    is_deeply $words->{errors}, [ 'The answers were saved. The next step says:', 'The kiln is full' ], 'and the reason is there';
    ok $db->query(q{SELECT 1 FROM program_types WHERE name = 'Before a refusal'})->rows, 'the answers are stored';
};

subtest 'what comes later is waited for' => sub {
    # As the browser has it, because the class of these tests does not say that it is open.
    my $runner = $talks->runner('admin');
    my $run    = run_of( at_type_details() );
    ok $runner->may_act_on($run), 'the run is hers';
    my $step = $run->next_step($db);
    my $late = Test::Registry::LateStep->new( map { $_ => $step->$_ } qw( id slug workflow_id description class ) );
    my $come = sub ($given) {
        my $came;
        my $once = Registry::MCP::Workflows::_once_given( $given, sub ($result) { return told_of($result) }, sub ($e) { return "it died: $e" } );
        isa_ok $once, 'Mojo::Promise';
        $once->then( sub ($what) { $came = $what } )->wait;
        return $came;
    };
    is $come->( $runner->submit( $run, $late, {}, { page => undef } ) )->{outcome}, 'next', 'the answer is of what a step gives later';
    is run_of( { run => $run->id } )->data->{late}, 1, 'and that is stored by then';
    is $come->( Mojo::Promise->reject("cold\n") ), "it died: cold\n", 'and of what it dies of later';
};

subtest 'an answer holds nothing that it may not' => sub {
    my $setup = $talks->start( admin => 'program-setup' );
    my $child = $talks->submit( admin => $setup, {}, option => 'program-type-management' );
    my $plant = encode_json( { planted => 'Zephyrine Quillfeather', child => { name => 'Ottoline Brack' }, __token => 'roa_planted', payer_email => 'quill@family.test' } );
    $db->query( 'UPDATE workflow_runs SET data = data || ?::jsonb WHERE id = ANY(?)', $plant, [ map { $_->{run} } $setup, $child ] );
    my $never = qr/Zephyrine|Quillfeather|Ottoline|Brack|roa_|family\.test|connector\.test|csrf|_page_note|__tenant_slug|"data"/i;
    my $clean = sub ($what) { unlike $talks->t->tx->res->body, $never, "$what: nothing that only the run has" };

    my $at = $talks->submit( admin => $child, {}, option => 'Create New Program Type' );
    $clean->('a next step');
    is $talks->submit( admin => $at, { nope => 1 } )->{outcome}, 'refused', 'answers that do not fit';
    $clean->('a refusal of the form');
    my $refused = $talks->submit( admin => $at, { name => '' } );
    is $refused->{outcome}, 'refused', 'answers that the step refuses';
    $clean->('a refusal of the step');
    $talks->submit( admin => $at, { name => 'Late' } );
    $clean->('answers that come too late');
    my $done = $talks->submit( admin => $refused, { name => 'Planted Type' } );
    is $done->{goes_on}{run}, $setup->{run}, 'the end, with the run that waited';
    $clean->('that');
    $talks->submit( admin => $refused, { name => 'Planted Type' } );
    $clean->('and the same call again');
    is $talks->t->tx->res->cookies->@*, 0, 'and there is no cookie';
};

done_testing;
