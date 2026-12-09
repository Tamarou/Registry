#!/usr/bin/env perl
# ABOUTME: A refund covers what an entitlement has paid so far, one request per payment, across its chain.
# ABOUTME: ApplyRefundPolicy->request and the stored Stripe refund events ApplyStripeRefund applies, against real Postgres.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use List::Util qw( sum0 );
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Mojo;
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::Async qw( settle );
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Registry::DAO::Entitlement;
use Registry::DAO::Offer;
use Registry::DAO::Payment;
use Registry::DAO::Resource;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Registry::DAO::WorkflowSteps::ApplyRefundPolicy;
use Mojo::Promise;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
$ENV{DB_URL} = $test_db->uri;
my $minion = Test::Registry::Mojo->new('Registry')->app->minion;
my $SELLER  = Test::Registry::Fixtures::platform_seller($db);
my $ACCOUNT = 'acct_platform_test';
my $tenant  = $db->query(q{SELECT id FROM registry.tenants WHERE slug = 'registry'})->array->[0];

my $made = 0;
sub person () { $db->insert( 'users', { username => 'psf-' . ++$made }, { returning => 'id' } )->hash->{id} }

sub reread ($e)  { scalar Registry::DAO::Entitlement->find( $db, { id => $e->id } ) }
sub request ($e) { Registry::DAO::WorkflowSteps::ApplyRefundPolicy->request( $db, $e ) }

# A payment of $cents on the studio's Stripe account.
sub payment ( $cents, %more ) {
    return Registry::DAO::Payment->create( $db, {
        user_id => person(), amount_cents => $cents, status => 'completed',
        stripe_payment_intent_id => 'pi_psf_' . ++$made, metadata => { tenant_slug => $SELLER }, %more,
    } );
}

# Part $seq of $count, paid on its own invoice, for $e.
sub instalment ( $e, $seq, $cents, $count = 3 ) {
    return payment( $cents, entitlement_id => $e->id, instalment_seq => $seq, instalment_count => $count,
        stripe_schedule_id => 'sub_sched_psf_' . $e->id );
}

# An instalment entitlement: share 9000 paid at checkout and two paid rows of 9000.
sub paid_in_instalments () {
    my $c = instalment_checkout( $db, count => 3, price_cents => 27000, slug => $SELLER,
        refund => { kind => 'full_until_cutoff', cutoff_at => '2099-01-01T00:00:00Z' } );
    my @rows = map { instalment( $c->{entitlement}, $_, 9000 ) } 2, 3;
    return ( $c->{entitlement}, $c->{payment}, @rows );
}

# The step that applies stored Stripe events, in a workflow of its own.
my $workflow = Registry::DAO::Workflow->create( $db, {
    name => 'Apply Stripe refund test', slug => 'apply-stripe-refund-test',
    description => 'drives ApplyStripeRefund', first_step => 'apply' } );
Registry::DAO::WorkflowStep->create( $db, {
    workflow_id => $workflow->id, slug => 'apply', description => 'Apply a stored refund',
    class => 'Registry::DAO::WorkflowSteps::ApplyStripeRefund' } );
my $step = Registry::DAO::WorkflowStep->find( $db, { workflow_id => $workflow->id, slug => 'apply' } );

# Stripe reports refund $id of $cents on $payment's intent: stored, then applied.
sub reported ( $payment, $id, $cents, %extra ) {
    my $event = "evt_$id" . ( $extra{status} ? "_$extra{status}" : '' );
    $db->insert( 'registry.webhook_events', {
        stripe_event_id => $event, event_type => 'refund.created', account => $ACCOUNT, tenant_id => $tenant,
        payload => { -json => { type => 'refund.created', account => $ACCOUNT, data => { object => {
            id => $id, object => 'refund', amount => $cents, status => 'succeeded',
            payment_intent => $payment->stripe_payment_intent_id, %extra } } } },
    } );
    my $run = $workflow->new_run($db);
    $run->update_data( $db, { stripe_event_id => $event } );
    settle( $run->process( $db, $step, {} ) );
}

subtest 'one request per payment summing what was paid' => sub {
    my ( $e, $cart, @rows ) = paid_in_instalments();
    is $e->paid_cents($db), 27000, 'it has paid 27000 so far';

    my $requests = request($e);
    is scalar @$requests, 3, 'three requests, one per payment';
    is_deeply [ map { $_->{payment}->id } @$requests ], [ $cart->id, map { $_->id } @rows ],
        'the checkout share first, then the instalments in order';
    is_deeply [ map { $_->{amount_cents} } @$requests ], [ 9000, 9000, 9000 ], 'each for its own part';
    is sum0( map { $_->{amount_cents} } @$requests ), 27000, 'together what was paid';
    is_deeply [ map { $_->{idempotency_key} } @$requests ],
        [ map { 'refund:entitlement:' . $e->id . ':' . $_->id . ':0:0' } $cart, @rows ], 'each under a key of its entitlement and payment';
    is_deeply [ map { Registry::DAO::Payment->find( $db, { id => $_->id } )->metadata->{entitlement_refund_requests}{ $e->id }{amount_cents} } $cart, @rows ],
        [ 9000, 9000, 9000 ], 'and each is recorded on its payment';
};

subtest 'all three refunds end it refunded' => sub {
    my ( $e, $cart, @rows ) = paid_in_instalments();
    reported( $_->[0], $_->[1], 9000 ) for [ $cart, 're_psf_a1' ], [ $rows[0], 're_psf_a2' ];
    is reread($e)->state, 'active', 'two of the three leave it active';
    reported( $rows[1], 're_psf_a3', 9000 );
    my $after = reread($e);
    is $after->state,        'refunded',   'the third ends it refunded';
    is $after->ended_reason, 're_psf_a3', 'naming the refund that finished it';
    is $e->paid_cents($db),  0,            'nothing is left paid';
    is $db->query( q{SELECT count(*) FROM entitlement_refunds WHERE entitlement_id = ? AND payment_id IS NOT NULL},
        $e->id )->array->[0], 3, 'each refund is recorded against the payment it returned';
    is scalar @{ request($e) }, 0, 'and nothing is left to ask for';
};

# An entitlement holding one seat of a resource of its own.
my $resource = Registry::DAO::Resource->create( $db, { name => 'Chain seats', kind => 'finite', capacity => 50 } );
my $version  = Registry::DAO::Offer->create( $db, { name => 'Chain' } )->draft( $db, offer_terms( $resource->id ) )->publish($db);
sub seat (%more) {
    return Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => person(), offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $resource->id, units => 1, %more } );
}

# An old entitlement with share 30000 of its payment, transferred to a new one
# that paid a 2000 difference in a payment of its own.
sub transferred_chain () {
    my $old_pay = payment(30000);
    my $old     = seat( payment_id => $old_pay->id, payment_share_cents => 30000 );
    $old->end( $db, 'transferred', 'moved' );
    my $new = seat( transferred_from_entitlement_id => $old->id );
    my $diff = payment( 2000, entitlement_id => $new->id );
    return ( $new, $old_pay, $diff );
}

# A place of its own on a payment of 9000, with its share of it.
sub paid_seat () {
    my $pay = payment(9000);
    my $e   = seat( payment_id => $pay->id, payment_share_cents => 9000 );
    return ( $e, $pay );
}

sub history ( $e, $pay ) {
    return Registry::DAO::Payment->find( $db, { id => $pay->id } )->metadata->{entitlement_refund_history}{ $e->id } // [];
}

subtest 'the refund key follows what was refunded, so a changed amount is never a replay' => sub {
    my ( $e, $pay ) = paid_seat();
    my $first = request($e)->[0];
    is $first->{idempotency_key}, 'refund:entitlement:' . $e->id . ':' . $pay->id . ':0:0', 'under the entitlement, payment, cents refunded and failed asks';
    is request($e)->[0]{idempotency_key}, $first->{idempotency_key}, 'the same ask again is the same key, so it is one refund';

    reported( $pay, 're_psf_key1', 4000 );    # a partial refund lands between the asks
    my $second = request($e)->[0];
    is $second->{amount_cents}, 5000, 'asked again, it is for what is left';
    is $second->{idempotency_key}, 'refund:entitlement:' . $e->id . ':' . $pay->id . ':4000:0',
        'under a key that counts the 4000 refunded, not the first ask\'s';
    isnt $second->{idempotency_key}, $first->{idempotency_key}, 'so Stripe is not asked to replay the old amount';
};

subtest 'a refund that failed is asked again under a new key' => sub {
    my ( $e, $pay ) = paid_seat();
    my $asked = request($e)->[0];
    # Stripe answered pending and the refund was held; then it failed.
    $pay->_apply_refund_result( $db, { id => 're_psf_fail1', status => 'pending' }, 9000, 'requested_by_customer', 0, $asked->{idempotency_key} );
    $pay->settle_pending_refund( $db, { id => 're_psf_fail1', status => 'failed' } );

    my $again = request($e)->[0];
    is $again->{amount_cents}, 9000, 'nothing went back, so all of it is asked again';
    is $again->{idempotency_key}, 'refund:entitlement:' . $e->id . ':' . $pay->id . ':0:1',
        'under a key that counts the failed refund, so Stripe does not replay its pending answer';
    $pay->settle_pending_refund( $db, { id => 're_psf_fail1', status => 'failed' } );
    is request($e)->[0]{idempotency_key}, $again->{idempotency_key}, 'a failure reported twice counts once';
};

subtest 'a sent refund Stripe later reports failed is asked again under a new key' => sub {
    my ( $e, $pay ) = paid_seat();
    my $asked = request($e)->[0];
    $pay->_apply_refund_result( $db, { id => 're_psf_fail2', status => 'succeeded' }, 9000, 'requested_by_customer', 0, $asked->{idempotency_key} );
    reported( $pay, 're_psf_fail2', 9000, status => 'succeeded' );
    is reread($e)->state, 'refunded', 'setup: the refund ended it';
    reported( $pay, 're_psf_fail2', 9000, status => 'failed' );
    is $e->refunded_cents($db), 0, 'the failed refund counts for nothing';
    my $head = reread($e)->current($db);
    isnt $head->id, $e->id, 'the booking is restored as a successor';
    is request($head)->[0]{idempotency_key}, 'refund:entitlement:' . $head->id . ':' . $pay->id . ':0:0',
        'and the next ask is for it, under a key of its own that Stripe has never seen';
};

subtest 'every request is kept, not just the latest' => sub {
    my ( $e, $pay ) = paid_seat();
    request($e);
    request($e);
    is_deeply [ map { $_->{amount_cents} } @{ history( $e, $pay ) } ], [9000], 'the same ask repeated is one entry';
    reported( $pay, 're_psf_hist1', 4000 );
    request($e);
    is_deeply [ map { $_->{amount_cents} } @{ history( $e, $pay ) } ], [ 9000, 5000 ], 'a changed ask is a second';
    like $_->{idempotency_key}, qr/\Arefund:entitlement:/, 'each under its key' for @{ history( $e, $pay ) };
    ok $_->{requested_at}, 'and when it was asked' for @{ history( $e, $pay ) };
    is Registry::DAO::Payment->find( $db, { id => $pay->id } )->metadata->{entitlement_refund_requests}{ $e->id }{amount_cents}, 5000,
        'the latest is still where the drop is looked up';
};

subtest 'a transferred chain refunds across both payments' => sub {
    my ( $new, $old_pay, $diff ) = transferred_chain();
    is $new->paid_cents($db), 32000, 'the chain has paid 32000';

    my $requests = request($new);
    is_deeply [ map { [ $_->{payment}->id, $_->{amount_cents} ] } @$requests ],
        [ [ $old_pay->id, 30000 ], [ $diff->id, 2000 ] ], 'two requests, the old payment then the difference';

    reported( $old_pay, 're_psf_b1', 30000 );
    is reread($new)->state, 'active', 'the old payment refunded alone leaves the head active';
    reported( $diff, 're_psf_b2', 2000 );
    is reread($new)->state, 'refunded', 'the head ends when both are refunded';
    is reread($new)->ended_reason, 're_psf_b2', 'naming the last refund';
};

subtest 'two of three refunds do not end it' => sub {
    my ( $e, $cart, @rows ) = paid_in_instalments();
    reported( $rows[1], 're_psf_c1', 9000 );
    reported( $rows[0], 're_psf_c2', 9000 );
    is reread($e)->state, 'active', 'still active';
    is $e->paid_cents($db), 9000, 'with the checkout share still paid';
    is_deeply [ map { [ $_->{payment}->id, $_->{amount_cents} ] } @{ request($e) } ], [ [ $cart->id, 9000 ] ],
        'and only that left to ask for';
};

subtest "a session's refund cutoff counts from its first day" => sub {
    my $c = instalment_checkout( $db, count => 3, price_cents => 27000, slug => $SELLER,
        refund => { kind => 'full_until_cutoff', cutoff_hours => 24 } );
    my $refusal = sub ($at) { Registry::DAO::WorkflowSteps::ApplyRefundPolicy->refusal( $db, $c->{entitlement}, $at ) };
    my ($first) = $c->{entitlement}->occurrence_windows($db)->[0]->@*;
    my $before  = sub ($hours) { $db->query( q{SELECT ?::timestamptz - make_interval(hours => ?)}, $first, $hours )->array->[0] };

    is $refusal->( $before->(25) ), undef, 'asked 25 hours before the first day it is honoured';
    like $refusal->( $before->(23) ), qr/24 hours before it starts/, '23 hours before the first day it is refused, though the last day is far off';
};

# Two children on one cart charge of 5000: A's share is 3000, B's 2000.
sub shared_cart () {
    my $cart = payment(5000);
    my $a = seat( payment_id => $cart->id, payment_share_cents => 3000 );
    my $b = seat( payment_id => $cart->id, payment_share_cents => 2000 );
    return ( $cart, $a, $b );
}

subtest "a drop's refund of a shared cart goes to the child who dropped" => sub {
    my ( $cart, $a, $b ) = shared_cart();
    is_deeply [ map { $_->{amount_cents} } @{ request($a) } ], [3000], 'A is asked 3000 of the 5000';
    reported( $cart, 're_cart_1', 3000, metadata => { entitlement_id => $a->id, payment_id => $cart->id } );
    is reread($a)->state, 'refunded', 'A ends refunded';
    is $b->refunded_cents($db), 0, 'B is untouched';
    is reread($b)->state, 'active', 'and keeps its seat';

    my ( $cart2, $c, $d ) = shared_cart();
    # The refund's own metadata lost: the key it was recorded under names the child.
    my $key = 'refund:entitlement:' . $c->id . ':' . $cart2->id . ':0:0';
    $db->query( q{UPDATE payments SET metadata = metadata || jsonb_build_object('recorded_refunds', jsonb_build_object(?::text, ?::text)) WHERE id = ?},
        're_cart_2', $key, $cart2->id );
    reported( $cart2, 're_cart_2', 3000 );
    is reread($c)->state, 'refunded', 'a refund recorded under the entitlement key goes to that entitlement too';
    is $d->refunded_cents($db), 0, 'and not to its sibling';

    my ( $cart3, $e, $f ) = shared_cart();
    reported( $cart3, 're_cart_3', 2500 );
    is_deeply [ $e->refunded_cents($db), $f->refunded_cents($db) ], [ 1500, 1000 ],
        'a refund Registry did not ask for (the dashboard) is still shared in proportion';
};

subtest 'a retry after the cutoff is not refused once the drop was honoured' => sub {
    my $c = instalment_checkout( $db, count => 3, price_cents => 27000, slug => $SELLER,
        refund => { kind => 'full_until_cutoff', cutoff_at => '2020-01-01T00:00:00Z' } );
    my $refusal = sub { Registry::DAO::WorkflowSteps::ApplyRefundPolicy->refusal( $db, $c->{entitlement} ) };
    like $refusal->(), qr/only until 2020-01-01/, 'a first ask past the cutoff is refused';
    # The drop was honoured before the cutoff and asked Stripe, then failed part way; the schedule is cancelled.
    request( $c->{entitlement} );
    is $refusal->(), undef, 'its retry is let through, or the family is left with a cancelled schedule and no refund';
};

# ApplyRefundPolicy in a one-step workflow, run for $e as an admin asking.
my $drop = Registry::DAO::Workflow->create( $db, {
    name => 'Refund paid so far test', slug => 'refund-paid-so-far-test',
    description => 'drives ApplyRefundPolicy', first_step => 'apply' } );
Registry::DAO::WorkflowStep->create( $db, {
    workflow_id => $drop->id, slug => 'apply', description => 'Apply the refund policy',
    class => 'Registry::DAO::WorkflowSteps::ApplyRefundPolicy' } );
my $drop_step = Registry::DAO::WorkflowStep->find( $db, { workflow_id => $drop->id, slug => 'apply' } );

sub drop ($e) {
    my $run = $drop->new_run($db);
    $run->update_data( $db, { refund_entitlement_id => $e->id, refund_approved => 1, user => { id => person(), role => 'admin' } } );
    return settle( $run->process( $db, $drop_step, {} ) );
}

# Stripe's answers, in the shapes it returns: a payment intent with its charge
# expanded (charge $charged cents, $refunded of them refunded) and a refund.
sub stripe ( $calls, %charge ) {
    return (
        retrieve_payment_intent_async => sub ( $self, $intent, $params = {} ) {
            push @{ $calls->{looked_up} }, $intent;
            my $paid = $charge{$intent} // { amount => 9000, amount_refunded => 0 };
            return Mojo::Promise->resolve( { id => $intent, object => 'payment_intent', amount => $paid->{amount},
                latest_charge => { id => "ch_$intent", object => 'charge', payment_intent => $intent, %$paid } } );
        },
        create_refund_async => sub ( $self, $params ) {
            push @{ $calls->{refunds} }, {%$params};
            return Mojo::Promise->resolve( { id => 're_sent_' . @{ $calls->{refunds} }, object => 'refund',
                amount => $params->{amount}, currency => 'usd', payment_intent => $params->{payment_intent},
                status => 'succeeded', reason => $params->{reason} } );
        },
    );
}

sub cancel_jobs ($e) { $minion->jobs( { tasks => ['cancel_instalment_schedule'], notes => [ $e->id ] } )->total }

subtest 'a drop refunds every payment and cancels the instalments' => sub {
    my $c = instalment_checkout( $db, count => 3, price_cents => 27000, slug => $SELLER,
        refund => { kind => 'full_until_cutoff', cutoff_at => '2099-01-01T00:00:00Z' } );
    my ( $e, $cart ) = ( $c->{entitlement}, $c->{payment} );
    my @rows = map { instalment( $e, $_, 9000 ) } 2, 3;

    my %calls;
    no warnings 'redefine';
    my %swap = stripe( \%calls );
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async           = $swap{create_refund_async};

    my $result = drop($e);
    ok !$result->{errors}, 'no error' or diag explain $result->{errors};
    is_deeply [ map { $_->{amount} } @{ $calls{refunds} } ], [ 9000, 9000, 9000 ], 'three refunds were sent, 9000 each';
    is_deeply [ map { $_->{payment_intent} } @{ $calls{refunds} } ], [ map { $_->stripe_payment_intent_id } $cart, @rows ],
        'against the checkout charge and each instalment charge';
    is_deeply [ map { $_->{_idempotency_key} } @{ $calls{refunds} } ],
        [ map { 'refund:entitlement:' . $e->id . ':' . $_->id . ':0:0' } $cart, @rows ], 'under a key for each';
    is_deeply [ map { [ @$_{qw( metadata[entitlement_id] metadata[payment_id] )} ] } @{ $calls{refunds} } ],
        [ map { [ $e->id, $_->id ] } $cart, @rows ], 'each refund names its entitlement and payment for Stripe to carry';
    is $result->{refund_requested}{amount_cents}, 27000, 'the step reports 27000 requested';
    is cancel_jobs($e), 1, 'and the cancel of its schedule is queued';

    drop($e);
    is scalar @{ $calls{refunds} }, 3, 'asked again, Stripe is sent nothing more';
    is cancel_jobs($e), 1, 'and no second cancel is queued';
};

subtest 'a refusal sends nothing and leaves the instalments billing' => sub {
    my $c = instalment_checkout( $db, count => 3, price_cents => 27000, slug => $SELLER,
        refund => { kind => 'full_until_cutoff', cutoff_at => '2020-01-01T00:00:00Z' } );
    my %calls;
    no warnings 'redefine';
    my %swap = stripe( \%calls );
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async           = $swap{create_refund_async};

    like drop( $c->{entitlement} )->{refund_refused}, qr/only until 2020-01-01/, 'the policy refuses it';
    is scalar @{ $calls{refunds} // [] }, 0, 'no refund was sent';
    is cancel_jobs( $c->{entitlement} ), 0, 'and no cancel was queued';
};

subtest 'a refund is cut to what Stripe shows left on the charge' => sub {
    my ( $e, $cart, @rows ) = paid_in_instalments();
    my %calls;
    no warnings 'redefine';
    # Stripe has already refunded 3000 of the last instalment's 9000, which Registry has not been told.
    my %swap = stripe( \%calls, $rows[1]->stripe_payment_intent_id => { amount => 9000, amount_refunded => 3000 } );
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async           = $swap{create_refund_async};
    my $told = $db->query( q{SELECT count(*) FROM notifications WHERE subject = 'Stripe and Registry disagree on a refund'} )->array->[0];

    drop($e);
    is_deeply [ map { $_->{amount} } @{ $calls{refunds} } ], [ 9000, 9000, 6000 ], "the last is cut to Stripe's 6000";
    my $count = sub { $db->query( q{SELECT count(*) FROM notifications WHERE subject = 'Stripe and Registry disagree on a refund'} )->array->[0] };
    ok $count->() > $told, 'and the admins are told the two differ';
    my $once = $count->();
    # The retry finds the same disagreement (the refund under that key was made, and a new key is a new ask).
    $db->query( q{UPDATE payments SET metadata = metadata - 'recorded_refunds' WHERE id = ?}, $rows[1]->id );
    drop($e);
    is $count->(), $once, 'asked again, they are not told a second time';
};

subtest 'a charge Stripe has refunded in full is not refunded again' => sub {
    my ( $e, $cart, @rows ) = paid_in_instalments();
    my %calls;
    no warnings 'redefine';
    my %swap = stripe( \%calls, $rows[0]->stripe_payment_intent_id => { amount => 9000, amount_refunded => 9000 } );
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async           = $swap{create_refund_async};

    my $result = drop($e);
    ok !$result->{errors}, 'no error' or diag explain $result->{errors};
    is scalar @{ $calls{refunds} }, 2, 'two refunds, none for the charge Stripe already returned';
};

subtest 'a failed lookup at Stripe sends nothing for that payment' => sub {
    my ( $e, $cart, @rows ) = paid_in_instalments();
    my %calls;
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = sub { Mojo::Promise->reject('Stripe is down') };
    local *Registry::Service::Stripe::create_refund_async = sub ( $self, $params ) { push @{ $calls{refunds} }, $params; Mojo::Promise->resolve({}) };

    my $result = drop($e);
    like $result->{errors}[0], qr/Nothing was sent to Stripe.*Stripe is down/, 'it says nothing was sent';
    is scalar @{ $calls{refunds} // [] }, 0, 'and nothing was';
};

subtest 'a failure part way says what was sent and that the rest is safe to retry' => sub {
    my ( $e, $cart, @rows ) = paid_in_instalments();
    my %calls;
    no warnings 'redefine';
    my %swap = stripe( \%calls );
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async = sub ( $self, $params ) {
        return Mojo::Promise->reject('Stripe says no') if @{ $calls{refunds} // [] } == 1;
        return $swap{create_refund_async}->( $self, $params );
    };

    my $result = drop($e);
    my $said = join ' ', @{ $result->{errors} // [] };
    unlike $said, qr/Nothing was sent to Stripe/, 'it does not say nothing was sent';
    like $said, qr/90.00 of 270.00 was refunded/, 'it says how much was refunded';
    like $said, qr/safe to ask again/i, 'and that asking again is safe';
    like $said, qr/Stripe says no/, 'with the reason';
};

subtest 'a refund from the dashboard that ends an instalment entitlement cancels its schedule' => sub {
    my ( $e, $cart, @rows ) = paid_in_instalments();
    my $queued = sub { $minion->jobs( { tasks => ['cancel_instalment_schedule'], notes => [ $e->id ] } )->total };
    reported( $_->[0], $_->[1], 9000 ) for [ $cart, 're_dash_1' ], [ $rows[0], 're_dash_2' ];
    is $queued->(), 0, 'while it is still active nothing is cancelled';
    reported( $rows[1], 're_dash_3', 9000 );
    is reread($e)->state, 'refunded', 'the last refund ends it';
    is $queued->(), 1, 'and its schedule cancel is queued';
    ok Registry::DAO::Payment->schedule_cancelled( $db, $cart->id, $e->id ), 'and recorded as cancelled';
};

subtest 'a drop with nothing left to refund is still recorded as a drop' => sub {
    my ( $e, $cart, @rows ) = paid_in_instalments();
    reported( $_->[0], $_->[1], 9000 ) for [ $cart, 're_nil_1' ], [ $rows[0], 're_nil_2' ], [ $rows[1], 're_nil_3' ];
    ok !Registry::DAO::Payment->refund_requested( $db, $e->id ), 'no refund of it was ever asked for';
    is scalar @{ request($e) }, 0, 'nothing is left to ask for';
    ok Registry::DAO::Payment->refund_requested( $db, $e->id ), 'but the drop is recorded, for the cancel and a later-paid invoice';
};

done_testing;
