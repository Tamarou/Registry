#!/usr/bin/env perl
# ABOUTME: Paying a missed instalment restores the place; the missed_payment_grace sweep ends a grace place once its deadline passes unpaid.
# ABOUTME: Signed Connect events make the place past due, real Minion runs the sweep, and Stripe's invoice answers are swapped in place.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is ok like unlike is_deeply subtest )];
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::StripeWebhook;
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::Async qw( promised );
use Registry::DAO::Entitlement;
use Registry::DAO::Tenant;
use Registry::Service::Stripe;
use Mojo::Promise;

local $ENV{STRIPE_WEBHOOK_SECRET}         = 'whsec_local_platform_grace';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_local_connect_grace';
local $ENV{STRIPE_SECRET_KEY}             = 'sk_test_missed_payment_grace';

my $t_db = Test::Registry::DB->new;
my $dao  = $t_db->db;
$ENV{DB_URL} = $t_db->uri;

my $t = Test::Registry::Mojo->new('Registry');
my $minion = $t->app->minion;

my $slug  = "grace_$$";
my $admin = $dao->create( User => { username => "grace_admin_$$", user_type => 'admin' } );
my $account = "acct_grace_$$";
Registry::DAO::Tenant->provision( $dao->db, {
    name => "Grace $$", slug => $slug, users => [$admin], stripe_connect_account_id => $account,
} );
my $db = $dao->connect_schema($slug)->db;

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
    my $parent = $dao->connect_schema($slug)->create( User => { username => "grace_parent_${i}_$$", user_type => 'parent' } );
    my $c      = instalment_checkout( $db, parent => $parent->id, missed_payment => $policy );
    my ( $sched, $sub ) = ( "sub_sched_grace_$i", "sub_grace_$i" );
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
             url => "https://invoice.stripe.com/i/$account/grace_$i" };
}

# Stripe's invoice as invoice.payment_failed carries it once it has stopped retrying.
sub invoice ( $s, %more ) {
    return {
        id => "in_grace_$s->{eid}", object => 'invoice', subscription => $s->{sub},
        payment_intent => "pi_grace_$s->{eid}", billing_reason => 'subscription_cycle',
        amount_due => 3333, amount_paid => 0, status => 'open', attempt_count => 4,
        next_payment_attempt => undef, hosted_invoice_url => $s->{url}, %more,
    };
}

sub deliver ( $type, $invoice, %event ) {
    Test::Registry::StripeWebhook::post_connect( $t, {
        type => $type, account => $account, data => { object => $invoice }, %event } )->status_is(200);
}

# Stripe's final failure of the place's missed invoice, $days ago.
sub missed ( $s, $days ) {
    deliver( 'invoice.payment_failed', invoice($s), created => time - $days * 86400 );
}

sub entitlement ($s) { Registry::DAO::Entitlement->find( $db, { id => $s->{eid} } ) }
sub payer_mail ($s) { $db->select( 'notifications', [qw( subject message )], { user_id => $s->{parent}->id } )->hashes->to_array }
# What the admins were told about this place; every message names its entitlement.
sub admin_alerts ($s) { $db->select( 'notifications', 'count(*)', { user_id => $admin->id, message => { -like => "%$s->{eid}%" } } )->array->[0] }
sub cancel_jobs ($s) { $minion->jobs( { tasks => ['cancel_instalment_schedule'], notes => [ $s->{eid} ] } )->total }

# Runs the sweep to its end with Stripe answering that each invoice is at
# $status (a hash of invoice id => status, or one status for all); returns
# the invoices it asked about.
sub sweep ( $status = 'open' ) {
    my @asked;
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_invoice_async = promised sub ( $s, $id ) {
        push @asked, [ $s->stripe_account, $id ];
        return { id => $id, object => 'invoice', status => ref $status ? $status->{$id} : $status, amount_due => 3333 };
    };
    my $id = $minion->enqueue('missed_payment_grace');
    $minion->perform_jobs_in_foreground( { id => $id } );
    is $minion->job($id)->info->{state}, 'finished', 'the sweep finished';
    return \@asked;
}

subtest 'paying on day six restores the place' => sub {
    my $s = setup( { kind => 'grace', days => 7 } );
    missed( $s, 6 );
    ok entitlement($s)->is_past_due, 'it is past due on day six';

    deliver( 'invoice.paid', invoice( $s, status => 'paid', amount_paid => 3333 ), created => time );
    my $e = entitlement($s);
    ok !$e->is_past_due, 'paying the owed invoice restores it';
    is $e->state, 'active', 'and it is still active';
    ok !defined $e->past_due_since, 'with nothing owed since';

    sweep();
    is entitlement($s)->state, 'active', 'the sweep leaves a restored place alone';
    is cancel_jobs($s), 0, 'and queues no cancel';
};

subtest 'unpaid on day eight ends unpaid and frees the seat' => sub {
    my $s = setup( { kind => 'grace', days => 7 } );
    missed( $s, 8 );
    my $free   = $s->{session}->free_units($db);
    my $alerts = admin_alerts($s);
    my $mail   = scalar @{ payer_mail($s) };

    my $asked = sweep('open');
    is_deeply $asked, [ [ $account, "in_grace_$s->{eid}" ] ], "Stripe is asked about the invoice, on the studio's account";

    my $e = entitlement($s);
    is $e->state, 'unpaid', 'ended unpaid';
    is $e->ended_reason, "in_grace_$s->{eid}", "naming Stripe's invoice";
    is $s->{session}->free_units($db), $free + 1, 'the seat is free';
    is cancel_jobs($s), 1, 'the schedule cancel is queued';

    my @new = @{ payer_mail($s) }[ $mail .. $#{ payer_mail($s) } ];
    is scalar(@new), 1, 'the payer is emailed once';
    like $new[0]{message}, qr/ended/, 'it says the place ended';
    unlike $new[0]{message}, qr/\Q$s->{url}\E|https?:/, 'with no pay link';
    is admin_alerts($s), $alerts + 1, 'and the admins are alerted';

    sweep('open');
    is cancel_jobs($s), 1, 'a second sweep changes nothing';
    is admin_alerts($s), $alerts + 1, 'and alerts no one again';
};

subtest 'a missed payment with no invoice link says nothing about a link' => sub {
    my $s = setup( { kind => 'grace', days => 7 } );
    my $mail = scalar @{ payer_mail($s) };
    deliver( 'invoice.payment_failed', invoice( $s, hosted_invoice_url => undef ), created => time - 86400 );
    my @new = @{ payer_mail($s) }[ $mail .. $#{ payer_mail($s) } ];
    is scalar(@new), 1, 'the payer is emailed' or return;
    like $new[0]{message}, qr/could not be collected/, 'it says the payment failed';
    unlike $new[0]{message}, qr/Pay it here|here: \./, 'and does not send them to a link that is not there';
    like $new[0]{message}, qr/place ends/, 'but still gives the deadline';
};

subtest 'an unpaid place inside its grace is left alone' => sub {
    my $s = setup( { kind => 'grace', days => 7 } );
    missed( $s, 6 );
    my $asked = sweep('open');
    is entitlement($s)->state, 'active', 'still active on day six';
    ok entitlement($s)->is_past_due, 'and still past due';
    is_deeply $asked, [], 'Stripe is not even asked';
};

subtest 'Stripe saying the invoice is paid keeps the place' => sub {
    my $s = setup( { kind => 'grace', days => 7 } );
    missed( $s, 8 );
    sweep('paid');
    is entitlement($s)->state, 'active', 'a payment Registry has not heard of yet keeps the place';
    is cancel_jobs($s), 0, 'and queues no cancel';
};

subtest 'an invoice Stripe no longer has open does not end the place, and the admins are told once' => sub {
    my $s = setup( { kind => 'grace', days => 7 } );
    missed( $s, 8 );
    my $alerts = admin_alerts($s);
    sweep('void') for 1 .. 2;
    is entitlement($s)->state, 'active', 'a voided invoice is not an unpaid one';
    is admin_alerts($s), $alerts + 1, 'the admins are told once';
};

subtest 'paying one of two owed invoices leaves the place past due, and its deadline moves' => sub {
    my $s = setup( { kind => 'grace', days => 7 } );
    missed( $s, 9 );
    my $second = "in_grace_second_$s->{eid}";
    my $e = entitlement($s);
    $e->mark_past_due( $db, $second, undef );
    deliver( 'invoice.paid', invoice( $s, status => 'paid', amount_paid => 3333 ), created => time );
    $e = entitlement($s);
    ok $e->is_past_due, 'still past due on the other invoice';
    my ($owed) = $db->select( 'entitlement_past_due_invoices', 'invoice_id', { entitlement_id => $s->{eid} } )->array->@*;
    is $owed, $second, 'which is the one left owing';

    sweep('open');
    is entitlement($s)->state, 'active', 'its grace now runs from that invoice, so the place is kept';
};

subtest 'keep_and_owe is never ended by the sweep' => sub {
    my $s = setup( { kind => 'keep_and_owe' } );
    missed( $s, 30 );
    ok entitlement($s)->is_past_due, 'it is past due, a month on';
    my $asked = sweep('open');
    is entitlement($s)->state, 'active', 'and the sweep keeps it';
    is cancel_jobs($s), 0, 'with no cancel queued';
    is_deeply $asked, [], 'asking Stripe nothing';
};

# A payment on invoice $id of $s's schedule, as Stripe reports it.
sub pay ( $s, $id ) { deliver( 'invoice.paid', invoice( $s, id => $id, status => 'paid', amount_paid => 3333 ), created => time ) }

sub told ( $s, $like ) {
    return $db->select( 'notifications', 'count(*)', { user_id => $admin->id, message => { -like => "%$like%$s->{eid}%" } } )->array->[0];
}

subtest 'a payment after the sweep ended the place alerts the admins, on the first invoice and on a later one' => sub {
    my $s = setup( { kind => 'grace', days => 7 } );
    missed( $s, 9 );
    my $second = "in_grace_second_$s->{eid}";
    entitlement($s)->mark_past_due( $db, $second, undef );
    sweep('open');
    is entitlement($s)->state, 'unpaid', 'the place ended on the first invoice it owed';

    pay( $s, $second );
    is told( $s, 'after the place had already ended' ), 1, 'the family paying the second invoice alerts the admins';
    pay( $s, "in_grace_$s->{eid}" );
    is told( $s, 'after the place had already ended' ), 2, 'and so does the first, once each';
    pay( $s, $second );
    is told( $s, 'after the place had already ended' ), 2, 'a redelivery tells no one again';
};

subtest 'a payment waits for the sweep on the place, then finds it ended' => sub {
    my $s = setup( { kind => 'grace', days => 7 } );
    missed( $s, 9 );
    my $sweeper = $dao->connect_schema($slug)->db;
    my $tx = $sweeper->begin;
    $sweeper->query( 'SELECT 1 FROM entitlements WHERE id = ? FOR UPDATE', $s->{eid} );

    $db->query(q{SET lock_timeout = '300ms'});
    my $err = do { local $@; eval { Registry::DAO::Entitlement->paid_owed( $db, $s->{rows}[0], invoice( $s, status => 'paid' ) ); 1 } ? '' : $@ };
    $db->query('RESET lock_timeout');
    like $err, qr/lock timeout/, 'the payment is held while the sweep owns the place';
    ok entitlement($s)->is_past_due, 'and cleared nothing';
    undef $tx;    # released: the sweep gave the place up
};

subtest 'an invoice paid after a cancel took its row, matching nothing, alerts the admins once' => sub {
    my $s = setup( { kind => 'keep_and_owe' } );
    $db->query( q{UPDATE payments SET status = 'cancelled' WHERE entitlement_id = ? AND instalment_seq > 1}, $s->{eid} );
    my $child = $db->select( 'family_members', 'child_name', { id => entitlement($s)->holder_family_member_id } )->array->[0];

    pay( $s, 'in_late_one' );
    is told( $s, 'in_late_one' ), 1, 'the admins are told';
    my ($msg) = map { $_->{message} } grep { $_->{message} =~ /in_late_one/ }
        @{ $db->select( 'notifications', 'message', { user_id => $admin->id } )->hashes->to_array };
    like $msg, qr/\$33\.33/, 'with the amount';
    like $msg, qr/\Q$child\E/, 'and the child';
    like $msg, qr/refund .*reinstate|reinstate .*refund/i, 'and what to do by hand';
    pay( $s, 'in_late_one' );
    is told( $s, 'in_late_one' ), 1, 'a redelivery tells no one again';
};

subtest 'the sweep queues each cancel as its place ends, and re-queues one that was lost' => sub {
    my ( $one, $two ) = ( setup( { kind => 'grace', days => 7 } ), setup( { kind => 'grace', days => 7 } ) );
    missed( $_, 9 ) for $one, $two;
    my $one_queued_when_two_read;
    {
        no warnings 'redefine';
        local *Registry::Service::Stripe::retrieve_invoice_async = promised sub ( $s, $id ) {
            $one_queued_when_two_read = cancel_jobs($one) if $id eq "in_grace_$two->{eid}" && entitlement($one)->state eq 'unpaid';
            return { id => $id, object => 'invoice', status => 'open', amount_due => 3333 };
        };
        my $id = $minion->enqueue('missed_payment_grace');
        $minion->perform_jobs_in_foreground( { id => $id } );
    }
    is $one_queued_when_two_read, 1, 'the first place has its cancel queued before the second is even looked at';
    is cancel_jobs($_), 1, 'each ended place has its cancel queued' for $one, $two;

    my $lost = setup( { kind => 'grace', days => 7 } );
    entitlement($lost)->end( $db, 'unpaid', 'in_lost' );
    is cancel_jobs($lost), 0, 'an unpaid place whose cancel was never queued';
    sweep('open');
    is cancel_jobs($lost), 1, 'has it queued by the next sweep';

    my $done = setup( { kind => 'grace', days => 7 } );
    entitlement($done)->end( $db, 'unpaid', 'in_done' );
    $db->query( q{UPDATE payments SET metadata = jsonb_set(metadata, '{cancelled_schedules}', to_jsonb(?::text[])) WHERE id = ?},
        [ $done->{eid} ], $done->{payment}->id );
    sweep('open');
    is cancel_jobs($done), 0, 'one whose schedule is recorded cancelled is left alone';
};

subtest 'one tenant whose Stripe fails does not stop the sweep for the others' => sub {
    my $other_slug    = "grace_other_$$";
    my $other_account = "acct_grace_other_$$";
    Registry::DAO::Tenant->provision( $dao->db, {
        name => "Grace Other $$", slug => $other_slug, users => [$admin], stripe_connect_account_id => $other_account,
    } );
    my $odb = $dao->connect_schema($other_slug)->db;
    my $c   = instalment_checkout( $odb, missed_payment => { kind => 'grace', days => 7 } );
    $c->{entitlement}->mark_past_due( $odb, 'in_other_tenant', scalar $odb->query(q{SELECT (now() - interval '9 days')::text})->array->[0] );

    my $s = setup( { kind => 'grace', days => 7 } );
    missed( $s, 9 );

    {
        no warnings 'redefine';
        local *Registry::Service::Stripe::retrieve_invoice_async = promised sub ( $client, $id ) {
            die "Stripe api_connection_error: unreachable\n" if $client->stripe_account eq $account;
            return { id => $id, object => 'invoice', status => 'open', amount_due => 3333 };
        };
        my $id = $minion->enqueue('missed_payment_grace');
        $minion->perform_jobs_in_foreground( { id => $id } );
        is $minion->job($id)->info->{state}, 'finished', 'the sweep finished';
    }
    is entitlement($s)->state, 'active', "the tenant whose Stripe failed keeps its place for the next run";
    is Registry::DAO::Entitlement->find( $odb, { id => $c->{entitlement}->id } )->state, 'unpaid',
        "and the other tenant's lapsed place still ended";
};
