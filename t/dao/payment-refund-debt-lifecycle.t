#!/usr/bin/env perl
# ABOUTME: A refund debt is owed once, paid once per increment, and cleared when paid.
# ABOUTME: A failed refund leaves the debt for the runbook; a returned row is not refunded again.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Fixtures;
use Test::Registry::Async qw( settle );
use Test::Registry::RefundDebt qw( owe_increment );
use Registry::DAO::Payment;
use Registry::Service::Stripe;
use Mojo::Promise;

local $ENV{STRIPE_SECRET_KEY} = 'sk_test_refund_debt';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $platform = Test::Registry::Fixtures::platform_seller($db);
state_platform_terms( $db, $platform, { rate => 0 } );

my $parent = $dao->create(User => {
    username => 'dbt_parent', name => 'DBT Parent', user_type => 'parent',
    email => 'dbt@test.local' });

sub a_paid_payment ($cents = 10000) {
    my $p = Registry::DAO::Payment->create($db, {
        user_id => $parent->id, amount_cents => $cents, status => 'completed',
        metadata => { tenant_slug => $platform } });
    $db->update('payments', { stripe_payment_intent_id => 'pi_dbt_' . $p->id },
        { id => $p->id });
    return Registry::DAO::Payment->find($db, { id => $p->id });
}
sub reload ($payment) { Registry::DAO::Payment->find($db, { id => $payment->id }) }

subtest 'a paid debt is cleared, so a later settlement does not pay it again' => sub {
    my $payment = a_paid_payment();
    owe_increment( $db, $payment, 10000 );
    is reload($payment)->refund_owed_cents, 10000, 'the debt is recorded';

    my @refunds;
    {
        no warnings 'redefine';
        local *Registry::Service::Stripe::create_refund_async = sub ($s, $p) {
            push @refunds, $p;
            Mojo::Promise->resolve({ id => 're_dbt', status => 'succeeded' });
        };
        # One call per unsettled increment, then settle that increment.
        # refund_async only records the Stripe reference; settle_refund_increment
        # subtracts exactly the increment it settles.
        my $p   = reload($payment);
        my $due = $p->unsettled_refund_increments($db);
        for my $inc (@$due) {
            settle( $p->refund_async($db, {
                amount_cents    => $inc->{cents},
                idempotency_key => "refund:capacity:@{[ $p->id ]}:$inc->{seq}",
                increment       => 1,
            }) );
            $p->settle_refund_increment( $db, $inc->{seq}, { id => 're_dbt' } );
        }
    }

    is scalar @refunds, 1, 'the refund is issued once';
    is $refunds[0]{amount}, 10000, 'for the increment amount, not a running total';
    ok !reload($payment)->refund_owed_cents,
        'and the debt marker is cleared once it is paid';
    is reload($payment)->refunded_cents, 10000,
        'with the cumulative total returned recorded, which jsonb never was';
    is scalar @{ reload($payment)->unsettled_refund_increments($db) }, 0,
        'and nothing is left to send';
};

subtest 'a refund_pending row is not money already returned' => sub {
    # refund_pending is owed, not yet returned; a classifier that called it
    # returned would stop a settlement that still has to pay.
    ok !Registry::DAO::Payment->_money_returned('refund_pending'),
        'a refund_pending row is not treated as money already returned';
    ok Registry::DAO::Payment->_money_returned($_),
        "$_ is treated as money already returned"
        for qw( refunded partially_refunded );
};

subtest 'a failed refund leaves the debt for the runbook' => sub {
    my $payment = a_paid_payment();
    owe_increment( $db, $payment, 10000 );

    {
        no warnings 'redefine';
        local *Registry::Service::Stripe::create_refund_async =
            sub { Mojo::Promise->reject('card network unavailable') };
        eval { settle( reload($payment)->refund_async($db, {
            amount_cents => 10000, idempotency_key => 'refund:capacity:fail',
            increment    => 1 }) ); 1 };
    }

    is reload($payment)->refund_owed_cents, 10000,
        'the debt survives a failed refund so the runbook can find it';
    is reload($payment)->status, 'completed', 'and the row stays completed, the debt being the marker';
};

done_testing;
