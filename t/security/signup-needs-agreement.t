#!/usr/bin/env perl
# ABOUTME: Signup's own step asks whether the terms are agreed to and whether the tenant and its admin are named, so no
# ABOUTME: caller can make a tenant without that. It makes nobody but the people it checked.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( platform_solo_offer_version_id );
use Test::Registry::Mojo;
use Registry::DAO;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowStep;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
$dao->import_workflows( ['workflows/tenant-signup.yml'] );

# More tenants are made here than a day has places for.
Registry::DAO::Resource->set_limit_units( $db, Registry::DAO::Resource->find( $db, { name => 'new studio signup' } )->id, 'tenant_signups', 1000 );

my $signup = Registry::DAO::Workflow->find( $db, { slug => 'tenant-signup' } );
my $review = $signup->get_step( $db, { slug => 'review' } );
my $solo   = platform_solo_offer_version_id($db);

my $NOT_AGREED = 'Terms of Service must be accepted to continue';
my %AGREED     = ( terms_accepted => 1, offer_version => $solo );
my %ADMIN      = ( admin_name => 'Ada', admin_email => 'ada@agreed.test', admin_username => 'ada' );

# A signup that waits for the button, with these answers.
my sub signup_run (%data) { return Registry::DAO::WorkflowRun->create( $db, { workflow_id => $signup->id, data => \%data } ) }
my sub stored     ($run)  { return Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data }
my sub made () {
    my %count = map { $_ => $db->query("SELECT count(*) FROM registry.$_")->array->[0] } qw( tenants users user_profiles tenant_users entitlements );
    $count{signups_metered} = $db->query(q{SELECT count(*) FROM registry.metering_events WHERE meter_key = 'tenant_signups'})->array->[0];
    return \%count;
}

# Who belongs to the tenant, by name, the primary admin first.
my sub people_of ($slug) {
    return $db->query( q{SELECT p.name, tu.role FROM tenant_users tu JOIN tenants t ON t.id = tu.tenant_id JOIN user_profiles p ON p.user_id = tu.user_id
        WHERE t.slug = ? ORDER BY tu.is_primary DESC, p.name}, $slug )->arrays->to_array;
}

subtest 'without the agreement nothing is made' => sub {
    my $before = made();
    my %answers = ( name => 'No Word', subdomain => 'noword', %ADMIN, terms_accepted => 1 );    # sent to an earlier page, which asks nothing of the kind
    for my $case (
        [ 'not sent' => {} ],
        map( { [ 'sent as ' . ( defined $_ ? "'$_'" : 'nothing' ) => { terms_accepted => $_ } ] } undef, '', ' ', 0, 'no', 'false' ),
        [ 'sent as a list' => { terms_accepted => [ 0, 0 ] } ],
        [ 'sent in parts'  => { 'terms_accepted[x]' => 1 } ],
        [ 'sent as a hash' => { terms_accepted => { x => 1 } } ],
    ) {
        my ( $what, $form ) = @$case;
        my $run    = signup_run(%answers);
        my $result = $review->process( $db, { offer_version => $solo, %$form }, $run );
        is_deeply $result->{errors}, [$NOT_AGREED], "$what: refused";
        ok !$result->{tenant_created}, 'with no tenant';
        is_deeply stored($run), \%answers, 'and nothing is written to the run';
    }
    is_deeply made(), $before, 'no tenant, user, right or metering event is there that was not';
};

subtest 'what is missing is named' => sub {
    my $before = made();
    my %whole  = ( name => 'Whole', subdomain => 'whole', billing_email => 'bills@agreed.test', %ADMIN );
    for my $case (
        [ 'Organization name'                                           => name        => '' ],
        [ 'Organization name'                                           => name        => '  ' ],
        [ 'Organization name'                                           => name        => { x => 1 } ],
        [ 'Admin name'                                                  => admin_name  => '' ],
        [ 'Admin name'                                                  => admin_name  => ' ' ],
        [ 'Admin email'                                                 => admin_email => '' ],
        [ 'Admin email'                                                 => admin_email => ['ada@agreed.test'] ],
        [ 'Contact email, Admin email'                                  => admin_email => undef, billing_email => undef ],
        [ 'Organization name, Contact email, Admin name, Admin email'   => map { $_ => undef } keys %whole ],
    ) {
        my ( $missing, %wrong ) = @$case;
        my %data = ( %whole, %wrong );
        delete $data{$_} for grep { !defined $data{$_} } keys %data;
        my $run = signup_run(%data);
        is_deeply $review->process( $db, {%AGREED}, $run )->{errors}, ["Missing required information: $missing"], $missing;
        is_deeply stored($run), \%data, 'and nothing is written to the run';
        is_deeply $review->process( $db, { offer_version => $solo }, $run )->{errors}, [$NOT_AGREED], 'the agreement is asked for first';
    }
    is_deeply made(), $before, 'nothing is made';

    is $review->process( $db, {%AGREED}, signup_run( organization_name => 'By Its Long Name', subdomain => 'longname', %ADMIN ) )->{next_step}, 'complete',
        'the other name of the name will do, and the address of the admin is a contact';
    is( Registry::DAO::Tenant->find( $db, { slug => 'longname' } )->name, 'By Its Long Name', 'and it is the name of the tenant' );

    # The profile can be edited in another window while the button is pressed.
    my $run   = signup_run( %whole, subdomain => 'emptied', selected_offer_version => $solo );
    my $stale = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } );
    $stale->data;
    $run->update_data( $db, { name => '' } );
    is_deeply $review->process( $db, {%AGREED}, $stale )->{errors}, ['Missing required information: Organization name'], 'what was emptied since the page was read is missing too';
    ok !Registry::DAO::Tenant->find( $db, { slug => 'emptied' } ), 'and no tenant is made';
};

subtest 'a run that made its tenant makes no second one' => sub {
    my $run    = signup_run( name => 'Twice', subdomain => 'twice', %ADMIN );
    my $first  = $review->process( $db, {%AGREED}, $run );
    ok $first->{tenant}, 'the first press makes it';
    my $before = made();
    for my $form ( {%AGREED}, {} ) {
        my $again = $review->process( $db, $form, Registry::DAO::WorkflowRun->find( $db, { id => $run->id } ) );
        is $again->{errors}, undef, 'the next is not refused';
        is_deeply [ $again->@{qw( next_step tenant )} ], [ 'complete', $first->{tenant} ], 'and ends with the same tenant';
    }
    is_deeply made(), $before, 'nothing more is made';
};

subtest 'a list of users that nobody checked makes nobody' => sub {
    my @LIST = ( { name => 'Mal', email => 'mal@list.test', username => 'mal', user_type => 'admin' }, { name => 'Moe', email => 'moe@list.test' } );
    my sub from_list () { return $db->query(q{SELECT count(*) FROM user_profiles WHERE email LIKE '%@list.test'})->array->[0] }

    my $run = signup_run( name => 'Beside', subdomain => 'beside', %ADMIN, users => \@LIST, team_members => [ { name => 'Bo', email => 'bo@agreed.test' } ] );
    is $review->process( $db, {%AGREED}, $run )->{next_step}, 'complete', 'beside an admin the list is no hindrance';
    is_deeply people_of('beside'), [ [ 'Ada', 'admin' ], [ 'Bo', 'staff' ] ], 'the admin and the team are in';
    is from_list(), 0, 'and nobody of the list';

    my $before = made();
    is_deeply $review->process( $db, {%AGREED}, signup_run( name => 'Alone', subdomain => 'alone', users => \@LIST ) )->{errors},
        ['Missing required information: Contact email, Admin name, Admin email'], 'alone it names no admin';
    is_deeply $review->process( $db, { %AGREED, users => \@LIST, %ADMIN }, signup_run( name => 'Alone', subdomain => 'alone' ) )->{errors},
        ['Missing required information: Contact email, Admin name, Admin email'], 'nor does what is sent with the button';
    is_deeply made(), $before, 'so nothing is made';

    $run = signup_run( name => 'Alone', subdomain => 'alone' );
    ok $run->process( $db, $signup->get_step( $db, { slug => 'users' } ), { users => \@LIST } )->{errors}, 'the page that asks for the people says so already';
    ok !exists stored($run)->{users}, 'and does not keep the list';
};

my sub client () {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    return $t;
}
my sub location ($t) { return $t->tx->res->headers->location // '' }

subtest 'another workflow with a step called review is not asked' => sub {
    my $workflow = Registry::DAO::Workflow->create( $db, { name => 'Essay', slug => 'essay', description => 'Has a step called review', public => 1 } );
    my $last;
    for my $slug (qw( write review hand-in )) {
        $last = Registry::DAO::WorkflowStep->create( $db, { workflow_id => $workflow->id, slug => $slug, class => 'Registry::DAO::WorkflowStep',
            description => $slug, ( $last ? ( depends_on => $last->id ) : () ) } );
    }
    $workflow->update( $db, { first_step => 'write' }, { id => $workflow->id } );

    my $t = client();
    $t->post_ok('/essay')->status_is(302);
    my $url = location($t);
    like $url, qr{/review\z}, 'at the step called review';
    $t->post_ok( $url => form => { verdict => 'good' } )->status_is(302);
    like location($t), qr{/hand-in\z}, 'it goes on';
    my ($id) = $url =~ m{/([0-9a-f-]{36})/};
    is( Registry::DAO::WorkflowRun->find( $db, { id => $id } )->data->{verdict}, 'good', 'and keeps the answer' );
};

subtest 'the browser says what it said before' => sub {
    my sub at_review (%profile) {
        my $t = client();
        $t->post_ok('/tenant-signup')->status_is(302);
        $t->post_ok( location($t) => form => \%profile )->status_is(302);
        $t->post_ok( location($t) => form => {%ADMIN} )->status_is(302);
        my $url = location($t);
        like $url, qr{/review\z}, 'at the review page';
        return ( $t, $url );
    }
    my $before = made();
    my ( $t, $url ) = at_review( name => 'Browsed', subdomain => 'browsed' );
    $t->post_ok( $url => form => { offer_version => $solo } )->status_is(302)->header_is( Location => $url, 'back to the same address' );
    $t->get_ok($url)->status_is(200)->text_is( '[role=alert] p', $NOT_AGREED, 'which says why' );

    my ( $other, $nameless ) = at_review( subdomain => 'nameless' );
    $other->post_ok( $nameless => form => {%AGREED} )->status_is(302)->header_is( Location => $nameless, 'the same where something is missing' );
    $other->get_ok($nameless)->status_is(200)->text_is( '[role=alert] p', 'Missing required information: Organization name', 'which is named' );
    is_deeply made(), $before, 'nothing is made';

    $t->post_ok( $url => form => {%AGREED} )->status_is(302);
    like location($t), qr{/complete\z}, 'with the agreement it goes on';
    ok( Registry::DAO::Tenant->find( $db, { slug => 'browsed' } ), 'and the tenant is there' );
};

done_testing;
