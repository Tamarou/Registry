#!/usr/bin/env perl
# ABOUTME: Stripe's final failed retry of an instalment invoice applies the version's missed_payment policy, once.
# ABOUTME: Posts signed Connect events for keep_and_owe, end and grace; a non-final or already-paid failure changes nothing.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is ok like unlike is_deeply subtest )];
use Test::Registry::Fork qw( forget_inherited_handles reap );
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::StripeWebhook;
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Registry::DAO::Entitlement;
use Registry::DAO::Tenant;
use Registry::Service::Stripe;
use Mojo::Promise;

local $ENV{STRIPE_WEBHOOK_SECRET}         = 'whsec_local_platform_missed';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_local_connect_missed';

my $t_db = Test::Registry::DB->new;
my $dao  = $t_db->db;
$ENV{DB_URL} = $t_db->uri;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );

my $slug  = "missed_$$";
my $admin = $dao->create( User => { username => "missed_admin_$$", user_type => 'admin' } );
Registry::DAO::Tenant->provision( $dao->db, {
    name => "Missed $$", slug => $slug, users => [$admin], stripe_connect_account_id => "acct_missed_$$",
} );
my $tdao    = $dao->connect_schema($slug);
my $db      = $tdao->db;
my $account = "acct_missed_$$";

# The subscription lookup the webhook makes is answered here, never sent to Stripe.
my %SUBSCRIPTIONS;
no warnings 'redefine';
local *Registry::Service::Stripe::retrieve_subscription_async = sub ( $s, $id, $params = {} ) {
    my $sub = $SUBSCRIPTIONS{$id} or return Mojo::Promise->reject("No such subscription: '$id'");
    return Mojo::Promise->resolve($sub);
};
use warnings 'redefine';

my $n = 0;

# One child's checkout under policy $policy, its parts two and three owed on a schedule of its own.
sub setup ($policy) {
    my $i      = ++$n;
    my $parent = $tdao->create( User => { username => "missed_parent_${i}_$$", user_type => 'parent' } );
    my $c      = instalment_checkout( $db, parent => $parent->id, missed_payment => $policy );
    my ( $sched, $sub ) = ( "sub_sched_missed_$i", "sub_missed_$i" );
    $SUBSCRIPTIONS{$sub} = { id => $sub, schedule => { id => $sched, metadata => {} } };
    my @rows = map {
        $db->insert( 'payments', {
            user_id => $parent->id, amount_cents => 3333, currency => 'USD', status => 'pending',
            instalment_seq => $_, instalment_count => 3, due_date => sprintf( '2026-%02d-01', 5 + $_ ),
            stripe_schedule_id => $sched, entitlement_id => $c->{entitlement}->id,
            metadata => { -json => { instalment_of => $c->{payment}->id, stripe_account_id => $account } },
        }, { returning => 'id' } )->hash->{id}
    } 2 .. 3;
    return { %$c, sub => $sub, rows => \@rows, parent => $parent, eid => $c->{entitlement}->id,
             seq => 0, url => "https://invoice.stripe.com/i/$account/test_$i" };
}

# Stripe's invoice as invoice.payment_failed carries it: next_payment_attempt
# is a time while retries remain, and null once Stripe has stopped.
sub invoice ( $s, %more ) {
    return {
        id => "in_missed_$s->{eid}", object => 'invoice', subscription => $s->{sub},
        payment_intent => "pi_missed_$s->{eid}", billing_reason => 'subscription_cycle',
        amount_due => 3333, amount_paid => 0, status => 'open', attempt_count => 4,
        next_payment_attempt => undef, hosted_invoice_url => $s->{url}, %more,
    };
}

sub deliver ( $type, $invoice, %event ) {
    Test::Registry::StripeWebhook::post_connect( $t, {
        type => $type, account => $account, data => { object => $invoice }, %event } )->status_is(200);
}

sub entitlement ($s) { Registry::DAO::Entitlement->find( $db, { id => $s->{eid} } ) }

sub payer_mail ($s) {
    return $db->select( 'notifications', [qw( subject message )], { user_id => $s->{parent}->id } )->hashes->to_array;
}

sub cancel_jobs ($s) {
    return $t->app->minion->jobs( { tasks => ['cancel_instalment_schedule'], notes => [ $s->{eid} ] } )->total;
}

subtest 'keep_and_owe marks past due and sends the pay link' => sub {
    my $s = setup( { kind => 'keep_and_owe' } );
    deliver( 'invoice.payment_failed', invoice($s) );

    my $e = entitlement($s);
    ok $e->is_past_due, 'it is past due';
    is $e->state, 'active', 'and still active: later instalments keep billing';
    is scalar( @{ payer_mail($s) } ), 1, 'the payer is emailed once';
    like payer_mail($s)->[0]{message}, qr/\Q$s->{url}\E/, 'with the pay link';
    is $db->select( 'notifications', 'count(*)', { user_id => $admin->id } )->array->[0], 1,
        'and the studio admins are alerted';
};

subtest 'end ends unpaid, frees the seat and queues the cancel' => sub {
    my $s = setup( { kind => 'end' } );
    my $free = $s->{session}->free_units($db);
    deliver( 'invoice.payment_failed', invoice($s) );

    my $e = entitlement($s);
    is $e->state, 'unpaid', 'ended unpaid';
    is $e->ended_reason, "in_missed_$s->{eid}", "naming Stripe's invoice";
    is $s->{session}->free_units($db), $free + 1, 'the seat is free';
    is cancel_jobs($s), 1, 'the schedule cancel is queued';
};

subtest 'grace marks past due with its deadline' => sub {
    my $s = setup( { kind => 'grace', days => 7 } );
    deliver( 'invoice.payment_failed', invoice($s) );

    my $e = entitlement($s);
    ok $e->is_past_due, 'it is past due';
    is $e->state, 'active', 'and keeps its place meanwhile';
    my ($by) = $db->query( q{SELECT to_char(past_due_since + interval '7 days', 'FMMonth FMDD, YYYY')
                               FROM entitlements WHERE id = ?}, $s->{eid} )->array->@*;
    my $child = $db->query( 'SELECT child_name FROM family_members WHERE id = ?', $e->holder_family_member_id )->array->[0];
    like payer_mail($s)->[0]{message}, qr/If it is not paid by \Q$by\E, \Q$child\E's place ends\./,
        'the payer is told the deadline';
};

subtest 'the payer email contains the hosted invoice url' => sub {
    # `end` sends the payer nothing: the plan gives it no email.
    for my $policy ( { kind => 'keep_and_owe' }, { kind => 'grace', days => 3 } ) {
        my $s = setup($policy);
        deliver( 'invoice.payment_failed', invoice($s) );
        like join( "\n", map { $_->{message} } @{ payer_mail($s) } ), qr/\Q$s->{url}\E/,
            "$policy->{kind}: the hosted invoice url is in the payer's email";
    }
};

subtest 'a non-final failure changes nothing' => sub {
    for my $policy ( { kind => 'keep_and_owe' }, { kind => 'end' }, { kind => 'grace', days => 7 } ) {
        my $s = setup($policy);
        deliver( 'invoice.payment_failed', invoice( $s, next_payment_attempt => time + 86400 ) );
        my $e = entitlement($s);
        ok !$e->is_past_due && $e->state eq 'active', "$policy->{kind}: still active and not past due";
        is scalar( @{ payer_mail($s) } ), 0, 'no email';
        is cancel_jobs($s), 0, 'no cancel queued';
    }
};

subtest 'a redelivered final failure sends no second email' => sub {
    for my $policy ( { kind => 'keep_and_owe' }, { kind => 'end' }, { kind => 'grace', days => 7 } ) {
        my $s = setup($policy);
        deliver( 'invoice.payment_failed', invoice($s) );
        my $mail = scalar @{ payer_mail($s) };
        my $alerts = $db->select( 'notifications', 'count(*)', { user_id => $admin->id } )->array->[0];
        # A different event for the same invoice: Stripe's own retry of the delivery, not a replay of its id.
        deliver( 'invoice.payment_failed', invoice($s) );
        is scalar( @{ payer_mail($s) } ), $mail, "$policy->{kind}: no second email";
        is $db->select( 'notifications', 'count(*)', { user_id => $admin->id } )->array->[0], $alerts,
            'no second alert';
        is cancel_jobs($s), ( $policy->{kind} eq 'end' ? 1 : 0 ), 'and at most one cancel';
    }
};

subtest 'a final failure after the invoice was paid applies nothing' => sub {
    for my $policy ( { kind => 'keep_and_owe' }, { kind => 'end' }, { kind => 'grace', days => 7 } ) {
        my $s = setup($policy);
        deliver( 'invoice.paid', invoice( $s, status => 'paid', amount_paid => 3333 ) );
        deliver( 'invoice.payment_failed', invoice($s) );
        my $e = entitlement($s);
        ok !$e->is_past_due && $e->state eq 'active', "$policy->{kind}: paid, so not past due and not ended";
        is scalar( @{ payer_mail($s) } ), 0, 'no email';
        is cancel_jobs($s), 0, 'no cancel queued';
    }
};

subtest 'a failure that reports the invoice paid applies nothing' => sub {
    my $s = setup( { kind => 'end' } );
    deliver( 'invoice.payment_failed', invoice( $s, status => 'paid' ) );
    is entitlement($s)->state, 'active', 'Stripe says it is paid, whatever order the events came in';
    is cancel_jobs($s), 0, 'no cancel queued';
};

subtest 'past due dates from when Stripe says the invoice failed' => sub {
    my $s = setup( { kind => 'keep_and_owe' } );
    my $created = time - 3 * 86400;
    deliver( 'invoice.payment_failed', invoice($s), created => $created );
    my ($since) = $db->query( 'SELECT extract(epoch FROM past_due_since)::bigint FROM entitlements WHERE id = ?',
        $s->{eid} )->array->@*;
    is $since, $created, "past_due_since is the event's created, not the delivery time";
};
