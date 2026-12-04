# ABOUTME: Tests MVP §6 -- a parent can see how many meetings their child attended.
# ABOUTME: The marks a parent reads distinguish present from absent and from unmarked, and one child's marks are not another's.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer book_child );

use Registry::DAO::Attendance;
use Registry::DAO::Family;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;

my $teacher = Test::Registry::Fixtures::create_user( $db, { username => 'attend_teacher' } );
my $parent  = Test::Registry::Fixtures::create_user( $db, { username => 'attend_parent' } );
my $child   = Registry::DAO::Family->add_child( $db, $parent->id, { child_name => 'Attending Kid', birth_date => '2018-01-01', grade => '3' } );
my $sibling = Registry::DAO::Family->add_child( $db, $parent->id, { child_name => 'Other Kid', birth_date => '2017-01-01', grade => '4' } );

# Three meetings, which is what makes a count meaningful: a fraction cannot be
# checked against a session that meets once. Past, so absences can be marked.
my $session = make_session( $db, name => 'Attend Week', days => [qw( 2020-06-15 2020-06-16 2020-06-17 )], teacher_id => $teacher->id );
my $version = session_offer( $db, $session, policies => { refund => { kind => 'none' }, use => { kind => 'optional_attendance' } } );
my $mine    = book_child( $db, $session, $version, $parent->id, $child->id );
my $theirs  = book_child( $db, $session, $version, $parent->id, $sibling->id );
my @days    = $session->session_days($db)->@*;

sub row () {
    my $dash = Registry::DAO::Family->dashboard( $db, $parent->id );
    my ($kid) = grep { $_->{name} eq 'Attending Kid' } $dash->{children}->@*;
    return ( $kid->{bookings}[0], $dash->{stats} );
}

subtest 'before any attendance is taken the parent sees none of three' => sub {
    my ($row) = row();
    ok $row, 'the booking is on the parent dashboard';
    is_deeply $row->{marks}, {}, 'no day is marked';
    is $row->{session}, 'Attend Week', 'named for the session';
    is_deeply Registry::DAO::Attendance->get_recent_for_parent( $db, $parent->id ), [], 'and there is no recent attendance';
};

subtest 'a present mark and an absent one are told apart' => sub {
    $mine->mark_day( $db, $days[0]{id}, 'present', $teacher->id );
    $mine->mark_day( $db, $days[1]{id}, 'absent',  $teacher->id );
    my ( $row, $stats ) = row();
    is_deeply $row->{marks}, { '2020-06-15' => 'present', '2020-06-16' => 'absent' }, 'two of the three are recorded';
    is $stats->{attendance_rate}, 50, 'one of the two recorded is attendance -- an absence is a record, not an attendance';
};

subtest 'attendance for another child does not count towards this one' => sub {
    $theirs->mark_day( $db, $days[2]{id}, 'present', $teacher->id );
    my ($row) = row();
    is_deeply $row->{marks}, { '2020-06-15' => 'present', '2020-06-16' => 'absent' },
        'the sibling being present at the third meeting is not this child attending';
};

subtest 'a full house reads three of three' => sub {
    $mine->mark_day( $db, $days[1]{id}, 'present', $teacher->id );
    $mine->mark_day( $db, $days[2]{id}, 'present', $teacher->id );
    my ( $row, $stats ) = row();
    is scalar keys $row->{marks}->%*, 3, 'all three counted';
    is $stats->{attendance_rate}, 100, 'every recorded day attended';
};

subtest 'the recent marks name the child and the day in the location\'s zone' => sub {
    my $recent = Registry::DAO::Attendance->get_recent_for_parent( $db, $parent->id, 100 );
    is scalar @$recent, 4, 'one for each mark taken, both children';
    my @mine = grep { $_->{child_name} eq 'Attending Kid' } @$recent;
    is scalar @mine, 3, 'three of them this child\'s';
    is_deeply [ sort map { $_->{status} } @mine ], [qw( present present present )], 'present';
    like $mine[0]{event_time}, qr/\AJun 1[567], 09:00 AM\z/, 'the day at its 09:00 in New York';
};

done_testing;
