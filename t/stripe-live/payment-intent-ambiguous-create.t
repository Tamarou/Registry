#!/usr/bin/env perl
# ABOUTME: Gated real-Stripe test: a create whose response was lost is retried on one key and Stripe returns the one intent.
# ABOUTME: Requires STRIPE_SECRET_KEY (sk_test_); skips entirely without one. A refusal Stripe states still fails the row.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::Promise;
use Test::Registry::StripeConnect;
use Test::Registry::DB;
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Async qw( settle );

use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Payment;

plan skip_all => 'STRIPE_SECRET_KEY (sk_test_) not set'
    unless Test::Registry::StripeConnect::available();

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $slug  = "amb_live_$$";
my $admin = Registry::DAO::User->create( $db, {
    username => "amb_admin_$$", email => "amb_admin_$$\@test.example",
    name => 'Ambiguous Admin', user_type => 'admin' } );
Registry::DAO::Tenant->provision( $db, { name => "Ambiguous create $$", slug => $slug, users => [$admin] } );
my $tdb = $dao->connect_schema($slug)->db;

note 'Waiting for charges_enabled on ready Stripe test account (up to 180s)...';
my $acct = Test::Registry::StripeConnect::ready_account();
like $acct, qr/^acct_/, 'ready account id obtained';
$db->query(
    'UPDATE registry.tenants SET stripe_connect_account_id = $1, stripe_charges_enabled = TRUE,
            stripe_details_submitted = TRUE WHERE slug = $2', $acct, $slug );
give_tenant_terms( $db, $slug, { rate => '0.025' } );

my $user = Registry::DAO::User->create( $tdb, {
    username => "amb_parent_$$", email => "amb_parent_$$\@test.example",
    name => 'Ambiguous Parent', user_type => 'parent' } );

# Payment->create seeds a fresh idempotency token per row, so each row's
# intent is created under its own key.
sub seller_payment ($amount_cents) {
    return Registry::DAO::Payment->create( $tdb, {
        user_id => $user->id, amount_cents => $amount_cents,
        metadata => { tenant_slug => $slug } } );
}

sub reloaded ($payment) { Registry::DAO::Payment->find( $tdb, { id => $payment->id } ) }

subtest 'a lost response is retried on the same row and key, and Stripe returns the one intent' => sub {
    my $payment = seller_payment(5000);

    # Stripe makes the intent; the response is then lost on its way back.
    my $made;
    {
        no warnings 'redefine';
        my $real = \&Registry::Service::Stripe::create_payment_intent_async;
        local *Registry::Service::Stripe::create_payment_intent_async = sub ( $self, $params ) {
            return $real->( $self, $params )->then( sub ($intent) {
                $made = $intent->{id};
                die "Premature connection close\n";
            } );
        };
        eval { settle( reloaded($payment)->create_payment_intent_async($tdb) ) };
        like $@, qr/Failed to create payment intent: Premature connection close/, 'the create failed';
    }
    like $made, qr/^pi_/, 'but Stripe had made an intent';
    is reloaded($payment)->status, 'pending', 'the payment is still pending, not failed';

    my $retry = settle( reloaded($payment)->create_payment_intent_async($tdb) );
    is $retry->{payment_intent_id}, $made, 'the retry, on the same key, returns the intent already made';
    is reloaded($payment)->stripe_payment_intent_id, $made, 'and it is the one the payment records';
};

subtest 'a refusal Stripe states fails the payment' => sub {
    # Below Stripe's minimum charge: invalid_request_error, which made nothing.
    my $payment = seller_payment(10);
    eval { settle( reloaded($payment)->create_payment_intent_async($tdb) ) };
    like $@, qr/Failed to create payment intent: Stripe invalid_request_error/, 'Stripe refused it';
    is reloaded($payment)->status, 'failed', 'and the payment is failed';
};

subtest 'a concurrent duplicate create is never classed as a refusal' => sub {
    my $payment = seller_payment(5000);
    # Two creates on one key at once: Stripe may answer one with HTTP 409
    # idempotency_key_in_use, an invalid_request_error by type. Whatever it
    # answers, an error here must not fail the row; the retry settles it.
    my @both = map { reloaded($payment)->create_payment_intent_async($tdb)->then( sub { 'ok' }, sub ($e) { "$e" } ) } 1, 2;
    # all() resolves with one [value] per promise; settle keeps only its first
    # argument, so gather every answer into one list before settling.
    my @answers = @{ settle( Mojo::Promise->all(@both)->then( sub { [ map { $_->[0] } @_ ] } ) ) };
    is scalar @answers, 2, 'both creates answered';
    note "answers: @answers";
    for my $a ( grep { $_ ne 'ok' } @answers ) {
        like $a, qr/idempotency_key_in_use|Failed to create/, 'an error is the duplicate in progress';
        is Registry::DAO::Payment->intent_create_outcome( $a =~ s/\AFailed to create payment intent: //r ), 'unknown', 'and is not a refusal';
    }
    isnt reloaded($payment)->status, 'failed', 'the row is not failed';
    my $retry = settle( reloaded($payment)->create_payment_intent_async($tdb) );
    like $retry->{payment_intent_id}, qr/^pi_/, 'the retry returns the one intent';
};

done_testing;
