#!/usr/bin/env perl
# ABOUTME: Instalment cadence arithmetic: due dates, the parts a total splits into, and whether a plan ends by a last day.
# ABOUTME: Pure functions shared by session-setup, checkout, holds and schedules; no database.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Registry::PriceOps::Instalments qw( due_dates parts fits cadence_dates );

subtest 'weekly due dates are seven days apart' => sub {
    is_deeply due_dates( { count => 3, cadence => 'weekly' }, '2027-05-31' ), [qw( 2027-05-31 2027-06-07 2027-06-14 )];
};

subtest 'part one is the first date; the rest anchor on part two, as Stripe bills a schedule that starts there' => sub {
    is_deeply due_dates( { count => 4, cadence => 'monthly' }, '2027-01-31' ),
        [qw( 2027-01-31 2027-02-28 2027-03-28 2027-04-28 )], 'monthly from 31 Jan: part two clamps, then stays on its day';
    is_deeply due_dates( { count => 4, cadence => 'quarterly' }, '2027-01-31' ),
        [qw( 2027-01-31 2027-04-30 2027-07-30 2027-10-30 )], 'quarterly from 31 Jan';
    is_deeply due_dates( { count => 3, cadence => 'monthly' }, '2028-01-30' ),
        [qw( 2028-01-30 2028-02-29 2028-03-29 )], '30 Jan in a leap year';
    is_deeply due_dates( { count => 4, cadence => 'monthly' }, '2027-01-15' ),
        [qw( 2027-01-15 2027-02-15 2027-03-15 2027-04-15 )], 'a mid-month date is unmoved';
    is_deeply due_dates( { count => 2, cadence => 'quarterly' }, '2027-11-30' ), [qw( 2027-11-30 2028-02-29 )];
    is_deeply due_dates( { count => 1, cadence => 'monthly' }, '2027-01-31' ), [qw( 2027-01-31 )], 'one part is just the first';
};

subtest 'a schedule bills every interval from its first start while before its end' => sub {
    is_deeply cadence_dates( weekly    => '2027-02-28', '2027-03-21' ), [qw( 2027-02-28 2027-03-07 2027-03-14 )];
    is_deeply cadence_dates( monthly   => '2027-02-28', '2027-05-28' ), [qw( 2027-02-28 2027-03-28 2027-04-28 )];
    is_deeply cadence_dates( monthly   => '2027-01-31', '2027-04-30' ), [qw( 2027-01-31 2027-02-28 2027-03-31 )], 'anchored on its start, not the one before';
    is_deeply cadence_dates( quarterly => '2027-04-30', '2027-10-30' ), [qw( 2027-04-30 2027-07-30 )];
    is_deeply cadence_dates( monthly   => '2027-03-15', '2027-04-15' ), [qw( 2027-03-15 )];
};

subtest 'parts split evenly with the remainder on the last' => sub {
    is_deeply parts( 10000, { count => 3, cadence => 'monthly' }, '2027-01-31' ), [
        { amount_cents => 3333, due_date => '2027-01-31' },
        { amount_cents => 3333, due_date => '2027-02-28' },
        { amount_cents => 3334, due_date => '2027-03-28' },
    ], 'each part with its due date';
};

subtest 'a surcharge is added before the split' => sub {
    is_deeply [ map { $_->{amount_cents} } parts( 10000, { count => 2, cadence => 'monthly', surcharge_pct => '5' }, '2027-01-01' )->@* ],
        [ 5250, 5250 ];
    is_deeply [ map { $_->{amount_cents} } parts( 999, { count => 2, cadence => 'weekly', surcharge_pct => '2.5' }, '2027-01-01' )->@* ],
        [ 512, 512 ], 'a fractional percent rounds half up, in whole cents (999 * 1.025 = 1023.975)';
};

subtest 'a plan that ends by the last day fits' => sub {
    ok fits( { count => 2, cadence => 'weekly' }, '2027-06-01', '2027-06-11' );
    ok fits( { count => 2, cadence => 'weekly' }, '2027-06-01', '2027-06-08' ), 'the last payment on the last day fits';
};

subtest 'a weekly plan past the last day does not fit' => sub {
    ok !fits( { count => 4, cadence => 'weekly' }, '2027-06-01', '2027-06-11' );
};

done_testing;
