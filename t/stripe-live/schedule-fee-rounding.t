#!/usr/bin/env perl
# ABOUTME: Records how Stripe rounds the fee on an instalment invoice when application_fee_percent lands on a half cent.
# ABOUTME: Stripe rounds a schedule's fee half up (ADR 005, 7c exception); requires STRIPE_SECRET_KEY (sk_test_).

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(signatures);
use Test::More;
use Test::Registry::StripeConnect;
use Registry::Service::Stripe;
use Registry::DAO::Payment;

plan skip_all => 'STRIPE_SECRET_KEY (sk_test_) not set'
    unless Test::Registry::StripeConnect::available();

my $stripe;
my ( @schedules, @customers );
END {
    local $?;
    my $s = $stripe or return;
    for my $id (@schedules) {
        eval { $s->cancel_subscription_schedule($id); 1 } or warn "# could not cancel $id: $@";
    }
    for my $id (@customers) {
        eval { $s->_await( $s->delete_customer_async($id) ); 1 } or warn "# could not delete $id: $@";
    }
}

my $acct = Test::Registry::StripeConnect::ready_account();
like $acct, qr/^acct_/, "a charges_enabled connected account ($acct)";
$stripe = Registry::Service::Stripe->from_env->for_account($acct);

my $product = $stripe->_await( $stripe->create_product_async( {
    name => 'Fee rounding probe', 'metadata[purpose]' => 'registry-test-suite' } ) );

# 2.5% of 1020 is 25.5: half to even is 26, half up 26, half down 25.
# 2.5% of 980 is 24.5: half to even is 24, half up 25, half down 24.
# Only the pair tells half to even from the other two.
for my $amount ( 1020, 980 ) {
    subtest "stripe's fee on a $amount cent instalment at 2.5%" => sub {
        my $customer = $stripe->create_customer( { email => 'rounding@tamarou.com', 'metadata[purpose]' => 'registry-test-suite' } );
        push @customers, $customer->{id};
        my $pm = $stripe->_await( $stripe->create_payment_method_async( { type => 'card', 'card[token]' => 'tok_visa' } ) );
        $stripe->_await( $stripe->attach_payment_method_async( $pm->{id}, $customer->{id} ) );

        my $params = Registry::DAO::Payment::instalment_schedule_params( {
            product => $product->{id}, customer => $customer->{id}, payment_method => $pm->{id},
            revenue_share_pct => 2.5, currency => 'usd', description => 'Fee rounding probe', cadence => 'monthly',
            entitlement_id => '00000000-0000-4000-8000-0000000000f2',
            instalments => [ { amount_cents => $amount, due_date => '2027-07-01' } ],
        } );
        $params->{start_date} = 'now';
        my $schedule = eval { $stripe->create_subscription_schedule($params) };
        ok $schedule, 'a schedule that bills at once' or do { diag $@; return };
        push @schedules, $schedule->{id};

        my $sub_id  = ref $schedule->{subscription} ? $schedule->{subscription}{id} : $schedule->{subscription};
        my $invoice = $stripe->_await( $stripe->retrieve_invoice_async(
            $stripe->_await( $stripe->retrieve_subscription_async($sub_id) )->{latest_invoice} ) );
        # Stripe holds a schedule's invoice in draft for about an hour; finalize and pay it now.
        $invoice = $stripe->_await( $stripe->_request_async( 'POST', "invoices/$invoice->{id}/finalize" ) )
            if $invoice->{status} eq 'draft';
        $invoice = $stripe->_await( $stripe->_request_async( 'POST', "invoices/$invoice->{id}/pay" ) )
            if $invoice->{status} eq 'open';
        for ( 1 .. 15 ) {
            last if $invoice->{status} eq 'paid';
            sleep 2;
            $invoice = $stripe->_await( $stripe->retrieve_invoice_async( $invoice->{id} ) );
        }
        is $invoice->{status}, 'paid', 'the invoice was paid' or return;
        is $invoice->{amount_paid}, $amount, 'for the whole instalment';

        # ADR 005, ruling 7c's exception: schedule fees are Stripe's, rounded half up.
        my $expected = int( ( $amount * 250 + 5_000 ) / 10_000 );
        note "Stripe's application_fee_amount on $amount at 2.5%: " . ( $invoice->{application_fee_amount} // 'none' )
            . ", half up: $expected, Registry's one-time half to even: "
            . Registry::DAO::Payment::application_fee_cents( $amount, '0.025' );
        is $invoice->{application_fee_amount}, $expected,
            "Stripe rounds the schedule fee half up ($expected), as ADR 005's 7c exception records";
    };
}

done_testing;
