#!/usr/bin/env perl
# ABOUTME: The held_refunds job settles a stored refund event whose refund is now held, and asks Stripe of refunds held too long.
# ABOUTME: Real Minion on real Postgres; Stripe is answered only through the retrieve_refund_async stand-in.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use experimental qw(signatures);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Async qw( settle );
use Test::Registry::StripeWebhook;
use Registry::DAO::Tenant;
use Registry::DAO::Payment;
use Registry::DAO::User;
use Registry::Service::Stripe;
use Mojo::Promise;

local $ENV{STRIPE_SECRET_KEY}             = 'sk_test_fake_for_held_refunds';
local $ENV{STRIPE_WEBHOOK_SECRET}         = 'whsec_test_fake_for_held_refunds';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_test_fake_for_held_refunds_connect';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $t = Test::Registry::Mojo->new('Registry');
my $minion = $t->app->minion;
$t->app->log->level('fatal');

my $admin = $dao->create( User => { username => 'hr_admin', name => 'A',
    user_type => 'admin', email => 'hr_admin@test.local' } );
my $slug    = "hr_$$";
my $account = "acct_hr_$$";
Registry::DAO::Tenant->provision( $db, {
    name => "HR $$", slug => $slug, users => [$admin],
    stripe_connect_account_id => $account,
    stripe_charges_enabled => 1, stripe_details_submitted => 1 } );
my $tdb = Registry::DAO->new( url => $test_db->uri, schema => $slug )->db;
state_platform_terms( $db, $slug, { rate => 0 } );

my $parent = Registry::DAO::User->create( $tdb, { username => 'hr_parent',
    name => 'P', user_type => 'parent', email => 'hr_p@test.local' } );

my $paid = 0;
sub a_paid_payment () {
    my $p = Registry::DAO::Payment->create( $tdb, {
        user_id => $parent->id, amount_cents => 10000, status => 'completed',
        stripe_payment_intent_id => 'pi_hr_' . ++$paid,
        metadata => { tenant_slug => $slug, stripe_account_id => $account } } );
    return Registry::DAO::Payment->find( $tdb, { id => $p->id } );
}

sub hold ( $payment, $refund_id ) {
    no warnings 'redefine';
    local *Registry::Service::Stripe::create_refund_async = sub ( $s, $p ) {
        Mojo::Promise->resolve( { id => $refund_id, amount => $p->{amount}, status => 'pending' } );
    };
    settle( $payment->refund_async( $tdb, { amount_cents => 4000, reason => 'requested_by_customer',
        idempotency_key => "refund:test:$refund_id" } ) );
}

sub payment_row ($p) { $tdb->select( 'payments', '*', { id => $p->id } )->expand->hash }
sub alerts_about ($refund_id) {
    $tdb->query( q{SELECT count(*) FROM notifications WHERE type = 'general' AND message LIKE ?},
        "%$refund_id%" )->array->[0];
}

# The refund event as Stripe sends it to the Connect endpoint, stored there.
sub post_event ( $type, $refund_id, $status, %object ) {
    Test::Registry::StripeWebhook::post_connect( $t, {
        type => $type, account => $account,
        data => { object => { id => $refund_id, object => 'refund', status => $status, %object } },
    } )->status_is(200);
}

# Asked of Stripe only through the stand-in; %ANSWER maps a refund id to what it says.
our %ANSWER;
my @asked;
sub run_job () {
    @asked = ();
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_refund_async = sub ( $s, $id ) {
        push @asked, [ $s->stripe_account, $id ];
        my $answer = $ANSWER{$id} or return Mojo::Promise->reject("No such refund: $id");
        return Mojo::Promise->resolve( { id => $id, object => 'refund', status => $answer, amount => 4000 } );
    };
    my $id = $minion->enqueue('held_refunds');
    $minion->perform_jobs_in_foreground( { id => $id } );
    is $minion->job($id)->info->{state}, 'finished', 'the job finished';
    return $minion->job($id)->info;
}

# A hold written long enough ago for the job to ask Stripe about it.
sub age_hold ( $payment, $refund_id ) {
    $tdb->query( q{UPDATE payments SET metadata = jsonb_set(metadata, ARRAY['pending_refunds', ?::text, 'held_at'], '0'::jsonb)
                    WHERE id = ?}, $refund_id, $payment->id );
}

subtest 'a hold records when it was written' => sub {
    my $p = a_paid_payment();
    hold( $p, 're_hr_stamp' );
    my $at = payment_row($p)->{metadata}{pending_refunds}{re_hr_stamp}{held_at};
    ok $at && abs( time - $at ) < 120, 'held_at is now';
};

for my $type (qw( refund.updated charge.refund.updated )) {
    subtest "a stored $type that beat its hold settles it" => sub {
        my $id = 're_hr_early_' . ( $type =~ s/\W//gr );
        my $p  = a_paid_payment();
        post_event( $type, $id, 'succeeded', amount => 4000 );
        is payment_row($p)->{refunded_cents}, 0, 'nothing is held yet, so the event settles nothing';

        hold( $p, $id );
        is payment_row($p)->{status}, 'refund_pending', 'the refund is held, and pending';

        run_job();
        my $row = payment_row($p);
        is $row->{refunded_cents}, 4000, 'the job counts it from the stored event';
        is $row->{status}, 'partially_refunded', 'and the payment follows the money';
        ok !$row->{metadata}{pending_refunds}{$id}, 'the hold is released';
        is_deeply \@asked, [], 'without asking Stripe';

        run_job();
        is payment_row($p)->{refunded_cents}, 4000, 'a second run counts nothing again';
    };
}

subtest 'a stored event that cannot be settled does not block the ones after it' => sub {
    my $bad  = a_paid_payment();
    my $good = a_paid_payment();
    post_event( 'refund.updated', 're_hr_poison', 'succeeded', amount => 4000 );
    post_event( 'refund.updated', 're_hr_after_poison', 'succeeded', amount => 4000 );
    hold( $_->[0], $_->[1] ) for [ $bad, 're_hr_poison' ], [ $good, 're_hr_after_poison' ];
    # A hold whose recorded amount is not a number: settling it dies in the database.
    $tdb->query( q{UPDATE payments SET metadata = jsonb_set(metadata, '{pending_refunds,re_hr_poison,cents}', '"x"') WHERE id = ?}, $bad->id );
    my $info = run_job();
    is payment_row($good)->{refunded_cents}, 4000, 'the next event is settled';
    is_deeply $info->{result}{tenants_skipped}, [], 'and the tenant is not skipped';
};

subtest 'a stored failed refund event releases the hold and alerts staff' => sub {
    my $p = a_paid_payment();
    post_event( 'refund.updated', 're_hr_early_failed', 'failed', amount => 4000 );
    hold( $p, 're_hr_early_failed' );
    run_job();
    my $row = payment_row($p);
    is $row->{refunded_cents}, 0, 'nothing is counted as returned';
    is $row->{status}, 'completed', 'the payment is as it was';
    is alerts_about('re_hr_early_failed'), 1, 'staff are alerted';
};

subtest 'a refund held too long with no webhook is asked of Stripe and settled' => sub {
    for my $answer (qw( succeeded failed canceled )) {
        my $id = "re_hr_late_$answer";
        my $p  = a_paid_payment();
        hold( $p, $id );
        age_hold( $p, $id );
        local %ANSWER = ( $id => $answer );
        run_job();
        is_deeply [ grep { $_->[1] eq $id } @asked ], [ [ $account, $id ] ],
            "$answer: asked on the account the payment was charged on";
        my $row = payment_row($p);
        ok !$row->{metadata}{pending_refunds}{$id}, "$answer: the hold is released";
        if ( $answer eq 'succeeded' ) {
            is $row->{refunded_cents}, 4000, "$answer: counted";
            is $row->{status}, 'partially_refunded', "$answer: status follows";
            is alerts_about($id), 0, "$answer: nobody is alerted";
        }
        else {
            is $row->{refunded_cents}, 0, "$answer: nothing returned";
            is $row->{status}, 'completed', "$answer: status as it was";
            is alerts_about($id), 1, "$answer: staff are alerted";
            like $row->{metadata}{refund_last_failure}{message} // '', qr/\Q$id\E/,
                "$answer: the runbook's failure record names it";
        }
    }
};

subtest 'a refund still pending at Stripe stays held, and a young hold is not asked' => sub {
    my $old = a_paid_payment();
    hold( $old, 're_hr_still' );
    age_hold( $old, 're_hr_still' );
    my $young = a_paid_payment();
    hold( $young, 're_hr_young' );

    local %ANSWER = ( re_hr_still => 'pending', re_hr_young => 'succeeded' );
    run_job();
    ok payment_row($old)->{metadata}{pending_refunds}{re_hr_still}, 'a pending refund stays held';
    is payment_row($old)->{status}, 'refund_pending', 'and the payment still says so';
    ok( !( grep { $_->[1] eq 're_hr_young' } @asked ), 'a hold of this hour is not asked about' );
    ok payment_row($young)->{metadata}{pending_refunds}{re_hr_young}, 'and stays held';
};

subtest 'one refund Stripe cannot find does not hold up the rest' => sub {
    my ( $lost, $ok ) = ( a_paid_payment(), a_paid_payment() );
    hold( $lost, 're_hr_lost' );
    hold( $ok,   're_hr_found' );
    age_hold( $lost, 're_hr_lost' );
    age_hold( $ok,   're_hr_found' );
    local %ANSWER = ( re_hr_found => 'succeeded' );
    run_job();
    ok payment_row($lost)->{metadata}{pending_refunds}{re_hr_lost}, 'the unfound refund stays held for the next run';
    is payment_row($ok)->{refunded_cents}, 4000, 'the other is settled';
};

done_testing;
