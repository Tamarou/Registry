#!/usr/bin/env perl
# ABOUTME: A payment reads refund_pending exactly while a Stripe refund of it is pending, and money decides its status after.
# ABOUTME: Capacity debt is not a status: it is refund_owed_cents or a manual-review flag, which the runbook queue reads.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Async qw( settle );
use Test::Registry::Fixtures;
use Test::Registry::RefundDebt qw( owe_increment );
use Registry::DAO::Payment;
use Registry::Service::Stripe;
use Mojo::Promise;

local $ENV{STRIPE_SECRET_KEY} = 'sk_test_pending_refund_status';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
state_platform_terms( $db, 'registry', { rate => 0 } );
my $seller = Test::Registry::Fixtures::platform_seller($db);

my $parent = $dao->create( User => { username => 'prs_parent', name => 'PRS Parent',
    user_type => 'parent', email => 'prs@test.local' } );

my $n = 0;
sub a_payment () {
    my $p = Registry::DAO::Payment->create( $db, {
        user_id => $parent->id, amount_cents => 10000, status => 'completed',
        stripe_payment_intent_id => 'pi_prs_' . ++$n,
        metadata => { enrollment_items => [], tenant_slug => $seller } } );
    return Registry::DAO::Payment->find( $db, { id => $p->id } );
}
sub row ($p) { $db->select( 'payments', '*', { id => $p->id } )->expand->hash }

# Stripe answers the refund 'pending', through the production refund call.
sub send_pending ( $p, $refund_id, %args ) {
    no warnings 'redefine';
    local *Registry::Service::Stripe::create_refund_async = sub ( $s, $params ) {
        Mojo::Promise->resolve( { id => $refund_id, amount => $params->{amount}, status => 'pending' } );
    };
    settle( $p->refund_async( $db, { idempotency_key => "refund:test:$refund_id", %args } ) );
}
sub settled ( $p, $refund_id, $status ) {
    $p->settle_pending_refund( $db, { id => $refund_id, status => $status } );
}

subtest 'a pending refund marks the payment refund_pending, and success follows the money' => sub {
    my $p = a_payment();
    send_pending( $p, 're_prs_a', amount_cents => 4000 );
    is row($p)->{status}, 'refund_pending', 'refund_pending while the refund is pending';
    is row($p)->{refunded_cents}, 0, 'nothing is counted as returned yet';

    settled( $p, 're_prs_a', 'succeeded' );
    is row($p)->{status}, 'partially_refunded', 'a succeeded part refund: partially_refunded';
    is row($p)->{refunded_cents}, 4000, 'and counted';

    my $full = a_payment();
    send_pending( $full, 're_prs_full' );
    is row($full)->{status}, 'refund_pending', 'a pending full refund: refund_pending';
    settled( $full, 're_prs_full', 'succeeded' );
    is row($full)->{status}, 'refunded', 'succeeded: refunded';
};

subtest 'a pending refund that fails or is cancelled leaves the payment as it was' => sub {
    for my $answer (qw( failed canceled )) {
        my $p = a_payment();
        send_pending( $p, "re_prs_$answer", amount_cents => 4000 );
        is row($p)->{status}, 'refund_pending', "$answer: pending first";
        settled( $p, "re_prs_$answer", $answer );
        is row($p)->{status}, 'completed', "$answer: back to completed";
        is row($p)->{refunded_cents}, 0, "$answer: nothing returned";
    }

    my $part = a_payment();
    send_pending( $part, 're_prs_first', amount_cents => 2000 );
    settled( $part, 're_prs_first', 'succeeded' );
    send_pending( $part, 're_prs_second', amount_cents => 1000 );
    is row($part)->{status}, 'refund_pending', 'a second refund is pending on a part-refunded payment';
    settled( $part, 're_prs_second', 'failed' );
    is row($part)->{status}, 'partially_refunded', 'its failure returns it to partially_refunded';
};

subtest 'while one refund is still pending, another settling does not clear refund_pending' => sub {
    my $p = a_payment();
    send_pending( $p, 're_prs_one', amount_cents => 2000 );
    send_pending( $p, 're_prs_two', amount_cents => 1000 );
    settled( $p, 're_prs_one', 'succeeded' );
    is row($p)->{status}, 'refund_pending', 'the other is still pending';
    settled( $p, 're_prs_two', 'failed' );
    is row($p)->{status}, 'partially_refunded', 'once none is, the money decides';
};

subtest 'a pending refund of a capacity debt is refund_pending, and its success discharges the debt' => sub {
    my $p = a_payment();
    owe_increment( $db, $p, 3000 );
    is row($p)->{status}, 'completed', 'a debt is not a status';
    is row($p)->{refund_owed_cents}, 3000, 'it is the owed amount';

    my ($inc) = @{ $p->unsettled_refund_increments($db) };
    send_pending( $p, 're_prs_inc', amount_cents => $inc->{cents}, increment => 1,
        idempotency_key => "refund:capacity:@{[ $p->id ]}:$inc->{seq}" );
    is row($p)->{status}, 'refund_pending', 'refund_pending while the increment refund is pending';

    settled( $p, 're_prs_inc', 'succeeded' );
    my $r = row($p);
    is $r->{refund_owed_cents}, 0, 'the debt is discharged';
    is $r->{status}, 'partially_refunded', 'and the status follows the money';
};

done_testing;
