#!/usr/bin/env perl
# ABOUTME: Cancelling an entitlement's instalment schedule settles its unbilled rows as cancelled, so nobody owes them.
# ABOUTME: Real Postgres; Registry::Service::Stripe's schedule calls are swapped in place with Stripe's object shapes.

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is ok is_deeply subtest )];
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::PricingProbe ();
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::Async qw( promised );
use Registry::DAO::Payment;
use Registry::Service::Stripe;

my $t_db = Test::Registry::DB->new;
my $db   = $t_db->db->db;

my $seller = Test::Registry::Fixtures::platform_seller($db);
Test::Registry::PricingProbe::give_tenant_terms( $db, $seller, { rate => '0.025', name => 'Solo' } );

my $n = 0;

# A child's set of four as schedule_instalments_for leaves it: part one paid
# by the checkout charge, parts two to four owed on one schedule.
sub set_of_four () {
    my $c = instalment_checkout( $db, slug => $seller, count => 4 );
    my $sched = 'sub_sched_settle_' . ++$n;
    for my $i ( 2 .. 4 ) {
        $db->insert( 'payments', {
            user_id => $c->{parent}, amount_cents => 2500, currency => 'USD', status => 'pending',
            instalment_seq => $i, instalment_count => 4, stripe_schedule_id => $sched,
            entitlement_id => $c->{entitlement}->id,
            metadata => { -json => { instalment_of => $c->{payment}->id } },
        } );
    }
    return ( $c, $sched );
}

sub statuses ($c) {
    return [ map { $_->[0] } $db->query( 'SELECT status FROM payments WHERE entitlement_id = ? AND instalment_seq IS NOT NULL ORDER BY instalment_seq',
        $c->{entitlement}->id )->arrays->each ];
}

# Cancels the schedule at Stripe, which reports it at $status.
sub cancel ( $c, $status = 'active' ) {
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_subscription_schedule_async = promised sub ( $s, $id ) { { id => $id, status => $status } };
    local *Registry::Service::Stripe::cancel_subscription_schedule_async = promised sub ( $s, $id, $p = {} ) { { id => $id, status => 'canceled' } };
    Registry::DAO::Payment->find( $db, { id => $c->{payment}->id } )->cancel_instalment_schedule( $db, $c->{entitlement} );
}

subtest 'a cancelled schedule settles the rows nothing will bill' => sub {
    my ( $c, $sched ) = set_of_four();
    my @owed_before = Registry::DAO::Payment->schedules_with_owed_instalments($db)->each;
    ok scalar( grep { $_ eq $sched } @owed_before ), 'before: the schedule has rows owed';

    cancel($c);
    is_deeply statuses($c), [qw( cancelled cancelled cancelled )], 'rows two to four are cancelled';
    ok !grep( { $_ eq $sched } Registry::DAO::Payment->schedules_with_owed_instalments($db)->each ),
        'the schedule has nothing owed';
    ok !grep( { $_->{instalment_seq} && $_->{instalment_seq} > 1 && $_->{instalment_count} == 4 && $_->{user_id} eq $c->{parent} }
        @{ Registry::DAO::Payment->outstanding_instalments( $db, limit => 500 ) } ),
        "and the studio's owed-instalments list does not show them";
    is $c->{entitlement}->paid_cents($db), $c->{entitlement}->payment_share_cents, 'what the entitlement paid is unchanged';

    cancel($c);
    is_deeply statuses($c), [qw( cancelled cancelled cancelled )], 'a second cancel changes nothing';
};

subtest 'a row that took money, failed, or is bound to an invoice is left as it is' => sub {
    my ( $c, $sched ) = set_of_four();
    my @ids = map { $_->[0] } $db->query( 'SELECT id FROM payments WHERE stripe_schedule_id = ? ORDER BY instalment_seq', $sched )->arrays->each;
    $db->update( 'payments', { status => 'completed' }, { id => $ids[0] } );
    $db->update( 'payments', { status => 'failed' },    { id => $ids[1] } );
    $db->query( q{UPDATE payments SET metadata = metadata || '{"stripe_invoice_id":"in_bound"}' WHERE id = ?}, $ids[2] );

    cancel($c);
    is_deeply statuses($c), [qw( completed failed pending )],
        'paid stays paid, a missed instalment stays missed, and one Stripe has invoiced stays open to its invoice';
};

subtest 'a schedule Stripe already ended is settled too' => sub {
    for my $at (qw( canceled released )) {
        my ($c) = set_of_four();
        $db->query( q{UPDATE payments SET metadata = metadata || '{"cancelled_schedules":[]}' WHERE id = ?}, $c->{payment}->id );
        no warnings 'redefine';
        local *Registry::Service::Stripe::retrieve_subscription_async = promised sub ( $s, $id ) { { id => $id, status => 'canceled' } };
        cancel( $c, $at );
        is_deeply statuses($c), [qw( cancelled cancelled cancelled )], "$at: rows two to four are cancelled";
    }
};

subtest 'a completed schedule has billed every part, so its rows are left alone' => sub {
    my ($c) = set_of_four();
    cancel( $c, 'completed' );
    is_deeply statuses($c), [qw( pending pending pending )], 'nothing is settled';
};
