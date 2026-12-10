#!/usr/bin/env perl
# ABOUTME: Once a missed payment ends a place, its open invoice is voided at Stripe so it cannot be paid for a place that is gone.
# ABOUTME: Stripe answers are swapped in place on Registry::Service::Stripe, with the invoice shapes it returns.

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is ok is_deeply like subtest )];
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::PricingProbe ();
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::Async qw( promised );
use Registry::DAO::Payment;
use Registry::Job::InstalmentSchedule;
use Registry::Service::Stripe;

my $t_db = Test::Registry::DB->new;
my $db   = $t_db->db->db;
my $seller = Test::Registry::Fixtures::platform_seller($db);
Test::Registry::PricingProbe::give_tenant_terms( $db, $seller, { rate => '0.025', name => 'Solo' } );

# A child's entitlement ended unpaid on invoice $invoice_id.
sub ended ($invoice_id = 'in_missed_1') {
    my $c = instalment_checkout( $db, slug => $seller );
    $c->{entitlement} = $c->{entitlement}->end( $db, 'unpaid', $invoice_id );
    return $c;
}

# Stripe's side: invoice $id is at $status; a void changes it. $on{void_dies}
# makes the void fail with Stripe's error, the invoice then being at $on{then}.
sub with_stripe ( $code, $id, $status, %on ) {
    my ( @calls, $void_calls, %voided );
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_invoice_async = promised sub ( $s, $inv ) {
        push @calls, [ retrieve_invoice => $inv ];
        return { id => $inv, object => 'invoice', status => $voided{$inv} ? 'void' : $status };
    };
    local *Registry::Service::Stripe::void_invoice_async = promised sub ( $s, $inv, $p = {} ) {
        push @calls, [ void_invoice => $inv, $p ];
        if ( $on{void_dies} && !( $on{once} && $void_calls++ ) ) { $status = $on{then}; die "Stripe invalid_request_error: Only open invoices can be voided\n" }
        $voided{$inv} = 1;
        return { id => $inv, object => 'invoice', status => 'void' };
    };
    local *Registry::Service::Stripe::retrieve_payment_intent_async = promised sub ( $s, $pi ) { { id => $pi } };
    my $result = eval { $code->() };
    return ( \@calls, $result, $@ );
}

subtest 'an open missed invoice is voided' => sub {
    my $c = ended();
    my ( $calls, $got ) = with_stripe( sub { $c->{payment}->void_missed_invoice( $db, $c->{entitlement} ) },
        'in_missed_1', 'open' );
    is $got, 'in_missed_1', 'the invoice it voided';
    my ($void) = grep { $_->[0] eq 'void_invoice' } @$calls;
    is $void->[1], 'in_missed_1', 'Stripe is asked to void it';
    ok !exists $void->[2]{_idempotency_key},
        'with no idempotency key: Stripe stores a refused request and would replay the refusal on every retry';
};

subtest 'a paid or voided invoice is left alone' => sub {
    for my $status (qw( paid void uncollectible )) {
        my $c = ended();
        my ( $calls, $got, $err ) = with_stripe( sub { $c->{payment}->void_missed_invoice( $db, $c->{entitlement} ) }, 'in_missed_1', $status );
        is $err, '', "$status: no error";
        ok !grep( { $_->[0] eq 'void_invoice' } @$calls ), "$status: nothing voided";
    }
};

subtest 'a void that lost a race to payment is tolerated, one that failed is not' => sub {
    my $c = ended();
    my ( undef, undef, $err ) = with_stripe( sub { $c->{payment}->void_missed_invoice( $db, $c->{entitlement} ) },
        'in_missed_1', 'open', void_dies => 1, then => 'paid' );
    is $err, '', 'the invoice was paid meanwhile: fine';

    ( undef, undef, $err ) = with_stripe( sub { $c->{payment}->void_missed_invoice( $db, $c->{entitlement} ) },
        'in_missed_1', 'open', void_dies => 1, then => 'open' );
    like $err, qr/Only open invoices/, 'still open and not voided: the job must retry';
};

subtest 'a void Stripe refused once voids when the job retries' => sub {
    my $c = ended();
    my ( $calls, undef, $err ) = with_stripe( sub {
        eval { $c->{payment}->void_missed_invoice( $db, $c->{entitlement} ) };    # the refused attempt: the job dies and retries
        $c->{payment}->void_missed_invoice( $db, $c->{entitlement} );
    }, 'in_missed_1', 'open', void_dies => 1, once => 1, then => 'open' );
    is $err, '', 'the retry succeeds';
    is scalar( grep { $_->[0] eq 'void_invoice' } @$calls ), 2, 'asking Stripe again, not replaying the refusal';
};

subtest 'an entitlement not ended for a missed payment asks Stripe nothing' => sub {
    my $c = instalment_checkout( $db, slug => $seller );
    $c->{entitlement} = $c->{entitlement}->end( $db, 'expired', 'occurrence ended' );
    my ( $calls, $got ) = with_stripe( sub { $c->{payment}->void_missed_invoice( $db, $c->{entitlement} ) }, 'x', 'open' );
    ok !defined $got && !@$calls, 'no calls';
};

subtest 'the cancel job voids it after the schedule' => sub {
    my $c = ended();
    my ( $calls ) = with_stripe( sub {
        Registry::Job::InstalmentSchedule->new->act_on( $db, $c->{entitlement}, 'cancel_instalment_schedule' ) }, 'in_missed_1', 'open' );
    ok scalar( grep { $_->[0] eq 'void_invoice' } @$calls ), 'the open invoice was voided';
};

subtest 'every invoice the place still owed is voided, not only the first' => sub {
    my $c = instalment_checkout( $db, slug => $seller, missed_payment => { kind => 'grace', days => 7 } );
    $c->{entitlement}->mark_past_due( $db, 'in_owed_first',  '2026-11-01 00:00+00' );
    $c->{entitlement}->mark_past_due( $db, 'in_owed_second', '2026-11-08 00:00+00' );
    $c->{entitlement} = $c->{entitlement}->end( $db, 'unpaid', 'in_owed_first' );

    my ( $calls, $got ) = with_stripe( sub { $c->{payment}->void_missed_invoice( $db, $c->{entitlement} ) },
        'in_owed_first', 'open' );
    is_deeply [ map { $_->[1] } grep { $_->[0] eq 'void_invoice' } @$calls ], [qw( in_owed_first in_owed_second )],
        'both open invoices are voided at Stripe, so neither can be paid for a place that is gone';
    is $got, 'in_owed_first', 'the first is the one reported';
};

# A schedule row of $c's entitlement, bound to Stripe invoice $invoice_id.
sub bound_row ( $c, $seq, $status, $invoice_id ) {
    return $db->insert( 'payments', {
        user_id => $c->{parent}, amount_cents => 3333, currency => 'USD', status => $status,
        instalment_seq => $seq, instalment_count => 4, stripe_schedule_id => 'sub_sched_void',
        entitlement_id => $c->{entitlement}->id,
        metadata => { -json => { stripe_invoice_id => $invoice_id } },
    }, { returning => 'id' } )->hash->{id};
}

sub row_status ($id) { $db->select( 'payments', 'status', { id => $id } )->array->[0] }

subtest 'the row of an invoice voided, or found void, is cancelled, so nothing shows it owed' => sub {
    for my $at (qw( open void )) {
        my $c = ended();
        my $row = bound_row( $c, 2, 'failed', 'in_missed_1' );
        with_stripe( sub { $c->{payment}->void_missed_invoice( $db, $c->{entitlement} ) }, 'in_missed_1', $at );
        is row_status($row), 'cancelled', "invoice $at: its failed row is cancelled";
    }
    my $c = ended();
    my $row = bound_row( $c, 2, 'failed', 'in_missed_1' );
    with_stripe( sub { $c->{payment}->void_missed_invoice( $db, $c->{entitlement} ) }, 'in_missed_1', 'paid' );
    is row_status($row), 'failed', 'a paid invoice leaves its row as it is';
};

subtest 'an invoice Stripe finalized for the next instalment is voided with the place, and its row cancelled' => sub {
    my $c = ended();
    my $failed = bound_row( $c, 2, 'failed',  'in_missed_1' );
    my $next   = bound_row( $c, 3, 'pending', 'in_next_month' );
    my $paid   = bound_row( $c, 4, 'completed', 'in_already_paid' );
    my ($calls) = with_stripe( sub { $c->{payment}->void_missed_invoice( $db, $c->{entitlement} ) }, 'in_missed_1', 'open' );
    is_deeply [ sort map { $_->[1] } grep { $_->[0] eq 'void_invoice' } @$calls ], [qw( in_missed_1 in_next_month )],
        'both open invoices are voided, and a paid one is not asked about';
    is row_status($next), 'cancelled', "the next month's row is cancelled";
    is row_status($paid), 'completed', 'a row that took money is not';
};
