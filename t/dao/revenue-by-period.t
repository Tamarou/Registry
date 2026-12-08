#!/usr/bin/env perl
# ABOUTME: revenue_by_period reports collected, refunded and net money per day, week or month, per currency, in each booking's own zone.
# ABOUTME: monthly_revenue is its current month, so the dashboard and the connector can never disagree.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking refund_of );
use Registry::DAO::AdminDashboard;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my %offer;
for my $tz (qw( America/Chicago Pacific/Auckland )) {
    my $s = make_session( $db, time_zone => $tz, capacity => 50 );
    $offer{$tz} = [ $s, session_offer( $db, $s ) ];
}

# booking($cents, completed_at => ..., tz => ..., currency => ...): a settled payment in that studio's zone.
sub booking ( $cents, %o ) {
    my ( $s, $v ) = $offer{ delete $o{tz} // 'America/Chicago' }->@*;
    my ( $p, $c ) = family_with_child($db);
    return paid_booking( $db, $s, $v, $p, $c, $cents, ends_at => '2099-01-01T00:00:00Z', %o );
}
sub refund_at ( $e, $pay, $cents, $at ) {
    refund_of( $db, $e, $pay, $cents );
    $db->query( q{UPDATE entitlement_refunds SET recorded_at = ? WHERE entitlement_id = ? AND amount_cents = ?}, $at, $e->id, $cents );
}
sub ledger (%o) { Registry::DAO::AdminDashboard->revenue_by_period( $db, %o ) }
sub money ($cur, $cents) { { currency => $cur, cents => $cents } }

subtest 'collected, refunded and net by month, per currency' => sub {
    booking( 10000, completed_at => '2031-03-10T15:00:00Z' );
    booking( 2000,  completed_at => '2031-03-20T15:00:00Z' );
    booking( 4000,  completed_at => '2031-04-02T15:00:00Z' );
    is_deeply [ ledger( period => 'month', from => '2031-03-01', to => '2031-04-30' )->@* ], [
        { period_start => '2031-03-01', collected => [ money( USD => 12000 ) ], refunded => [ money( USD => 0 ) ], net => [ money( USD => 12000 ) ] },
        { period_start => '2031-04-01', collected => [ money( USD => 4000 ) ],  refunded => [ money( USD => 0 ) ], net => [ money( USD => 4000 ) ] },
    ], 'ordered, with no empty month';
};

subtest 'a refund counts in the month it was recorded, not the month paid' => sub {
    my ( $e, $pay ) = booking( 7000, completed_at => '2031-06-05T15:00:00Z' );
    refund_at( $e, $pay, 3000, '2031-07-08T15:00:00Z' );
    my %by = map { $_->{period_start} => $_ } ledger( period => 'month', from => '2031-06-01', to => '2031-07-31' )->@*;
    is_deeply $by{'2031-06-01'}{net}, [ money( USD => 7000 ) ], 'June keeps the whole payment';
    is_deeply $by{'2031-07-01'}, { period_start => '2031-07-01', collected => [ money( USD => 0 ) ], refunded => [ money( USD => -3000 ) ], net => [ money( USD => -3000 ) ] },
        'July carries the refund, negative';
};

subtest 'a payment at 23:30 local on the last day buckets in that month, as the dashboard does' => sub {
    # 23:30 Chicago (CST, UTC-6) on 30 Nov 2031 is 05:30 UTC on 1 Dec; Auckland (NZDT+13) 00:30 on 1 Dec is 11:30 UTC on 30 Nov.
    booking( 111, completed_at => '2031-12-01T05:30:00Z' );
    booking( 222, completed_at => '2031-11-30T11:30:00Z', tz => 'Pacific/Auckland' );
    my %by = map { $_->{period_start} => $_->{net} } ledger( period => 'month', from => '2031-11-01', to => '2031-12-31' )->@*;
    is_deeply $by{'2031-11-01'}, [ money( USD => 111 ) ], 'Chicago 23:30 is November';
    is_deeply $by{'2031-12-01'}, [ money( USD => 222 ) ], 'Auckland 00:30 is December';
    my %day = map { $_->{period_start} => $_->{net} } ledger( period => 'day', from => '2031-11-30', to => '2031-12-01' )->@*;
    is_deeply [ sort keys %day ], [ '2031-11-30', '2031-12-01' ], 'and the days are local days';
};

subtest 'day and week periods' => sub {
    # 2031-10-05 is a Sunday: its week starts Monday 2031-09-29; 2031-10-06 starts the next.
    booking( 10, completed_at => '2031-10-05T18:00:00Z' );
    booking( 20, completed_at => '2031-10-06T18:00:00Z' );
    booking( 30, completed_at => '2031-10-06T20:00:00Z' );
    my $weeks = ledger( period => 'week', from => '2031-09-29', to => '2031-10-12' );
    is_deeply [ map { $_->{period_start} } @$weeks ], [ '2031-09-29', '2031-10-06' ], 'weeks start on Monday';
    is_deeply [ map { $_->{net} } @$weeks ], [ [ money( USD => 10 ) ], [ money( USD => 50 ) ] ], 'and sum their days';
    my $days = ledger( period => 'day', from => '2031-10-06', to => '2031-10-06' );
    is_deeply $days->[0]{net}, [ money( USD => 50 ) ], 'from and to are inclusive local dates';
    is scalar @$days, 1, 'one day';
    is_deeply ledger( period => 'day', from => '2031-10-07', to => '2031-10-20' ), [], 'an empty range is an empty list';
};

subtest 'currencies are never added together' => sub {
    booking( 500, completed_at => '2032-01-10T15:00:00Z', currency => 'eur' );
    booking( 700, completed_at => '2032-01-11T15:00:00Z' );
    my ($m) = ledger( period => 'month', from => '2032-01-01', to => '2032-01-31' )->@*;
    is_deeply $m->{net}, [ money( EUR => 500 ), money( USD => 700 ) ], 'one figure per currency, by code';
};

subtest 'monthly_revenue is the current month of revenue_by_period' => sub {
    my $now = time;
    booking( 900, completed_at => scalar gmtime($now) . ' UTC' ) for 1;
    my $net = ledger( period => 'month', current => 1 )->[0]{net};
    ok $net, 'there is a current month';
    is_deeply Registry::DAO::AdminDashboard->monthly_revenue($db), $net, 'the same figures';
};

subtest 'a refund near local midnight buckets by its local date' => sub {
    my ( $e, $pay ) = booking( 5000, completed_at => '2032-02-01T15:00:00Z' );
    refund_at( $e, $pay, 1234, '2032-03-01T05:30:00Z' );    # 23:30 CST on 29 Feb
    my %by = map { $_->{period_start} => $_->{refunded} } ledger( period => 'day', from => '2032-02-28', to => '2032-03-02' )->@*;
    is_deeply $by{'2032-02-29'}, [ money( USD => -1234 ) ], 'in the local day it happened';
    ok !$by{'2032-03-01'}, 'not the UTC one';
};

subtest 'a day across a clock change is a local day' => sub {
    # Chicago springs forward on 2031-03-09.
    booking( 1, completed_at => '2031-03-09T06:30:00Z' );    # 00:30 CST Sun
    booking( 2, completed_at => '2031-03-10T04:30:00Z' );    # 23:30 CDT Sun
    booking( 4, completed_at => '2031-03-10T05:30:00Z' );    # 00:30 CDT Mon
    my %d = map { $_->{period_start} => $_->{net}[0]{cents} } ledger( period => 'day', from => '2031-03-08', to => '2031-03-11' )->@*;
    is_deeply \%d, { '2031-03-09' => 3, '2031-03-10' => 10004 }, 'Sunday holds 00:30 and 23:30, Monday the rest (and the 10000 of the first test)';
};

subtest 'pending and failed payments are excluded' => sub {
    for my $status (qw( pending failed )) {
        my ( $e, $pay ) = booking( 1000, completed_at => '2033-05-05T15:00:00Z' );
        $db->query( q{UPDATE payments SET status = ? WHERE id = ?}, $status, $pay->id );
    }
    is_deeply ledger( period => 'month', from => '2033-05-01', to => '2033-05-31' ), [], 'nothing counted';
};

done_testing;
