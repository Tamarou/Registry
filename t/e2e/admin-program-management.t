
# Email::Sender defaults to a real SMTP transport. Nothing here delivered mail
# before message notifications were given a default of ON, so this file quietly
# had no need of the guard; now it does, and a test suite must never attempt to
# send actual email.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }
use 5.42.0;
use lib          qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw( done_testing is ok like is_deeply diag note )];
defer { done_testing };

use Registry::DAO;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Registry::DAO::WaitlistEntry;
use Registry::PriceOps::Hold;
use DateTime;
my $test_db = Test::Registry::DB->new();
my $dao = $test_db->db;

# Test complete admin/Morgan journey for program creation and management

{    # Step 1: Admin Account Setup
    my $morgan = $dao->create( User => {
        username => 'morgan',
        password => 'password123',
        email => 'morgan@afterschoolprograms.org',
        name => 'Morgan Smith',
        user_type => 'admin'
    });
    
    ok $morgan, 'Morgan admin account created';
    is $morgan->user_type, 'admin', 'Morgan has admin role';
    is $morgan->name, 'Morgan Smith', 'Morgan name correct';
}

{    # Step 2: Location Setup
    my $morgan = $dao->find( User => { email => 'morgan@afterschoolprograms.org' });
    ok $morgan, 'Morgan found by email';
    
    # Create multiple locations
    my $elementary = $dao->create( Location => { time_zone => 'America/New_York',
        name => 'Riverside Elementary',
        slug => 'riverside-elementary',
        address_info => {
            address => '456 River Road',
            capacity => 100
        },
        metadata => {
            facilities => { gymnasium => 1, computer_lab => 1, art_room => 1 }
        }
    });
    
    my $middle_school = $dao->create( Location => { time_zone => 'America/New_York',
        name => 'Valley Middle School',
        slug => 'valley-middle',
        address_info => {
            address => '789 Valley Avenue',
            capacity => 150
        },
        metadata => {
            facilities => { gymnasium => 1, computer_lab => 2, science_lab => 1 }
        }
    });
    
    ok $elementary, 'Elementary location created';
    ok $middle_school, 'Middle school location created';
    is $elementary->name, 'Riverside Elementary', 'Elementary name correct';
}


{    # Step 3: Program Type Configuration
    require Registry::DAO::ProgramType;
    
    # Use existing program types that are seeded in the database
    my $afterschool_type = Registry::DAO::ProgramType->find_by_slug($dao->db, 'afterschool');
    my $summer_type = Registry::DAO::ProgramType->find_by_slug($dao->db, 'summer-camp');
    
    ok $afterschool_type, 'After school program type found';
    ok $summer_type, 'Summer camp program type found';
    is $afterschool_type->name, 'After School Program', 'After school program type name correct';
    is $summer_type->name, 'Summer Camp', 'Summer camp program type name correct';
}

{    # Step 4: Program Creation
    my $morgan = $dao->find( User => { email => 'morgan@afterschoolprograms.org' });
    
    # Create STEM program
    my $stem_program = $dao->create( Project => {
        name => 'STEM Explorers',
        notes => 'Hands-on science, technology, engineering, and math activities',
        program_type_slug => 'afterschool',
        metadata => {
            age_range => '6-12',
            learning_objectives => [
                'Introduction to programming concepts',
                'Basic engineering principles',
                'Scientific method exploration'
            ],
            requirements => {
                grade_min => 1,
                grade_max => 6,
                special_needs_accommodation => 1
            }
        }
    });
    
    # Create Arts program
    my $arts_program = $dao->create( Project => {
        name => 'Creative Arts Workshop',
        notes => 'Explore various art mediums and creative expression',
        program_type_slug => 'afterschool',
        metadata => {
            age_range => '5-14',
            learning_objectives => [
                'Develop artistic skills',
                'Explore different art mediums',
                'Build creative confidence'
            ],
            requirements => {
                grade_min => 'K',
                grade_max => 8,
                materials_fee => 25.00
            }
        }
    });
    
    ok $stem_program, 'STEM program created';
    ok $arts_program, 'Arts program created';
    is $stem_program->name, 'STEM Explorers', 'STEM program name correct';
}

my ( %session, %version, @families, @bookings );

{    # Step 5: Session Creation and Scheduling
    my $elementary = $dao->find( Location => { slug => 'riverside-elementary' });
    my $stem_program = $dao->find( Project => { name => 'STEM Explorers' });
    my $arts_program = $dao->find( Project => { name => 'Creative Arts Workshop' });

    # Create instructors for the sessions' days
    my $alex = $dao->create( User => {
        username => 'alex.teacher',
        password => 'password123',
        email => 'alex.teacher@afterschool.org',
        name => 'Alex Thompson',
        user_type => 'staff'
    });

    my $arts_instructor = $dao->create( User => {
        username => 'sarah.artist',
        password => 'password123',
        email => 'sarah.artist@afterschool.org',
        name => 'Sarah Martinez',
        user_type => 'staff'
    });

    ok $alex, 'STEM instructor Alex created';
    ok $arts_instructor, 'Arts instructor Sarah created';

    # Twelve weeks of two meetings each. STEM began three weeks ago, so its first days can be
    # marked; Arts begins in three days, so its seats can still be offered.
    my %first = ( stem => DateTime->now( time_zone => 'UTC' )->subtract( days => 21 ),
                  arts => DateTime->now( time_zone => 'UTC' )->add( days => 3 ) );
    my $days = sub ( $which, @offsets ) {
        [ map { my $w = $_; map { $first{$which}->clone->add( weeks => $w, days => $_ )->ymd } @offsets } 0 .. 11 ];
    };
    my %use = ( refund => { kind => 'none' }, use => { kind => 'optional_attendance' } );

    # Create Fall sessions: STEM on two days a week, Arts on two others
    $session{stem} = make_session( $dao->db, name => 'STEM Explorers - Fall 2024',
        project_id => $stem_program->id, location_id => $elementary->id, teacher_id => $alex->id,
        capacity => 20, waitlist => { kind => 'queue', offer_hold_hours => 24 },
        days => $days->( stem => 0, 2 ), start => '15:00', minutes => 120 );
    $session{arts} = make_session( $dao->db, name => 'Creative Arts - Fall 2024',
        project_id => $arts_program->id, location_id => $elementary->id, teacher_id => $arts_instructor->id,
        capacity => 2, waitlist => { kind => 'queue', offer_hold_hours => 24 },
        days => $days->( arts => 1, 3 ), start => '15:00', minutes => 120 );
    $version{stem} = session_offer( $dao->db, $session{stem}, price_cents => 18000, policies => \%use );
    $version{arts} = session_offer( $dao->db, $session{arts}, price_cents => 16000, policies => \%use );

    ok $session{stem}, 'STEM fall session created';
    ok $session{arts}, 'Arts fall session created';

    is scalar $session{stem}->session_days($dao->db)->@*, 24, 'All STEM days created (12 weeks x 2 days)';
    is scalar $session{arts}->session_days($dao->db)->@*, 24, 'All Arts days created (12 weeks x 2 days)';
}

# The teachers of a session are those its days are assigned.
sub session_teachers ($session) {
    return $dao->db->query( 'SELECT DISTINCT teacher_id FROM events WHERE session_resource_id = ?', $session->id )
        ->arrays->map( sub { $_->[0] } )->to_array;
}

{    # Step 6: Staff Assignment
    my $alex = $dao->find( User => { email => 'alex.teacher@afterschool.org' });
    my $arts_instructor = $dao->find( User => { email => 'sarah.artist@afterschool.org' });

    ok $alex, 'STEM instructor found';
    ok $arts_instructor, 'Arts instructor found';

    is_deeply session_teachers( $session{stem} ), [ $alex->id ], 'STEM instructor assigned to session';
    is_deeply session_teachers( $session{arts} ), [ $arts_instructor->id ], 'Arts instructor assigned to session';
}

{    # Step 7: Booking Management
    # Create families for booking testing
    for my $i (1..25) {
        my $parent = $dao->create( User => {
            username => "parent$i",
            password => 'password123',
            email => "parent$i\@families.com",
            name => "Parent $i",
            user_type => 'parent'
        });

        my $child = $dao->create( FamilyMember => {
            family_id => $parent->id,
            child_name => "Child $i",
            birth_date => '2015-03-15',
            grade => ($i % 3 == 0) ? '1st' : (($i % 3 == 1) ? '2nd' : '3rd')
        });

        push @families, { parent => $parent, child => $child };
    }

    # Fill STEM session to capacity (20)
    for my $i (0..19) {
        my $family = $families[$i];
        push @bookings, {
            %$family,
            booking => book_child( $dao->db, $session{stem}, $version{stem}, $family->{parent}->id, $family->{child}->id ),
        };
    }

    # Add some children to STEM waitlist (session is full)
    my @waiting;
    for my $i (20..22) {
        my $family = $families[$i];
        push @waiting, Registry::DAO::WaitlistEntry->join_and_tell( $dao->db, {
            resource_id => $session{stem}->id,
            family_member_id => $family->{child}->id,
            payer_user_id => $family->{parent}->id,
        } );
    }

    is scalar @bookings, 20, 'STEM session filled to capacity';
    is $session{stem}->free_units( $dao->db ), 0, 'No seat of the STEM session is free';

    is Registry::DAO::WaitlistEntry->queued_count( $dao->db, $session{stem}->id ), 3, 'Three children on STEM waitlist';
    is Registry::DAO::WaitlistEntry->position( $dao->db, $waiting[0]->id ), 1, 'First waitlist position correct';
}

{    # Step 8: Waitlist Management and Progression
    import_all_workflows($dao);    # the offer is made through a checkout run

    # The Arts session has two seats: fill them, and a third child waits
    my @arts = map { $families[$_] } 23, 24;
    my @arts_booked = map { book_child( $dao->db, $session{arts}, $version{arts}, $_->{parent}->id, $_->{child}->id ) } @arts;
    my $family = $families[22];
    Registry::DAO::WaitlistEntry->join_and_tell( $dao->db, {
        resource_id => $session{arts}->id,
        family_member_id => $family->{child}->id,
        payer_user_id => $family->{parent}->id,
    } );

    # Simulate a cancellation
    $arts_booked[0]->end( $dao->db, 'refunded', 're_admin_e2e' );

    # Process waitlist
    my $offered_entry = Registry::DAO::WaitlistEntry->offer_next( $dao->db, $session{arts}->id );

    ok $offered_entry, 'Waitlist entry offered when spot opened';
    is $offered_entry->state, 'offered', 'First waitlist entry offered spot';
    ok $dao->db->query( 'SELECT expires_at > now() FROM holds WHERE id = ?', $offered_entry->hold_id )->array->[0],
        'Offer expiration time set in future';
    is $session{arts}->free_units( $dao->db ), 0, 'The freed seat is held for the offer, not open to anyone';

    # The family accepts and books the place: the checkout turns the held seat into the booking
    my $accepted = $offered_entry->accept( $dao->db );
    is $accepted->state, 'accepted', 'Waitlist offer accepted';

    my $hold = Registry::PriceOps::Hold->find( $dao->db, { id => $offered_entry->hold_id }, { -asc => 'id' } );
    my $new_booking = $hold->convert( $dao->db, {
        holder_family_member_id => $family->{child}->id, payer_user_id => $family->{parent}->id,
        offer_version_id => $version{arts}->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session{arts}->occurrence_window( $dao->db ) )[1],
    } );
    ok $new_booking, 'New booking created from waitlist acceptance';

    is scalar $session{arts}->held_units( $dao->db )->@*, 2, 'Session maintains capacity after waitlist progression';
}

{    # Step 9: Attendance Tracking and Notifications
    my $alex = $dao->find( User => { email => 'alex.teacher@afterschool.org' });

    my @days = $session{stem}->session_days( $dao->db )->@*;
    ok @days >= 2, "STEM session has at least 2 days (got " . scalar(@days) . ")";

    # Take attendance for the first day: the first ten bookings, a quarter of them absent
    my $attendance_count = 0;
    for my $held ( @bookings[ 0 .. 9 ] ) {
        my $status = ($attendance_count % 4 == 0) ? 'absent' : 'present'; # 25% absent rate
        $held->{booking}->mark_day( $dao->db, $days[0]{id}, $status, $alex->id );
        $attendance_count++;
    }

    ok $attendance_count >= 10, 'Attendance taken for first day';

    my %marked = map { $_->{mark} => $_->{n} } $dao->db->query(
        'SELECT mark, count(*) AS n FROM entitlement_uses WHERE event_id = ? GROUP BY mark', $days[0]{id} )->hashes->each;

    ok $marked{present} >= 7, 'Multiple students marked present';
    ok $marked{absent} >= 1, 'Some students marked absent for notification testing';
}

{    # Step 10: Payment Processing and Financial Tracking
    # Process payments for booked students
    require Registry::DAO::Payment;
    my $total_revenue = 0;
    my $payment_count = 0;

    for my $held (@bookings) {
        my $amount = ($payment_count % 3 == 0) ? 15000 : 18000; # Mix of early bird and standard

        Registry::DAO::Payment->create($dao->db, {
            user_id => $held->{parent}->id,  # the payer
            amount_cents => $amount,
            currency => 'USD',
            status => 'completed',
            stripe_payment_intent_id => "pi_test_$payment_count",
            metadata => {
                session_id => $session{stem}->id,
                entitlement_id => $held->{booking}->id
            }
        });

        $total_revenue += $amount;
        $payment_count++;
    }

    is $payment_count, 20, 'Payments processed for all booked students';
    ok $total_revenue >= 300000, 'Total revenue recorded (at least $3000)'; # 20 students x $150+ each
}

{    # Step 11: Program Communication
    my $morgan = $dao->find( User => { email => 'morgan@afterschoolprograms.org' });

    require Registry::DAO::Message;
    my $db = $dao->db;

    # Send welcome message to all STEM parents: the families whose children hold STEM places
    my $recipients = Registry::DAO::Message->recipients_for(
        $db, { scope => 'session', id => $session{stem}->id }
    );

    my @recipient_ids = map { $_->{id} } @$recipients;

    my $welcome_message = Registry::DAO::Message->send_message($dao->db, {
        sender_id => $morgan->id,
        subject => 'Welcome to STEM Explorers Fall 2024!',
        body => q{
Dear Families,

Welcome to our STEM Explorers program! We're excited to have your children join us for an amazing semester of learning.

Program Details:
- Classes: Mondays and Wednesdays, 3:00-5:00 PM
- Location: Riverside Elementary Computer Lab
- Instructor: Alex Thompson

What to bring:
- Water bottle
- Notebook and pencil
- Enthusiasm for learning!

We'll be sending regular updates about your child's progress and upcoming projects.

Best regards,
Morgan Smith
Program Director
        },
        message_type => 'announcement',
        scope => 'session',
        scope_id => $session{stem}->id
    }, \@recipient_ids, send_now => 1);

    ok $welcome_message, 'Welcome message sent to all parents';
    ok $welcome_message->is_sent, 'Message marked as sent';
    is scalar(@recipient_ids), 20, 'Message sent to all 20 families';
}

{    # Step 12: Admin Dashboard Verification
    # Verify admin can access comprehensive dashboard data
    my $dashboard_stats = $dao->db->query(q{
        SELECT
            (SELECT COUNT(*) FROM entitlements WHERE state = 'active') as active_bookings,
            (SELECT COUNT(*) FROM projects) as active_programs,
            (SELECT COUNT(*) FROM waitlist_entries WHERE state IN ('waiting', 'offered')) as waitlist_entries,
            (SELECT SUM(amount_cents) FROM payments WHERE status = 'completed') as total_revenue
    })->hash;

    ok $dashboard_stats, 'Admin dashboard data retrieved';
    ok $dashboard_stats->{active_bookings} >= 20, 'Active bookings tracked';
    ok $dashboard_stats->{active_programs} >= 2, 'Active programs tracked';
    ok $dashboard_stats->{waitlist_entries} >= 2, 'Waitlist entries tracked';
    ok $dashboard_stats->{total_revenue} >= 300000, 'Revenue tracked correctly';

    # Verify program overview data
    my $program_overview = $dao->db->query(q{
        SELECT
            p.name as program_name,
            COUNT(DISTINCT r.id) as session_count,
            COUNT(DISTINCT en.id) FILTER (WHERE en.state = 'active') as total_bookings,
            SUM(DISTINCT r.capacity) as total_capacity,
            COUNT(DISTINCT w.id) as waitlist_count
        FROM projects p
        LEFT JOIN events ev ON ev.project_id = p.id AND ev.session_resource_id IS NOT NULL
        LEFT JOIN resources r ON r.id = ev.session_resource_id
        LEFT JOIN entitlement_units u ON u.resource_id = r.id
        LEFT JOIN entitlements en ON en.id = u.entitlement_id
        LEFT JOIN waitlist_entries w ON w.resource_id = r.id AND w.state IN ('waiting', 'offered')
        GROUP BY p.id, p.name
        ORDER BY p.name
    })->hashes->to_array;

    ok @$program_overview >= 2, 'Program overview shows all programs';

    my $stem_overview = (grep { $_->{program_name} eq 'STEM Explorers' } @$program_overview)[0];
    ok $stem_overview, 'STEM program in overview';
    is $stem_overview->{total_bookings}, 20, 'STEM booking count correct';
}

{    # Step 13: End-to-End Data Integrity Verification
    # Verify complete data consistency across all systems
    my $integrity_check = $dao->db->query(q{
        SELECT
            'bookings_without_students' as check_type,
            COUNT(*) as violations
        FROM entitlements en
        LEFT JOIN family_members fm ON en.holder_family_member_id = fm.id
        WHERE en.holder_family_member_id IS NOT NULL AND fm.id IS NULL

        UNION ALL

        SELECT 'attendance_without_events', COUNT(*)
        FROM entitlement_uses eu
        LEFT JOIN events ev ON eu.event_id = ev.id
        WHERE ev.id IS NULL

        UNION ALL

        SELECT 'payments_without_users', COUNT(*)
        FROM payments p
        LEFT JOIN users u ON p.user_id = u.id
        WHERE u.id IS NULL

        UNION ALL

        SELECT 'waitlist_without_sessions', COUNT(*)
        FROM waitlist_entries w
        LEFT JOIN resources r ON w.resource_id = r.id
        WHERE r.id IS NULL

        UNION ALL

        SELECT 'session_days_without_programs', COUNT(*)
        FROM events ev
        LEFT JOIN projects p ON ev.project_id = p.id
        WHERE ev.session_resource_id IS NOT NULL AND p.id IS NULL
    })->hashes->to_array;

    for my $check (@$integrity_check) {
        if ($check->{violations} > 0) {
            diag "Data integrity violation in $check->{check_type}: $check->{violations} records";
        }
        is $check->{violations}, 0, "Data integrity check passed: $check->{check_type}";
    }

    # Verify financial consistency
    my $financial_check = $dao->db->query(q{
        SELECT
            COUNT(DISTINCT en.id) as paid_bookings,
            SUM(p.amount_cents) as total_payments,
            AVG(p.amount_cents) as average_payment
        FROM entitlements en
        JOIN payments p ON en.payer_user_id = p.user_id
        WHERE en.state = 'active' AND p.status = 'completed'
    })->hash;

    note "Financial check: paid_bookings=" . ($financial_check->{paid_bookings} || 0) .
         ", total_payments=" . ($financial_check->{total_payments} || 0);
    ok $financial_check->{paid_bookings} >= 20, 'All active bookings have payments';
    ok $financial_check->{total_payments} >= 300000, 'Total payments match expected revenue';
    ok $financial_check->{average_payment} >= 15000, 'Average payment in expected range';
}
{    # Step 14: Managing a session resource: seats, waitlist, and listing it
    require Test::Registry::Sessions;
    my $db      = $dao->db;
    my $stem    = $dao->find( Project => { name => 'STEM Explorers' } );
    my $session = Test::Registry::Sessions::make_session( $db, project_id => $stem->id, name => 'STEM Explorers - Winter', capacity => 12 );
    my $version = Test::Registry::Sessions::session_offer( $db, $session );
    my $parent  = $dao->find( User => { email => 'parent1@families.com' } );
    my $child   = $dao->find( FamilyMember => { family_id => $parent->id } );
    Test::Registry::Sessions::book_child( $db, $session, $version, $parent->id, $child->id );

    $session->update_session_settings( $db, { capacity => 15, waitlist => { kind => 'queue', offer_hold_hours => 24 } } );
    my $fresh = $dao->find( Resource => { id => $session->id } );
    is $fresh->capacity, 15, 'Morgan raised the session\'s capacity';
    is $fresh->waitlist->{kind}, 'queue', 'and gave it a waitlist';

    ok !eval { $fresh->update_session_settings( $db, { capacity => 0 } ); 1 }, 'capacity below the held seat is refused';
    is $dao->find( Resource => { id => $session->id } )->capacity, 15, 'and nothing changed';

    $session->set_session_published( $db, 0 );
    ok !$session->on_sale($db), 'withdrawn, the session is off sale';
    $session->set_session_published( $db, 1 );
    ok $session->on_sale($db), 'and listed again';
}
