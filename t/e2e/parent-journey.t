
# Email::Sender defaults to a real SMTP transport. Nothing here delivered mail
# before message notifications were given a default of ON, so this file quietly
# had no need of the guard; now it does, and a test suite must never attempt to
# send actual email.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }
use 5.42.0;
use lib          qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw( done_testing is ok like is_deeply diag cmp_ok )];
defer { done_testing };

use Registry::DAO;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Registry::DAO::WaitlistEntry;
my $test_db = Test::Registry::DB->new();
my $dao = $test_db->db;

# Test complete parent journey from discovery to booking

my ( $session, $version, $booking );
import_all_workflows($dao);    # the offer's checkout

{    # Step 1: Program Discovery
    # A teacher, and a session whose three days are past, so attendance can be taken
    my $teacher = $dao->create( User => {
        username => 'robotics.teacher',
        password => 'password123',
        email => 'robotics.teacher@afterschool.org',
        name => 'Alex Robotics',
        user_type => 'staff'
    });

    $session = make_session( $dao->db, name => 'Fall 2024 Robotics', capacity => 15,
        teacher_id => $teacher->id, days => [qw( 2020-09-07 2020-09-14 2020-09-21 )] );
    $version = session_offer( $dao->db, $session, price_cents => 25000,
        policies => { refund => { kind => 'none' }, use => { kind => 'optional_attendance' } } );

    ok $session, 'Session created with its days';
    ok $version, 'Session offered for sale';
}

{    # Step 2: Parent Account Creation
    my $parent = $dao->create( User => {
        username => 'sarah.johnson',
        email => 'sarah.johnson@email.com',
        name => 'Sarah Johnson',
        password => 'password123',
        user_type => 'parent'
    });
    
    ok $parent, 'Parent account created successfully';
    is $parent->email, 'sarah.johnson@email.com', 'Parent email correct';
    is $parent->user_type, 'parent', 'Parent user type assigned correctly';
}

{    # Step 3: Child Profile Creation
    my $parent = $dao->find( User => { email => 'sarah.johnson@email.com' });
    
    my $child = $dao->create( FamilyMember => {
        family_id => $parent->id,
        child_name => 'Emma Johnson',
        birth_date => '2015-08-15',
        grade => '3rd',
        medical_info => { allergies => ['nuts'], emergency_contact => 'John Johnson' }
    });
    
    ok $child, 'Child profile created successfully';
    is $child->child_name, 'Emma Johnson', 'Child name correct';
    is $child->grade, '3rd', 'Child grade correct';
}

{    # Step 4: Booking a place in the session
    my $parent = $dao->find( User => { email => 'sarah.johnson@email.com' });
    my $child = $dao->find( FamilyMember => { child_name => 'Emma Johnson' });

    $booking = book_child( $dao->db, $session, $version, $parent->id, $child->id );

    ok $booking, 'Child booked into session successfully';
    is $booking->holder_family_member_id, $child->id, 'Emma holds the place';
}

{    # Step 5: Payment Processing (simulate)
    my $family_member = $dao->find( FamilyMember => { id => $booking->holder_family_member_id });
    require Registry::DAO::Payment;
    my $payment = Registry::DAO::Payment->create($dao->db, {
        user_id => $family_member->family_id,
        amount_cents => 25000,
        currency => 'USD',
        status => 'completed',
        stripe_payment_intent_id => 'pi_test_12345',
        metadata => {
            session_id => $session->id,
            payment_method => 'stripe'
        }
    });

    ok $payment, 'Payment record created successfully';
    is $payment->status, 'completed', 'Payment completed successfully';
    cmp_ok $payment->amount_cents, q{==}, 25000, q{Payment amount correct};
}

{    # Step 6: Attendance Tracking Over Time
    my $parent = $dao->find( User => { email => 'sarah.johnson@email.com' });
    my @days = $session->session_days($dao->db)->@*;
    is scalar @days, 3, 'Session has three days';

    $booking->mark_day( $dao->db, $_->{id}, 'present', $parent->id ) for @days;

    my $recent = Registry::DAO::Family->recent_attendance( $dao->db, $parent->id, 100 );
    is scalar @$recent, 3, 'Attendance marked for 3 days';
}

{    # Step 7: Parent Dashboard Usage
    my $parent = $dao->find( User => { email => 'sarah.johnson@email.com' });

    my $dash = Registry::DAO::Family->dashboard( $dao->db, $parent->id );
    my ($child) = grep { $_->{name} eq 'Emma Johnson' } $dash->{children}->@*;

    ok $child && $child->{bookings}->@* >= 1, 'Parent can see bookings on dashboard';
    is $child->{bookings}[0]{session}, 'Fall 2024 Robotics', 'Session name shown correctly';
    is scalar keys $child->{bookings}[0]{marks}->%*, 3, 'Attendance shown for 3 days';
}

{    # Step 8: Message Communication
    my $parent = $dao->find( User => { email => 'sarah.johnson@email.com' });
    # Create admin user to send message
    my $admin = $dao->create( User => {
        username => 'admin',
        email => 'admin@school.edu',
        name => 'School Administrator',
        role => 'admin'
    });
    
    # Send message to parent
    require Registry::DAO::Message;
    my $message = Registry::DAO::Message->send_message($dao->db, {
        sender_id => $admin->id,
        subject => 'Welcome to Robotics Program!',
        body => 'Welcome Emma to our robotics program. Classes start next week.',
        message_type => 'announcement',
        scope => 'session',
        scope_id => $session->id
    }, [$parent->id], send_now => 1);
    
    ok $message, 'Message sent to parent successfully';
    ok $message->is_sent, 'Message marked as sent';
    
    # Parent receives and reads message
    my $parent_messages = Registry::DAO::Message->get_messages_for_parent(
        $dao->db, $parent->id
    );
    
    ok @$parent_messages >= 1, 'Parent received message';
    
    my $received_message = $parent_messages->[0];
    is $received_message->{subject}, 'Welcome to Robotics Program!', 'Message subject correct';
}

{    # Step 9: Waitlist Scenario (Different Session)
    my $parent = $dao->find( User => { email => 'sarah.johnson@email.com' });
    my $child = $dao->find( FamilyMember => { child_name => 'Emma Johnson' });

    # A full session with a queue
    my $full_session = make_session( $dao->db, name => 'Fall 2024 Advanced Art', capacity => 2,
        waitlist => { kind => 'queue', offer_hold_hours => 48 } );
    my $full_version = session_offer( $dao->db, $full_session, price_cents => 25000 );

    my $other_parent = $dao->create( User => {
        username => 'other.parent',
        email => 'other.parent@email.com',
        name => 'Other Parent',
        role => 'parent'
    });

    my @filled;
    for my $i (1..2) {
        my $other_child = $dao->create( FamilyMember => {
            family_id => $other_parent->id,
            child_name => "Child $i",
            birth_date => '2015-05-01',
            grade => '3rd'
        });
        push @filled, book_child( $dao->db, $full_session, $full_version, $other_parent->id, $other_child->id );
    }

    # Emma wants a place but the session is full -- she joins the queue
    my $waitlist_entry = Registry::DAO::WaitlistEntry->join_and_tell(
        $dao->db, { resource_id => $full_session->id, family_member_id => $child->id, payer_user_id => $parent->id }
    );

    ok $waitlist_entry, 'Child added to waitlist when session full';
    is $waitlist_entry->state, 'waiting', 'Waitlist status is waiting';

    # Step 10: Waitlist Progression -- someone drops out and the seat is offered
    $filled[0]->end( $dao->db, 'refunded', 're_parent_journey' );
    my $offered_entry = Registry::DAO::WaitlistEntry->offer_next( $dao->db, $full_session->id );

    ok $offered_entry, 'Waitlist processed when spot opened';
    is $offered_entry->state, 'offered', 'Waitlist entry status changed to offered';
    ok $offered_entry->hold_id, 'The freed seat is held for the offer';

    my $accepted = $offered_entry->accept($dao->db);
    is $accepted->state, 'accepted', 'Offer accepted by the parent';
}

{    # Step 11: Notification System Integration
    my $parent = $dao->find( User => { email => 'sarah.johnson@email.com' });
    
    # Set notification preferences
    require Registry::DAO::UserPreference;
    Registry::DAO::UserPreference->set_preference(
        $dao->db, $parent->id, 'attendance_missing', 'email', 1
    );
    
    Registry::DAO::UserPreference->set_preference(
        $dao->db, $parent->id, 'waitlist_offer', 'email', 1
    );
    
    # Verify preferences set
    my $attendance_pref = Registry::DAO::UserPreference->wants_notification(
        $dao->db, $parent->id, 'attendance_missing', 'email'
    );
    
    my $waitlist_pref = Registry::DAO::UserPreference->wants_notification(
        $dao->db, $parent->id, 'waitlist_offer', 'email'
    );
    
    ok $attendance_pref, 'Attendance notification preference set';
    ok $waitlist_pref, 'Waitlist notification preference set';
}

{    # Step 12: Complete Journey Verification
    my $parent = $dao->find( User => { email => 'sarah.johnson@email.com' });

    my $family_data = $dao->db->query(q{
        SELECT
            up.name as parent_name,
            up.email as parent_email,
            fm.child_name,
            COUNT(DISTINCT en.id) as bookings,
            COUNT(DISTINCT eu.event_id) as attendance_records,
            COUNT(DISTINCT mr.id) as messages_received,
            COUNT(DISTINCT p.id) as payments
        FROM users u
        JOIN user_profiles up ON u.id = up.user_id
        JOIN family_members fm ON u.id = fm.family_id
        LEFT JOIN entitlements en ON fm.id = en.holder_family_member_id
        LEFT JOIN entitlement_uses eu ON en.id = eu.entitlement_id
        LEFT JOIN message_recipients mr ON u.id = mr.recipient_id
        LEFT JOIN payments p ON u.id = p.user_id
        WHERE u.id = ?
        GROUP BY u.id, up.name, up.email, fm.child_name
    }, $parent->id)->hash;

    ok $family_data, 'Complete family data retrieved';
    is $family_data->{parent_name}, 'Sarah Johnson', 'Parent name preserved';
    is $family_data->{child_name}, 'Emma Johnson', 'Child name preserved';
    ok $family_data->{bookings} >= 1, 'Booking recorded';

    ok $family_data->{attendance_records} >= 3, 'Attendance records present';
    ok $family_data->{messages_received} >= 1, 'Messages received';
    ok $family_data->{payments} >= 1, 'Payment records present';

    # Referential integrity: no booking or attendance without its child, no payment without its payer
    my $orphaned_records = $dao->db->query(q{
        SELECT 'entitlements' as table_name, COUNT(*) as count
        FROM entitlements en
        LEFT JOIN family_members fm ON en.holder_family_member_id = fm.id
        WHERE fm.id IS NULL AND en.holder_family_member_id IS NOT NULL

        UNION ALL

        SELECT 'entitlement_uses', COUNT(*)
        FROM entitlement_uses eu
        LEFT JOIN entitlements en ON eu.entitlement_id = en.id
        WHERE en.id IS NULL

        UNION ALL

        SELECT 'payments', COUNT(*)
        FROM payments p
        LEFT JOIN users u ON p.user_id = u.id
        WHERE u.id IS NULL
    })->hashes->to_array;

    for my $check (@$orphaned_records) {
        is $check->{count}, 0, "No orphaned records in $check->{table_name}";
    }
}
