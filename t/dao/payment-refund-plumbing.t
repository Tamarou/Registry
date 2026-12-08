#!/usr/bin/env perl
# ABOUTME: A refund_pending payment can be refunded, and a refund carries an idempotency key.
# ABOUTME: The refund guards are an allow-list, and the key travels as a header, never a form field.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Fixtures;
use Test::Registry::Async qw( settle );
use Registry::DAO::Payment;
use Registry::Service::Stripe;
use Mojo::Promise;

local $ENV{STRIPE_SECRET_KEY} = 'sk_test_refund_plumbing';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $platform = Test::Registry::Fixtures::platform_seller($db);
state_platform_terms( $db, $platform, { rate => 0 } );

my $parent = $dao->create(User => {
    username => 'rp_parent', name => 'RP Parent', user_type => 'parent',
    email => 'rp@test.local',
});

sub payment_with ($status) {
    my $p = Registry::DAO::Payment->create($db, {
        user_id => $parent->id,
        amount_cents => 15000,
        status => $status,
        metadata => { enrollment_items => [], tenant_slug => $platform },
    });
    # A completed payment has an intent; the guards check for one separately.
    $db->update('payments', { stripe_payment_intent_id => 'pi_rp_' . $p->id },
        { id => $p->id });
    return Registry::DAO::Payment->find($db, { id => $p->id });
}

subtest 'the refund guards are an allow-list of completed and refund_pending' => sub {
    for my $status (qw( completed refund_pending )) {
        my $async = payment_with($status);

        my $async_ok = eval {
            no warnings 'redefine';
            local *Registry::Service::Stripe::create_refund_async =
                sub ($s, $p) { Mojo::Promise->resolve({ id => 're_ok', status => 'succeeded' }) };
            settle( $async->refund_async($db) );
            1;
        };
        ok $async_ok, "refund_async accepts a $status payment" or diag $@;
    }
};

subtest 'the allow-list has not become anything' => sub {
    # Task 5b writes refund_pending and immediately refunds; widening the guard
    # far enough to let that through must not also let through a row that was
    # never charged.
    for my $status (qw( pending failed processing )) {
        my $payment = payment_with($status);
        my $ok = eval { settle( $payment->refund_async($db) ); 1 };
        ok !$ok, "refund_async still refuses a $status payment";
    }
};

subtest 'a refund carries an idempotency key and does not post it as a form field' => sub {
    my $payment = payment_with('completed');
    my %captured;
    my $captured_key;

    no warnings 'redefine';
    # _request_async is where the key and the form body part company: the key
    # becomes a header, the body must not carry it. Stripe 400s on unknown form
    # parameters, so a leaked _idempotency_key fails the whole refund.
    local *Registry::Service::Stripe::_request_async = sub ($s, $method, $path, $params = undef, $ik = undef) {
        %captured     = %{ $params // {} };
        $captured_key = $ik;
        return Mojo::Promise->resolve({ id => 're_key', status => 'succeeded' });
    };

    settle( $payment->refund_async($db, { idempotency_key => 'refund:capacity:abc' }) );

    is $captured_key, 'refund:capacity:abc', 'the key reaches the request layer';
    ok !exists $captured{_idempotency_key},
        'and is deleted from the form body before the POST';
    ok exists $captured{payment_intent}, 'the real refund params survive';
};

done_testing;
