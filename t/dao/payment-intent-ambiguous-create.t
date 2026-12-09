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
my $admin = $dao->create( User => { username => 'amb_admin', user_type => 'admin',
    email => 'amb_admin@test.example', name => 'Amy Admin' } );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $admin->id );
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
    # Stripe's concurrent-duplicate answer (HTTP 409): an invalid_request_error by type, told apart by its code.
    'Stripe invalid_request_error: There is currently another request in progress using this idempotency key. (idempotency_key_in_use)',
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

subtest 'a retry whose parameters changed alerts staff and warns, and stays pending' => sub {
    my $error = 'Stripe idempotency_error: Keys for idempotent requests can only be used with the same parameters they were first used with.';
    my $p = a_payment();
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    my ( undef, $err ) = create_with( $p, $error );
    like $err, qr/Failed to create payment intent/, 'the caller is told';
    is row($p)->{status}, 'pending', 'the row stays pending';
    is $tdb->query( q{SELECT count(*) FROM notifications WHERE message LIKE ?}, '%' . $p->id . '%' )->array->[0], 1,
        'one alert goes to the studio admins naming the payment';
    like "@warned", qr/idempotency_error.*\Q@{[ $p->id ]}\E|\Q@{[ $p->id ]}\E.*idempotency_error/s, 'and it is logged';
    is Registry::DAO::Payment->intent_create_outcome($error), 'unknown', 'it is still not a refusal';
};

subtest 'an error from before any request was sent fails the row' => sub {
    my $p = a_payment();
    $tdb->query( q{UPDATE payments SET metadata = metadata - 'stripe_account_id' WHERE id = ?}, $p->id );
    @KEYS = ();
    my ( undef, $err ) = create_with( $p, { id => 'pi_never', client_secret => 's', status => 'requires_payment_method' } );
    like $err, qr/no seller Stripe account/, 'the caller is told why';
    is scalar @KEYS, 0, 'nothing was sent to Stripe';
    is row($p)->{status}, 'failed', 'so nothing can be waiting on a retry: the row is failed';
};

subtest 'classification is of the error text alone' => sub {
    is Registry::DAO::Payment->intent_create_outcome($_), 'unknown', 'unknown: ' . ( $_ // 'undef' ) for @AMBIGUOUS, '', undef;
    is Registry::DAO::Payment->intent_create_outcome($_), 'refused', "refused: $_" for @DEFINITE;
};

done_testing;
