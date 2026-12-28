#!/usr/bin/env perl
# ABOUTME: A workflow that requires a holding is refused at the gate to a tenant that does not hold it, at every entry.
# ABOUTME: Pins may_start_workflow: its three refusals render as before, it never renders, and its memo is per request.
use 5.42.0;
use warnings;
use experimental 'signatures';

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw(accept_solo);
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Test::Registry::OperatorRight qw( revoke_operator restore_operator );
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $SLUG   = 'platform-fee-refund-exception';
my $studio = 'hold_studio';
my $HOST   = { Host => "$studio.localhost" };
# Accepting Solo, as signup does, copies the workflow and gives the studio its run right: the
# holding is what refuses the studio's admins, not a missing right.
accept_solo( $db, Registry::DAO::Tenant->provision( $db, { name => 'Hold Studio', slug => $studio, users => [] } ) );
my $studio_dao = $dao->connect_schema($studio);

sub a_user ( $name, $role, $slug ) {
    my $user = Registry::DAO::User->create( $db, {
        username => $name, name => $name, user_type => $role, email => "$name\@holding.test",
    } );
    join_tenant( $dao, $user, $role, $slug );
    return $user;
}

my $platform_admin = a_user( 'hold_platform_admin', 'admin',  'registry' );
my $studio_admin   = a_user( 'hold_studio_admin',   'admin',  $studio );
my $studio_parent  = a_user( 'hold_studio_parent',  'parent', $studio );

sub app_as ($user = undef) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}

# A controller for one request to $host, signed in as $user (or nobody), with no route run.
sub controller_for ( $host, $user = undef ) {
    my $c = Test::Registry::Mojo->new('Registry')->app->build_controller;
    $c->req->headers->host($host);
    $c->req->url->parse('/');
    if ($user) {
        my $stashed = { id => $user->id, username => $user->username, name => $user->name };
        $c->stash( current_user => $stashed );
        $stashed->{role} = $c->tenant_role // '';
    }
    return $c;
}

sub rendered_nothing ( $c, $name ) {
    ok !defined $c->res->code && !length $c->res->body && !$c->stash('mojo.finished'), "$name rendered nothing";
}

sub runs_of ( $schema_db, $slug ) {
    $schema_db->query( q{SELECT count(*) FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id WHERE w.slug = ?},
        $slug )->array->[0];
}

# A workflow in the studio's schema admitting admins, with no run right.
sub studio_workflow ( $slug, $head ) {
    Registry::DAO::Workflow->from_yaml( $studio_dao, "name: $slug\nslug: $slug\ndescription: fixture\n$head"
        . "steps:\n  - slug: first\n    description: x\n  - slug: second\n    description: y\n" );
}
studio_workflow( 'hold-no-right-flow', "roles: [admin]\n" );

ok $studio_dao->find( 'Registry::DAO::Workflow', { slug => $SLUG } ), "the studio has its own copy of $SLUG";
is $studio_dao->find( 'Registry::DAO::Workflow', { slug => $SLUG } )->requires_holding, 'operator',
    'and that copy requires the operator holding';

subtest 'an operator-only workflow refuses a tenant admin at the GET and admits the platform admin' => sub {
    my $t = app_as($studio_admin);
    $t->get_ok( "/$SLUG" => $HOST )->status_is( 403, 'the tenant admin is refused at the GET' )
      ->content_like( qr/\Q$Registry::DAO::WorkflowRun::REFUSAL\E/, 'with the refusal the gate gives a missing right' );
    is runs_of( $studio_dao->db, $SLUG ), 0, 'and no run is created';

    app_as($platform_admin)->get_ok("/$SLUG")->status_is( 200, 'the platform admin is served' )
      ->element_exists( '#workflow-content form', 'its first screen' );
};

subtest 'tenant admin cannot post past the gate' => sub {
    # A run the platform started, carried to its first step's form.
    my $p = app_as($platform_admin);
    $p->get_ok("/$SLUG")->status_is(200);
    my $action = $p->tx->res->dom->at('#workflow-content form')->attr('action');
    my ($run_id) = $action =~ m{/$SLUG/([0-9a-f-]{36})/} or BAIL_OUT("no run id in '$action'");
    my $state = sub { $db->query( 'SELECT data::text, latest_step_id FROM workflow_runs WHERE id = ?', $run_id )->hash };
    my %before = ( registry => runs_of( $db, $SLUG ), studio => runs_of( $studio_dao->db, $SLUG ), run => $state->() );

    my $t = app_as($studio_admin);
    $t->post_ok( "/$SLUG" => $HOST => form => {} )->status_is( 403, 'a POST to the start is refused' );
    $t->post_ok( "/$SLUG/$run_id/find-payment" => $HOST => form => { payment_tenant => $studio, payment_id => $run_id } )
      ->status_is( 403, "a POST to a step of the platform's run is refused on the tenant host" );
    $t->get_ok( "/$SLUG/$run_id/find-payment" => $HOST )->status_is( 403, 'as is a GET of it' );
    $t->post_ok( "/$SLUG/$run_id/find-payment" => form => { payment_tenant => $studio, payment_id => $run_id } )
      ->status_is( 403, 'and on the platform host, where the tenant admin holds no role' );

    is runs_of( $db, $SLUG ),               $before{registry}, 'no platform run is created';
    is runs_of( $studio_dao->db, $SLUG ),   $before{studio},   'no studio run is created';
    is_deeply $state->(), $before{run}, "the platform's run is unchanged";
};

subtest 'each refusal still renders as it did' => sub {
    # No row in this tenant: tenant-signup's template exists, its row is registry's alone.
    app_as($studio_admin)->get_ok( '/tenant-signup' => $HOST )->status_is(403)->element_exists('main [data-refusal]');

    # Role not admitted: an anonymous visitor is sent to sign in, a signed-in one refused.
    app_as()->get_ok( '/program-creation' => $HOST )->status_is(302)->header_like( Location => qr{/auth/login\z} );
    app_as()->get_ok( '/program-creation' => { %$HOST, Accept => 'application/json' } )->status_is(401);
    app_as($studio_parent)->get_ok( '/program-creation' => $HOST )->status_is(403)->element_exists('main [data-refusal]');
    app_as($studio_admin)->get_ok( '/program-creation' => $HOST )->status_is( 200, 'the control: an admin is served' );

    # No run right, and no holding: the plan copy.
    for my $slug ( 'hold-no-right-flow', $SLUG ) {
        app_as($studio_admin)->get_ok( "/$slug" => $HOST )->status_is(403)
          ->content_like( qr/\Q$Registry::DAO::WorkflowRun::REFUSAL\E/, "$slug answers with the plan copy" );
        app_as($studio_admin)->get_ok( "/$slug" => { %$HOST, Accept => 'application/json' } )->status_is(403)
          ->json_is( '/error' => $Registry::DAO::WorkflowRun::REFUSAL );
    }
};

subtest 'disabled workflow keeps its refusal' => sub {
    # Each client's server has started (signing in is a request) before the copy is disabled: a
    # starting server reconciles the tenant's copies of registry's workflows.
    my ( $admin, $anonymous ) = ( app_as($studio_admin), app_as() );
    $anonymous->get_ok( '/' => $HOST );
    $studio_dao->db->update( 'workflows', { disabled_at => \'now()' }, { slug => 'program-creation' } );
    $admin->get_ok( '/program-creation' => $HOST )->status_is(403)
      ->content_like( qr/\Q$Registry::DAO::WorkflowRun::REFUSAL\E/, 'a disabled copy answers with the plan copy' );
    $anonymous->get_ok( '/program-creation' => $HOST )->status_is( 302, 'and an anonymous visitor is still sent to sign in' );
    is_deeply [ controller_for( "$studio.localhost", $studio_admin )->may_start_workflow('program-creation') ],
        [ 0, 'disabled' ], 'may_start_workflow says why';
    $studio_dao->db->update( 'workflows', { disabled_at => undef }, { slug => 'program-creation' } );
};

subtest 'refusals are false in scalar context' => sub {
    my %case = (
        'unknown slug'       => [ $studio_admin,  'no-such-flow',       'unknown' ],
        'no row here'        => [ $studio_admin,  'tenant-signup',      'unknown' ],
        'role not admitted'  => [ $studio_parent, 'program-creation',    'role' ],
        'signed out'         => [ undef,          'program-creation',    'role' ],
        'no run right'       => [ $studio_admin,  'hold-no-right-flow', 'no_right' ],
        'no holding'         => [ $studio_admin,  $SLUG,                'holding' ],
    );
    for my $name ( sort keys %case ) {
        my ( $user, $slug, $why ) = $case{$name}->@*;
        my $c = controller_for( "$studio.localhost", $user );
        my $scalar = $c->may_start_workflow($slug);
        ok defined $scalar && !$scalar, "$name: false in scalar context";
        is_deeply [ $c->may_start_workflow($slug) ], [ 0, $why ], "$name: (0, '$why') in list context";
        rendered_nothing( $c, $name );
    }
    my $c = controller_for( "$studio.localhost", $studio_admin );
    is scalar $c->may_start_workflow('program-creation'), 1, 'an admitted start is true in scalar context';
    is_deeply [ $c->may_start_workflow('program-creation') ], [1], 'and (1) in list context';
    is_deeply [ controller_for( 'localhost', $platform_admin )->may_start_workflow($SLUG) ], [1],
        'the platform admin may start the operator-only workflow';
    rendered_nothing( $c, 'an admitted start' );
};

subtest 'hostile slug is refused quietly' => sub {
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    for my $slug ( '../x', "x';--", q{'; DROP TABLE workflows; --}, '', undef ) {
        my $label = $slug // 'undef';
        my $c = controller_for( "$studio.localhost", $studio_admin );
        my @answer = eval { $c->may_start_workflow($slug) };
        is $@, '', "'$label' raises no error";
        is_deeply \@answer, [ 0, 'unknown' ], "'$label' is refused as unknown";
        rendered_nothing( $c, "'$label'" );
    }
    ok $studio_dao->db->query(q{SELECT 1 FROM workflows LIMIT 1})->rows, 'the workflows table is still there';
    is_deeply \@warnings, [], 'and nothing warned';
};

subtest 'public does not bypass the holding' => sub {
    app_as()->get_ok( '/tenant-storefront' => $HOST )->status_is( 200, 'the control: the storefront is public' );
    $studio_dao->db->update( 'workflows', { requires_holding => 'operator' }, { slug => 'tenant-storefront' } );
    app_as()->get_ok( '/tenant-storefront' => $HOST )->status_is( 403, 'an anonymous visitor is refused' );
    app_as($studio_admin)->get_ok( '/tenant-storefront' => $HOST )
      ->status_is( 403, 'as is an admin of a tenant without the holding' );
    is_deeply [ controller_for("$studio.localhost")->may_start_workflow('tenant-storefront') ], [ 0, 'holding' ],
        'refused for the holding';
    $studio_dao->db->update( 'workflows', { requires_holding => undef }, { slug => 'tenant-storefront' } );
};

subtest 'memo does not outlive the request' => sub {
    my $t = app_as($platform_admin);
    $t->get_ok("/$SLUG")->status_is( 200, 'served while the platform holds operator' );

    my $c = controller_for( 'localhost', $platform_admin );
    ok scalar $c->may_start_workflow($SLUG), 'a request asks and is admitted';

    my $held = revoke_operator($db);
    ok scalar $c->may_start_workflow($SLUG), 'within that request the answer is remembered';
    is_deeply [ controller_for( 'localhost', $platform_admin )->may_start_workflow($SLUG) ], [ 0, 'holding' ],
        'a new request asks again and is refused';
    $t->get_ok("/$SLUG")->status_is( 403, 'the next GET is refused' );
    restore_operator( $db, $held );

    $t->get_ok("/$SLUG")->status_is( 200, 'and served again once the holding is back' );
};

done_testing;
