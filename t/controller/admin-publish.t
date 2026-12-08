#!/usr/bin/env perl
# ABOUTME: Controller tests for admin publish/unpublish endpoints.
# ABOUTME: Admins toggle program and session publish state from the dashboard.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Registry;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw(authenticate_as);
use Test::Registry::Helpers qw(join_tenant);
use Registry::DAO::Project;
use Test::Registry::Sessions qw( make_session );
use Registry::DAO::Resource;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

my $t = Test::Registry::Mojo->new('Registry');

# Create an admin user and authenticate.
my $admin = $dao->create(User => {
    username  => 'victoria_admin',
    name      => 'Victoria',
    email     => 'victoria@test.local',
    user_type => 'admin',
    password  => 'x',
});
join_tenant( $dao, $admin );
authenticate_as($t, $admin);

# Create a draft program that Victoria is about to publish.
my $program = Test::Registry::Fixtures::create_project($dao, {
    name   => 'Draft Art Program',
    status => 'draft',
});

subtest 'admin can publish a draft program' => sub {
    $t->post_ok("/admin/programs/@{[ $program->id ]}/status" => form => {
        status => 'published',
    })->status_is(200, 'returns 200')
      ->content_like(qr/published/i, 'response confirms new status');

    my $refreshed = Registry::DAO::Project->find($dao->db, { id => $program->id });
    is( $refreshed->status, 'published', 'program is published in DB' );
};

subtest 'admin can unpublish back to draft' => sub {
    $t->post_ok("/admin/programs/@{[ $program->id ]}/status" => form => {
        status => 'draft',
    })->status_is(200, 'returns 200');

    my $refreshed = Registry::DAO::Project->find($dao->db, { id => $program->id });
    is( $refreshed->status, 'draft', 'program back to draft' );
};

subtest 'invalid status is rejected' => sub {
    $t->post_ok("/admin/programs/@{[ $program->id ]}/status" => form => {
        status => 'weird',
    })->status_is(400, 'returns 400 on invalid status');

    my $refreshed = Registry::DAO::Project->find($dao->db, { id => $program->id });
    is( $refreshed->status, 'draft', 'program status unchanged' );
};

subtest 'non-existent program returns 404' => sub {
    $t->post_ok(
        '/admin/programs/00000000-0000-0000-0000-000000000000/status' => form => {
            status => 'published',
        }
    )->status_is(404, 'returns 404 for unknown id');
};

sub days_status ($session) {
    my %seen = map { $_->{status} => 1 }
        $dao->db->select( 'events', 'status', { session_resource_id => $session->id } )->hashes->each;
    return join ',', sort keys %seen;
}

subtest 'session publish toggle' => sub {
    # A session resource must belong to a published program before it can be
    # published itself; publishing flips every one of its days.
    my $published_program = Registry::DAO::Project->create($dao->db, {
        name => 'Parent Program', status => 'published',
    });
    my $session = make_session( $dao->db, project_id => $published_program->id );
    $session->set_session_published( $dao->db, 0 );
    is( days_status($session), 'draft', 'the session starts as a draft' );

    $t->post_ok("/admin/sessions/@{[ $session->id ]}/status" => form => {
        status => 'published',
    })->status_is(200, 'session status update returns 200')
      ->json_is('/status' => 'published');
    is( days_status($session), 'published', 'every day is published' );

    $t->post_ok("/admin/sessions/@{[ $session->id ]}/status" => form => {
        status => 'draft',
    })->status_is(200);
    is( days_status($session), 'draft', 'and unpublishing makes every day a draft' );
};

subtest 'cannot publish a session under a draft program' => sub {
    my $draft_program = Registry::DAO::Project->create($dao->db, {
        name => 'Not-Yet-Public Program', status => 'draft',
    });
    my $session = make_session( $dao->db, project_id => $draft_program->id );
    $session->set_session_published( $dao->db, 0 );

    $t->post_ok("/admin/sessions/@{[ $session->id ]}/status" => form => {
        status => 'published',
    })->status_is(409, 'returns 409 Conflict')
      ->content_like(qr/parent program must be published/i,
                     'error message names the reason');

    is( days_status($session), 'draft', 'session remains draft' );
};

subtest 'unauthenticated users cannot toggle status' => sub {
    my $anon = Test::Registry::Mojo->new('Registry');

    $anon->post_ok("/admin/programs/@{[ $program->id ]}/status" => form => {
        status => 'published',
    });

    # Either 302 redirect to login or 401/403 -- whichever the app does.
    my $code = $anon->tx->res->code;
    ok( $code == 302 || $code == 401 || $code == 403,
        "unauthenticated request is rejected (got $code)" );
};

done_testing();
