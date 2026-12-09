#!/usr/bin/env perl
# ABOUTME: A declined instalment invoice walks Stripe's retries to a final failure, then is voided, as missed_payment reads it.
# ABOUTME: Runs on a test clock; requires STRIPE_SECRET_KEY (sk_test_) and skips entirely without one.

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(signatures);
use Test::More;
use Test::Registry::StripeConnect;
use Registry::Service::Stripe;
use Registry::DAO::Payment;
use Registry::PriceOps::Instalments ();

plan skip_all => 'STRIPE_SECRET_KEY (sk_test_) not set'
    unless Test::Registry::StripeConnect::available();

my $stripe;
my @clocks;
END {
    local $?;
    my $s = $stripe or return;
    # Deleting a test clock deletes its customers and their schedules.
    for my $id (@clocks) {
        eval { $s->_await( $s->_request_async( 'DELETE', "test_helpers/test_clocks/$id" ) ); 1 }
            or warn "# could not delete $id: $@";
    }
}

my $acct = Test::Registry::StripeConnect::ready_account();
like $acct, qr/^acct_/, "a charges_enabled connected account ($acct)";
$stripe = Registry::Service::Stripe->from_env->for_account($acct);

# A read can land while Stripe is still working the invoice after the clock moved; Stripe then
# answers lock_timeout and asks for a retry. Reads are retried for that alone; writes never are.
sub api ( $method, $path, $params = {} ) {
    for my $try ( 1 .. 10 ) {
        my $got = eval { $stripe->_await( $stripe->_request_async( $method, $path, $params ) ) };
        return $got if $got;
        die $@ unless $method eq 'GET' && $@ =~ /\(lock_timeout\)/ && $try < 10;
        sleep 2;
    }
}
sub noon ($ymd) { Registry::DAO::Payment::_epoch_for_date($ymd) }

sub advance ( $clock, $to ) {
    api( POST => "test_helpers/test_clocks/$clock->{id}/advance", { frozen_time => $to } );
    for ( 1 .. 120 ) {
        return if api( GET => "test_helpers/test_clocks/$clock->{id}" )->{status} eq 'ready';
        sleep 2;
    }
    die "test clock $clock->{id} did not reach $to\n";
}

my $product = $stripe->_await( $stripe->create_product_async( {
    name => 'Summer Camp', 'metadata[purpose]' => 'registry-test-suite' } ) );

# A customer whose card attaches but declines every charge (Stripe's
# "decline after attaching" test card, 4000 0000 0000 0341), on a test clock.
my $first = '2027-01-15';
my $parts = Registry::PriceOps::Instalments::parts( 10000, { count => 3, cadence => 'monthly' }, $first );
my $clock = api( POST => 'test_helpers/test_clocks', { frozen_time => noon($first) + 3600, name => 'registry missed payment' } );
push @clocks, $clock->{id};
my $cus  = $stripe->create_customer( { test_clock => $clock->{id}, 'metadata[purpose]' => 'registry-test-suite' } );
my $card = api( POST => 'payment_methods', { type => 'card', 'card[token]' => 'tok_chargeCustomerFail' } );
api( POST => "payment_methods/$card->{id}/attach", { customer => $cus->{id} } );

my $made = eval { $stripe->create_subscription_schedule( Registry::DAO::Payment::instalment_schedule_params( {
    product => $product->{id}, customer => $cus->{id}, payment_method => $card->{id},
    revenue_share_pct => 2.5, currency => 'usd', description => 'Summer Camp', cadence => 'monthly',
    entitlement_id => '00000000-0000-4000-8000-0000000000f1',
    instalments => [ @{$parts}[ 1 .. $#$parts ] ],
} ) ) };
ok $made, 'the schedule was created' or BAIL_OUT("no schedule: $@");

# Part two falls due and, an hour later, is finalized and charged: declined.
advance( $clock, noon( $parts->[1]{due_date} ) + 2 * 3600 );
my $sub = $stripe->retrieve_subscription_schedule( $made->{id} )->{subscription};
$sub = $sub->{id} if ref $sub;
my ($invoice) = sort { $a->{created} <=> $b->{created} }
    @{ $stripe->list_invoices( { subscription => $sub, limit => 10 } )->{data} // [] };
ok $invoice, "Stripe raised part two's invoice ($invoice->{id})" or BAIL_OUT('no invoice');

# What each failed attempt reports, until Stripe stops: [ attempt_count, next_payment_attempt ].
sub at_stripe { api( GET => "invoices/$invoice->{id}" ) }
my ( @seen, @history );
sub look {
    my $now = at_stripe();
    push @seen, $now;
    # Kept for the failure diagnostic only: what Stripe said, and when, per look.
    push @history, { look => scalar @seen, at => time, attempt_count => $now->{attempt_count},
        next_payment_attempt => $now->{next_payment_attempt},
        clock => api( GET => "test_helpers/test_clocks/$clock->{id}" )->{frozen_time} };
    return $now;
}

# Walk to Stripe's documented end (no next attempt), bounded by the clock on the wall, not a
# count of passes: Stripe's schedule may be long, and recording an attempt may lag the test clock.
my $deadline = time + 15 * 60;
my $now = look();
while ( $now->{next_payment_attempt} && time < $deadline ) {
    my ( $count, $due ) = ( $now->{attempt_count}, $now->{next_payment_attempt} );
    # A clock already past the attempt is not advanced again: the attempt is only late.
    advance( $clock, $due + 3600 ) if api( GET => "test_helpers/test_clocks/$clock->{id}" )->{frozen_time} < $due + 3600;
    # Wait in place for the attempt to be recorded (or the next one rescheduled).
    until ( time >= $deadline ) {
        my $seen = at_stripe();
        last if $seen->{attempt_count} > $count || ( $seen->{next_payment_attempt} // 0 ) != $due;
        sleep 2;
    }
    $now = look();
}

subtest 'while Stripe still retries, the failure is not final' => sub {
    my $first_failure = $seen[0];
    is $first_failure->{status}, 'open', 'a declined invoice stays open, so it is still payable';
    cmp_ok $first_failure->{attempt_count}, '>=', 1, 'at least one attempt is counted';
    ok $first_failure->{next_payment_attempt}, 'and Stripe reports when it will try next';
    like $first_failure->{hosted_invoice_url}, qr{^https://}, 'with the hosted page the family pays on';
    like $first_failure->{amount_due}, qr/^\d+$/, 'and what is due';
};

subtest "Stripe's last failed attempt reports no next attempt and leaves the invoice open" => sub {
    my $last = $seen[-1];
    ok !$last->{next_payment_attempt}, 'next_payment_attempt is null'
        or diag explain { looks => scalar @seen, history => \@history };
    is $last->{status}, 'open', 'the invoice is still open';
    cmp_ok $last->{attempt_count}, '>', $seen[0]{attempt_count}, 'after more attempts than the first';
    like $last->{hosted_invoice_url}, qr{^https://}, 'and still has its pay link';

    # What InstalmentReconcile reads: the open invoice, with its last charge expanded.
    my ($listed) = grep { $_->{id} eq $invoice->{id} }
        @{ $stripe->list_invoices( { subscription => $sub, status => 'open', limit => 100, 'expand[]' => 'data.charge' } )->{data} // [] };
    ok $listed, 'the open invoice is listed';
    is ref $listed->{charge}, 'HASH', 'with its last charge expanded';
    like $listed->{charge}{created}, qr/^\d+$/, 'and when that attempt was made';

    # What decides whether it is a missed payment: the subscription is still billing.
    like $stripe->retrieve_subscription($sub)->{status}, qr/^(?:active|past_due|unpaid|canceled)$/, 'the subscription reports a status';
};

# Task 21's cancel job voids an ended place's open invoice, with no
# idempotency key (Stripe would replay a refused void on every retry).
subtest 'an open missed invoice is voided' => sub {
    my $voided = $stripe->void_invoice( $invoice->{id} );
    is $voided->{status}, 'void', 'Stripe voids it';
    is $stripe->retrieve_invoice( $invoice->{id} )->{status}, 'void', 'and reports it void';
};

done_testing;
