#!/usr/bin/env perl
# ABOUTME: Jordan (business owner) journey: admin dashboard overview and navigation.
# ABOUTME: Tests that Jordan can see program stats, bookings and queued requests, and navigate to admin tools.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw(done_testing diag is ok like subtest)];
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Helpers qw(authenticate_as import_all_workflows);
use Test::Registry::Helpers qw(join_tenant);
use Registry::DAO;
use Registry::DAO::User;
use Registry::DAO::Family;
use Registry::DAO::Project;
use Registry::DAO::Entitlement;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( paid_booking pending_request );
use DateTime;

my $test_db = Test::Registry::DB->new;
my $dao = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

import_all_workflows($dao);

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper(dao => sub { $dao });

# --- Test Data Setup ---

my $jordan = $dao->create(User => {
    username  => 'jordan_owner_' . $$,
    name      => 'Jordan Rivera',
    email     => "jordan_$$\@tinyartempire.com",
    user_type => 'admin',
});

my $program = $dao->create(Project => { status => 'published',
    name              => 'Summer Art Camp',
    program_type_slug => 'summer-camp',
    metadata          => { description => 'Creative art exploration for kids' },
});

# A session running today at the studio, in the studio's own zone.
my $today   = DateTime->now( time_zone => 'America/New_York' )->ymd;
my $session = make_session( $dao->db, project_id => $program->id, name => 'Week 1 - Painting',
    time_zone => 'America/New_York', days => [$today], capacity => 16 );

# A parent with a child who has paid for a place in it.
my $parent = $dao->create(User => {
    username  => 'nancy_parent',
    name      => 'Nancy Martinez',
    email     => 'nancy@example.com',
    user_type => 'parent',
});

my $child = Registry::DAO::Family->add_child($dao->db, $parent->id, {
    child_name        => 'Liam Martinez',
    birth_date        => '2017-09-01',
    grade             => '3',
    medical_info      => {},
    emergency_contact => { name => 'Nancy', phone => '407-555-0123' },
});

my ($booking) = paid_booking( $dao->db, $session, session_offer( $dao->db, $session ), $parent, $child, 42000,
    ends_at => '2099-01-01T00:00:00Z' );

# Authenticate as Jordan
join_tenant( $dao, $jordan );
authenticate_as($t, $jordan);

# === Jordan's Dashboard Journey ===

subtest 'Jordan can access admin dashboard' => sub {
    $t->get_ok('/admin/dashboard')
      ->status_is(200)
      ->content_like(qr/Admin Dashboard/, 'Dashboard title is rendered');
};

# The dashboard renders in the shell: the bar carries the menu of Jordan's home
# (read from its metadata, each entry gated), and the Settings panel reaches the
# admin pages no menu entry fronts. The old hard-coded dashboard nav is gone.
subtest 'admin dashboard renders in the shell' => sub {
    $t->get_ok('/admin/dashboard')
      ->status_is(200)
      ->element_exists('body[data-layout="app"]', 'the shell')
      ->element_exists('header.shell-bar a.shell-brand[data-brand]', 'the bar, its brand linking home')
      ->element_exists('#shell-sheet nav[aria-label="Main"] a.shell-link[data-menu-entry]', 'the home menu in the bar')
      ->element_exists('#home-settings a[href="/admin/domains"]', 'Settings links domain management')
      ->element_exists('[data-home="admin-dashboard"]', 'the dashboard itself in the page')
      ->element_exists_not('nav.dashboard-nav', 'and no dashboard nav');
};

# What an admin opens the dashboard to find out: what is happening today.
# The suite asserted the page rendered and never that it listed anything, so it
# would have passed against a query returning nothing.
subtest "today's events lists the session running today" => sub {
    $t->get_ok("/admin/dashboard/todays_events?date=$today")
      ->status_is(200)
      ->content_like(qr/Week 1 - Painting/, 'the session running today is named');
};

subtest 'the dashboard reports the booking that exists' => sub {
    $t->get_ok('/admin/dashboard/program_overview')
      ->status_is(200)
      ->content_like(qr/Summer Art Camp/, 'the seeded program is listed')
      ->content_like(qr{1/16 held}, 'with the seat the child holds')
      ->content_like(qr/USD 420\.00/, 'and what the family paid');
};

# The admin's queue. A refund request has to appear in it, and stop appearing
# once it is decided -- a list that never empties is as useless as one that
# never fills.
subtest 'a pending request appears in the queue and leaves it when decided' => sub {
    my $request = pending_request( $dao->db, $booking, $parent, kind => 'refund' );

    $t->get_ok('/admin/dashboard/pending_requests')
      ->status_is(200)
      ->content_like(qr/Liam Martinez/, 'the child is named in the queue')
      ->content_like(qr{/entitlement-decision\?request_id=\Q${\$request->id}\E}, 'with the link that opens it');

    $request->decide( $dao->db, 'approved', $jordan->id );

    $t->get_ok('/admin/dashboard/pending_requests')
      ->status_is(200)
      ->content_unlike(qr/Liam Martinez/, 'and is gone once decided');
};

# Publishing is the admin's core action, and the only one that changes what a
# parent can see. Asserting the response alone would pass against a handler
# that answered 200 and wrote nothing.
subtest 'unpublishing a program changes the row, not just the response' => sub {
    $t->post_ok( "/admin/programs/${\$program->id}/status" => form => { status => 'draft' } )
      ->status_is(200);

    is Registry::DAO::Project->find( $dao->db, { id => $program->id } )->status,
        'draft', 'the program is now a draft';

    $t->post_ok( "/admin/programs/${\$program->id}/status" => form => { status => 'published' } )
      ->status_is(200);

    is Registry::DAO::Project->find( $dao->db, { id => $program->id } )->status,
        'published', 'and published again';
};

subtest 'a status the handler does not recognise is refused' => sub {
    $t->post_ok( "/admin/programs/${\$program->id}/status" => form => { status => 'sideways' } )
      ->status_is(400);

    is Registry::DAO::Project->find( $dao->db, { id => $program->id } )->status,
        'published', 'and the row is untouched';
};

subtest 'Jordan can navigate to program creation' => sub {
    $t->get_ok('/program-creation')
      ->status_is(200)
      ->content_like(qr/program|Program/, 'Program creation page rendered');
};

subtest 'Jordan can access template editor' => sub {
    $t->get_ok('/admin/templates')
      ->status_is(200);
};

subtest 'Jordan can access domain management' => sub {
    $t->get_ok('/admin/domains')
      ->status_is(200);
};
