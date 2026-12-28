#!/usr/bin/env perl
# ABOUTME: Controller tests for the teacher dashboard at the HTTP layer.
# ABOUTME: Tests dashboard rendering, attendance endpoint, and event lookup.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers;
use Test::Registry::Helpers qw(join_tenant);
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer book_child );

use Registry::DAO qw(Workflow);
use Registry::DAO::User;
use Registry::DAO::Family;
use Registry::DAO::MagicLinkToken;
use Mojo::Home;
use YAML::XS qw(Load);
use DateTime;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

# Import workflows
my @files = Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
for my $file (@files) {
    next if Load($file->slurp)->{draft};
    Workflow->from_yaml($dao, $file->slurp);
}

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper(dao => sub { $dao });

# --- Test Data Setup ---

my $teacher = $dao->create(User => {
    username => 'ms_rivera', name => 'Ms Rivera',
    user_type => 'staff', email => 'rivera@test.com',
});
join_tenant( $dao, $teacher );

my $parent = $dao->create(User => {
    username => 'rivera_parent', name => 'Rivera Parent',
    user_type => 'parent', email => 'rivera_parent@test.com',
});

# A session whose first day is today, with two children holding places in it.
my $db      = $dao->db;
my $session = make_session( $db, teacher_id => $teacher->id,
    days => [ DateTime->today->subtract( days => 1 )->ymd, DateTime->today->ymd ] );
my ($yesterday, $event) = $session->session_days($db)->@*;
my $version = session_offer( $db, $session,
    policies => { refund => { kind => 'none' }, use => { kind => 'optional_attendance' } } );
for my $name (qw( Ada Bo )) {
    my $child = Registry::DAO::Family->add_child( $db, $parent->id, {
        child_name => $name, birth_date => '2018-01-01', grade => '3',
        medical_info => {}, emergency_contact => { name => 'Rivera Parent', phone => '555' },
    } );
    book_child( $db, $session, $version, $parent->id, $child->id );
}

# Authenticate as teacher via magic link
my (undef, $teacher_token) = Registry::DAO::MagicLinkToken->generate($dao->db, {
    user_id    => $teacher->id,
    purpose    => 'login',
    expires_in => 24,
});

$t->get_ok("/auth/magic/$teacher_token")->status_is(200);
$t->post_ok("/auth/magic/$teacher_token/complete")->status_is(302);

# ============================================================
# Test 1: GET /teacher/ lands on the home, whose events panel links the register
# ============================================================
subtest 'GET /teacher/ lands on the home with today\'s register' => sub {
    $t->get_ok('/teacher/')->status_is(302)->header_is( Location => '/admin-dashboard', 'the teacher page is the home now' );
    $t->get_ok('/admin-dashboard')->status_is(200)
      ->element_exists( '[data-home-panel="todays_events"][hx-get="/admin/dashboard/todays_events"]', 'with the events panel' );

    $t->get_ok( '/admin/dashboard/todays_events?date=' . DateTime->today->ymd => { 'HX-Request' => 'true' } )->status_is(200);
    $t->content_unlike(qr/Internal Server Error/, 'No server error');
    $t->element_exists( 'a[href="/teacher/attendance/' . $event->{id} . '"]', "today's day links to its register" );
    $t->content_like(qr{\b2/12 enrolled}, 'and counts the children holding places, not enrollments');
};

# ============================================================
# Test 2: GET /teacher/attendance/:event_id lists the roster
# ============================================================
subtest 'GET /teacher/attendance/:event_id lists the roster' => sub {
    $t->get_ok("/teacher/attendance/$yesterday->{id}")->status_is(200)
      ->text_like( 'title', qr/^Take Attendance/ )
      ->element_count_is( '[data-entitlement-id]', 2 );
};

# ============================================================
# Test 3: GET for nonexistent event returns 404
# ============================================================
subtest 'GET attendance for nonexistent event returns 404' => sub {
    $t->get_ok('/teacher/attendance/00000000-0000-0000-0000-000000000000')
      ->status_is(404);
};

# ============================================================
# Test 4: Unauthenticated access denied
# ============================================================
subtest 'unauthenticated access denied' => sub {
    # Create a fresh Test::Mojo without auth
    my $t2 = Test::Registry::Mojo->new('Registry');
    $t2->app->helper(dao => sub { $dao });

    $t2->get_ok('/teacher/');
    my $status = $t2->tx->res->code;
    ok($status == 302 || $status == 401, "Unauthenticated GET returns $status (redirect or 401)");
};

done_testing;
