#!/usr/bin/env perl
# ABOUTME: Registry::WorkflowRunner without a browser: whose run it finds, what only the server sets, and which answers it keeps.
# ABOUTME: One subtest builds it from a request, as every controller does.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( import_all_workflows join_tenant );
use Test::Registry::Mojo;
use Registry::DAO;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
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
        redirect stay next_step errors field_errors _validation_errors template_data step_outcome _page_note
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

done_testing;
