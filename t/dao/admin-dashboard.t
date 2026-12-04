#!/usr/bin/env perl
# ABOUTME: The admin dashboard's figures, each against a known fixture of paid bookings in two currencies and two zones.
# ABOUTME: Counts entitlements, sums payments per currency less refunds and lost disputes, queues requests, sorts instalments.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use DateTime;
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking refund_of pending_request instalment_row );
use Registry::DAO::AdminDashboard;
use Registry::DAO::Entitlement;
use Registry::DAO::EntitlementRequest;
use Registry::DAO::WaitlistEntry;

# Every figure is asked of the DAO and graded against numbers this file works out from its own fixture.
my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my $FAR     = '2099-01-01T00:00:00Z';

my $admin = Test::Registry::Fixtures::create_user( $db, { username => 'dash-admin', user_type => 'admin' } );

# Session A at a New York studio and session B at an Auckland studio, each with a day that is today where it is.
# Their zones are a day apart for part of every day, so a figure bucketed in any one zone is wrong for one of them.
my $ny_today = DateTime->now( time_zone => 'America/New_York' )->ymd;
my $nz_today = DateTime->now( time_zone => 'Pacific/Auckland' )->ymd;
my $programs_before = $db->select( 'projects', 'count(*)' )->array->[0];
my $A = make_session( $db, time_zone => 'America/New_York', days => [$ny_today], capacity => 12 );
my $B = make_session( $db, time_zone => 'Pacific/Auckland', days => [$nz_today], capacity => 3,
    waitlist => { kind => 'queue', offer_hold_hours => 24 } );
my $vA = session_offer( $db, $A );
my $vB = session_offer( $db, $B );

# Auckland's month starts at its own midnight, which is the previous day in UTC.
my ( $before, $after ) = $db->query( q{
    SELECT (date_trunc('month', now() AT TIME ZONE 'Pacific/Auckland') AT TIME ZONE 'Pacific/Auckland' - interval '1 hour')::text,
           (date_trunc('month', now() AT TIME ZONE 'Pacific/Auckland') AT TIME ZONE 'Pacific/Auckland' + interval '1 hour')::text
} )->array->@*;
my $long_ago = $db->query(q{SELECT (now() - interval '40 days')::text})->array->[0];

sub book ( $session, $version, $cents, %o ) {
    my ( $payer, $child ) = family_with_child($db);
    my ( $e, $payment ) = paid_booking( $db, $session, $version, $payer, $child, $cents, ends_at => $FAR, %o );
    return { entitlement => $e, payment => $payment, payer => $payer, child => $child };
}

my $e1   = book( $A, $vA, 20000 );
my $e2   = book( $A, $vA, 15000 );
my $old  = book( $A, $vA, 9999, completed_at => $long_ago );
my $lost = book( $A, $vA, 8000 );
my $nz1  = book( $B, $vB, 12000, currency => 'EUR' );
my $nz2  = book( $B, $vB, 7000,  currency => 'EUR', completed_at => $before );
my $nz3  = book( $B, $vB, 5000,  currency => 'EUR', completed_at => $after );

refund_of( $db, $e2->{entitlement}, $e2->{payment}, 5000 );

# A lost dispute takes back the whole charge and ends the booking, as Stripe reports it.
Registry::DAO::Entitlement->take_back( $db, {
    id => 'dp_dash_lost', amount => 8000, payment_intent => $lost->{payment}->stripe_payment_intent_id,
    ended_as => 'dispute_lost', noun => 'dispute',
} );

my ( $waiting_parent, $waiting_child ) = family_with_child($db);
Registry::DAO::WaitlistEntry->join( $db, {
    resource_id => $B->id, family_member_id => $waiting_child->id, payer_user_id => $waiting_parent->id,
} );

sub stats () { Registry::DAO::AdminDashboard->get_overview_stats($db) }

subtest 'counts match entitlements' => sub {
    my $stats = stats();
    is $stats->{active_enrollments}, 6, 'six bookings are in effect: the lost dispute ended its own';
    is $stats->{active_programs},    $programs_before + 2, 'the two programs made here are counted';
    is $stats->{waitlist_entries},   1, 'one child waits';
    is $stats->{todays_events},      2, 'each studio has a day that is today where it is';

    $old->{entitlement}->end( $db, 'expired', 'done' );
    is stats()->{active_enrollments}, 5, 'an ended booking is no longer counted';
};

subtest 'revenue is paid cents less a refund' => sub {
    my %by_currency = map { $_->{currency} => $_->{cents} } stats()->{monthly_revenue}->@*;
    is_deeply [ sort keys %by_currency ], [qw( EUR USD )], 'one figure per currency, never mixed';
    is $by_currency{USD}, 20000 + 15000 - 5000 + 8000 - 8000,
        'USD: the paid cents less the partial refund and the lost dispute; the payment from 40 days ago is not this month';
    is $by_currency{EUR}, 12000 + 5000,
        'EUR: a payment is in the month of its own studio, so one from just before Auckland\'s month is out and one just after is in';
    is stats()->{monthly_revenue}[0]{currency}, 'EUR', 'currencies are in alphabetical order';
};

subtest 'a lost dispute counts like a refund' => sub {
    is $lost->{entitlement}->paid_cents($db), 0, 'the booking has nothing paid';
    my ($row) = grep { $_->{child} eq $lost->{child}->child_name } Registry::DAO::AdminDashboard->get_export_data( $db, 'enrollments' )->@*;
    is $row->{state},      'dispute_lost', 'its state is the dispute';
    is $row->{paid_cents}, 0,              'and it paid nothing';
};

subtest 'a pending refund appears with an approve link' => sub {
    is stats()->{pending_requests}, 0, 'nothing waits yet';
    my $request = pending_request( $db, $e2->{entitlement}, $e2->{payer}, kind => 'refund' );
    my $queue   = Registry::DAO::AdminDashboard->pending_requests($db);
    is scalar @$queue, 1, 'the request is queued';
    is $queue->[0]{kind},       'refund',                  'a refund';
    is $queue->[0]{child_name}, $e2->{child}->child_name,  'for its child';
    is $queue->[0]{decide_url}, '/entitlement-decision?request_id=' . $request->id, 'with the link that opens it for a decision';
    is stats()->{pending_requests}, 1, 'and the tile counts it';

    $request->decide( $db, 'approved', $admin->id );
    is scalar Registry::DAO::AdminDashboard->pending_requests($db)->@*, 0, 'a decided request is gone from the queue';
};

subtest 'past due instalments sort first' => sub {
    my $future  = instalment_row( $db, $e2->{entitlement}, $e2->{payer}, 1, 'pending', due => '2099-01-01' );
    my $overdue = instalment_row( $db, $e2->{entitlement}, $e2->{payer}, 2, 'pending', due => '2020-01-01' );
    my $failed  = instalment_row( $db, $e2->{entitlement}, $e2->{payer}, 3, 'failed',  due => '2098-01-01', error => 'declined' );
    instalment_row( $db, $e1->{entitlement}, $e1->{payer}, 1, 'completed', due => '2019-01-01' );

    my $rows = Registry::DAO::AdminDashboard->outstanding_instalments($db);
    is_deeply [ map { $_->{id} } @$rows ], [ $overdue->id, $failed->id, $future->id ],
        'overdue and failed first, each group by due date; a paid one is not owed';
    is_deeply [ map { $_->{past_due} ? 1 : 0 } @$rows ], [ 1, 1, 0 ], 'and they say which are past due';
    is $rows->[0]{entitlement_id}, $e2->{entitlement}->id,   'each row names its booking';
    is $rows->[0]{child_name},     $e2->{child}->child_name, 'its child';
    is $rows->[0]{session_name},   $A->name,                 'and its session';
    is $rows->[0]{currency},       'USD',                    'and its currency';
};

subtest 'a nearly full session is reported' => sub {
    my %by_session = map { $_->{session_name} => $_ } Registry::DAO::AdminDashboard->get_enrollment_alerts($db)->@*;
    ok $by_session{ $B->name }, 'a session with every seat held is reported';
    is $by_session{ $B->name }{capacity},         3,   'against the session capacity';
    is $by_session{ $B->name }{enrolled_count},   3,   'with the seats held';
    is $by_session{ $B->name }{utilization_rate}, 100, 'at a hundred percent';
    ok !$by_session{ $A->name }, 'a session with seats to spare is not';
};

subtest 'the waitlist reads the waitlist entries' => sub {
    my $summary = Registry::DAO::AdminDashboard->get_waitlist_summary($db);
    is scalar @$summary, 1, 'one session has a line';
    is $summary->[0]{session_name},   $B->name, 'session B';
    is $summary->[0]{total_waiting},  1,        'one child in it';
    is $summary->[0]{offers_pending}, 0,        'with no offer out';

    my $line = Registry::DAO::AdminDashboard->waitlist($db);
    is scalar @$line, 1, 'the register lists the entry';
    is $line->[0]{child_name},   $waiting_child->child_name, 'its child';
    is $line->[0]{parent_email}, $waiting_parent->email,     'and the payer to contact';
    is $line->[0]{position},     1,                          'first in line';
    is $line->[0]{state},        'waiting',                  'waiting';
    is scalar Registry::DAO::AdminDashboard->waitlist( $db, 'offered' )->@*, 0, 'and not offered';
};

subtest 'trends count the bookings made' => sub {
    for my $period (qw( week month quarter )) {
        my $trends = Registry::DAO::AdminDashboard->get_enrollment_trends( $db, $period );
        is $trends->{period}, $period, "$period: echoes the period";
        is scalar @{ $trends->{labels} }, scalar @{ $trends->{data} }, "$period: one label per point";
        my $total = 0;
        $total += $_ for @{ $trends->{data} };
        is $total, 7, "$period: every booking made in this run, ended ones included";
    }
};

subtest 'the export carries the bookings' => sub {
    my $rows = Registry::DAO::AdminDashboard->get_export_data( $db, 'enrollments' );
    is scalar @$rows, 7, 'one row per booking';
    is_deeply [ sort keys %{ $rows->[0] } ], [qw( child offer paid_cents session state )], 'with the entitlement columns';
    my ($row) = grep { $_->{child} eq $e2->{child}->child_name } @$rows;
    is $row->{paid_cents}, 10000,    'paid cents are what it paid less the refund';
    is $row->{session},    $A->name, 'its session';
    is $row->{state},      'active', 'its state';

    is_deeply Registry::DAO::AdminDashboard->get_export_data( $db, 'nothing' ), [], 'an unknown type has no rows';
    ok defined Registry::DAO::AdminDashboard->get_export_data( $db, 'attendance' ), 'the attendance export runs';
    my ($waiting) = Registry::DAO::AdminDashboard->get_export_data( $db, 'waitlist' )->@*;
    is $waiting->{child_name}, $waiting_child->child_name, 'the waitlist export names the child waiting';
};

done_testing;
