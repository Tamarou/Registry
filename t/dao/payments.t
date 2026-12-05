#!/usr/bin/env perl
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Registry::DAO::Payment;
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db;

# Create test tenant and set search path  
$db->query(q{
    INSERT INTO registry.tenants (id, name, slug)
    VALUES ('00000000-0000-0000-0000-000000000001', 'Test Tenant', 'test-tenant')
});
$db->query("SET search_path TO registry, public");

# Create test user
my $user = Registry::DAO::User->create($db, {
    username => 'testuser',
    email    => 'test@example.com',
    password => 'password123',
    name     => 'Test User'
});

subtest 'Create payment' => sub {
    my $payment = Registry::DAO::Payment->create($db, {
        user_id      => $user->id,
        amount_cents => 10050
    });

    ok $payment, 'Payment object created';
    isa_ok $payment, 'Registry::DAO::Payment', 'Payment is correct class';
    ok $payment->id, 'Payment created with ID';
    is $payment->user_id, $user->id, 'User ID matches';
    cmp_ok $payment->amount_cents, '==', 10050, 'Amount matches';
    is $payment->status, 'pending', 'Default status is pending';
    is $payment->currency, 'USD', 'Default currency is USD';
};

subtest 'payment no longer offers enrollment methods' => sub {
    can_ok 'Registry::DAO::Payment', qw( create for_user process_payment mark_completed refund_async );
    ok !Registry::DAO::Payment->can($_), "Payment has no $_"
        for qw( finalize_enrollment add_line_item line_items calculate_enrollment_total
                record_capacity_obligation capacity_refund_key drop_refund_key );
};

subtest 'Payment for user' => sub {
    # Create a few payments for the user
    Registry::DAO::Payment->create($db, {
        user_id      => $user->id,
        amount_cents => 5000,
        status       => 'completed'
    });

    Registry::DAO::Payment->create($db, {
        user_id      => $user->id,
        amount_cents => 7500,
        status       => 'pending'
    });
    
    my $payments = Registry::DAO::Payment->for_user($db, $user->id);
    ok scalar(@$payments) >= 2, 'At least 2 payments found for user';
    
    # Should be ordered by created_at DESC
    my $is_ordered = 1;
    for (my $i = 1; $i < @$payments; $i++) {
        # Use string comparison for timestamps to avoid numeric warnings
        if ($payments->[$i-1]->created_at lt $payments->[$i]->created_at) {
            $is_ordered = 0;
            last;
        }
    }
    ok $is_ordered, 'Payments ordered by created_at DESC';
};

# The dollars-to-cents conversion that used to live here is gone: money is
# stored and carried as integer cents end to end, so there is nothing left to
# convert and no rounding to get wrong. See t/dao/payment-amount-cents.t.

# The calls that need a real Stripe answer -- creating an intent, and Stripe
# refusing an intent id it does not know -- live in
# t/stripe-live/payment-intent-dao.t, which CI's stripe-e2e job runs.

subtest 'Process payment with no seller account fails before Stripe' => sub {
    my $payment = Registry::DAO::Payment->create($db, {
        user_id      => $user->id,
        amount_cents => 2500
    });

    my $result = $payment->process_payment($db, 'pi_never_retrieved');

    ok !$result->{success}, 'Payment fails';
    like $result->{error}, qr/no seller Stripe account/, 'for want of a seller account';
    is $payment->status, 'failed', 'Payment status updated to failed';
    is Registry::DAO::Payment->find($db, { id => $payment->id })->status, 'failed',
        'and the failure is saved';
};

done_testing();