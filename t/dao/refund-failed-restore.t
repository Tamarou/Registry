#!/usr/bin/env perl
# ABOUTME: A Stripe refund that fails after it ended a booking restores it as a successor, unless the seat was resold.
# ABOUTME: Both ways a refund is settled as failed (the stored event and the held-refund sweep), against real Postgres.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::Async qw( settle );
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::Mojo;
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::Offer;
use Registry::DAO::Payment;
use Registry::DAO::Resource;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowSteps::ApplyRefundPolicy;
use Registry::DAO::WorkflowStep;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my $SELLER  = Test::Registry::Fixtures::platform_seller($db);
my $ACCOUNT = 'acct_platform_test';
my $tenant  = $db->query(q{SELECT id FROM registry.tenants WHERE slug = 'registry'})->array->[0];

$ENV{DB_URL} = $test_db->uri;
Test::Registry::Mojo->new('Registry');    # the Minion the refund's instalment cancel is queued on
my $made = 0;
sub person ( $type = 'parent' ) { $db->insert( 'users', { username => 'rfr-' . ++$made, user_type => $type }, { returning => 'id' } )->hash->{id} }
my $admin = person('admin');

sub reread ($e) { scalar Registry::DAO::Entitlement->find( $db, { id => $e->id } ) }

my $workflow = Registry::DAO::Workflow->create( $db, {
    name => 'Apply Stripe refund restore test', slug => 'apply-stripe-refund-restore-test',
    description => 'drives ApplyStripeRefund', first_step => 'apply' } );
Registry::DAO::WorkflowStep->create( $db, {
    workflow_id => $workflow->id, slug => 'apply', description => 'Apply a stored refund',
    class => 'Registry::DAO::WorkflowSteps::ApplyStripeRefund' } );
my $step = Registry::DAO::WorkflowStep->find( $db, { workflow_id => $workflow->id, slug => 'apply' } );

# Stripe reports refund $id of $cents on $payment's intent as $status: stored, then applied.
sub reported ( $payment, $id, $cents, $status = 'succeeded', %extra ) {
    my $event = "evt_${id}_$status" . ( $extra{again} // '' );
    $db->insert( 'registry.webhook_events', {
        stripe_event_id => $event, event_type => 'refund.updated', account => $ACCOUNT, tenant_id => $tenant,
        payload => { -json => { type => 'refund.updated', account => $ACCOUNT, data => { object => {
            id => $id, object => 'refund', amount => $cents, status => $status,
            payment_intent => $payment->stripe_payment_intent_id } } } },
    } );
    my $run = $workflow->new_run($db);
    $run->update_data( $db, { stripe_event_id => $event } );
    settle( $run->process( $db, $step, {} ) );
}

sub payment ( $cents ) {
    return Registry::DAO::Payment->create( $db, {
        user_id => person(), amount_cents => $cents, status => 'completed',
        stripe_payment_intent_id => 'pi_rfr_' . ++$made, metadata => { tenant_slug => $SELLER } } );
}

# A class 48 hours off whose seats are the resource, sold under a version that ends with the occurrence.
my $teacher = person('staff');
sub occurrence ( $capacity = 3 ) {
    my $class = $db->insert( 'projects', { name => 'Class ' . ++$made, slug => "rfr-class-$made" }, { returning => 'id' } )->hash->{id};
    my $room  = $db->insert( 'locations', { time_zone => 'America/New_York', name => 'Room ' . $made, slug => "rfr-room-$made" },
        { returning => 'id' } )->hash->{id};
    my $event = $db->insert( 'events', {
        project_id => $class, location_id => $room, teacher_id => $teacher,
        time => \"now() + interval '48 hours'", duration => 90, capacity => $capacity }, { returning => 'id' } )->hash->{id};
    my $resource = Registry::DAO::Resource->for_occurrence( $db, $event );
    my $version  = Registry::DAO::Offer->create( $db, { name => 'Restore ' . $made } )->draft( $db,
        offer_terms( $resource->id, policies => { refund => { kind => 'none' }, expiry => { kind => 'end_of_occurrence' } } ) )->publish($db);
    return ( $resource, $version, $event );
}

# $holder's seat of $resource under $version, paid $cents of a payment of its own.
sub seat ( $resource, $version, $pay, %more ) {
    my ( undef, $ends ) = $resource->occurrence_window($db);
    return Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => person(), offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => $ends, resource_id => $resource->id, units => 1,
        payment_id => $pay->id, payment_share_cents => $pay->amount_cents, %more } );
}

sub told ($subject) {
    $db->query( q{SELECT count(*) FROM notifications WHERE subject = ? AND user_id = ?}, $subject, $admin )->array->[0];
}
my $RESTORED = 'A failed refund was undone: the booking is restored';
my $RESOLD   = 'A failed refund could not be undone: the seat was resold';
my $LAPSED   = 'A failed refund could not be undone: the class is over';

# The refund ends the booking, then Stripe reports it failed.
sub refunded_then_failed ($e, $pay, $id) {
    reported( $pay, $id, $pay->amount_cents );
    is reread($e)->state, 'refunded', 'setup: the refund ended the booking';
}

subtest 'a refund that fails after it ended the booking restores it as a successor' => sub {
    my ( $resource, $version ) = occurrence();
    my $pay = payment(9000);
    my $e   = seat( $resource, $version, $pay );
    my $free = $resource->free_units($db);
    refunded_then_failed( $e, $pay, 're_rfr_ok' );
    is $resource->free_units($db), $free + 1, 'its seat went free when it ended';

    reported( $pay, 're_rfr_ok', 9000, 'failed' );
    my $ended = reread($e);
    is $ended->state, 'refunded', 'the ended booking stays as the refund ended it';
    my $head = $ended->current($db);
    isnt $head->id, $e->id, 'a new booking took over';
    is $head->state, 'active', 'it is active';
    is $head->transferred_from_entitlement_id, $e->id, 'linked to the one that ended';
    is $head->holder_user_id, $e->holder_user_id, 'for the same holder';
    is $head->offer_version_id, $e->offer_version_id, 'under the same offer version';
    is $head->payment_plan_id, $e->payment_plan_id, 'and plan';
    is $head->unit_count($db), 1, 'holding the seat again';
    is $resource->free_units($db), $free, 'so the seat is no longer free';
    my ( undef, $over ) = $resource->occurrence_window($db);
    is $db->query( q{SELECT upper(in_effect) = ?::timestamptz FROM entitlements WHERE id = ?}, $over, $head->id )->array->[0], 1,
        'in effect until the class ends';
    is $head->paid_cents($db), 9000, 'it counts what the family paid, since the refund did not go back';
    ok !Registry::DAO::Payment->refund_requested( $db, $head->id ), 'and the drop that asked for the refund is withdrawn';
    is told($RESTORED), 1, 'the admins are told it was restored';

    reported( $pay, 're_rfr_ok', 9000, 'failed', again => '_replay' );
    is reread($e)->current($db)->id, $head->id, 'the same failure reported again makes no second successor';
    is told($RESTORED), 1, 'and tells no one twice';
    is $db->query( q{SELECT count(*) FROM entitlements WHERE transferred_from_entitlement_id = ?}, $e->id )->array->[0], 1,
        'one successor in all';
};

subtest 'a seat that was resold is not restored, and the admins are told to pay the family by hand' => sub {
    my ( $resource, $version ) = occurrence(1);
    my $pay = payment(9000);
    my $e   = seat( $resource, $version, $pay );
    refunded_then_failed( $e, $pay, 're_rfr_sold' );
    my $buyer = seat( $resource, $version, payment(9000) );

    reported( $pay, 're_rfr_sold', 9000, 'failed' );
    is reread($e)->current($db)->id, $e->id, 'no successor was made';
    is reread($e)->state, 'refunded', 'it stays ended';
    is reread($buyer)->state, 'active', 'and the new holder keeps the seat';
    is $resource->free_units($db), 0, 'the resource is not over capacity';
    is told($RESOLD), 1, 'the admins are told';
    like $db->query( q{SELECT message FROM notifications WHERE subject = ? AND user_id = ?}, $RESOLD, $admin )->array->[0],
        qr/pay .* by hand/i, 'to pay the family out by hand';

    reported( $pay, 're_rfr_sold', 9000, 'failed', again => '_replay' );
    is told($RESOLD), 1, 'a replay tells no one twice';
};

subtest 'a class that is over is not restored, and the admins are told' => sub {
    my ( $resource, $version, $event ) = occurrence();
    my $pay = payment(9000);
    my $e   = seat( $resource, $version, $pay );
    refunded_then_failed( $e, $pay, 're_rfr_over' );
    $db->query( q{UPDATE events SET time = now() - interval '3 days' WHERE id = ?}, $event );

    reported( $pay, 're_rfr_over', 9000, 'failed' );
    is reread($e)->current($db)->id, $e->id, 'no successor was made for a class already held';
    is told($LAPSED), 1, 'the admins are told';
};

subtest "a child's place is restored with its payer" => sub {
    my ( $resource, $version ) = occurrence();
    my $payer = person();
    my $kid   = Registry::DAO::FamilyMember->create( $db, { family_id => $payer, child_name => 'Kid', birth_date => '2018-05-01' } );
    my $pay   = payment(9000);
    my ( undef, $ends ) = $resource->occurrence_window($db);
    my $e = Registry::DAO::Entitlement->grant( $db, {
        holder_family_member_id => $kid->id, payer_user_id => $payer, offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => $ends, resource_id => $resource->id, units => 1,
        payment_id => $pay->id, payment_share_cents => 9000 } );
    refunded_then_failed( $e, $pay, 're_rfr_kid' );
    reported( $pay, 're_rfr_kid', 9000, 'failed' );
    my $head = reread($e)->current($db);
    isnt $head->id, $e->id, 'restored';
    is $head->holder_family_member_id, $kid->id, 'for the same child';
    is $head->payer_user_id, $payer, 'with the same payer';
};

subtest 'a held refund the sweep settles as failed restores the booking too' => sub {
    my ( $resource, $version ) = occurrence();
    my $pay = payment(9000);
    my $e   = seat( $resource, $version, $pay );
    $pay->_apply_refund_result( $db, { id => 're_rfr_held', status => 'pending' }, 9000, 'requested_by_customer', 0, 'refund:test:held' );
    reported( $pay, 're_rfr_held', 9000 );
    is reread($e)->state, 'refunded', 'setup: the refund Stripe reported ended the booking';
    my $before = told($RESTORED);

    is( Registry::DAO::Payment->settle_held_refund( $db, { id => 're_rfr_held', status => 'failed', payment_intent => $pay->stripe_payment_intent_id } ),
        'failed', 'the sweep settles it as failed' );
    my $head = reread($e)->current($db);
    isnt $head->id, $e->id, 'a successor took over';
    is $head->state, 'active', 'active';
    is told($RESTORED), $before + 1, 'and the admins are told';
};

subtest 'a late succeeded report does not undo a restore, by the stored event or the held-refund sweep' => sub {
    my ( $resource, $version ) = occurrence();
    my $pay = payment(9000);
    my $e   = seat( $resource, $version, $pay );
    refunded_then_failed( $e, $pay, 're_rfr_late' );
    reported( $pay, 're_rfr_late', 9000, 'failed' );
    my $head = reread($e)->current($db);
    reported( $pay, 're_rfr_late', 9000, 'succeeded', again => '_late' );
    is reread($e)->current($db)->id, $head->id, 'the stored event: no change';
    is $head->paid_cents($db), 9000, 'the family is still counted as having paid';
    is reread($head)->state, 'active', 'and the booking is active';

    # The held-refund sweep: held pending, ended by Stripe's report, failed by the sweep, then a late success.
    my $pay2 = payment(9000);
    my $e2   = seat( $resource, $version, $pay2 );
    $pay2->_apply_refund_result( $db, { id => 're_rfr_late2', status => 'pending' }, 9000, 'requested_by_customer', 0, 'refund:test:late2' );
    reported( $pay2, 're_rfr_late2', 9000 );
    Registry::DAO::Payment->settle_held_refund( $db, { id => 're_rfr_late2', status => 'failed', payment_intent => $pay2->stripe_payment_intent_id } );
    my $head2 = reread($e2)->current($db);
    isnt $head2->id, $e2->id, 'setup: restored';
    reported( $pay2, 're_rfr_late2', 9000, 'succeeded', again => '_late' );
    is reread($e2)->current($db)->id, $head2->id, 'the sweep: a late succeeded report changes nothing';
    is $head2->paid_cents($db), 9000, 'and the family still counts as paid';
};

subtest 'a refund Registry never sent that fails is remembered too' => sub {
    my ( $resource, $version ) = occurrence();
    my $pay = payment(9000);
    my $e   = seat( $resource, $version, $pay );
    reported( $pay, 're_rfr_dash', 9000 );    # a dashboard refund: not in recorded_refunds
    reported( $pay, 're_rfr_dash', 9000, 'failed' );
    ok reread($e)->current($db)->state eq 'active' && reread($e)->current($db)->id ne $e->id, 'restored';
    reported( $pay, 're_rfr_dash', 9000, 'succeeded', again => '_late' );
    is reread($e)->current($db)->state, 'active', 'a late success does not end it';
};

subtest 'a refund really asked for is withdrawn when it fails and the booking is restored' => sub {
    my ( $resource, $version ) = occurrence();
    my $pay = payment(9000);
    my $e   = seat( $resource, $version, $pay );
    Registry::DAO::WorkflowSteps::ApplyRefundPolicy->request( $db, $e );
    ok Registry::DAO::Payment->refund_requested( $db, $e->id ), 'setup: the drop is on the payment';
    refunded_then_failed( $e, $pay, 're_rfr_asked' );
    reported( $pay, 're_rfr_asked', 9000, 'failed' );
    my $head = reread($e)->current($db);
    isnt $head->id, $e->id, 'restored';
    ok !Registry::DAO::Payment->refund_requested( $db, $head->id ), 'and no longer a drop, so it can be refunded again';
    ok !Registry::DAO::Payment->refund_requested( $db, $e->id ), 'nor the ended one';
};

subtest 'a failed partial refund on a booking still active makes no successor' => sub {
    my ( $resource, $version ) = occurrence();
    my $pay = payment(9000);
    my $e   = seat( $resource, $version, $pay );
    my $before = told($RESTORED) + told($RESOLD);
    reported( $pay, 're_rfr_part', 4000 );
    is reread($e)->state, 'active', 'setup: a partial refund leaves it active';
    reported( $pay, 're_rfr_part', 4000, 'failed' );
    is reread($e)->current($db)->id, $e->id, 'no successor';
    is told($RESTORED) + told($RESOLD), $before, 'and nobody is told one was restored or lost';
};

subtest 'restoring twice from the same rows makes one successor' => sub {
    my ( $resource, $version ) = occurrence();
    my $pay = payment(9000);
    my $e   = seat( $resource, $version, $pay );
    refunded_then_failed( $e, $pay, 're_rfr_twice' );
    my $rows = [ { entitlement_id => $e->id, amount_cents => 9000 } ];
    my $first = Registry::DAO::Entitlement->restore_after_failed_refund( $db, 're_rfr_twice', $rows );
    is $first->[0]{outcome}, 'restored', 'the first call restores';
    my $second = Registry::DAO::Entitlement->restore_after_failed_refund( $db, 're_rfr_twice', $rows );
    is scalar @$second, 0, 'the second restores nothing';
    is $db->query( q{SELECT count(*) FROM entitlements WHERE transferred_from_entitlement_id = ?}, $e->id )->array->[0], 1, 'one successor';
    is $db->query( q{SELECT count(*) FROM entitlements WHERE transferred_from_entitlement_id = ?}, $first->[0]{successor_id} )->array->[0], 0,
        'and none after that';
};

subtest 'a restored instalment booking says its schedule was cancelled and what is left to collect' => sub {
    my $c = instalment_checkout( $db, count => 3, price_cents => 30000, slug => $SELLER );
    my $e = $c->{entitlement};
    $db->insert( 'payments', { user_id => $c->{payment}->user_id, amount_cents => 10000, status => 'pending',
        entitlement_id => $e->id, instalment_seq => $_, instalment_count => 3, stripe_schedule_id => 'sub_sched_rfr' } ) for 2, 3;
    my $pay = $c->{payment};
    reported( $pay, 're_rfr_inst', $pay->amount_cents );
    is reread($e)->state, 'refunded', 'setup: refunded';
    reported( $pay, 're_rfr_inst', $pay->amount_cents, 'failed' );
    isnt reread($e)->current($db)->id, $e->id, 'restored';
    my $text = $db->query( q{SELECT message FROM notifications WHERE subject = ? AND user_id = ? ORDER BY created_at DESC LIMIT 1}, $RESTORED, $admin )->array->[0];
    like $text, qr/schedule at Stripe was cancelled/i, 'the admins are told the Stripe schedule was cancelled';
    like $text, qr/200\.00|20000/, 'and what the remaining instalments come to';
};

subtest 'a restored booking not on instalments says nothing of a schedule' => sub {
    my ( $resource, $version ) = occurrence();
    my $pay = payment(9000);
    my $e   = seat( $resource, $version, $pay );
    refunded_then_failed( $e, $pay, 're_rfr_plain' );
    reported( $pay, 're_rfr_plain', 9000, 'failed' );
    unlike $db->query( q{SELECT message FROM notifications WHERE subject = ? AND user_id = ? ORDER BY created_at DESC LIMIT 1}, $RESTORED, $admin )->array->[0],
        qr/schedule|instalment/i, 'no mention of a schedule';
};

subtest 'a refund that failed before it ended anything restores nothing' => sub {
    my ( $resource, $version ) = occurrence();
    my $pay = payment(9000);
    my $e   = seat( $resource, $version, $pay );
    reported( $pay, 're_rfr_never', 9000, 'failed' );
    is reread($e)->current($db)->id, $e->id, 'the booking is as it was';
    is reread($e)->state, 'active', 'active';
};

done_testing;
