#!/usr/bin/env perl
# ABOUTME: Registry::WorkflowRunner without a browser: whose run it finds, what only the server sets, and which answers it keeps.
# ABOUTME: One subtest builds it from a request, as every controller does.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use Mojo::Transaction::HTTP;
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( import_all_workflows join_tenant own_run_right );
use Test::Registry::Mojo;
use Registry::Controller::Workflows;
use Registry::DAO;
use Registry::DAO::ApiKey;
use Registry::DAO::Location;
use Registry::DAO::OAuthToken;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowRunStep;
use Registry::DAO::WorkflowSteps::AccountCheck;
use Registry::FormNote;
use Registry::WorkflowRunner;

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

    # Its first step is a page and nothing more.
    my %save  = ( do => 'save', page => 'tenant-storefront/program-listing', source => '# Mine' );
    my $pages = sub { $db->query('SELECT count(*) FROM theme_pages')->array->[0] };
    my $run   = begun( 'page-editor', sent => {%save}, is_form => 1 );
    is_deeply recorded($run), ['pages stayed'], 'a page is given no form, not even with a POST';
    is $pages->(), 0, 'so nothing is saved';

    is_deeply recorded( begun( 'session-setup', sent => { csrf_token => 'x' }, is_form => 1 ) ), ['program stayed'], 'a form with a token alone answers nothing, and nobody is refused';
};

done_testing;
