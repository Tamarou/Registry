#!/usr/bin/env perl

use 5.42.0;

# Set up test email transport BEFORE loading any modules that might use Email::Sender
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test'; }

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Registry::DAO::User;
use Registry::DAO::Event;
use DateTime;
use Test::Registry::AttendanceCheck qw( plant_day );
use Registry::DAO::Notification;
use Registry::DAO::UserPreference;
use Registry::DAO::Workflow;

my $db_helper = Test::Registry::DB->new;
my $dao = $db_helper->setup_test_database;
my $db = $dao->db;

# All schemas are already deployed by Test::Registry::DB->new

# Import workflows for testing
system('carton exec ./registry workflow import registry') == 0 
    or die "Failed to import workflows for testing";

# The real attendance_check job, through Minion's own worker.
my $minion = Test::Registry::Mojo->new('Registry')->app->minion;
sub run_attendance_check {
    my $id = $minion->enqueue('attendance_check');
    $minion->perform_jobs_in_foreground( { id => $id } );
    is $minion->job($id)->info->{state}, 'finished', 'the attendance check ran';
}

# A teacher with a profile, so notifications have an address.
sub make_teacher {
    my $unique_id = time() . '_' . $$ . '_' . int(rand(999999));
    my $teacher = Registry::DAO::User->create($db, {
        username => 'teacher1_' . $unique_id,
        passhash => 'fake_hash'
    });
    $db->insert('user_profiles', {
        user_id => $teacher->id,
        email => 'teacher1_' . $unique_id . '@example.com',
        name => 'Test Teacher'
    });
    return $teacher;
}

# Ids of the events a finder returned.
sub ids ($events) { [ sort map { $_->{id} } @$events ] }

subtest 'an ended event with an unmarked holder is missing attendance' => sub {
    my $teacher = make_teacher();
    # Started ten minutes ago, ran five: it has ended.
    my $unmarked = plant_day( $db, teacher_id => $teacher->id, holders => 2 );
    $unmarked->{bookings}[0]->mark_day( $db, $unmarked->{event_id}, 'present', $teacher->id );

    my $missing = Registry::DAO::Event->find_events_missing_attendance($db);
    ok( ( grep { $_->{id} eq $unmarked->{event_id} } @$missing ), 'reported although one holder is marked' );
    my ($row) = grep { $_->{id} eq $unmarked->{event_id} } @$missing;
    is $row->{teacher_id}, $teacher->id, 'for its teacher';
    is $row->{enrolled_count}, 2, 'with the holders counted from the register';
};

subtest 'a fully marked event is not reported missing' => sub {
    my $teacher = make_teacher();
    my $marked  = plant_day( $db, teacher_id => $teacher->id, holders => 2, marked => 1 );
    my $empty   = plant_day( $db, teacher_id => $teacher->id, holders => 0 );

    my $missing = Registry::DAO::Event->find_events_missing_attendance($db);
    ok !( grep { $_->{id} eq $marked->{event_id} } @$missing ), 'every holder marked';
    ok !( grep { $_->{id} eq $empty->{event_id} } @$missing ), 'and an event with no holders has nothing to mark';
};

# Whether the missing-attendance finder reports the planted day.
sub reported ($day) { scalar grep { $_->{id} eq $day->{event_id} } Registry::DAO::Event->find_events_missing_attendance($db)->@* }

subtest 'a refunded or transferred booking is not reported unmarked' => sub {
    my $teacher = make_teacher();
    ok reported( plant_day( $db, teacher_id => $teacher->id ) ), 'a live unmarked booking is reported';
    for my $state (qw( refunded transferred )) {
        my $day = plant_day( $db, teacher_id => $teacher->id );
        $day->{bookings}[0]->end( $db, $state, 'test' );
        ok !reported($day), "a booking $state after the day began is not on the register";
    }
};

subtest "an expired booking's last day still counts" => sub {
    my $day = plant_day( $db, teacher_id => make_teacher()->id );
    $day->{bookings}[0]->end( $db, 'expired', 'ran out', DateTime->now->subtract( minutes => 5 )->iso8601 . 'Z' );
    ok reported($day), 'it held the place when the day began';
};

subtest 'a booking that records no attendance is not reported' => sub {
    my $day = plant_day( $db, teacher_id => make_teacher()->id, use => { kind => 'none' } );
    ok !reported($day), 'its use policy takes no attendance';
};

subtest "the unmarked holders are the register's unmarked rows" => sub {
    my $teacher = make_teacher();
    my $day     = plant_day( $db, teacher_id => $teacher->id, holders => 3 );
    $day->{bookings}[0]->mark_day( $db, $day->{event_id}, 'present', $teacher->id );
    my $event    = Registry::DAO::Event->find( $db, { id => $day->{event_id} } );
    my @unmarked = grep { !defined $_->{mark} } $event->roster($db)->@*;
    is scalar @unmarked, 2, 'two of the three holders have no mark';
    ok reported($day), 'so the event is reported';
    my @marked = map { $_->id } $day->{bookings}[1], $day->{bookings}[2];
    $_->mark_day( $db, $day->{event_id}, 'absent', $teacher->id ) for $day->{bookings}->@[1, 2];
    is scalar( grep { !defined $_->{mark} } $event->roster($db)->@* ), 0, 'marking the rest empties the unmarked rows';
    ok !reported($day), 'and the event is no longer reported';
};

subtest 'upcoming reminders go to the event teacher' => sub {
    my $teacher = make_teacher();
    my $soon    = plant_day( $db, teacher_id => $teacher->id, minutes_ago => -3, minutes => 60 );
    my $later   = plant_day( $db, teacher_id => $teacher->id, minutes_ago => -10, minutes => 60 );

    my $upcoming = Registry::DAO::Event->find_events_starting_soon($db);
    my ($row)    = grep { $_->{id} eq $soon->{event_id} } @$upcoming;
    ok $row, 'an event starting in three minutes is found';
    is $row->{teacher_id}, $teacher->id, 'and carries its teacher, who is the one reminded';
    ok !( grep { $_->{id} eq $later->{event_id} } @$upcoming ), 'one starting in ten is not';
};

subtest 'Job execution with notifications' => sub {
    # Clean up any existing notifications
    $db->delete('notifications', {});

    my $teacher = make_teacher();

    # Set up user preferences to allow notifications
    Registry::DAO::UserPreference->update_notification_preferences($db, $teacher->id, {
        attendance_missing => { email => 1, in_app => 1 },
        attendance_reminder => { email => 1, in_app => 1 }
    });

    plant_day( $db, teacher_id => $teacher->id );                                          # missing attendance
    plant_day( $db, teacher_id => $teacher->id, minutes_ago => -3, minutes => 60 );        # starting soon

    run_attendance_check();

    # Check that notifications were created
    my $notifications = $db->select('notifications', '*', {
        user_id => $teacher->id
    })->hashes->to_array;

    # Should have 4 notifications: 2 for missing attendance (email + in_app) + 2 for reminder (email + in_app)
    is(scalar @$notifications, 4, 'Created expected number of notifications');

    # Check notification types
    my @missing_notifications = grep { $_->{type} eq 'attendance_missing' } @$notifications;
    my @reminder_notifications = grep { $_->{type} eq 'attendance_reminder' } @$notifications;

    is(scalar @missing_notifications, 2, 'Created 2 attendance missing notifications');
    is(scalar @reminder_notifications, 2, 'Created 2 attendance reminder notifications');

    # Check channels
    my @email_notifications = grep { $_->{channel} eq 'email' } @$notifications;
    my @in_app_notifications = grep { $_->{channel} eq 'in_app' } @$notifications;

    is(scalar @email_notifications, 2, 'Created 2 email notifications');
    is(scalar @in_app_notifications, 2, 'Created 2 in-app notifications');

    # Check that in-app notifications are marked as sent
    for my $notification (@in_app_notifications) {
        ok(defined $notification->{sent_at}, 'In-app notification marked as sent');
    }
};

subtest 'Prevent duplicate reminder notifications' => sub {
    # Clean up any existing notifications
    $db->delete('notifications', {});

    my $teacher = make_teacher();
    my $event_id = plant_day( $db, teacher_id => $teacher->id, minutes_ago => -3, minutes => 60 )->{event_id};

    # Manually create a reminder notification
    Registry::DAO::Notification->create($db, {
        user_id => $teacher->id,
        type => 'attendance_reminder',
        channel => 'email',
        subject => 'Existing Reminder',
        message => 'Existing reminder message',
        metadata => { event_id => $event_id }
    });

    run_attendance_check();

    # Should still only have 1 reminder notification (no duplicates)
    my $reminder_count = $db->query(
        'SELECT count(*) FROM notifications WHERE user_id = ? AND type = ? AND metadata->>? = ?',
        $teacher->id, 'attendance_reminder', 'event_id', $event_id
    )->array->[0];

    is($reminder_count, 1, 'No duplicate reminder notifications created');
};

subtest 'One missing-attendance notification per event, however often the check runs' => sub {
    $db->delete('notifications', {});
    my $teacher = make_teacher();
    Registry::DAO::UserPreference->update_notification_preferences($db, $teacher->id, {
        attendance_missing => { email => 1, in_app => 1 },
    });
    my $event_id = plant_day( $db, teacher_id => $teacher->id )->{event_id};

    run_attendance_check() for 1 .. 3;

    my $sent = $db->query(
        q{SELECT channel, count(*) AS n FROM notifications
          WHERE user_id = ? AND type = 'attendance_missing' AND metadata->>'event_id' = ?
          GROUP BY channel},
        $teacher->id, $event_id )->hashes->to_array;
    is_deeply { map { $_->{channel} => $_->{n} } @$sent }, { email => 1, in_app => 1 },
        'one email and one in-app notice after three runs';
};

subtest 'A failed missing-attendance send is retried, a delivered one is not' => sub {
    $db->delete('notifications', {});
    my $teacher = make_teacher();
    Registry::DAO::UserPreference->update_notification_preferences($db, $teacher->id, {
        attendance_missing => { email => 1, in_app => 1 },
    });
    my $event_id = plant_day( $db, teacher_id => $teacher->id )->{event_id};
    my $count = sub ($channel) { $db->query(
        q{SELECT count(*) FROM notifications WHERE user_id = ? AND type = 'attendance_missing'
          AND metadata->>'event_id' = ? AND channel = ?}, $teacher->id, $event_id, $channel )->array->[0] };

    run_attendance_check();
    # What send_email's catch leaves behind when the transport fails.
    $db->query( q{UPDATE notifications SET sent_at = NULL, failed_at = now(), failure_reason = 'transport down'
                  WHERE user_id = ? AND type = 'attendance_missing' AND channel = 'email'}, $teacher->id );

    run_attendance_check();
    is $count->('email'),  2, 'the failed email is sent again on the next run';
    is $count->('in_app'), 1, 'the delivered in-app notice is not repeated';

    run_attendance_check();
    is $count->('email'), 2, 'and once the email is delivered it is not sent again';
};

$db_helper->cleanup_test_database;
done_testing;