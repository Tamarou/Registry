#!/usr/bin/env perl
# ABOUTME: A payment intent create whose outcome is unknown is retried on the same row and key; only a definite refusal fails the row.
# ABOUTME: A lost response may have made the intent, so a new row (new key) would make a second one that is never cancelled.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';
use Mojo::Promise;
use Test::Registry::DB;
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Fixtures;
use Test::Registry::Async qw( settle );
use Registry::DAO::Payment;
use Registry::Service::Stripe;

local $ENV{STRIPE_SECRET_KEY} = 'sk_test_ambiguous_create';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $slug    = 'amb_create';
Test::Registry::Fixtures::create_tenant( $db, { name => 'Ambiguous Studio', slug => $slug } );
$db->query( 'UPDATE registry.tenants SET stripe_connect_account_id = ? WHERE slug = ?', 'acct_amb_create', $slug );
state_platform_terms( $db, $slug, { rate => 0 } );
my $parent = $dao->create( User => { username => 'amb_parent', user_type => 'parent',
    email => 'amb@test.example', name => 'Amy Ambiguous' } );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $parent->id );
my $tdb = $dao->connect_schema($slug)->db;

sub a_payment () {
    return Registry::DAO::Payment->create( $tdb, { user_id => $parent->id, amount_cents => 5000,
        status => 'pending', metadata => { tenant_slug => $slug, enrollment_items => [] } } );
}
sub row ($p) { $tdb->select( 'payments', '*', { id => $p->id } )->hash }

# Asked only through the create_payment_intent_async stand-in; @KEYS are the idempotency keys it saw.
my @KEYS;
sub create_with ( $payment, $answer ) {
    no warnings 'redefine';
    local *Registry::Service::Stripe::create_payment_intent_async = sub ( $s, $params ) {
        push @KEYS, $params->{_idempotency_key};
        return ref $answer ? Mojo::Promise->resolve($answer) : Mojo::Promise->reject($answer);
    };
    my $fresh = Registry::DAO::Payment->find( $tdb, { id => $payment->id } );
    my $out = eval { settle( $fresh->create_payment_intent_async($tdb) ) };
    return ( $out, $@ );
}

my @AMBIGUOUS = (
    'Premature connection close',
    'Inactivity timeout',
    'Connect timeout',
    'Stripe api_error: An error occurred with our API. (lock_timeout)',
    'Stripe idempotency_error: A request with this key is in progress. (idempotency_key_in_use)',
    'Stripe API Error: HTTP 502 - <html>Bad Gateway</html>',
);
my @DEFINITE = (
    'Stripe card_error: Your card was declined. (card_declined)',
    'Stripe invalid_request_error: Invalid currency: xyz. (parameter_invalid_string)',
    'Stripe authentication_error: Invalid API Key provided.',
    'Stripe permission_error: The provided key does not have access.',
    'Stripe rate_limit_error: Too many requests.',
);

subtest 'an ambiguous failure leaves the row pending, and the retry uses the same key' => sub {
    for my $error (@AMBIGUOUS) {
        my $p = a_payment();
        @KEYS = ();
        my ( undef, $err ) = create_with( $p, $error );
        like $err, qr/Failed to create payment intent/, "the caller is told: $error";
        is row($p)->{status}, 'pending', 'the row is still pending';
        is row($p)->{error_message}, undef, 'and records no failure';

        my ( $intent, $err2 ) = create_with( $p, { id => 'pi_amb_ok', client_secret => 'sec',
            status => 'requires_payment_method' } );
        is $err2, '', 'the retry settles';
        is $intent->{payment_intent_id}, 'pi_amb_ok', 'and returns the intent';
        is scalar @KEYS, 2, 'two creates were sent';
        is $KEYS[1], $KEYS[0], 'under one idempotency key, so Stripe makes one intent';
    }
};

subtest 'a definite refusal fails the row' => sub {
    for my $error (@DEFINITE) {
        my $p = a_payment();
        my ( undef, $err ) = create_with( $p, $error );
        like $err, qr/Failed to create payment intent/, "the caller is told: $error";
        is row($p)->{status}, 'failed', 'the row is failed';
        like row($p)->{error_message}, qr/\S/, 'with the reason';
    }
};

subtest 'classification is of the error text alone' => sub {
    is Registry::DAO::Payment->intent_create_outcome($_), 'unknown', 'unknown: ' . ( $_ // 'undef' ) for @AMBIGUOUS, '', undef;
    is Registry::DAO::Payment->intent_create_outcome($_), 'refused', "refused: $_" for @DEFINITE;
};

done_testing;
