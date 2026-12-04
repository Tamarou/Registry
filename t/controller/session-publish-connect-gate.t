#!/usr/bin/env perl
# ABOUTME: A session resource sold for money cannot be published until the tenant can actually take money.
# ABOUTME: The Connect check existed only at checkout, so parents discovered it, not tenants.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw(authenticate_as join_tenant);
use Test::Registry::Sessions qw( make_session session_offer );
use Registry::DAO::Resource;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $db = $dao->db;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );

my $admin = $dao->create( User => { username => 'publish_admin', user_type => 'admin' } );
join_tenant( $dao, $admin );
authenticate_as( $t, $admin );

my $program = $dao->create( Project => {
    status => 'published', name => 'Connect Gate Camp',
    program_type_slug => 'summer-camp', metadata => {},
} );

# A draft session of the program: its days are drafts until it is published.
sub new_session () {
    my $s = make_session( $db, project_id => $program->id );
    $s->set_session_published( $db, 0 );
    return $s;
}

sub status_of ($session) {
    return $db->query( q{
        SELECT CASE WHEN bool_and(status = 'published') THEN 'published' ELSE 'draft' END
          FROM events WHERE session_resource_id = ?
    }, $session->id )->array->[0];
}

sub set_connect ($ready) {
    $db->query(
        'UPDATE registry.tenants SET stripe_connect_account_id = ?,
            stripe_charges_enabled = ?, stripe_details_submitted = ? WHERE slug = ?',
        ( $ready ? 'acct_test_gate' : undef ), $ready, $ready, 'registry' );
}

sub publish ($session) {
    $t->post_ok( "/admin/sessions/" . $session->id . "/status" => form => { status => 'published' } );
    return $t->tx->res->code;
}

# WorkflowSteps/Payment.pm already refuses to charge unless the tenant is
# stripe_connect_ready, but that is the checkout, so the first person to
# discover a tenant cannot take money is a PARENT. The same line is drawn here,
# where the tenant can still act on it.
subtest 'publishing without a stripe account is refused' => sub {
    set_connect(0);
    my $session = new_session();
    session_offer( $db, $session, price_cents => 5000 );

    is publish($session), 409, 'publishing is refused';
    $t->json_has('/action_url', 'and names where to go')
      ->json_like( '/error' => qr/Stripe Connect/, 'and why' );
    is status_of($session), 'draft', 'and the session stays a draft';
    ok !$session->on_sale($db), 'off sale';
};

subtest 'a free session publishes without Connect' => sub {
    set_connect(0);
    my $session = new_session();
    session_offer( $db, $session, price_cents => 0 );

    is publish($session), 200, 'publishing succeeds';
    is status_of($session), 'published', 'and the session is published';
};

subtest 'a session with no offer at all publishes' => sub {
    set_connect(0);
    my $session = new_session();

    is publish($session), 200, 'publishing succeeds';
};

subtest 'a priced session publishes once Connect is ready' => sub {
    set_connect(1);
    my $session = new_session();
    session_offer( $db, $session, price_cents => 5000 );

    is publish($session), 200, 'publishing succeeds';
    is status_of($session), 'published', 'and the session is published';
    ok $session->on_sale($db), 'and on sale';
};

subtest 'unpublishing a priced session is never blocked' => sub {
    set_connect(0);
    my $session = new_session();
    session_offer( $db, $session, price_cents => 5000 );
    $session->set_session_published( $db, 1 );

    $t->post_ok( "/admin/sessions/" . $session->id . "/status" => form => { status => 'draft' } );
    is $t->tx->res->code, 200,
        'a tenant whose Connect lapsed can still withdraw what is already listed';
    is status_of($session), 'draft', 'and its days are drafts';
};

subtest 'only a session can be published, with a status it knows' => sub {
    set_connect(1);
    my $session = new_session();
    $t->post_ok( "/admin/sessions/" . $session->id . "/status" => form => { status => 'weird' } )->status_is(400);
    $t->post_ok( '/admin/sessions/00000000-0000-0000-0000-000000000000/status' => form => { status => 'published' } )->status_is(404);
    my $other = Registry::DAO::Resource->create( $db, { name => 'Not a session', kind => 'finite', capacity => 4 } );
    $t->post_ok( "/admin/sessions/" . $other->id . "/status" => form => { status => 'published' } )->status_is(404, 'a resource without days is no session');
};

# A session's days can belong to several programs; "the program goes first"
# has to mean ALL of them.
subtest 'a session is not publishable while any of its programmes is draft' => sub {
    set_connect(1);    # Connect ready, so only the programme rule is in play

    my $draft_program = $dao->create( Project => {
        status => 'draft', name => 'Draft Companion Programme',
        program_type_slug => 'summer-camp', metadata => {},
    } );

    my $session = new_session();
    my ($second) = $session->session_days($db)->@[1];
    $db->update( 'events', { project_id => $draft_program->id }, { id => $second->{id} } );

    is scalar( $session->session_projects($db)->@* ), 2, 'the session reports both of its programmes';

    is publish($session), 409, 'publishing is refused while one of them is draft';
    $t->json_like( '/unpublished_programs' => qr/Draft Companion Programme/, 'and names it' );
    is status_of($session), 'draft', 'and the session really did not publish';

    $draft_program->update( $db, { status => 'published' } );
    is publish($session), 200, 'and it publishes once every programme is published';
};

done_testing;
