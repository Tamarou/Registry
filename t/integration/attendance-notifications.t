#!/usr/bin/env perl

use 5.42.0;

# Set up test email transport BEFORE loading any modules that might use Email::Sender
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test'; }

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Registry::DAO::User;
use Registry::DAO::Notification;
use Registry::DAO::UserPreference;
use Test::Registry::AttendanceCheck qw( plant_day );

my $db_helper = Test::Registry::DB->new;
my $dao = $db_helper->setup_test_database;
my $db = $dao->db;

# Deploy all necessary schemas
$db_helper->deploy_sqitch_changes([
    'events-and-sessions',
    'attendance-tracking', 
    'notifications-and-preferences',
    'summer-camp-module'
]);

# The real attendance_check job, through Minion's own worker.
my $app = Test::Registry::Mojo->new('Registry')->app;
$app->import_workflows;    # attendance_check runs the attendance-check workflow
my $minion = $app->minion;
sub run_attendance_check {
    my $id = $minion->enqueue('attendance_check');
    $minion->perform_jobs_in_foreground( { id => $id } );
    is $minion->job($id)->info->{state}, 'finished', 'the attendance check ran';
}

subtest 'End-to-end attendance notification workflow' => sub {
    # Clean up any existing data
    $db->delete('notifications', {});
    
    # Create test users
    my $teacher1 = Registry::DAO::User->create($db, {
        username => 'teacher1',
        passhash => 'fake_hash'
    });
    
    $db->insert('user_profiles', {
        user_id => $teacher1->id,
        email => 'teacher1@example.com',
        name => 'Ms. Smith'
    });

    my $teacher2 = Registry::DAO::User->create($db, {
        username => 'teacher2',
        passhash => 'fake_hash'
    });
    
    $db->insert('user_profiles', {
        user_id => $teacher2->id,
        email => 'teacher2@example.com',
        name => 'Mr. Johnson'
    });

    # Set up notification preferences
    # Teacher1: wants all notifications via email and in-app
    Registry::DAO::UserPreference->update_notification_preferences($db, $teacher1->id, {
        attendance_missing => { email => 1, in_app => 1 },
        attendance_reminder => { email => 1, in_app => 1 }
    });

    # Teacher2: only wants in-app notifications
    Registry::DAO::UserPreference->update_notification_preferences($db, $teacher2->id, {
        attendance_missing => { email => 0, in_app => 1 },
        attendance_reminder => { email => 0, in_app => 1 }
    });

    # Scenario 1: an event that started 10 minutes ago and ended, one holder unmarked
    plant_day( $db, teacher_id => $teacher1->id, title => 'Math Tutoring - Morning Session' );

    # Scenario 2: an event starting in 3 minutes (should get reminder)
    plant_day( $db, teacher_id => $teacher2->id, minutes_ago => -3, minutes => 60, title => 'Art Workshop - Afternoon Session' );

    # Scenario 3: an event that started 5 minutes ago and every holder is marked
    plant_day( $db, teacher_id => $teacher1->id, minutes_ago => 5, minutes => 2, marked => 1, title => 'Math Tutoring - Completed Session' );

    run_attendance_check();

    # Verify email notifications were created and sent successfully
    my $email_notifications = $db->select('notifications', 'count(*)', {
        channel => 'email',
        'sent_at' => { '!=' => undef }
    })->array->[0];
    
    is($email_notifications, 1, 'One email notification was created and marked as sent');
    
    # Verify no email notifications failed
    my $failed_emails = $db->select('notifications', 'count(*)', {
        channel => 'email',
        'failed_at' => { '!=' => undef }
    })->array->[0];
    
    is($failed_emails, 0, 'No email notifications failed');

    # Verify notifications were created correctly
    my $all_notifications = $db->select('notifications', '*', {}, { -asc => ['user_id', 'type', 'channel'] })->hashes->to_array;

    # Should have:
    # - 2 notifications for teacher1 (missing attendance: email + in_app)
    # - 1 notification for teacher2 (reminder: in_app only)
    is(scalar @$all_notifications, 3, 'Created expected number of notifications');

    # Check teacher1's notifications (missing attendance)
    my @teacher1_notifications = grep { $_->{user_id} eq $teacher1->id } @$all_notifications;
    is(scalar @teacher1_notifications, 2, 'Teacher1 received 2 notifications');

    my ($teacher1_email) = grep { $_->{channel} eq 'email' } @teacher1_notifications;
    my ($teacher1_in_app) = grep { $_->{channel} eq 'in_app' } @teacher1_notifications;

    ok($teacher1_email, 'Teacher1 received email notification');
    ok($teacher1_in_app, 'Teacher1 received in-app notification');

    is($teacher1_email->{type}, 'attendance_missing', 'Email notification has correct type');
    is($teacher1_in_app->{type}, 'attendance_missing', 'In-app notification has correct type');

    like($teacher1_email->{subject}, qr/Attendance Missing/, 'Email subject contains "Attendance Missing"');
    like($teacher1_email->{message}, qr/Math Tutoring - Morning Session/, 'Email message contains event title');

    # Check that in-app notification is marked as sent
    ok(defined $teacher1_in_app->{sent_at}, 'In-app notification marked as sent');

    # Check teacher2's notification (reminder)
    my @teacher2_notifications = grep { $_->{user_id} eq $teacher2->id } @$all_notifications;
    is(scalar @teacher2_notifications, 1, 'Teacher2 received 1 notification');

    my $teacher2_notification = $teacher2_notifications[0];
    is($teacher2_notification->{channel}, 'in_app', 'Teacher2 received only in-app notification');
    is($teacher2_notification->{type}, 'attendance_reminder', 'Notification has correct type');
    like($teacher2_notification->{subject}, qr/Attendance Reminder/, 'Subject contains "Attendance Reminder"');
    like($teacher2_notification->{message}, qr/Art Workshop - Afternoon Session/, 'Message contains event title');

    # Test notification methods
    my $notification_obj = Registry::DAO::Notification->new(%$teacher1_in_app);
    ok($notification_obj->is_sent, 'Notification correctly identified as sent');
    ok($notification_obj->is_attendance_notification, 'Notification correctly identified as attendance notification');
    
    done_testing();
};

subtest 'Notification preferences respected' => sub {
    # Clean up
    $db->delete('notifications', {});
    
    # Create a teacher who doesn't want any notifications
    my $teacher_no_notif = Registry::DAO::User->create($db, {
        username => 'teacher_no_notif',
        passhash => 'fake_hash'
    });
    
    $db->insert('user_profiles', {
        user_id => $teacher_no_notif->id,
        email => 'no_notif@example.com',
        name => 'Ms. Quiet'
    });

    # Set preferences to disable all notifications
    Registry::DAO::UserPreference->update_notification_preferences($db, $teacher_no_notif->id, {
        attendance_missing => { email => 0, in_app => 0 },
        attendance_reminder => { email => 0, in_app => 0 }
    });

    plant_day( $db, teacher_id => $teacher_no_notif->id, title => 'Silent Study Session' );

    run_attendance_check();

    # Verify no notifications were created
    my $notification_count = $db->select('notifications', 'count(*)', {
        user_id => $teacher_no_notif->id
    })->array->[0];

    is($notification_count, 0, 'No notifications created when teacher has disabled them');
    
    done_testing();
};

subtest 'Duplicate prevention' => sub {
    # Clean up
    $db->delete('notifications', {});
    
    # Create teacher and basic infrastructure 
    my $teacher = Registry::DAO::User->create($db, {
        username => 'teacher_dup_test',
        passhash => 'fake_hash'
    });
    
    $db->insert('user_profiles', {
        user_id => $teacher->id,
        email => 'dup_test@example.com',
        name => 'Ms. DupTest'
    });

    my $event_id = plant_day( $db, teacher_id => $teacher->id, minutes_ago => -3, minutes => 60, title => 'Dup Test Event' )->{event_id};

    # Manually create a reminder notification first
    Registry::DAO::Notification->create($db, {
        user_id => $teacher->id,
        type => 'attendance_reminder',
        channel => 'email',
        subject => 'Manual Reminder',
        message => 'Manually created reminder',
        metadata => { event_id => $event_id }
    });

    run_attendance_check();

    # Should only have 1 reminder notification (no duplicates)
    my $reminder_count = $db->query(
        'SELECT count(*) FROM notifications WHERE user_id = ? AND type = ? AND metadata->>? = ?',
        $teacher->id, 'attendance_reminder', 'event_id', $event_id
    )->array->[0];

    is($reminder_count, 1, 'Duplicate reminder notifications prevented');
    
    done_testing();
};

$db_helper->cleanup_test_database;
done_testing;