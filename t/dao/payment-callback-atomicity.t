#!/usr/bin/env perl
# ABOUTME: The parent-return callback settles a session cart's charge under the payment row's lock, in one transaction.
# ABOUTME: The payment step only settles the charge; the children's entitlements are completion's, the next step.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Sessions qw( make_session session_offer held_cart );
use Test::Registry::Async qw( settle );
use Registry::DAO::FamilyMember;
use Registry::DAO::Payment;
use Registry::DAO::WorkflowRun;
use Registry::Service::Stripe;
use Mojo::Promise;
use Mojo::Pg;
use POSIX ();
use Test::Registry::Fork qw( forget_inherited_handles reap );

local $ENV{STRIPE_SECRET_KEY} = 'sk_test_callback_atomicity';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $platform = Test::Registry::Fixtures::platform_seller($db);
$db->query( q{UPDATE registry.tenants SET stripe_charges_enabled = TRUE, stripe_details_submitted = TRUE
               WHERE slug = ?}, $platform );
state_platform_terms( $db, $platform, { rate => 0 } );
my $uri = $test_db->uri;

my $parent = Test::Registry::Fixtures::create_user( $db, {
    username => 'cb_parent', name => 'CB Parent', email => 'cb@test.local' } );
my $kids = 0;

# A one-child cart whose charge was started: its payment row stores the
# intent Registry created, as the step leaves it when the card form is shown.
sub started_cart () {
    my $kid = Registry::DAO::FamilyMember->create( $db, {
        family_id => $parent->id, child_name => 'CB Kid ' . ++$kids, birth_date => '2018-01-01' } );
    my $session = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ] );
    my ( $run, $step ) = held_cart( $dao, $parent->id,
        [ $kid->id, $session->id, session_offer( $db, $session, price_cents => 10000 )->id, 'pay' ] );
    my $payment = $step->owed_payment( $db, $run )->{payment};
    $payment->_record_intent( $db, { id => 'pi_cb_' . $payment->id, client_secret => 's' } );
    return ( $run, $step, Registry::DAO::Payment->find( $db, { id => $payment->id } ) );
}

# The real _apply_intent runs against this: only the network call is stood in for.
sub intent_for ($payment, %over) {
    return {
        id             => 'pi_cb_' . $payment->id,
        status         => 'succeeded',
        amount         => 10000,
        payment_method => 'pm_cb_test',
        metadata       => { payment_id => $payment->id },
        %over,
    };
}

# A guard: while it lives the database refuses any write to a payment's platform fee, and
# dropping it (even when the settlement dies) puts the trigger back to nothing.
sub no_fee_write ($db) {
    $db->query( q{CREATE FUNCTION cb_no_fee() RETURNS trigger LANGUAGE plpgsql
                  AS $$ BEGIN RAISE EXCEPTION 'probe: failed after the completed-write'; END $$} );
    $db->query( q{CREATE TRIGGER cb_no_fee BEFORE UPDATE ON registry.payments FOR EACH ROW
                  WHEN (NEW.platform_fee_cents IS DISTINCT FROM OLD.platform_fee_cents)
                  EXECUTE FUNCTION cb_no_fee()} );
    return bless { db => $db }, 'NoFeeWrite';
}
sub NoFeeWrite::DESTROY ($self) {
    local ( $@, $? );
    $self->{db}->query('DROP TRIGGER IF EXISTS cb_no_fee ON registry.payments');
    $self->{db}->query('DROP FUNCTION IF EXISTS cb_no_fee()');
}

sub status_of ($payment) { Registry::DAO::Payment->find( $db, { id => $payment->id } )->status }

subtest 'a clean return completes the payment and hands the run on' => sub {
    my ( $run, $step, $payment ) = started_cart();

    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async =
        sub { Mojo::Promise->resolve( intent_for($payment) ) };

    my $result = settle( $run->process( $db, $step, { payment_intent_id => 'pi_cb_' . $payment->id } ) );

    ok !$result->{errors}, 'no refusal' or diag explain $result;
    is status_of($payment), 'completed', 'payment is completed';
    is Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->latest_step($db)->slug, 'payment',
        'the run is past its payment';
    is $db->query( 'SELECT count(*) FROM entitlements WHERE payment_id = ?', $payment->id )->array->[0], 0,
        'the payment step grants nothing itself';
};

subtest 'a failure inside the settlement rolls the completed-write back' => sub {
    my ( $run, $step, $payment ) = started_cart();

    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async =
        sub { Mojo::Promise->resolve( intent_for( $payment, application_fee_amount => 100 ) ) };
    # The database refuses the fee write that follows mark_completed, inside the
    # transaction they share. record_platform_fee swallows the error itself, so
    # only the aborted transaction can keep the completed-write from committing.
    my $no_fee = no_fee_write($db);

    my @warned;
    my $got = do {
        local $SIG{__WARN__} = sub { push @warned, @_ };
        settle( $step->handle_payment_callback( $db, $run, { payment_intent_id => 'pi_cb_' . $payment->id } ) );
    };
    undef $no_fee;

    like "@warned", qr/probe: failed after the completed-write/, 'the failed fee write was reported';
    like $got->{errors}[0], qr/could not be checked just now/, 'the callback refuses rather than reporting a settled payment';
    is status_of($payment), 'pending', 'the completed-write is rolled back with it';
};

subtest 'the settlement holds the payment row while it decides' => sub {
    # A second backend, in its own process, holds the row's lock and settles the
    # reprices the cart (as a refresh mid-flight does) while the callback queues
    # behind it. A callback that took the lock compares the intent with the price
    # as it then is, and refuses; one that read the row first would settle a
    # $100 charge against a cart now priced at $120.
    my ( $run, $step, $payment ) = started_cart();

    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async =
        sub { Mojo::Promise->resolve( intent_for($payment) ) };

    pipe( my $from_child, my $child_out ) or die "pipe: $!";
    my $pid = fork // die "fork: $!";
    if ( !$pid ) {
        forget_inherited_handles();
        close $from_child;
        my $other = Mojo::Pg->new($uri)->db;
        my $tx    = $other->begin;
        $other->query( 'SELECT id FROM registry.payments WHERE id = ? FOR UPDATE', $payment->id );
        syswrite $child_out, "locked\n";
        for ( 1 .. 200 ) {    # up to 10s for the callback to arrive and queue behind us
            last if $other->query( q{SELECT 1 FROM pg_stat_activity
                WHERE wait_event_type = 'Lock' AND pid <> pg_backend_pid()} )->rows;
            select undef, undef, undef, 0.05;
        }
        $other->query( q{UPDATE registry.payments SET amount_cents = 12000 WHERE id = ?},
            $payment->id );
        $tx->commit;
        POSIX::_exit(0);
    }
    close $child_out;
    is scalar <$from_child>, "locked\n", 'a second backend holds the payment row';

    my @warned;
    my $got = do {
        local $SIG{__WARN__} = sub { push @warned, @_ };
        settle( $step->handle_payment_callback( $db, $run, { payment_intent_id => 'pi_cb_' . $payment->id } ) );
    };
    like "@warned", qr/is not for what run/, 'the log says so';
    reap($pid);

    is status_of($payment), 'pending', 'the charge did not settle the repriced cart';
    like $got->{errors}[0] // '', qr/does not pay for what is owed now/, 'refused for the amount, not for something else' or diag explain $got;
};

done_testing;
