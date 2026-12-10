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
use Test::Registry::Async qw( promised );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::Payment;
use Registry::DAO::Tenant;
use Registry::Service::Stripe;
use Mojo::Promise;
use Mojo::JSON ();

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

# The schedules Stripe lists for a customer, answered here and never sent to
# Stripe: the list shape, each schedule as Stripe reports it after the
# subscription it managed was cancelled directly (released first, then cancelled).
my %SCHEDULES;
# A customer's second page, listed after the first when it has one.
my %PAGE_TWO;
my @listed;
no warnings 'redefine';
local *Registry::Service::Stripe::list_subscription_schedules_async = sub ( $c, $params = {} ) {
    push @listed, [ $c->stripe_account, {%$params} ];
    my $two = $PAGE_TWO{ $params->{customer} };
    return Mojo::Promise->resolve( { object => 'list', url => '/v1/subscription_schedules',
        has_more => ( $two && !$params->{starting_after} ? Mojo::JSON::true : Mojo::JSON::false ),
        data => $two && $params->{starting_after} ? $two : $SCHEDULES{ $params->{customer} } // [] } );
};
use warnings 'redefine';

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

subtest 'a cancel registry requested gives no alert' => sub {
    my $s = setup();
    $db->query( q{UPDATE payments SET metadata = metadata || jsonb_build_object('stripe_account_id', ?::text) WHERE id = ?},
        $account, $s->{payment}->id );
    {
        no warnings 'redefine';
        local *Registry::Service::Stripe::retrieve_subscription_schedule_async = promised sub ( $c, $id ) { { id => $id, status => 'active' } };
        local *Registry::Service::Stripe::cancel_subscription_schedule_async   = promised sub ( $c, $id, $p = {} ) { { id => $id, status => 'canceled' } };
        Registry::DAO::Payment->find( $db, { id => $s->{payment}->id } )->cancel_instalment_schedule( $db, $s->{entitlement} );
    }
    # Stripe's report can beat the settling of the rows: the record is what says it was ours.
    $db->update( 'payments', { status => 'pending' }, { stripe_schedule_id => $s->{sched} } );
    my $seen = @{ alerts() };

    deliver( schedule_canceled($s) );
    deliver( subscription_deleted($s) );

    is scalar( @{ alerts() } ), $seen, 'neither event alerts';
    is_deeply state_of($s)->{rows}, [qw( pending pending )], 'and nothing changed';
};

subtest 'a redelivered cancel gives no second alert' => sub {
    my $s    = setup();
    my $seen = @{ alerts() };

    deliver( schedule_canceled($s), id => "evt_cancelled_once_$$" );
    deliver( schedule_canceled($s), id => "evt_cancelled_once_$$" );
    is scalar( @{ alerts() } ), $seen + 1, 'the same event again is told once';

    deliver( subscription_deleted($s) );
    is scalar( @{ alerts() } ), $seen + 1, 'and the subscription that ended with the schedule adds none';
};

subtest 'only a cancel that leaves instalments unscheduled on an active place alerts' => sub {
    my $s    = setup();
    my $seen = @{ alerts() };
    deliver( subscription_deleted($s) );
    is scalar( @{ alerts() } ), $seen + 1, 'a subscription deleted with its schedule alerts';

    $seen = @{ alerts() };
    deliver( subscription_deleted( setup(), schedule => undef ) );
    is scalar( @{ alerts() } ), $seen, 'a released schedule\'s subscription names no schedule and alerts nothing';

    my $unknown = { %{ setup() }, sched => 'sub_sched_not_ours' };
    deliver( schedule_canceled($unknown) );
    is scalar( @{ alerts() } ), $seen, 'a schedule Registry did not record alerts nothing';

    my $done = setup();
    $db->update( 'payments', { status => 'completed' }, { stripe_schedule_id => $done->{sched} } );
    deliver( subscription_deleted($done) );
    is scalar( @{ alerts() } ), $seen, 'a schedule that ran its course, every part billed, alerts nothing';

    my $ended = setup();
    $ended->{entitlement}->end( $db, 'unpaid', 'in_x' );
    deliver( schedule_canceled($ended) );
    is scalar( @{ alerts() } ), $seen, 'a place that already ended alerts nothing';
};

subtest 'two events for one cancel in flight together give one alert' => sub {
    my $s    = setup();
    my $seen = @{ alerts() };

    # The first event's transaction is open with its alert uncommitted when the
    # second arrives on its own connection: it must wait, then find the alert.
    my $first  = Registry::DAO->new( url => $t_db->uri, schema => $slug )->db;
    my $second = Registry::DAO->new( url => $t_db->uri, schema => $slug )->db;
    $second->query(q{SET lock_timeout = '300ms'});

    my $tx = $first->begin;
    ok Registry::DAO::Entitlement->schedule_cancelled_at_stripe( $first, $s->{sched} ), 'the first event tells the admins';
    eval { Registry::DAO::Entitlement->schedule_cancelled_at_stripe( $second, $s->{sched} ); 1 };
    like $@, qr/lock timeout/, 'the second waits on the entitlement rather than reading no alert';
    $tx->commit;

    Registry::DAO::Entitlement->schedule_cancelled_at_stripe( $second, $s->{sched} );
    is scalar( @{ alerts() } ), $seen + 1, 'one alert in all';
};

subtest 'a registry cancel is of one schedule: a later schedule Stripe cancels still alerts' => sub {
    my $s = setup();
    $db->query( q{UPDATE payments SET metadata = metadata || jsonb_build_object('stripe_account_id', ?::text) WHERE id = ?},
        $account, $s->{payment}->id );
    {
        no warnings 'redefine';
        local *Registry::Service::Stripe::retrieve_subscription_schedule_async = promised sub ( $c, $id ) { { id => $id, status => 'active' } };
        local *Registry::Service::Stripe::cancel_subscription_schedule_async   = promised sub ( $c, $id, $p = {} ) { { id => $id, status => 'canceled' } };
        Registry::DAO::Payment->find( $db, { id => $s->{payment}->id } )->cancel_instalment_schedule( $db, $s->{entitlement} );
    }
    my $seen = @{ alerts() };

    # The studio made the family's instalments again, on a schedule of its own.
    my $again = { %$s, sched => "$s->{sched}_again", sub => "$s->{sub}_again" };
    $db->insert( 'payments', {
        user_id => $s->{parent}, amount_cents => 3333, currency => 'USD', status => 'pending',
        instalment_seq => 2, instalment_count => 3, stripe_schedule_id => $again->{sched},
        entitlement_id => $s->{eid}, metadata => { -json => { instalment_of => $s->{payment}->id } },
    } );
    deliver( schedule_canceled($again) );
    is scalar( @{ alerts() } ), $seen + 1, 'Stripe cancelling the new schedule alerts, the old one being the one Registry cancelled';
};

# The docs: a subscription a schedule manages is first released from the
# schedule and then cancelled, so a studio cancelling it in its dashboard sends
# customer.subscription.deleted with no schedule on it.
subtest 'a subscription the studio cancelled directly is traced to its released schedule' => sub {
    my $s = setup();
    $SCHEDULES{"cus_direct_$s->{eid}"} = [
        { id => 'sub_sched_other', object => 'subscription_schedule', status => 'active', released_subscription => undef, subscription => 'sub_other' },
        { id => $s->{sched}, object => 'subscription_schedule', status => 'released', released_subscription => $s->{sub}, subscription => undef },
    ];
    my $seen = @{ alerts() };
    @listed = ();

    deliver( subscription_deleted( $s, schedule => undef, customer => "cus_direct_$s->{eid}" ) );

    is scalar( @{ alerts() } ), $seen + 1, 'the admins are told';
    is_deeply \@listed, [ [ $account, { customer => "cus_direct_$s->{eid}", limit => 100 } ] ],
        "after listing the customer's schedules on the studio's account";

    deliver( subscription_deleted( $s, schedule => undef, customer => "cus_direct_$s->{eid}" ) );
    is scalar( @{ alerts() } ), $seen + 1, 'once';

    my $stranger = setup();
    deliver( subscription_deleted( $stranger, schedule => undef, customer => 'cus_nobody' ) );
    is scalar( @{ alerts() } ), $seen + 1, 'a subscription no schedule of ours released alerts nothing';
};

subtest 'a released schedule on the second page of the customer\'s schedules is found' => sub {
    my $s = setup();
    my $customer = "cus_paged_$s->{eid}";
    $SCHEDULES{$customer} = [ { id => 'sub_sched_page_one', object => 'subscription_schedule', status => 'active', subscription => 'sub_one' } ];
    $PAGE_TWO{$customer}  = [ { id => $s->{sched}, object => 'subscription_schedule', status => 'released', released_subscription => $s->{sub}, subscription => undef } ];
    my $seen = @{ alerts() };
    @listed = ();

    deliver( subscription_deleted( $s, schedule => undef, customer => $customer ) );

    is scalar( @{ alerts() } ), $seen + 1, 'the admins are told';
    is_deeply [ map { $_->[1]{starting_after} } @listed ], [ undef, 'sub_sched_page_one' ], 'after following the first page to the second';
};
