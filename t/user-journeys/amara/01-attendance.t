#!/usr/bin/env perl
# ABOUTME: Amara (teacher) journey: view schedule, take attendance, mark students.
# ABOUTME: Tests the teacher dashboard and attendance marking workflow at HTTP layer.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw(diag done_testing is is_deeply ok like subtest)];
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Helpers qw(authenticate_as import_all_workflows);
use Test::Registry::Helpers qw(join_tenant);
use Registry::DAO;
use Registry::DAO::User;
use Registry::DAO::Family;
use DateTime;
use Test::Registry::Sessions qw( make_session session_offer makeup_use book_child );

my $test_db = Test::Registry::DB->new;
my $dao = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

import_all_workflows($dao);

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper(dao => sub { $dao });

# --- Test Data Setup ---

my $amara = $dao->create(User => {
    username  => 'amara_teacher',
    name      => 'Amara Chen',
    email     => 'amara@tinyartempire.com',
    user_type => 'staff',
});

# A session whose second day is today, so it appears on the teacher dashboard; its first day, already
# begun, is the register Amara takes.
my $db      = $dao->db;
my $session = make_session( $db, teacher_id => $amara->id, name => "Today's Painting Class",
    days => [ DateTime->today->subtract( days => 1 )->ymd, DateTime->today->ymd ] );
my $day     = $session->session_days($db)->[0]{id};
my $version = session_offer( $db, $session,
    policies => { refund => { kind => 'none' }, use => makeup_use($db) } );

my $parent = $dao->create(User => {
    username  => 'att_parent',
    name      => 'Parent One',
    email     => 'parent1@example.com',
    user_type => 'parent',
});

my %booking;
for my $name ( 'Student Alpha', 'Student Beta' ) {
    my $child = Registry::DAO::Family->add_child($dao->db, $parent->id, {
        child_name        => $name,
        birth_date        => '2017-03-15',
        grade             => '3',
        medical_info      => {},
        emergency_contact => { name => 'Parent One', phone => '555-0001' },
    });
    $booking{$name} = book_child( $db, $session, $version, $parent->id, $child->id );
}
my ( $alpha, $beta ) = @booking{ 'Student Alpha', 'Student Beta' };

# Authenticate as Amara
join_tenant( $dao, $amara );
authenticate_as($t, $amara);

# === Amara's Teaching Journey ===

subtest 'Amara reaches her home from the teacher page' => sub {
    $t->get_ok('/teacher/')
      ->status_is(302)
      ->header_is( Location => '/admin-dashboard', 'the teacher page sends her to her home' );
    $t->get_ok('/admin-dashboard')
      ->status_is(200)
      ->element_exists('[data-home="admin-dashboard"]', 'the admin and staff home rendered')
      ->element_exists('body[data-layout="app"] header.shell-bar', 'in the shell, under its bar');
};

# The shell's bar takes her home from anywhere, and carries her home's menu;
# her registers are reached from today's classes on the home (below).
subtest 'Amara sees navigation with appropriate links' => sub {
    $t->get_ok('/admin-dashboard')
      ->status_is(200)
      ->element_exists('a.shell-brand[href="/admin-dashboard"]', 'the brand links her home')
      ->element_exists('#shell-sheet nav[aria-label="Main"] a[data-menu-entry]', "her home's menu in the bar")
      ->element_exists_not('nav.dashboard-nav', 'and no dashboard nav');
};

subtest "Amara's classes list today's register" => sub {
    my $today = $session->session_days($db)->[1]{id};
    $t->get_ok( '/admin/dashboard/todays_events?date=' . DateTime->today->ymd => { 'HX-Request' => 'true' } )
      ->status_is(200)
      ->element_exists( qq{a[href="/teacher/attendance/$today"]}, "today's class links its register" );
};

subtest 'Amara can view attendance page for an event' => sub {
    $t->get_ok("/teacher/attendance/$day")
      ->status_is(200)
      ->content_like(qr/Class Session|Attendance/, 'Attendance page rendered')
      ->element_exists('body[data-layout="app"] a.shell-brand[href="/admin-dashboard"]', 'in the shell, its brand linking her home')
      ->element_count_is('[data-entitlement-id]', 2, 'one row for each child holding a place');
};

# Marking attendance is the thing a teacher does every session. A 200 that
# recorded nothing is the failure this journey exists to catch, so each
# subtest reads the mark back out of the database.
sub recorded_mark ( $booking ) {
    my $row = $dao->db->select( 'entitlement_uses', ['mark'], { entitlement_id => $booking->id, event_id => $day } )->hash;
    return $row ? $row->{mark} : undef;
}

sub mark_each ( @pairs ) {
    $t->get_ok("/teacher/attendance/$day")->status_is(200);
    $t->post_ok( "/teacher/attendance/$day", form => { map { ( 'marks[' . $_->[0]->id . ']' => $_->[1] ) } @pairs } )
      ->status_is(200);
}

subtest 'Amara can mark student attendance' => sub {
    mark_each( [ $alpha => 'present' ], [ $beta => 'absent' ] );

    is recorded_mark($alpha), 'present', 'the present child is recorded';
    is recorded_mark($beta),  'absent',  'the absent child is recorded';
    is scalar $beta->makeup_credits($dao->db)->@*, 1, 'and the absence earned a make-up credit';
};

# A teacher correcting a mistake mid-session, which is the common case: the
# same student marked twice must end with one row, not two.
subtest 'marking a student again corrects the record rather than duplicating it' => sub {
    mark_each( [ $beta => 'present' ] );

    is recorded_mark($beta), 'present', 'the status is updated';
    my $rows = $dao->db->select( 'entitlement_uses', 'COUNT(*)',
        { entitlement_id => $beta->id, event_id => $day } )->array->[0];
    is $rows, 1, 'leaving one row for this student on this day';
    is $beta->makeup_credits($dao->db)->[0], undef, 'and the unused credit is gone';
};

# A mark the DAO does not recognise is refused and shown, not counted as marked.
subtest 'a mark that is not present or absent is refused' => sub {
    mark_each( [ $alpha => 'present' ], [ $beta => 'maybe' ] );

    $t->element_exists('.alert-error', 'the refusal is shown');
    is recorded_mark($alpha), 'present', 'the valid mark is recorded';
    is recorded_mark($beta),  'present', 'and the refused one leaves the earlier mark';
};

subtest 'staff user cannot access admin-only routes' => sub {
    $t->get_ok('/admin/domains')
      ->status_is(403, 'Staff cannot access admin-only domain management');
};
