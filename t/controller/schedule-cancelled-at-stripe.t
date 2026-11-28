#!/usr/bin/env perl
# ABOUTME: A schedule or subscription Stripe cancels on its own alerts the studio's admins once and changes nothing.
# ABOUTME: Posts signed Connect events; Registry's own cancels (metadata.cancelled_schedules) and ended places raise no alert.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is ok like is_deeply subtest )];
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::StripeWebhook;
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Registry::DAO::Entitlement;
use Registry::DAO::Payment;
use Registry::DAO::Tenant;
use Registry::Service::Stripe;

local $ENV{STRIPE_WEBHOOK_SECRET}         = 'whsec_local_platform_cancelled';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_local_connect_cancelled';

my $t_db = Test::Registry::DB->new;
my $dao  = $t_db->db;
$ENV{DB_URL} = $t_db->uri;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );

my $slug  = "cancelled_$$";
my $admin = $dao->create( User => { username => "cancelled_admin_$$", user_type => 'admin' } );
Registry::DAO::Tenant->provision( $dao->db, {
    name => "Cancelled $$", slug => $slug, users => [$admin], stripe_connect_account_id => "acct_cancelled_$$",
} );
my $tdao    = $dao->connect_schema($slug);
my $db      = $tdao->db;
my $account = "acct_cancelled_$$";

my $n = 0;

# One child's checkout, its parts two and three owed on a schedule of its own.
sub setup () {
    my $i      = ++$n;
    my $parent = $tdao->create( User => { username => "cancelled_parent_${i}_$$", user_type => 'parent' } );
    my $c      = instalment_checkout( $db, parent => $parent->id );
    my ( $sched, $sub ) = ( "sub_sched_cancelled_$i", "sub_cancelled_$i" );
    for my $seq ( 2 .. 3 ) {
        $db->insert( 'payments', {
            user_id => $parent->id, amount_cents => 3333, currency => 'USD', status => 'pending',
            instalment_seq => $seq, instalment_count => 3, due_date => sprintf( '2026-%02d-01', 5 + $seq ),
            stripe_schedule_id => $sched, entitlement_id => $c->{entitlement}->id,
            metadata => { -json => { instalment_of => $c->{payment}->id, stripe_account_id => $account } },
        } );
    }
    return { %$c, sched => $sched, sub => $sub, eid => $c->{entitlement}->id };
}

# What Stripe sends when a schedule is cancelled: the schedule itself, and the
# subscription it managed, which ends with it and still names the schedule.
sub schedule_canceled ($s) {
    return { type => 'subscription_schedule.canceled', data => { object => {
        id => $s->{sched}, object => 'subscription_schedule', status => 'canceled',
        subscription => $s->{sub}, metadata => { entitlement_id => $s->{eid} },
    } } };
}

sub subscription_deleted ( $s, %more ) {
    return { type => 'customer.subscription.deleted', data => { object => {
        id => $s->{sub}, object => 'subscription', status => 'canceled', schedule => $s->{sched}, %more,
    } } };
}

sub deliver ( $event, %more ) {
    Test::Registry::StripeWebhook::post_connect( $t, { %$event, account => $account, %more } )->status_is(200);
}

sub alerts () {
    return $db->select( 'notifications', 'message', { user_id => $admin->id }, 'id' )->hashes->map( sub { $_->{message} } )->to_array;
}

sub state_of ($s) {
    my $e = Registry::DAO::Entitlement->find( $db, { id => $s->{eid} } );
    return {
        state => $e->state, past_due => $e->past_due_since, free => $s->{session}->free_units($db),
        paid  => $e->paid_cents($db), rows => $db->query(
            'SELECT status FROM payments WHERE stripe_schedule_id = ? ORDER BY instalment_seq', $s->{sched} )->arrays->flatten->to_array,
    };
}

subtest 'an unexpected cancel alerts once and changes nothing' => sub {
    my $s      = setup();
    my $before = state_of($s);
    my $seen   = @{ alerts() };

    deliver( schedule_canceled($s) );

    my @new = @{ alerts() }[ $seen .. $#{ alerts() } ];
    is scalar(@new), 1, 'the studio admins are told once';
    like $new[0], qr/\AStripe cancelled the instalments for Instalment child \d+ in .+; 2 payments of \$66\.66 are no longer scheduled\. Nothing in Registry changed\./,
        'saying which child and place, how many payments and how much';
    like $new[0], qr/collect them from the family some other way/, 'and what the studio should do';
    is_deeply state_of($s), $before, 'no entitlement, row or seat changes';
    is $before->{state}, 'active', 'the place is still active';
};
