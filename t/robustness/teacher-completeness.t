#!/usr/bin/env perl
# ABOUTME: Tests for teacher dashboard completeness on entitlements.
# ABOUTME: Verifies day-mark persistence, several events per day, and who a correction is recorded under.

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Sessions qw( make_session session_offer book_child );

use Registry::DAO::Event;
use Registry::DAO::Family;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;

my $teacher1 = Test::Registry::Fixtures::create_user( $db, { username => 'tc_teacher1', name => 'Primary Teacher', user_type => 'staff', email => 'teacher1@test.com' } );
my $teacher2 = Test::Registry::Fixtures::create_user( $db, { username => 'tc_teacher2', name => 'Substitute Teacher', user_type => 'staff', email => 'teacher2@test.com' } );
my $parent   = Test::Registry::Fixtures::create_user( $db, { username => 'tc_parent', name => 'TC Parent', user_type => 'parent', email => 'tc_parent@test.com' } );
my $child    = Registry::DAO::Family->add_child( $db, $parent->id, {
    child_name => 'TC Kid', birth_date => '2018-01-01', grade => '3',
    medical_info => {}, emergency_contact => { name => 'P', phone => '555' },
} );

# Two sessions on the same day, one in the morning and one after lunch, that
# the child holds a place in. Day-marks are for classes that are on now or
# soon, so the day is tomorrow.
my $class_day = days_from_now(1);
my %event;
my %booking;
for my $slot ( [ morning => '09:00' ], [ afternoon => '13:00' ] ) {
    my ( $name, $start ) = @$slot;
    my $session = make_session( $db, teacher_id => $teacher1->id, days => [$class_day], start => $start, minutes => 180 );
    my $version = session_offer( $db, $session, policies => { refund => { kind => 'none' }, use => { kind => 'optional_attendance' } } );
    $event{$name}   = $session->session_days($db)->[0]{id};
    $booking{$name} = book_child( $db, $session, $version, $parent->id, $child->id );
}

sub mark_of ( $name ) {
    return ( $db->select( 'entitlement_uses', 'mark', { entitlement_id => $booking{$name}->id, event_id => $event{$name} } )->hash // {} )->{mark};
}

subtest 'day marks persist and update correctly' => sub {
    $booking{morning}->mark_day( $db, $event{morning}, 'present', $teacher1->id );
    is mark_of('morning'), 'present', 'the mark persisted';

    $booking{morning}->mark_day( $db, $event{morning}, 'absent', $teacher1->id );
    is mark_of('morning'), 'absent', 'and updates to absent';
    is $db->select( 'entitlement_uses', 'count(*)', { entitlement_id => $booking{morning}->id } )->array->[0], 1,
        'leaving one row for the day';
};

subtest 'multiple events same day tracked independently' => sub {
    $booking{morning}->mark_day( $db, $event{morning}, 'present', $teacher1->id );
    $booking{afternoon}->mark_day( $db, $event{afternoon}, 'absent', $teacher1->id );

    is mark_of('morning'),   'present', 'Morning: present';
    is mark_of('afternoon'), 'absent',  'Afternoon: absent (independent)';
};

subtest 'teacher sees multiple events on same day' => sub {
    my $events = Registry::DAO::Event->get_teacher_events_for_date( $db, $teacher1->id, $class_day );
    ok scalar @$events >= 2, "Teacher has 2+ events on $class_day";
    is_deeply [ map { $_->{enrolled_count} } @$events ], [ 1, 1 ], 'each counting the child holding a place in it';
};

subtest 'a correction is recorded under whoever made it' => sub {
    $booking{afternoon}->mark_day( $db, $event{afternoon}, 'present', $teacher2->id );

    is mark_of('afternoon'), 'present', 'the substitute updated the mark';
    is $db->select( 'entitlement_uses', 'recorded_by', { entitlement_id => $booking{afternoon}->id } )->hash->{recorded_by},
        $teacher2->id, 'and is the one recorded';
};

done_testing;
