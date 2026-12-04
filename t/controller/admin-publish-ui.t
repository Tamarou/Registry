#!/usr/bin/env perl
# ABOUTME: UI test for the admin dashboard publish/unpublish controls.
# ABOUTME: Each program card should expose a button that toggles status.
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
use DateTime;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

my $t = Test::Registry::Mojo->new('Registry');

my $admin = $dao->create(User => {
    username  => 'publish_ui_admin_' . $$,
    name      => 'Admin',
    email     => "publish_ui_admin_$$\@test.local",
    user_type => 'admin',
    password  => 'x',
});
join_tenant( $dao, $admin );
authenticate_as($t, $admin);

# A program with a session (a resource whose days are events), so the overview lists it. The session
# has a day today where it is, so the dashboard's 'current' range includes it.
my $program = $dao->create(Project => {
    name   => 'Draft UI Program',
    status => 'draft',
});
my $today   = DateTime->now( time_zone => 'America/New_York' )->ymd;
my $session = make_session( $dao->db, project_id => $program->id, name => 'Draft UI Session', days => [$today], capacity => 10 );

# The program_overview partial is rendered as part of the admin-dashboard
# workflow (admin-dashboard/dashboard-overview.html.ep includes it). Hit
# the full workflow page and assert the publish controls are there.
subtest 'admin dashboard program overview shows publish button for draft' => sub {
    $t->get_ok('/admin/dashboard')
      ->status_is(200)
      ->content_like(qr/Draft UI Program/, 'program listed')
      ->content_like(qr/hx-post="\/admin\/programs\/\Q@{[ $program->id ]}\E\/status"/,
                     'publish form posts to program status endpoint')
      ->content_like(qr{<input type="hidden" name="status" value="published">},
                     'draft program offers Publish action')
      ->content_like(qr/>Publish</, 'button labelled Publish');
};

subtest 'admin dashboard shows unpublish button for published program' => sub {
    $program->update($dao->db, { status => 'published' });

    $t->get_ok('/admin/dashboard')
      ->status_is(200)
      ->content_like(qr{<input type="hidden" name="status" value="draft">},
                     'published program offers Unpublish action')
      ->content_like(qr/>Unpublish</, 'button labelled Unpublish');
};

subtest 'program card lists sessions with publish toggles' => sub {
    # Add a draft session (a day that is not published) to the existing published program.
    my $draft_session = make_session( $dao->db, project_id => $program->id, name => 'Draft UI Child Session',
        days => [$today], capacity => 10 );
    $dao->db->update( 'events', { status => 'draft' }, { session_resource_id => $draft_session->id } );

    $t->get_ok('/admin/dashboard')
      ->status_is(200)
      ->content_like(qr/Draft UI Child Session/,
                     'session listed on program card')
      ->content_like(
            qr/hx-post="\/admin\/sessions\/\Q@{[ $draft_session->id ]}\E\/status"/,
            'session publish form targets session endpoint')
      ->content_like(qr{name="status" value="published"},
                     'draft session offers Publish action');

    # Flip the session to published and re-check.
    $dao->db->update( 'events', { status => 'published' }, { session_resource_id => $draft_session->id } );

    # Fetch the dashboard, find the session's form, and verify its
    # hidden status field targets 'draft' (i.e. the button unpublishes).
    $t->get_ok('/admin/dashboard')
      ->status_is(200);

    my $session_id = $draft_session->id;
    my $body       = $t->tx->res->body;
    like(
        $body,
        qr{hx-post="/admin/sessions/\Q$session_id\E/status"(?:[^<]|<(?!/form))*?<input type="hidden" name="status" value="draft">}s,
        'published session form posts status=draft (Unpublish)',
    );
};

subtest 'clicking the session toggle flips the session and the next page offers the opposite' => sub {
    my $toggle_session = make_session( $dao->db, project_id => $program->id, name => 'Clicked UI Session',
        days => [$today], capacity => 10 );
    my $id = $toggle_session->id;
    $dao->db->update( 'events', { status => 'draft' }, { session_resource_id => $id } );

    # The form as the page renders it: htmx posts its action with its hidden status.
    my $click = sub {
        $t->get_ok('/admin/dashboard')->status_is(200);
        my ($form) = $t->tx->res->body =~ m{(<form class="publish-toggle-session"\s+hx-post="/admin/sessions/\Q$id\E/status".*?</form>)}s;
        ok $form, 'the session has a toggle form' or return;
        my ($action) = $form =~ m{hx-post="([^"]+)"};
        my ($status) = $form =~ m{name="status" value="(\w+)"};
        $t->post_ok( $action => form => { status => $status } )->status_is(200)->json_is( '/status' => $status );
        return $status;
    };

    is $click->(), 'published', 'a draft session offers Publish, and clicking it publishes';
    is_deeply [ map { $_->{status} } $dao->db->select( 'events', 'status', { session_resource_id => $id } )->hashes->each ], ['published'], 'its day is published';
    is $click->(), 'draft', 'then it offers Unpublish, and clicking it withdraws the session';
    is_deeply [ map { $_->{status} } $dao->db->select( 'events', 'status', { session_resource_id => $id } )->hashes->each ], ['draft'], 'and its day is a draft again';
};

done_testing();
