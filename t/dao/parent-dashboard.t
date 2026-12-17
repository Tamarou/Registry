#!/usr/bin/env perl
# ABOUTME: Family->dashboard: each child's bookings, payments owed, past due pay link, day marks, make-up credits and waitlist places.
# ABOUTME: Covers only entitlements the parent pays for and children of the parent's family; times are the location's.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::Sessions qw( make_session session_offer makeup_use book_child );
use DateTime;
use DBI::Profile;
use Registry::DAO::Entitlement;
use Registry::DAO::Family;
use Registry::DAO::FamilyMember;
use Registry::DAO::Payment;
use Registry::DAO::WaitlistEntry;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my $made = 0;

sub parent ( $name = 'dash-parent' ) {
    return Test::Registry::Fixtures::create_user( $db, { username => $name . '-' . ++$made . "-$$" } );
}

sub child ( $parent, $name ) {
    return Registry::DAO::Family->add_child( $db, $parent->id, {
        child_name => $name, birth_date => '2018-01-01', grade => '3',
        medical_info => {}, emergency_contact => { name => 'P', phone => '555' },
    } );
}

sub kid ( $dash, $name ) { ( grep { $_->{name} eq $name } $dash->{children}->@* )[0] }

my $teacher = parent('dash-teacher');
my $mum     = parent();
my $ben     = child( $mum, 'Ben Absent' );
my $cy      = child( $mum, 'Cy Waiting' );
child( $mum, 'Di Nothing' );

# Ana pays in three instalments, two of them still to come; the first failed.
my $ic = instalment_checkout( $db, parent => $mum->id );
$db->update( 'family_members', { child_name => 'Ana Instalments' }, { id => $ic->{entitlement}->holder_family_member_id } );
for my $seq ( 2, 3 ) {
    Registry::DAO::Payment->create( $db, {
        user_id => $mum->id, amount_cents => 3333, status => $seq == 2 ? 'failed' : 'pending',
        entitlement_id => $ic->{entitlement}->id, instalment_seq => $seq, instalment_count => 3,
        due_date => $seq == 2 ? '2029-05-01' : '2029-06-01',
    } );
}
$ic->{entitlement}->mark_past_due( $db, 'in_ana_2' );

# Ben's three days are over; he was absent on the first, present on the second, unmarked on the third.
my $past    = make_session( $db, days => [qw( 2020-06-01 2020-06-02 2020-06-03 )], teacher_id => $teacher->id );
my $version = session_offer( $db, $past, policies => { refund => { kind => 'none' }, use => makeup_use($db) } );
my $ben_e   = book_child( $db, $past, $version, $mum->id, $ben->id );
my ( $d1, $d2 ) = $past->session_days($db)->@*;
$ben_e->mark_day( $db, $d1->{id}, 'absent',  $teacher->id );
$ben_e->mark_day( $db, $d2->{id}, 'present', $teacher->id );

# Cy waits for a session in Auckland, second in line behind another family's child.
my $queue = make_session( $db, time_zone => 'Pacific/Auckland', waitlist => { kind => 'queue', offer_hold_hours => 24 },
    teacher_id => $teacher->id );
my $other  = parent('dash-other');
my $theirs = child( $other, 'Other Kid' );
Registry::DAO::WaitlistEntry->join( $db, { resource_id => $queue->id, family_member_id => $theirs->id, payer_user_id => $other->id } );
Registry::DAO::WaitlistEntry->join( $db, { resource_id => $queue->id, family_member_id => $cy->id, payer_user_id => $mum->id } );

my $dash = Registry::DAO::Family->dashboard( $db, $mum->id );

subtest 'a past due instalment booking shows its pay link' => sub {
    is_deeply [ map { $_->{name} } $dash->{children}->@* ],
        [ 'Ana Instalments', 'Ben Absent', 'Cy Waiting', 'Di Nothing' ], 'every child of the family, by name';
    is_deeply Registry::DAO::Family->past_due_invoice_ids( $db, $mum->id ), ['in_ana_2'], 'the invoices to ask Stripe about';

    my $with = Registry::DAO::Family->dashboard( $db, $mum->id, { in_ana_2 => 'https://invoice.stripe.com/i/ana' } );
    my ($booking) = kid( $with, 'Ana Instalments' )->{bookings}->@*;
    is $booking->{entitlement_id}, $ic->{entitlement}->id, 'the booking';
    is $booking->{state}, 'active', 'still active';
    is $booking->{past_due}{invoice_url}, 'https://invoice.stripe.com/i/ana', 'the pay link Stripe gave';
    ok $booking->{past_due}{since}, 'past due since a date';

    my ($without) = kid( $dash, 'Ana Instalments' )->{bookings}->@*;
    ok $without->{past_due}, 'past due without a link';
    is $without->{past_due}{invoice_url}, undef, 'and no link when Stripe was not asked';

    is $booking->{plan}{paid_cents}, $ic->{line}{share_cents}, 'paid so far is the first share';
    is_deeply [ map { @$_{qw( due_date amount_cents status )} } $booking->{plan}{owed}->@* ],
        [ '2029-05-01', 3333, 'failed', '2029-06-01', 3333, 'pending' ], 'the payments still owed, earliest first';
    is $booking->{session}, $ic->{session}->name, 'the session named';
    ok length $booking->{offer}, 'the offer named';
    is $booking->{first_day}, '2029-06-04', 'first day';
    is $booking->{last_day},  '2029-06-05', 'last day';
};

subtest 'an absence shows in the marks' => sub {
    my ($booking) = kid( $dash, 'Ben Absent' )->{bookings}->@*;
    is_deeply $booking->{marks}, { '2020-06-01' => 'absent', '2020-06-02' => 'present' }, 'a mark for each marked day, by date';
    is $booking->{makeup_credits}, 1, 'the absence earned a make-up credit';
    is $booking->{past_due}, undef, 'not past due';
    is_deeply $booking->{plan}{owed}, [], 'nothing owed';
};

subtest 'the waitlist position is shown' => sub {
    my $waiting = kid( $dash, 'Cy Waiting' )->{waitlist};
    is scalar @$waiting, 1, 'one place in line';
    is $waiting->[0]{session}, $queue->name, 'for the session';
    is $waiting->[0]{position}, 2, 'second, behind the other family';
    is_deeply kid( $dash, 'Cy Waiting' )->{bookings}, [], 'no booking yet';
    is_deeply kid( $dash, 'Di Nothing' )->{waitlist}, [], 'a child in no line has none';
};

subtest 'days are the location\'s, not UTC' => sub {
    my $nz = make_session( $db, time_zone => 'Pacific/Auckland', days => [qw( 2027-06-07 2027-06-08 )], teacher_id => $teacher->id );
    my $e  = book_child( $db, $nz, session_offer( $db, $nz ), $mum->id, $cy->id );
    my ($booking) = grep { $_->{entitlement_id} eq $e->id }
        kid( Registry::DAO::Family->dashboard( $db, $mum->id ), 'Cy Waiting' )->{bookings}->@*;
    is $booking->{first_day}, '2027-06-07', '09:00 in Auckland is the 6th in UTC; the parent sees the 7th';
    is $booking->{last_day},  '2027-06-08', 'last day';
};

subtest 'a past due booking shows when its place ends' => sub {
    my $grace = instalment_checkout( $db, parent => $mum->id, missed_payment => { kind => 'grace', days => 5 } );
    $grace->{entitlement}->mark_past_due( $db, 'in_grace_1' );
    my $dash = Registry::DAO::Family->dashboard( $db, $mum->id );
    my ($booking) = grep { $_->{entitlement_id} eq $grace->{entitlement}->id }
        map { $_->{bookings}->@* } $dash->{children}->@*;
    my $due  = DateTime->now( time_zone => 'America/New_York' )->add( days => 6 );
    my $ends = join ' ', $due->month_name, $due->day . ',', $due->year;
    is $booking->{past_due}{ends_on}, $ends, 'five days of grace, from today, in the location\'s zone';

    my ($keeps) = kid( $dash, 'Ana Instalments' )->{bookings}->@*;
    is $keeps->{past_due}{ends_on}, undef, 'a booking that is kept while owing has no end date';
};

subtest 'paid so far counts a transferred booking\'s whole chain, as paid_cents does' => sub {
    my $kid     = child( $mum, 'Eve Moved' );
    my $session = make_session( $db, teacher_id => $teacher->id );
    my $offer   = session_offer( $db, $session );
    my $paid    = sub ($cents) { Registry::DAO::Payment->create( $db, {
        user_id => $mum->id, amount_cents => $cents, status => 'completed', stripe_payment_intent_id => 'pi_dash_' . ++$made . "_$$" } ) };
    my $first = $paid->(4000);
    my $old   = Registry::DAO::Entitlement->grant( $db, {
        holder_family_member_id => $kid->id, payer_user_id => $mum->id, offer_version_id => $offer->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($db) )[1], resource_id => $session->id, units => 1,
        payment_id => $first->id, payment_share_cents => 4000 } );
    my $second = $paid->(1500);
    my $new    = Registry::DAO::Entitlement->grant( $db, {
        holder_family_member_id => $kid->id, payer_user_id => $mum->id, offer_version_id => $offer->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($db) )[1], resource_id => $session->id, units => 1,
        payment_id => $second->id, payment_share_cents => 1500, transferred_from_entitlement_id => $old->id } );
    $old->end_transferred( $db, $new->id );

    my ($booking) = kid( Registry::DAO::Family->dashboard( $db, $mum->id ), 'Eve Moved' )->{bookings}->@*;
    is $booking->{entitlement_id}, $new->id, 'only the current booking is listed';
    is $booking->{plan}{paid_cents}, 5500, 'it shows what the chain paid';
    is $booking->{plan}{paid_cents}, $new->paid_cents($db), 'which is what paid_cents says';
};

subtest 'paid so far over a change with a fee, an instalment, a refund and a failed payment' => sub {
    my $mum = parent();
    my $eve = child( $mum, 'Eve' );
    my $fay = child( $mum, 'Fay' );
    my $session = make_session( $db, teacher_id => $teacher->id );
    my $offer   = session_offer( $db, $session );
    my $paid = sub ( $cents, %more ) {
        Registry::DAO::Payment->create( $db, { user_id => $mum->id, amount_cents => $cents, status => 'completed',
            stripe_payment_intent_id => 'pi_paid_' . ++$made . "_$$", %more } );
    };
    my %grant = ( payer_user_id => $mum->id, offer_version_id => $offer->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($db) )[1],
        resource_id => $session->id, units => 1 );
    my $old = Registry::DAO::Entitlement->grant( $db, { %grant, holder_family_member_id => $eve->id,
        payment_id => $paid->(4000)->id, payment_share_cents => 4000 } );
    my $new = Registry::DAO::Entitlement->grant( $db, { %grant, holder_family_member_id => $eve->id,
        payment_id => $paid->(1500)->id, payment_share_cents => 1500, transferred_from_entitlement_id => $old->id } );
    $old->end_transferred( $db, $new->id );
    $paid->( 2500, entitlement_id => $new->id, metadata => { change_fee_cents => 500 } );
    $paid->( 1000, entitlement_id => $old->id );
    Registry::DAO::Payment->create( $db, { user_id => $mum->id, amount_cents => 999, status => 'failed', entitlement_id => $new->id } );
    $db->insert( 'entitlement_refunds', { entitlement_id => $old->id, amount_cents => 700, stripe_refund_id => "re_paid_$$" } );
    my $other = Registry::DAO::Entitlement->grant( $db, { %grant, holder_family_member_id => $fay->id,
        payment_id => $paid->(800)->id, payment_share_cents => 800 } );

    my %shown = map { $_->{entitlement_id} => $_->{plan}{paid_cents} }
        map { $_->{bookings}->@* } Registry::DAO::Family->dashboard( $db, $mum->id )->{children}->@*;
    is $shown{ $new->id }, 7800, '4000 + 1500 + (2500 - 500 fee) + 1000 - 700';
    is $shown{ $new->id }, $new->paid_cents($db), 'which is what paid_cents says';
    is $shown{ $other->id }, 800, 'an unrelated booking counts only its own';
    is_deeply Registry::DAO::Entitlement->paid_cents_for( $db, [ $new->id, $other->id ] ),
        { $new->id => 7800, $other->id => 800 }, 'paid_cents_for answers many at once';
};

# Counts the database calls a block makes, with DBI's own profiler.
sub queries_in ($code) {
    my $profile = DBI::Profile->new( Path => [] );
    $db->dbh->{Profile} = $profile;
    $code->();
    $db->dbh->{Profile} = undef;
    my $count = $profile->{Data}[0];
    $profile->{Data} = undef;    # an unread profile prints a report when it is destroyed
    return $count;
}

subtest 'a family with many bookings issues a bounded number of queries' => sub {
    my $family = sub ($children) {
        my $p = parent('dash-many');
        my $session = make_session( $db, teacher_id => $teacher->id, waitlist => { kind => 'queue', offer_hold_hours => 24 } );
        my $offer   = session_offer( $db, $session );
        for my $i ( 1 .. $children ) {
            my $kid = child( $p, "Many $i" );
            book_child( $db, $session, $offer, $p->id, $kid->id );
            my $line = make_session( $db, teacher_id => $teacher->id, waitlist => { kind => 'queue', offer_hold_hours => 24 } );
            Registry::DAO::WaitlistEntry->join( $db, { resource_id => $line->id, family_member_id => $kid->id, payer_user_id => $p->id } );
        }
        return $p;
    };
    my ( $few, $many ) = ( $family->(2), $family->(6) );
    Registry::DAO::Family->dashboard( $db, $few->id );    # loads modules
    my $two = queries_in( sub { Registry::DAO::Family->dashboard( $db, $few->id ) } );
    my $six = queries_in( sub { Registry::DAO::Family->dashboard( $db, $many->id ) } );
    is $six, $two, 'six bookings and six places in line cost what two do';
};

subtest 'a student sees the bookings they hold, and money only when they pay' => sub {
    my $student = parent('dash-student');
    my $payer   = parent('dash-sponsor');
    my $session = make_session( $db, teacher_id => $teacher->id );
    my $held = sub ( $paid_by = undef ) {
        Registry::DAO::Entitlement->grant( $db, {
            holder_user_id => $student->id, payer_user_id => $paid_by, offer_version_id => session_offer( $db, $session )->id,
            payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($db) )[1],
            resource_id => $session->id, units => 1,
        } );
    };
    my $own       = $held->();
    my $sponsored = $held->( $payer->id );
    $_->[0]->mark_past_due( $db, $_->[1] ) for [ $own, 'in_student_own' ], [ $sponsored, 'in_student_sponsored' ];

    is_deeply Registry::DAO::Family->held_past_due_invoice_ids( $db, $student->id ), ['in_student_own'],
        'the invoices to ask Stripe about are those the student pays';
    is_deeply Registry::DAO::Family->held_past_due_invoice_ids( $db, $mum->id ), [], 'a parent holds none';

    my $dash = Registry::DAO::Family->holder_dashboard( $db, $student->id,
        { in_student_own => 'https://invoice.stripe.com/i/own', in_student_sponsored => 'https://invoice.stripe.com/i/sp' } );
    my ($entry) = $dash->{children}->@*;
    is scalar $dash->{children}->@*, 1, 'one entry, the student';
    is $entry->{name}, undef, 'with no name';
    my %booking = map { $_->{entitlement_id} => $_ } $entry->{bookings}->@*;
    is_deeply [ sort keys %booking ], [ sort $own->id, $sponsored->id ], 'every booking the student holds, and no other';
    is $booking{ $own->id }{past_due}{invoice_url}, 'https://invoice.stripe.com/i/own', 'their own pay link';
    ok $booking{ $own->id }{plan}, 'and what they paid';
    is $booking{ $sponsored->id }{past_due}, undef, 'nothing of the payment someone else owes';
    is $booking{ $sponsored->id }{plan}, undef, 'nor of what they paid';
    is_deeply $dash->{stats}, { bookings => 2, waitlist => 0, attendance_rate => 0 }, 'and their stats';

    my $none = Registry::DAO::Family->holder_dashboard( $db, $mum->id );
    is_deeply $none->{children}[0]{bookings}, [], "a parent holds none of their children's bookings";
};

done_testing;
