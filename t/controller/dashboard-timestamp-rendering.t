# ABOUTME: Regression tests that dashboard widgets render real timestamp data: the admin waitlist, and the parent's messages and days.
# ABOUTME: Postgres returns timestamps as strings, so epochs are extracted for DateTime and the parent's days are formatted in each location's zone (#217).
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw(authenticate_as import_all_workflows);
use Test::Registry::Helpers qw(join_tenant);
use Registry::DAO::Family;
use Registry::DAO::WaitlistEntry;
use Registry::PriceOps::Hold;
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Test::Registry::AdminData qw( family_with_child paid_booking );
use Registry::DAO::Message;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

import_all_workflows($dao);

my $t = Test::Registry::Mojo->new('Registry');
# Pin the controller's dao() to the seeded test schema regardless of tenant.
$t->app->helper(dao => sub { $dao });

# A second client used for the parent dashboard; authenticate_as pins the
# first user it sees for the life of the app instance, so the parent needs
# its own client distinct from the admin's.
my $tp = Test::Registry::Mojo->new('Registry');
$tp->app->helper(dao => sub { $dao });

# --- Seed an enrollment chain plus an OFFERED waitlist entry --------------
my $teacher = $dao->create(User => { username => 'ts_teacher_' . $$, user_type => 'staff' });
my $parent = $dao->create(User => {
    username => 'ts_parent_' . $$, name => 'Timestamp Parent',
    user_type => 'parent', email => "ts_$$\@example.com",
});
my $child = Registry::DAO::Family->add_child($dao->db, $parent->id, {
    child_name => 'Timestamp Kid', birth_date => '2018-01-01', grade => '3',
    medical_info => {}, emergency_contact => { name => 'P', phone => '555' },
});

# An OFFERED waitlist entry, so the template renders the offer's expiry. Postgres returns the
# timestamp as a string, which is what used to 500 (#217). One seat, held; the child joins the
# queue; the booking ends and the seat is offered.
my $session = make_session( $dao->db, days => ['2099-06-15'], capacity => 1,
    waitlist => { kind => 'queue', offer_hold_hours => 12 } );
my $price   = session_offer( $dao->db, $session );
my ($filler, $filler_child) = family_with_child( $dao->db );
my ($booking) = paid_booking( $dao->db, $session, $price, $filler, $filler_child, 10000, ends_at => '2100-01-01T00:00:00Z' );
Registry::DAO::WaitlistEntry->join( $dao->db, { resource_id => $session->id, family_member_id => $child->id, payer_user_id => $parent->id } );
$booking->end( $dao->db, 'refunded', 're_timestamp_test' );
Registry::DAO::WaitlistEntry->offer_next( $dao->db, $session->id ) or die "no offer was made\n";

# A sent message so the parent dashboard renders sent_at via from_epoch.
my $message = Registry::DAO::Message->send_message($dao->db, {
    sender_id    => $teacher->id,
    subject      => 'Timestamp Notice',
    body         => 'Hello from the timestamp test',
    message_type => 'announcement',
    scope        => 'tenant-wide',
    scope_id     => undef,
}, [ $parent->id ], send_now => 1);

# --- Admin assertions ------------------------------------------------------

my $admin = $dao->create(User => {
    username  => 'timestamp_admin_' . $$,
    name      => 'Timestamp Admin',
    email     => "timestamp_admin_$$\@test.local",
    user_type => 'admin',
    password  => 'x',
});
join_tenant( $dao, $admin );
authenticate_as($t, $admin);

subtest 'admin waitlist_management renders an offered entry (expires_at)' => sub {
    $t->get_ok('/admin/dashboard/waitlist_management?status=all')
      ->status_is(200)
      ->content_like(qr/Timestamp Kid/, 'shows the offered child')
      ->content_like(qr/Expires/, 'rendered the expires_at line via from_epoch');
};

# --- Parent assertions -----------------------------------------------------

join_tenant( $dao, $parent );
authenticate_as($tp, $parent);

subtest 'parent messages panel renders recent message (sent_at)' => sub {
    $tp->get_ok('/parent/dashboard/messages')
      ->status_is(200)
      ->content_like(qr/Timestamp Notice/, 'shows the sent message');
};

# --- A booking and an offered place in Auckland, where UTC is another day ---
my $db      = $dao->db;
my $nz      = make_session( $db, name => 'Auckland Booking', time_zone => 'Pacific/Auckland',
    days => [qw( 2027-06-07 2027-06-08 )], teacher_id => $teacher->id );
book_child( $db, $nz, session_offer( $db, $nz ), $parent->id, $child->id );

my $queue = make_session( $db, name => 'Auckland Queue', time_zone => 'Pacific/Auckland',
    waitlist => { kind => 'queue', offer_hold_hours => 12 }, teacher_id => $teacher->id );
my $workflow = $db->insert( 'workflows', { slug => 'ts-offer', name => 'Timestamp offer' }, { returning => 'id' } )->hash->{id};
my $run      = $db->insert( 'workflow_runs', { workflow_id => $workflow }, { returning => 'id' } )->hash->{id};
my $hold     = Registry::PriceOps::Hold->place( $db, {
    resource_id => $queue->id, units => 1, workflow_run_id => $run, expires_at => \"clock_timestamp() + interval '12 hours'",
} );
Registry::DAO::WaitlistEntry->join( $db, { resource_id => $queue->id, family_member_id => $child->id, payer_user_id => $parent->id } )
    ->offer( $db, $hold->id, $run );

subtest 'parent bookings panel renders a booking\'s days and an offer\'s deadline in the location\'s zone' => sub {
    $tp->get_ok('/parent/dashboard/bookings')->status_is(200)
      ->content_like(qr/Auckland Booking/, 'shows the booking')
      ->content_like(qr/2027-06-07 to 2027-06-08/, 'its days are Auckland\'s, not the 6th UTC')
      ->content_like(qr/Auckland Queue/, 'shows the offered place')
      ->content_like(qr{until [^<]*\(Pacific/Auckland\)}, 'the offer\'s deadline names the location\'s zone');
};

done_testing();
