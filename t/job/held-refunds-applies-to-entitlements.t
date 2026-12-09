#!/usr/bin/env perl
# ABOUTME: A refund the held_refunds job settles as succeeded is applied to the entitlements its payment bought.
# ABOUTME: The refund ledger row and the stopped instalments match the webhook path, and a later webhook for it applies nothing twice.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use experimental qw(signatures);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Async qw( settle );
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Registry::DAO::Entitlement;
use Registry::DAO::Payment;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Registry::Service::Stripe;
use Mojo::Promise;

local $ENV{STRIPE_SECRET_KEY} = 'sk_test_fake_for_held_refunds_applies';

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
$ENV{DB_URL} = $test_db->uri;
my $t = Test::Registry::Mojo->new('Registry');
$t->app->log->level('fatal');
my $minion  = $t->app->minion;
my $ACCOUNT = 'acct_hr_applies';
$db->query( q{UPDATE registry.tenants SET stripe_connect_account_id = ? WHERE slug = 'registry'}, $ACCOUNT );
my $tenant = $db->query(q{SELECT id FROM registry.tenants WHERE slug = 'registry'})->array->[0];

# The step that applies stored Stripe events, as the webhook path runs it.
my $workflow = Registry::DAO::Workflow->create( $db, { name => 'Apply held refund test',
    slug => 'apply-held-refund-test', description => 'drives ApplyStripeRefund', first_step => 'apply' } );
Registry::DAO::WorkflowStep->create( $db, { workflow_id => $workflow->id, slug => 'apply',
    description => 'Apply a stored refund', class => 'Registry::DAO::WorkflowSteps::ApplyStripeRefund' } );
my $step = Registry::DAO::WorkflowStep->find( $db, { workflow_id => $workflow->id, slug => 'apply' } );

sub reported ( $payment, $id, $cents ) {
    $db->insert( 'registry.webhook_events', {
        stripe_event_id => "evt_$id", event_type => 'charge.refund.updated', account => $ACCOUNT, tenant_id => $tenant,
        payload => { -json => { type => 'charge.refund.updated', account => $ACCOUNT, data => { object => {
            id => $id, object => 'refund', amount => $cents, status => 'succeeded',
            payment_intent => $payment->stripe_payment_intent_id } } } } } );
    my $run = $workflow->new_run($db);
    $run->update_data( $db, { stripe_event_id => "evt_$id" } );
    settle( $run->process( $db, $step, {} ) );
}

sub ledger ($e) { $db->query( q{SELECT stripe_refund_id, amount_cents FROM entitlement_refunds WHERE entitlement_id = ?}, $e->id )->hashes->to_array }

subtest 'a refund settled by the job is applied like one the webhook reports' => sub {
    my $c = instalment_checkout( $db, count => 3, price_cents => 27000, slug => 'registry' );
    my ( $e, $cart ) = ( $c->{entitlement}, $c->{payment} );
    $db->query( q{UPDATE payments SET metadata = metadata || jsonb_build_object('stripe_account_id', ?::text) WHERE id = ?},
        $ACCOUNT, $cart->id );
    $cart = Registry::DAO::Payment->find( $db, { id => $cart->id } );

    {
        no warnings 'redefine';
        local *Registry::Service::Stripe::create_refund_async = sub ( $s, $p ) {
            Mojo::Promise->resolve( { id => 're_hra_1', amount => $p->{amount}, status => 'pending' } );
        };
        settle( $cart->refund_async( $db, { amount_cents => 9000, reason => 'requested_by_customer',
            idempotency_key => 'refund:test:hra_1', metadata => { entitlement_id => $e->id } } ) );
    }
    $db->query( q{UPDATE payments SET metadata = jsonb_set(metadata, '{pending_refunds,re_hra_1,held_at}', '0'::jsonb) WHERE id = ?}, $cart->id );

    {
        no warnings 'redefine';
        # Stripe's answer without a payment_intent: the held payment's own is used.
        local *Registry::Service::Stripe::retrieve_refund_async = sub ( $s, $id ) {
            Mojo::Promise->resolve( { id => $id, object => 'refund', status => 'succeeded', amount => 9000 } );
        };
        my $id = $minion->enqueue('held_refunds');
        $minion->perform_jobs_in_foreground( { id => $id } );
        is $minion->job($id)->info->{state}, 'finished', 'the job finished';
    }

    is_deeply ledger($e), [ { stripe_refund_id => 're_hra_1', amount_cents => 9000 } ], 'the refund is on the entitlement ledger';
    is( Registry::DAO::Entitlement->find( $db, { id => $e->id } )->state, 'refunded', 'a refund of all it paid ends it' );
    is $minion->jobs( { tasks => ['cancel_instalment_schedule'], notes => [ $e->id ] } )->total, 1,
        'and its instalment schedule is stopped';

    reported( $cart, 're_hra_1', 9000 );
    is_deeply ledger($e), [ { stripe_refund_id => 're_hra_1', amount_cents => 9000 } ], 'a later webhook for it applies nothing again';
    is $db->query( q{SELECT refunded_cents FROM payments WHERE id = ?}, $cart->id )->array->[0], 9000,
        'and the payment counts it once';
};

done_testing;
