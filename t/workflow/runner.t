#!/usr/bin/env perl
# ABOUTME: Registry::WorkflowRunner without a browser: whose run it finds, what only the server sets, and which answers it keeps.
# ABOUTME: One subtest builds it from a request, as every controller does.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use Mojo::IOLoop;
use Mojo::Promise;
use Mojo::Transaction::HTTP;
use Object::Pad;
use Test::More;
use Test::Registry::Async qw(settle);
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now import_all_workflows join_tenant own_run_right );
use Test::Registry::LateStep;
use Test::Registry::Mojo;
use Test::Registry::Sessions qw(make_session);
use Registry::Controller::Workflows;
use Registry::DAO;
use Registry::DAO::ApiKey;
use Registry::DAO::Location;
use Registry::DAO::OAuthToken;
use Registry::DAO::OutcomeDefinition;
use Registry::DAO::Payment;
use Registry::DAO::Resource;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowRunStep;
use Registry::DAO::WorkflowSteps::AccountCheck;
use Registry::FormNote;
use Registry::Middleware::RateLimit;
use Registry::PriceOps::Hold;
use Registry::WorkflowRunner;

# A step that gives what $data->{with} holds, or rejects its promise with that.
class Gives :isa(Registry::DAO::WorkflowStep) {
    method process ( $db, $data, $run = undef ) {
        return $data->{rejects} ? Mojo::Promise->reject( $data->{with} ) : $data->{with};
    }
}

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
my $app = Test::Registry::Mojo->new('Registry')->app;

# Who asks, as the stash of a request names them.
my sub person ($name) {
    my $user = Test::Registry::Fixtures::create_user( $dao, { username => "run_$name", name => "Run \u$name", email => "$name\@runner.test", user_type => 'admin' } );
    join_tenant( $dao, $user, 'admin' );
    return { ( map { $_ => $user->$_ } qw( id username name email user_type ) ), role => 'admin' };
}
my $ada = person('ada');
my $ben = person('ben');

my sub runner_of ( $user = undef, %more ) {
    return Registry::WorkflowRunner->new( app => $app, dao => $dao, tenant => 'registry', user => $user, %more );
}
my sub workflow_named ($slug) { return Registry::DAO::Workflow->find( $db, { slug => $slug } ) }
my $LOCATIONS = workflow_named('location-management');

# A run of $workflow with this data, and what is stored of a run.
my sub run_with ( $data = {}, $workflow = $LOCATIONS ) {
    my $run = $workflow->new_run( $db, { started_by => 'staff' } );
    $run->update_data( $db, $data ) if %$data;
    return $run;
}

# How each step of a run ended, "step outcome", as the record has it.
my sub recorded ($run) { return [ map { join ' ', $_->step, $_->outcome } Registry::DAO::WorkflowRunStep->of_run( $db, $run->id )->@* ] }
my sub stored ($run) { return Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data // {} }

subtest 'a run is found only for who may act on it' => sub {
    my sub found ( $runner, $run, $listed = [], $workflow = $LOCATIONS ) {
        my $found = $runner->find_run( $workflow, $run->id, $listed );
        is $found->id, $run->id, 'the run that was asked for' if $found;
        return $found ? 1 : 0;
    }
    my $signup = workflow_named('tenant-signup');

    for my $data ( { user_id => $ada->{id} }, { user => { id => $ada->{id} } }, { user_id => $ada->{id}, user => { id => $ada->{id} } } ) {
        my $run  = run_with($data);
        my $what = 'named by ' . join ' and ', sort keys %$data;
        is found( runner_of($ada), $run ), 1, "$what: found for its person";
        is found( runner_of($ada), $run, [], $signup ), 0, "$what: not as a run of another workflow";
        is found( runner_of($ben), $run, [ $run->id ] ), 0, "$what: not for another person, also when it is in their list";
        is found( runner_of(), $run, [ $run->id ] ), 0, "$what: nor for a visitor";
    }
    my $of_two = run_with( { user_id => $ada->{id}, user => { id => $ben->{id} } } );
    is found( runner_of($_), $of_two, [ $of_two->id ] ), 0, "a run that names two people is found for neither ($_->{username})" for $ada, $ben;

    my ( $unowned, $other ) = ( run_with(), run_with() );
    for my $who ( undef, $ada ) {
        my $name = $who ? 'a person' : 'a visitor';
        is found( runner_of($who), $unowned ), 0, "$name: an unowned run is not found without a list";
        is found( runner_of($who), $unowned, [ $other->id ] ), 0, "$name: nor when it is not in the list";
        is found( runner_of($who), $unowned, [ $other->id, $unowned->id ] ), 1, "$name: it is when it is in the list";
        is found( runner_of($who), $unowned, [ $unowned->id ], $signup ), 0, "$name: but not as a run of another workflow";
    }

    my $none = '00000000-0000-4000-8000-000000000000';
    is runner_of($ada)->find_run( $LOCATIONS, $none, [$none] ), undef, 'an id that no run has finds none';
    for my $bad ( undef, '', 'session', $unowned->id . "\n", { '!=' => $none }, [ $unowned->id ] ) {
        is runner_of($ada)->find_run( $LOCATIONS, $bad, [ $unowned->id ] ), undef, 'nor does what is no id at all';
    }
};

subtest 'names that only the server sets are dropped' => sub {
    my @names = qw(
        user user_id payment_user_id __tenant_slug selected_offer_version __remote_address stripe_account_id tenant
        change_hold change_outcome change_refund change_entitlement_id change_destination_id change_targets change_needs_admin
        owed_payment owed_payment_id __driver retry stripe_event_id
        refund_entitlement_id refund_outcome refund_approved refund_declined refund_refused
        change_approved change_declined change_refused decision_state decision_run_id
        booking_hold agreed_terms_version booking_refund cart_lines cart_holds checkout_outcome waitlist_entry_id offered_line checkout_requeued
        subscription setup_intent_id payment_method_id payment_attempts
        redirect stay next_step errors field_errors _validation_errors template_data step_outcome _page_note _must_wait
    );
    my %kept = ( name => 'Boat House', user_name => 'Ada', 'contact[user]' => 'x', tenants => 2, next_steps => 'later' );
    my $sent = sub { return { %kept, map { ( $_ => 'SENT', "$_\[!=]" => 'SENT', "$_\[a][b]" => 'SENT' ) } @names } };

    is_deeply runner_of( undef, tenant => undef )->server_owned( $sent->() ), \%kept, 'all go where the server has nothing to set, and nothing else does';

    my $set = runner_of( $ada, tenant => 'clayhouse', remote_address => '192.0.2.7' )->server_owned( $sent->() );
    is_deeply $set, { %kept, user_id => $ada->{id}, user => $ada, __tenant_slug => 'clayhouse', __remote_address => '192.0.2.7' },
        'the server sets the person, the tenant and the address';

    is_deeply runner_of()->server_owned( $sent->() ), { %kept, __tenant_slug => 'registry' }, 'a visitor is nobody';

    my $run = run_with( { cart_lines => ['its own'] } );
    runner_of($ada)->server_owned( $sent->(), $run );
    is_deeply stored($run), { cart_lines => ['its own'], user => $ada, __tenant_slug => 'registry' }, 'a run gets the person and the tenant at once, and no more';
    runner_of()->server_owned( $sent->(), $run );
    is_deeply stored($run)->{user}, $ada, 'a visitor does not take the person out of it';
};

# A place whose unit and country the shipped page does not show, a run that edits it, and that page.
my $PAGE    = $app->build_controller->page_for('location-management/location-details');
my $DETAILS = $LOCATIONS->get_step( $db, { slug => 'location-details' } );
my %ADDRESS = ( street_address => '1 Quay', unit => '4B', city => 'Tampa', state => 'FL', postal_code => '33601', country => 'US' );
my @SHOWN   = qw( name time_zone street_address city state postal_code capacity );
my $places  = 0;
my sub editing_run () {
    my $place = Registry::DAO::Location->create( $db, { name => 'Pier ' . ++$places, capacity => 12, time_zone => 'America/Chicago', address_info => {%ADDRESS} } );
    return run_with( { editing_location_id => $place->id } );
}

# The note of a form of that page in $run, and the answers sent with it.
my sub note_of ( $run, %other ) {
    return Registry::FormNote->seal( $app->secrets->[0], { run => $run->id, page => $PAGE->{name}, form => 'location', fields => \@SHOWN, version => 1, %other } );
}
my sub answers_with ( $note, %answer ) {
    return { name => 'Pier', time_zone => 'America/Chicago', city => 'Orlando', ( defined $note ? ( _page_note => $note ) : () ), %answer };
}

# What add_unshown adds to these answers.
my sub added ( $run, $sent, $page = $PAGE ) {
    my $data = {%$sent};
    runner_of($ada)->add_unshown( $run, $DETAILS, $page, $data );
    is_deeply { %$data{ keys %$sent } }, $sent, 'what was sent stays as it was';
    return { map { $_ => $data->{$_} } grep { !exists $sent->{$_} } keys %$data };
}

subtest 'what the page did not show is kept' => sub {
    my $run  = editing_run();
    my $sent = answers_with( note_of($run) );
    is_deeply added( $run, $sent ), { unit => '4B', country => 'US' }, 'what is stored is added, and a field that was shown and not sent stays blank';
    is_deeply added( $run, { %$sent, unit => '' } ), { country => 'US' }, 'an answer that was sent counts, also a blank one';
    is_deeply added( $run, answers_with( note_of( $run, fields => [ @SHOWN, 'unit' ] ) ) ), { country => 'US' }, 'a field that the note says was shown is left blank';

    my $of_few = { _page_note => note_of( $run, fields => ['city'] ) };
    is_deeply added( $run, $of_few ), { %ADDRESS{qw( street_address unit state postal_code country )}, capacity => 12 }, 'one that is required is not filled in: the step asks for it';

    my $runner = runner_of($ada);
    $runner->add_unshown( $run, $DETAILS, $PAGE, $sent );
    $run->process( $db, $DETAILS, $runner->server_owned( $sent, $run ) );
    is_deeply stored($run)->{location_pending}{address_info}, { city => 'Orlando', unit => '4B', country => 'US' }, 'the step keeps both';
    ok !exists stored($run)->{_page_note}, 'and the note is not stored';
};

subtest 'a note of another run counts for nothing' => sub {
    my ( $run, $other ) = ( editing_run(), editing_run() );
    my $note = note_of($run);
    my %page = ( %$PAGE, name => 'location-management/select-contact' );
    my %bad  = (
        'no note'                  => undef,
        'the note of another run'  => note_of($other),
        'the note of another page' => note_of( $run, page => $page{name} ),
        'one of a form it has not' => note_of( $run, form => 'contact' ),
        'one signed by another'    => Registry::FormNote->seal( 'not the secret', { run => $run->id, page => $PAGE->{name}, form => 'location', fields => [], version => 1 } ),
        'a changed one'            => $note =~ s/\A(.)/$1 eq 'e' ? 'f' : 'e'/er,
        'two at once'              => [ $note, $note ],
    );
    for my $what ( sort keys %bad ) {
        my $sent = answers_with( $bad{$what} );
        is_deeply added( $run, $sent ), {}, "$what: nothing is added";
        is runner_of($ada)->note_sent( $run, $PAGE, $sent ), undef, "$what: and it is no note";
    }
    is_deeply added( $run, answers_with($note), \%page ), {}, 'nor when another page is asked about';
    is_deeply runner_of($ada)->note_sent( $run, $PAGE, answers_with($note) )->{fields}, \@SHOWN, 'its own is one';
};

subtest 'no token gets into a run' => sub {
    my ($api_key) = Registry::DAO::ApiKey->generate( $db, { user_id => $ada->{id}, name => 'runner' } );
    my $token = Registry::DAO::OAuthToken->new( ( map { $_ => "THE $_" } qw( id token_hash kind grant_id client_id tenant_id resource expires_at created_at ) ),
        user_id => $ada->{id}, scopes => ['registry:read'] );

    # A run as a controller starts it and goes on with it.
    my $tx         = Mojo::Transaction::HTTP->new;
    my $controller = Registry::Controller::Workflows->new( app => $app, tx => $tx );
    $controller->stash( current_user => { %$ada, oauth_token => $token, api_key => $api_key } );
    $controller->req->method('POST');
    my $run    = $controller->new_run( workflow_named('user-creation') );
    my $runner = $controller->runner;
    $run->process( $db, 'landing', $runner->server_owned( { sent => 'x' }, $run ) );

    my $at_account = run_with();
    $runner->record_signed_in_user( $at_account, Registry::DAO::WorkflowSteps::AccountCheck->new( id => $run->id, slug => 'account', workflow_id => $run->workflow_id, description => 'Account', class => 'Registry::DAO::WorkflowSteps::AccountCheck' ) );

    is_deeply stored($run)->{user}, $ada, 'the run has the person';
    is_deeply stored($at_account), { user_id => $ada->{id}, user_name => $ada->{name}, user_email => $ada->{email} }, 'the account step of another has who they are';
    unlike $db->query( 'SELECT data::text FROM workflow_runs WHERE id = ?', $_->id )->array->[0], qr/oauth|api_?key|token|THE /i, 'and it holds neither a token nor the name of its class'
        for $run, $at_account;
    is ref $controller->stash('current_user')->{oauth_token}, 'Registry::DAO::OAuthToken', 'the request still has it';

    is $controller->runner, $runner, 'a request has one runner';
    my $other = $controller->runner( user => undef );
    isnt $other, $runner, 'one that is asked for with more is its own';
    is_deeply $other->server_owned( {} ), { __tenant_slug => 'registry' }, 'and takes what it is given';
    is $controller->runner, $runner, 'and is not kept';
    ok !eval { $controller->runner( usr => undef ); 1 }, 'a name that it does not know is refused';
};

subtest 'a run is made for who asks' => sub {
    my $labels = sub ($run) { $db->query( q{SELECT labels->>'started_by' FROM registry.metering_events WHERE source_id = ?}, $run->id )->array->[0] };
    my $run    = runner_of( $ada, started_by => 'staff' )->create_run($LOCATIONS);
    is $labels->($run), 'staff', 'it is metered as started by who the caller says';
    is $run->continuation_id, undef, 'it comes from no other run';
    is_deeply recorded($run), [], 'and none of its steps has run';
    is $labels->( runner_of()->create_run( workflow_named('tenant-signup') ) ), 'anonymous', 'a visitor is anonymous';
    is runner_of($ada)->create_run( $LOCATIONS, { continuation_id => $run->id } )->continuation_id, $run->id, 'one that another run waits for names it';

    my $headless = Registry::DAO::Workflow->create( $db, { name => 'Headless', slug => 'headless', first_step => 'missing' } );
    my $count    = sub { $db->query('SELECT count(*) FROM workflow_runs')->array->[0] };
    my $before   = $count->();
    ok !eval { runner_of($ada)->create_run($headless); 1 }, 'a workflow without a first step is refused';
    like $@, qr/headless has no first step/, 'by name';
    ok !eval { runner_of($ada)->create_run( $LOCATIONS, { system => 1 } ); 1 }, 'and so is an option that it does not know';
    like $@, qr/create_run has no option system/, 'by name';
    is $count->(), $before, 'before a run is made';
};

subtest 'a link carries only what its step allows' => sub {
    my $runner = runner_of($ada);
    my sub begun ( $slug, %how ) {
        my $run = $runner->create_run( workflow_named($slug) );
        $runner->begin( $run, \%how );
        return $run;
    }
    my %sent = ( entitlement_id => '00000000-0000-4000-8000-000000000000', name => 'Pier' );

    is_deeply recorded( begun( 'entitlement-refund', sent => {%sent}, is_form => 0 ) ), ['choose refused'], 'the name that the first step lists gets there';
    is_deeply recorded( begun( 'entitlement-refund', sent => { name => 'Pier' }, is_form => 0 ) ), ['choose stayed'], 'another does not: nothing was sent';

    my $plain = Registry::DAO::Workflow->create( $db, { name => 'Plain', slug => 'plain', description => 'plain' } );
    own_run_right( $db, $plain );
    $plain->add_step( $db, { slug => $_, class => 'Registry::DAO::WorkflowStep' } ) for qw( ask end );
    my $by_link = begun( 'plain', sent => {%sent}, is_form => 0 );
    ok !grep( { exists stored($by_link)->{$_} } keys %sent ), 'a step that lists none is given none';
    is stored( begun( 'plain', sent => {%sent}, is_form => 1 ) )->{name}, 'Pier', 'a form is given to it whole';
    is stored( begun( 'plain', sent => { %sent, user_id => $ben->{id} }, is_form => 1 ) )->{user_id}, $ada->{id}, 'but for what only the server sets';
    ok !eval { begun( 'plain', sent => {%sent} ); 1 }, 'whether it is a form has to be said';
    like $@, qr/begin needs is_form/, 'by name';

    ok !eval { $runner->begin( $by_link, { sent => {}, is_form => 0 } ); 1 }, 'a run that has begun is not taken back to its first step';
    like $@, qr/has not begun/, 'but refused';

    # Its first step is a page and nothing more.
    my %save  = ( do => 'save', page => 'tenant-storefront/program-listing', source => '# Mine' );
    my $pages = sub { $db->query('SELECT count(*) FROM theme_pages')->array->[0] };
    my $run   = begun( 'page-editor', sent => {%save}, is_form => 1 );
    is_deeply recorded($run), ['pages stayed'], 'a page is given no form, not even with a POST';
    is $pages->(), 0, 'so nothing is saved';

    is_deeply recorded( begun( 'session-setup', sent => { csrf_token => 'x' }, is_form => 1 ) ), ['program stayed'], 'a form with a token alone answers nothing, and nobody is refused';
};

# --- what came of a step -----------------------------------------------------

my $NO_PAGE = { page => undef };
my $STAFF   = person('sam');

# A run of the workflow $slug at its first step, as its address begins it.
my sub started ( $slug, $runner = runner_of($ada), %opt ) {
    my $run = $runner->create_run( workflow_named($slug), \%opt );
    $runner->begin( $run, { sent => {}, is_form => 0 } );
    return $run;
}
# Ada's runner, which was asked whether this run is hers, as it is of each request.
my sub for_ada ($run) {
    my $runner = runner_of($ada);
    $runner->may_act_on( $run, [ $run->id ] ) or die 'the run is not hers';
    return $runner;
}
my sub answer ( $run, $slug, $answers, $opt = $NO_PAGE ) {
    my $step = $run->workflow($db)->get_step( $db, { slug => $slug } );
    return for_ada($run)->submit( $run, $step, $answers, $opt );
}

# The kind of $result and the step where its run waits, which is so in the database too, and the kind is what the record says.
my %IN_RECORD = ( redirected => 'stayed', finished => 'moved' );
my sub came_to ( $result, $kind, $at, $what ) {
    is $result->kind, $kind, "$what: $kind";
    is $result->step && $result->step->slug, $at, $what . ( $at ? ": the run waits at $at" : ': the run waits for nothing' );
    my $run = Registry::DAO::WorkflowRun->find( $db, { id => $result->run->id } );
    is $run->completed($db) ? undef : $run->next_step($db)->slug, $at, 'and does in the database';
    is( ( split / /, recorded($run)->[-1] )[1], $IN_RECORD{$kind} // $kind, 'as the record says' );
    is $result->stop, undef, 'nobody is stopped';
    is $result->not_taken, undef, 'and a step got the answers';
    return $result;
}

# A workflow of plain steps, and its step two as an object of a class that is made for tests.
my $made = 0;
my sub plain_workflow (@steps) {
    my $n        = ++$made;
    my $workflow = Registry::DAO::Workflow->create( $db, { name => "Made $n", slug => "made-$n", description => 'made' } );
    own_run_right( $db, $workflow );
    $workflow->add_step( $db, { slug => $_->[0], class => 'Registry::DAO::WorkflowStep', $_->@[ 1 .. $_->$#* ] } ) for @steps;
    return $workflow;
}
my $OF_THREE = plain_workflow( ['one'], ['two'], ['three'] );
my sub at_two () { my $run = started( $OF_THREE->slug ); $run->process( $db, 'one', {} ) if !$run->latest_step($db); return $run }
my sub two_as ($class) {
    my $two = $OF_THREE->get_step( $db, { slug => 'two' } );
    return $class->new( map { $_ => $two->$_ } qw( id slug workflow_id description class ) );
}

subtest 'each kind of result' => sub {
    my $site = Test::Registry::Fixtures::create_location( $db, { name => 'Camp field', slug => 'camp-field' } );
    my $run  = started('session-setup');
    my $result = came_to( answer( $run, 'program', { program_mode => 'create', program_name => 'Camp', location_id => $site->id } ), 'moved', 'sessions', 'a program' );
    is $result->run, $run, 'it names the run';
    is_deeply [ $result->errors ], [], 'nothing is wrong';
    is_deeply $result->given, {}, 'and what the run holds is not in it';

    my %week = ( name => 'Week 1', first_day => '2027-06-07', last_day => '2027-06-11', weekdays => [ 1 .. 5 ],
        start => '09:00', minutes => 420, capacity => 12, waitlist => 'none', teacher_id => $STAFF->{id} );
    came_to( answer( $run, 'sessions', { action => 'add', %week } ), 'stayed', 'sessions', 'a session that is added' );
    came_to( answer( $run, 'sessions', { action => 'continue' } ), 'moved', 'offer-basics', 'going on' );

    $result = came_to( answer( $run, 'offer-basics', { offer_name => '' } ), 'refused', 'offer-basics', 'an offer without a session' );
    ok scalar( grep { $_ eq 'Name the offer' } $result->errors ), 'errors that a page shows itself are told too';
    is_deeply $result->field_errors, {}, 'of no field in particular';
    my $week = Registry::DAO::Resource->find( $db, { name => 'Week 1' } );
    came_to( answer( $run, 'offer-basics', { resource_ids => $week->id, offer_name => 'Week' } ), 'moved', 'offer-price', 'one with a session' );

    $result = came_to( answer( $run, 'offer-price', { price_cents => 'much' } ), 'refused', 'offer-price', 'a price that is none' );
    is( ( $result->errors )[0], 'The price must be a whole number of cents, zero or more', 'it says what is wrong' );

    # Errors of a field, as a step gives them and as the base class does.
    my $place = editing_run();
    my $id    = stored($place)->{editing_location_id};
    answer( $place, 'list-or-create', { action => 'edit', id => $id } );
    $result = came_to( answer( $place, 'location-details', { name => '', time_zone => 'UTC', capacity => 'many' } ), 'refused', 'location-details', 'a place without a name' );
    is_deeply [ $result->errors ], [ 'Location name is required', 'Capacity must be a positive integer' ], 'each error';
    is_deeply $result->field_errors, { name => 'Location name is required', capacity => 'Capacity must be a positive integer' }, 'and its field';
    my $needs = Registry::DAO::OutcomeDefinition->create( $db, { name => 'needs answer', schema => { fields => [ { id => 'answer', type => 'text', required => 1 } ] } } );
    my $asks  = started( plain_workflow( ['ask'], [ needs => ( outcome_definition_id => $needs->id ) ], ['end'] )->slug );
    $result = came_to( answer( $asks, 'needs', {} ), 'refused', 'needs', 'a required answer that is missing' );
    is_deeply [ $result->errors ], ['Field is required'], 'a text, not the hash that the class gives';
    is_deeply $result->field_errors, { answer => 'Field is required' }, 'with its field';

    # A step that shows a refusal in its own way, and one that says it both ways.
    $result = came_to( answer( started('entitlement-decision'), 'decide', { request_id => 'none' } ), 'refused', 'decide', 'a request that is not there' );
    is_deeply [ $result->errors ], ['Choose a request to decide'], 'what its page says';
    $run = at_two();
    $result = came_to( for_ada($run)->submit( $run, two_as('Gives'), { with => { stay => 1, step_outcome => 'refused' } }, $NO_PAGE ), 'refused', 'two', 'one that says only that it refuses' );
    is_deeply [ $result->errors ], [], 'has no words for it but on its page';

    # A visitor who chooses to sign in.
    my $visitor = runner_of();
    $run    = started( 'session-checkout', $visitor );
    $result = came_to( $visitor->submit( $run, $run->next_step($db), { action => 'login' }, $NO_PAGE ), 'redirected', 'account', 'signing in' );
    is $result->given->{redirect}, '/auth/login', 'it says where to';

    $run = at_two();
    came_to( answer( $run, 'two', {} ), 'moved', 'three', 'the step before the last page' );
    ok $run->rests($db), 'where only the page that says it is done is left';
    $result = came_to( answer( $run, 'three', {} ), 'finished', undef, 'the last' );
    is $result->parent, undef, 'no run waits for it';
    is_deeply $result->given, {}, 'and what the run holds is not in it';
};

subtest 'a finished run names the one that waits for it' => sub {
    my $setup = started('program-setup');
    my $run   = started( 'location-management', runner_of($ada), continuation_id => $setup->id );
    answer( $run, 'list-or-create', { action => 'new' } );
    answer( $run, 'location-details', { name => 'Jetty', time_zone => 'UTC' } );
    my $result = came_to( answer( $run, 'select-contact', { contact_mode => 'existing', contact_id => $ada->{id} } ), 'moved', 'complete', 'the last question' );
    is $result->parent, undef, 'it is not over yet';
    $result = came_to( answer( $run, 'complete', {} ), 'finished', undef, 'its last page' );
    is_deeply [ $result->parent->{workflow}->slug, $result->parent->{run}->id, $result->parent->{step}->slug ], [ 'program-setup', $setup->id, 'overview' ], 'the run that called it, and its step';
};

subtest 'a promise gives a result and a rejected one rejects' => sub {
    my $run     = at_two();
    my $promise = for_ada($run)->submit( $run, two_as('Test::Registry::LateStep'), {}, $NO_PAGE );
    isa_ok $promise, 'Mojo::Promise';
    came_to( settle($promise), 'moved', 'three', 'a step that answers later' );
    is stored($run)->{late}, 1, 'and its answer is kept';

    # The run was moved on in the meantime: the answers are kept, and it is not taken back.
    $run = at_two();
    my $meanwhile = sub { my $other = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } ); $other->process( $db, $_, {} ) for map { $OF_THREE->get_step( $db, { slug => $_ } ) } qw( two three ) };
    my $result = settle( for_ada($run)->submit( $run, two_as('Test::Registry::LateStep'), { meanwhile => $meanwhile }, $NO_PAGE ) );
    is $result->kind, 'finished', 'one that somebody else finished meanwhile is finished';

    # Its steps were changed in the meantime, so that nothing follows the one it stands on, which is not the last.
    $run = at_two();
    my %id    = map { $_ => $OF_THREE->get_step( $db, { slug => $_ } )->id } qw( one two three );
    my $relay = sub ($after) { $db->update( 'workflow_steps', { depends_on => $id{$after} }, { id => $id{three} } ) };
    $result = settle( for_ada($run)->submit( $run, two_as('Test::Registry::LateStep'), { meanwhile => sub { $relay->('one') } }, $NO_PAGE ) );
    is_deeply [ $result->kind, $result->step, $result->given ], [ 'moved', undef, {} ], 'one that no step follows waits at none, and is not finished';
    $relay->('two');

    $run     = at_two();
    $promise = for_ada($run)->submit( $run, two_as('Gives'), { rejects => 1, with => "the kiln is cold\n" }, $NO_PAGE );
    isa_ok $promise, 'Mojo::Promise';
    ok !eval { settle($promise); 1 }, 'one that is rejected rejects';
    is $@, "the kiln is cold\n", 'with what the step died of';
    is recorded($run)->[-1], 'two failed', 'which is recorded';
    is $run->next_step($db)->slug, 'two', 'and the run still waits there';
};

subtest 'submit and revise keep what the page did not show' => sub {
    my $place = Registry::DAO::Location->create( $db, { name => 'Long Pier', capacity => 12, time_zone => 'America/Chicago', address_info => {%ADDRESS} } );
    my $run   = started('location-management');
    answer( $run, 'list-or-create', { action => 'edit', id => $place->id } );

    my $sent   = answers_with( note_of($run), name => 'Long Pier' );
    my $before = {%$sent};
    came_to( answer( $run, 'location-details', $sent, { page => $PAGE } ), 'moved', 'select-contact', 'the form of the page' );
    is_deeply $sent, $before, 'the answers of the caller stay as they were';
    my $kept = sub { stored($run)->{location_pending}{address_info} };
    is_deeply $kept->(), { city => 'Orlando', unit => '4B', country => 'US' }, 'the unit and the country, which it did not show, are kept';
    ok !exists stored($run)->{_page_note}, 'and the note is not stored';

    my $at     = $run->next_step($db);
    my $revise = sub ( $slug, $answers, $opt = { page => $PAGE } ) { return for_ada($run)->revise( $run, $at, $slug, $answers, $opt ) };
    $sent = answers_with( note_of($run), name => 'Long Pier', city => 'Miami' );
    came_to( $revise->( 'location-details', $sent ), 'stayed', 'select-contact', 'the same form, sent again to change it' );
    is_deeply $kept->(), { city => 'Miami', unit => '4B', country => 'US' }, 'keeps them too';

    my $result = came_to( $revise->( 'location-details', answers_with( note_of($run), name => '' ) ), 'refused', 'select-contact', 'a change that is wrong' );
    is_deeply $result->field_errors, { name => 'Location name is required' }, 'says why';
    is_deeply $kept->(), { city => 'Miami', unit => '4B', country => 'US' }, 'and changes nothing';

    for my $call ( sub { answer( $run, 'select-contact', {}, {} ) }, sub { $revise->( 'location-details', {}, {} ) } ) {
        ok !eval { $call->(); 1 }, 'which page the form came from has to be said';
        like $@, qr/(?:submit|revise) needs page/, 'by name';
    }
    ok !eval { answer( $run, 'select-contact', {}, { page => undef, pages => $PAGE } ); 1 }, 'and a slip in an option is not passed over';

    # An earlier step that cannot be answered again, and one after the run has moved on.
    my $rows = recorded($run);
    is $revise->( 'list-or-create', { action => 'new' } )->not_taken, 'elsewhere', 'a step that the run does not let one change gets nothing';
    $db->update( 'workflow_runs', { latest_step_id => $at->id }, { id => $run->id } );
    is $revise->( 'location-details', $sent )->not_taken, 'elsewhere', 'nor does one once somebody else moved the run on';
    is_deeply recorded($run), $rows, 'and neither is recorded';
};

subtest 'answers that the run does not wait for reach no step' => sub {
    my sub refused_for ( $run, $slug, $answers, $why, $what ) {
        my ( $rows, $data ) = ( recorded($run), stored($run) );
        my $result = answer( Registry::DAO::WorkflowRun->find( $db, { id => $run->id } ), $slug, $answers );
        is $result->not_taken, $why, "$what: $why";
        is_deeply [ $result->errors ], [], 'nothing is wrong with them';
        is_deeply [ recorded($run), stored($run) ], [ $rows, $data ], 'and nothing has changed';
        return $result;
    }
    my $run = started('location-management');
    answer( $run, 'list-or-create', { action => 'new' } );
    my $choice = refused_for( $run, 'list-or-create', { action => 'new' }, 'another_choice', 'another choice from the list' );
    is_deeply [ $choice->kind, $choice->step->slug ], [ 'stayed', 'location-details' ], 'the run stands where it did';
    refused_for( $run, 'select-contact', { contact_mode => 'new' }, 'elsewhere', 'a step that is not reached yet' );

    answer( $run, 'location-details', { name => 'Mole', time_zone => 'UTC' } );
    refused_for( $run, 'location-details', { name => 'Mole 2', time_zone => 'UTC' }, 'elsewhere', 'an earlier step, which only revise answers again' );
    answer( $run, 'select-contact', { contact_mode => 'existing', contact_id => $ada->{id} } );
    refused_for( $run, 'location-details', { name => 'Mole 2', time_zone => 'UTC' }, 'saved_before', 'a form of a place that is saved' );
    is refused_for( $run, 'none-such', {}, 'saved_before', 'a step that the workflow has not' )->kind, 'stayed', 'nor does the run end';
    answer( $run, 'complete', {} );
    is refused_for( $run, 'location-details', { name => 'Mole 2', time_zone => 'UTC' }, 'saved_before', 'the same after the last page' )->kind, 'finished', 'the run is over';
    is refused_for( $run, 'complete', {}, 'over', 'the last page again' )->step, undef, 'and waits for nothing';

    $run = at_two();
    answer( $run, $_, {} ) for qw( two three );
    is refused_for( $run, 'two', { again => 1 }, 'elsewhere', 'an earlier form of a run whose last page says it is done' )->kind, 'finished', 'which it is';
};

subtest 'nothing is run for somebody whom nobody asked about' => sub {
    my $runner = runner_of($ada);
    my $run    = $runner->create_run($LOCATIONS);
    $runner->begin( $run, { sent => {}, is_form => 0 } );
    my ( $step, $before ) = ( $run->next_step($db), stored($run) );
    my $dies = sub ( $what, $call ) { ok !eval { $call->(); 1 }, $what; like $@, qr/whether this person may act on the run/, 'and says what to ask' };

    my $other = runner_of($ben);
    ok !$other->may_act_on($run), 'it is not theirs';
    for my $case ( [ $other, 'who may not' ], [ runner_of($ada), 'who may, and was not asked about' ], [ runner_of(), 'who is nobody' ] ) {
        my ( $asker, $what ) = @$case;
        $dies->( "submit by one $what", sub { $asker->submit( $run, $step, { name => 'Mole' }, { page => undef } ) } );
        $dies->( "revise by one $what", sub { $asker->revise( $run, $step, 'list-or-create', {}, { page => undef } ) } );
    }
    my $new = run_with();
    $dies->( 'begin of a run that another made', sub { $other->begin( $new, { sent => {}, is_form => 0 } ) } );
    is_deeply stored($run), $before, 'and nothing is stored';

    my $again = runner_of($ada);
    ok $again->find_run( $LOCATIONS, $run->id ), 'once it is asked';
    ok eval { $again->submit( $run, $step, {}, { page => undef } ); 1 }, 'it runs' or diag $@;
};

subtest 'a step that wants a retry queues one job' => sub {
    my $workflow = plain_workflow( ['ask'], ['pay'], [ complete => ( class => 'Registry::DAO::WorkflowSteps::CompleteBooking' ) ], ['done'] );
    my $waiting  = sub ($run) { grep { $_->{args}[0]{run_id} eq $run->id } $app->minion->backend->list_jobs( 0, 100, { tasks => ['continue_workflow_run'] } )->{jobs}->@* };
    my $jobs     = sub ($run) { scalar( () = $waiting->($run) ) };
    my $turn     = sub { for ( 1 .. 5 ) { Mojo::IOLoop->timer( 0.01 => sub { } ); Mojo::IOLoop->one_tick } };

    # A booking that was not made, whose payment cannot be given back now: it says so before Stripe is asked.
    my $run     = started( $workflow->slug );
    my $seats   = make_session( $db, days => [ days_from_now(30) ] );
    my $hold    = Registry::PriceOps::Hold->place( $db, { resource_id => $seats->id, units => 1, workflow_run_id => $run->id, expires_at => \"clock_timestamp() + interval '1 hour'" } );
    my $payment = Registry::DAO::Payment->create( $db, { user_id => $ada->{id}, amount_cents => 5000, status => 'failed', metadata => {} } );
    $run->update_data( $db, { booking_hold => { hold_id => $hold->id }, booking_refund => { payment_id => $payment->id, amount_cents => 5000, idempotency_key => 'refund:runner', reason => 'full' } } );

    my $result = answer( $run, 'pay', {} );
    is_deeply [ $result->kind, $result->step->slug ], [ 'moved', 'complete' ], 'the step before is done, and the next has nothing to ask';
    $turn->();
    is recorded($run)->[-1], 'complete refused', 'it was passed over, and could not finish';
    is $jobs->($run), 1, 'one job goes on with it';

    came_to( settle( answer( $run, 'complete', {} ) ), 'refused', 'complete', 'the same step, answered by a person' );
    $turn->();
    is $jobs->($run), 1, 'queues no second one while that waits';

    $app->minion->job( $_->{id} )->remove for $waiting->($run);
    came_to( settle( answer( $run, 'complete', {} ) ), 'refused', 'complete', 'and once more, when none waits' );
    $turn->();
    is $jobs->($run), 1, 'queues one of its own';
};

# A run of a change that was refused, which stands on this step.
my sub refused_change ($stands_on) {
    my $run = runner_of($ada)->create_run( workflow_named('entitlement-change') );
    $db->update( 'workflow_runs', { latest_step_id => $run->workflow($db)->get_step( $db, { slug => $stands_on } )->id }, { id => $run->id } );
    $run = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } );
    $run->update_data( $db, { change_refused => 'no room' } );
    return $run;
}
my $RETURN = { page => undef, is_return => 1 };

subtest 'a late return from Stripe reaches its step' => sub {
    my $sent = { payment_intent_id => 'pi_late' };

    # The card form was still open when the change was refused.
    my $over   = refused_change('done');
    my $result = settle( answer( $over, 'pay', $sent, $RETURN ) );
    is_deeply [ $result->kind, $result->not_taken ], [ 'finished', undef ], 'a run that is over';
    is_deeply recorded($over), ['pay stayed'], 'its step got the return';
    ok( Registry::DAO::WorkflowRun->find( $db, { id => $over->id } )->completed($db), 'and it is still over' );

    # For any other step the word changes nothing.
    my $run = at_two();
    is answer( $run, 'one', {}, $RETURN )->not_taken, 'elsewhere', 'a step that takes no payment gets nothing by it';
};

subtest 'a step that is passed over and dies later queues one job' => sub {
    my $run = refused_change('hold-target');
    $db->query(q{CREATE FUNCTION cold_kiln() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'the kiln is cold'; END $$});
    $db->query(q{CREATE TRIGGER cold_kiln BEFORE INSERT ON workflow_run_steps FOR EACH ROW WHEN (NEW.step = 'complete-change' AND NEW.outcome = 'moved') EXECUTE FUNCTION cold_kiln()});
    my $result = answer( $run, 'pay', {} );
    for ( 1 .. 5 ) { Mojo::IOLoop->timer( 0.01 => sub { } ); Mojo::IOLoop->one_tick }
    $db->query('DROP FUNCTION cold_kiln CASCADE');

    is $result->step->slug, 'complete-change', 'the run waits at the step that is passed over';
    is_deeply recorded($run), [ 'pay moved', 'complete-change failed' ], 'whose promise is rejected';
    is scalar( grep { $_->{args}[0]{run_id} eq $run->id } $app->minion->backend->list_jobs( 0, 100, { tasks => ['continue_workflow_run'] } )->{jobs}->@* ), 1, 'one job goes on with it';
};

subtest 'whoever submits too often must wait' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    local $Registry::Middleware::RateLimit::WINDOW_SECONDS = 600;    # no minute ends in the middle
    my $run   = started('page-editor');
    my $press = sub (%more) { return settle( answer( $run, 'pages', { do => 'start-again', page => 'tenant-storefront/program-listing', %more } ) )->given->{template_data}{screen}{must_wait} };
    is_deeply [ grep {defined} map { $press->() } 1 .. 20 ], [], 'twenty times in a minute';
    ok $press->(), 'and no more';
    ok $press->( _must_wait => 0 ), 'whatever is sent';
};

done_testing;
