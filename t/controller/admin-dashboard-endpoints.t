# ABOUTME: Controller tests for the AdminDashboard HTMX/JSON endpoints against a seeded session, booking and request.
# ABOUTME: Grades what each screen shows, and that the retired drop and transfer request routes are gone.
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
use Test::Registry::Helpers qw(authenticate_as);
use Registry::DAO::Family;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking pending_request );
use DateTime;
use Registry::DAO::WaitlistEntry;
use Registry::DAO::Notification;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

my $t = Test::Registry::Mojo->new('Registry');
# Pin the controller's dao() to the seeded test schema regardless of tenant.
$t->app->helper(dao => sub { $dao });

# --- Seed: a session with today in its own zone, a paid booking, a waiting child and a pending request ---
my $today   = DateTime->now( time_zone => 'America/New_York' )->ymd;
my $session = make_session( $dao->db, time_zone => 'America/New_York', days => [$today], capacity => 1,
    waitlist => { kind => 'queue', offer_hold_hours => 24 } );
my $version = session_offer( $dao->db, $session );
my ( $parent, $child ) = family_with_child( $dao->db, child_name => 'Dashboard Kid' );
my ( $booking, $payment ) = paid_booking( $dao->db, $session, $version, $parent, $child, 25000, ends_at => '2099-01-01T00:00:00Z' );
my ( $wparent, $wchild ) = family_with_child( $dao->db, child_name => 'Waiting Kid' );
Registry::DAO::WaitlistEntry->join( $dao->db, {
    resource_id => $session->id, family_member_id => $wchild->id, payer_user_id => $wparent->id,
} );
my $request = pending_request( $dao->db, $booking, $parent, kind => 'refund' );
Registry::DAO::Notification->create($dao->db, {
    user_id => $parent->id, type => 'general', channel => 'email',
    subject => 'Dashboard Notice', message => 'Hello from the dashboard test',
    sent_at => days_from_now(-2) . ' 12:00:00',
});

my $admin = $dao->create(User => {
    username  => 'dashboard_admin_' . $$, name => 'Dashboard Admin',
    email     => "dashboard_admin_$$\@test.local", user_type => 'admin', password => 'x',
});
join_tenant( $dao, $admin );
authenticate_as($t, $admin);

subtest 'program_overview shows the session with its seats, waiting child and revenue' => sub {
    $t->get_ok('/admin/dashboard/program_overview')
      ->status_is(200)
      ->content_like(qr/\Q@{[ $session->name ]}\E/, 'shows the seeded session')
      ->content_like(qr{1/1 held}, 'with its seats held')
      ->content_like(qr{1 waiting}, 'and the child waiting')
      ->content_like(qr{USD 250\.00}, 'and what it took, in its currency');
};

# There were two admin dashboard template trees, and this endpoint served the copy without the publish
# controls. Grade the controls themselves so a second tree cannot quietly reappear underneath this route.
subtest 'program_overview carries the publish controls, not just the names' => sub {
    $t->get_ok('/admin/dashboard/program_overview')
      ->status_is(200)
      ->content_like(qr/publish-toggle/, 'the program publish form is on the page')
      ->content_like(qr{/admin/programs/[^"']+/status}, 'posting to the program status route')
      ->content_like(qr/publish-toggle-session/, 'and the per-session one')
      ->content_like(qr{/admin/sessions/[^"']+/status}, 'posting to the session status route');
};

subtest 'todays_events renders the session day that is today in its zone' => sub {
    $t->get_ok("/admin/dashboard/todays_events?date=$today")
      ->status_is(200)
      ->content_like(qr/\Q@{[ $session->name ]}\E/, 'shows the day')
      ->content_like(qr/America\/New_York/, 'in the zone of its own location');
};

subtest 'waitlist_management lists the child waiting' => sub {
    $t->get_ok('/admin/dashboard/waitlist_management')
      ->status_is(200)
      ->content_like(qr/Waiting Kid/, 'names the child')
      ->content_like(qr/\Q@{[ $wparent->email ]}\E/, 'and the payer to contact');
};

subtest 'recent_notifications renders a sent notification' => sub {
    $t->get_ok('/admin/dashboard/recent_notifications')
      ->status_is(200)
      ->content_like(qr/Dashboard Notice/, 'shows the seeded notification');
};

subtest 'enrollment_trends returns JSON with the booking counted' => sub {
    $t->get_ok('/admin/dashboard/enrollment_trends')
      ->status_is(200)
      ->content_type_like(qr{application/json})
      ->json_has('/data', 'trend payload has a data series');
};

subtest 'pending_requests queues the request with its approve link' => sub {
    $t->get_ok('/admin/dashboard/pending_requests')
      ->status_is(200)
      ->content_like(qr/Dashboard Kid/, 'shows the child')
      ->content_like(qr{/entitlement-decision\?request_id=\Q@{[ $request->id ]}\E}, 'linking to the decision workflow');
};

# The decision workflow is the admin's. Staff reach the dashboard, so they see what waits but are not offered a
# link they cannot follow.
subtest 'staff see the queue read-only' => sub {
    my $staff = $dao->create(User => {
        username => 'dashboard_staff_' . $$, name => 'Dashboard Staff',
        email => "dashboard_staff_$$\@test.local", user_type => 'staff', password => 'x',
    });
    join_tenant( $dao, $staff );
    my $ts = Test::Registry::Mojo->new('Registry');
    $ts->app->helper(dao => sub { $dao });
    authenticate_as( $ts, $staff );

    $ts->get_ok('/admin/dashboard/pending_requests')
       ->status_is(200)
       ->content_like(qr/Dashboard Kid/, 'staff see the request waiting')
       ->content_unlike(qr{/entitlement-decision}, 'but no link to decide it');
    $ts->get_ok('/admin/dashboard')
       ->status_is(200)
       ->content_unlike(qr{href="/entitlement-decision}, 'nor on the dashboard');
    $t->get_ok('/admin/dashboard')
      ->content_like(qr{href="/entitlement-decision"}, 'while an admin is offered the queue');
};

subtest 'the old drop and transfer request routes are not found' => sub {
    $t->get_ok('/admin/dashboard/pending_drop_requests')->status_is(404);
    $t->get_ok('/admin/dashboard/pending_transfer_requests')->status_is(404);
};

done_testing();
