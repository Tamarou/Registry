#!/usr/bin/env perl
# ABOUTME: Families accept, decline and follow waitlist offers on the queue: only the payer sees an entry, POST with CSRF only.
# ABOUTME: Real Postgres and Minion; declining hands the seat to the next child at once, and never while the offer is being paid for.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows days_from_now );
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::SessionCheckout qw( started_charge );
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::WaitlistEntry;
use Registry::DAO::WorkflowRun;
use Registry::Terms;
use Registry::DAO::Payment;
use Mojo::Promise;

local $ENV{STRIPE_SECRET_KEY}             = 'sk_test_placeholder_waitlist_accept_decline';
local $ENV{STRIPE_WEBHOOK_SECRET}         = 'whsec_waitlist_accept_decline';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_waitlist_accept_decline_connect';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $seller = Test::Registry::Fixtures::platform_seller($db);
$db->query( q{UPDATE registry.tenants SET stripe_charges_enabled = TRUE, stripe_details_submitted = TRUE
               WHERE slug = ?}, $seller );
state_platform_terms( $db, $seller, { rate => '0.025' } );

my $QUEUE = { kind => 'queue', offer_hold_hours => 48 };
my $WAIT  = 'Registry::DAO::WaitlistEntry';

my $ann    = Test::Registry::Fixtures::create_user( $db, { username => 'ad_ann', name => 'Ann Payer', email => 'ad_ann@test.example' } );
my $bo     = Test::Registry::Fixtures::create_user( $db, { username => 'ad_bo', name => 'Bo Payer', email => 'ad_bo@test.example' } );
my $filler = Test::Registry::Fixtures::create_user( $db, { username => 'ad_filler' } );
sub child ( $family, $name ) {
    Registry::DAO::FamilyMember->create( $db, { family_id => $family->id, child_name => $name, birth_date => '2016-01-01' } );
}
my ( $ann_kid, $ann_kid2, $bo_kid ) = ( child( $ann, 'Annkid One' ), child( $ann, 'Annkid Two' ), child( $bo, 'Bokid One' ) );

# A one-seat queue session, its seat booked: ( $session, $booking ).
sub full_session () {
    my $s = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 1, waitlist => $QUEUE );
    my $price = session_offer( $db, $s, price_cents => 30000 );
    my $booking = Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } );
    return ( $s, $booking );
}
sub line_up ( $s, @pairs ) {    # [ child, payer ] in turn
    $WAIT->join_and_tell( $db, { resource_id => $s->id, family_member_id => $_->[0]->id, payer_user_id => $_->[1]->id } ) for @pairs;
}
sub free_seat ($booking) { $booking->end( $db, 'refunded', 're_waitlist_accept_decline' ) }
sub entry_of ( $s, $child ) { $WAIT->find( $db, { resource_id => $s->id, family_member_id => $child->id }, 'id' ) }
sub fresh ($entry) { $WAIT->find( $db, { id => $entry->id }, 'id' ) }
sub hold_of ($entry) { $db->select( 'holds', '*', { id => $entry->hold_id } )->hash }
sub notes ( $user, $type, $s ) {
    $db->query( q{SELECT * FROM notifications WHERE user_id = ? AND type = ? AND metadata->>'resource_id' = ?},
        $user->id, $type, $s->id )->hashes->to_array;
}
sub as ($user) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->log->level('fatal');
    authenticate_as( $t, $user ) if $user;
    return $t;
}

# Ann's child first in line, Bo's behind; the seat freed and offered to Ann's child.
sub offered_to_ann () {
    my ( $s, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ], [ $bo_kid, $bo ] );
    free_seat($booking);
    return ( $s, $WAIT->offer_next( $db, $s->id ) );
}

subtest 'decline frees the seat to the next child' => sub {
    my ( $s, $entry ) = offered_to_ann();
    is $entry->state, 'offered', 'the first child is offered the seat';

    my $t = as($ann);
    $t->get_ok( '/waitlist/' . $entry->id )->status_is(200)
      ->content_like( qr/Annkid One/, 'the offer names the child' )
      ->content_like( qr/\(America\/New_York\)/, 'and says when it ends in the location\'s zone' );
    $t->post_ok( '/waitlist/' . $entry->id . '/decline' )->status_is(200);

    is fresh($entry)->state, 'left', 'the declined entry is left';
    is hold_of($entry)->{state}, 'released', 'its hold is released';
    my $next = entry_of( $s, $bo_kid );
    is $next->state, 'offered', 'the next child is offered the seat at once, not at the sweep';
    is $s->free_units($db), 0, 'the seat is held again, for them';
    is hold_of($next)->{workflow_run_id}, $next->workflow_run_id, 'their hold is for their own offer run';
    is Registry::DAO::WorkflowRun->find( $db, { id => $next->workflow_run_id } )->data->{user_id}, $bo->id,
        'owned by their payer';
    is scalar @{ notes( $bo, 'waitlist_offered', $s ) }, 1, 'their payer is told once';

    my $id = $t->app->minion->enqueue('waitlist_offers');
    $t->app->minion->perform_jobs_in_foreground( { id => $id } );
    is scalar @{ notes( $bo, 'waitlist_offered', $s ) }, 1, 'a sweep after it makes no second offer';
    is fresh($next)->hold_id, $next->hold_id, 'and keeps their hold';

    $t->post_ok( '/waitlist/' . $entry->id . '/decline' )->status_is( 409, 'declining again is refused' );
    is entry_of( $s, $bo_kid )->state, 'offered', 'and changes nothing';
    is scalar @{ notes( $bo, 'waitlist_offered', $s ) }, 1, 'nor tells anyone again';
};

subtest 'status lists the payer positions' => sub {
    my ( $s1, $b1 ) = full_session();
    line_up( $s1, [ $bo_kid, $bo ], [ $ann_kid, $ann ] );
    my ( $s2, $b2 ) = full_session();
    line_up( $s2, [ $ann_kid2, $ann ] );
    free_seat($b2);
    my $offered = $WAIT->offer_next( $db, $s2->id );

    my $t = as($ann);
    $t->get_ok('/waitlist/status')->status_is(200);
    my $text = $t->tx->res->dom->all_text;
    like $text, qr/\Q@{[ $s1->name ]}\E.*?Annkid One.*?number 2\b/s, 'a waiting child shows its place in line';
    like $text, qr/\Q@{[ $s2->name ]}\E.*?Annkid Two.*?until \Q@{[ $offered->facts($db)->{deadline} ]}\E/s,
        'an offered child shows when the offer ends, in the tenant\'s zone';
    unlike $text, qr/Bokid One/, 'another family\'s child is not listed';
    $t->element_exists( 'a[href="/waitlist/' . $offered->id . '"]', 'the offer links to its page' );

    my $bos = as($bo);
    $bos->get_ok('/waitlist/status')->status_is(200)->content_like( qr/Bokid One.*?number 1\b/s, 'each payer sees their own' )
        ->content_unlike( qr/Annkid/, 'and none of the other family\'s' );
};

subtest 'accept goes to the offer run cart' => sub {
    my ( $s, $entry ) = offered_to_ann();
    my $t = as($ann);
    $t->post_ok( '/waitlist/' . $entry->id . '/accept' )->status_is(302)
      ->header_like( Location => qr{/session-checkout/\Q@{[ $entry->workflow_run_id ]}\E/cart\z}, 'to the offer\'s cart' );
    is fresh($entry)->state, 'offered', 'accepting books nothing: the family still pays at checkout';
    $t->get_ok( $t->tx->res->headers->location )->status_is(200)->content_like( qr/In your cart/, 'the cart opens with its line' );
};

subtest 'only the payer sees the entry' => sub {
    my ( $s, $entry ) = offered_to_ann();
    my $path = '/waitlist/' . $entry->id;

    for my $who ( [ 'another family' => as($bo) ], [ 'a signed-out visitor' => as(undef) ] ) {
        my ( $label, $t ) = @$who;
        $t->get_ok($path)->status_is( 404, "$label gets 404 for the entry" )
          ->content_unlike( qr/Annkid|Ann Payer|\Q@{[ $s->name ]}\E/, 'and learns nothing of it' );
        $t->post_ok("$path/accept")->status_is( 404, "$label cannot accept it" );
        $t->post_ok("$path/decline")->status_is( 404, "$label cannot decline it" );
    }
    is fresh($entry)->state, 'offered', 'the entry is untouched';
    is hold_of($entry)->{state}, 'held', 'and so is its hold';

    my $t = as($bo);
    $t->get_ok('/waitlist/00000000-0000-0000-0000-000000000000')->status_is( 404, 'an unknown entry is the same 404' );
    $t->get_ok('/waitlist/not-an-id')->status_is( 404, 'and so is a malformed id' );
};

subtest 'accept and decline are POSTs with CSRF' => sub {
    my ( $s, $entry ) = offered_to_ann();
    my $t = as($ann);
    $t->get_ok( '/waitlist/' . $entry->id )->status_is(200);
    my $form = $t->tx->res->dom->find('main form')->map( sub { $_->attr('action') } )->to_array;
    is_deeply [ sort @$form ], [ map {"/waitlist/@{[ $entry->id ]}/$_"} qw( accept decline ) ], 'the page offers both as forms';
    for my $verb (qw( accept decline )) {
        $t->get_ok("/waitlist/@{[ $entry->id ]}/$verb")->status_is( 404, "GET $verb is no route" );
        my $tx = $t->ua->post( "/waitlist/@{[ $entry->id ]}/$verb" => form => {} );
        is $tx->res->code, 403, "POST $verb without the CSRF token is refused";
        $tx = $t->ua->post( "/waitlist/@{[ $entry->id ]}/$verb" => form => { csrf_token => 'forged' } );
        is $tx->res->code, 403, 'and with a wrong one';
    }
    is fresh($entry)->state, 'offered', 'nothing changed';
};

subtest 'accept and decline on an entry that is not offered do nothing' => sub {
    my ( $s, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ] );
    my $waiting = entry_of( $s, $ann_kid );
    my $t = as($ann);
    for my $verb (qw( accept decline )) {
        $t->post_ok("/waitlist/@{[ $waiting->id ]}/$verb")->status_is( 409, "$verb on a waiting entry" )
          ->content_like( qr/no open offer/i, 'says there is no open offer' );
    }
    is fresh($waiting)->state, 'waiting', 'the waiting entry still waits';
    $t->get_ok( '/waitlist/' . $waiting->id )->status_is(200)->content_like( qr/number 1\b/, 'its page says where it stands' )
      ->element_exists_not( 'main form', 'with nothing to accept or decline' );

    free_seat($booking);
    my $offered = $WAIT->offer_next( $db, $s->id );
    $offered->lapse($db);
    for my $verb (qw( accept decline )) {
        $t->post_ok("/waitlist/@{[ $offered->id ]}/$verb")->status_is( 409, "$verb on a lapsed entry" )
          ->content_like( qr/no open offer/i, 'says so' );
    }
    is fresh($offered)->state, 'lapsed', 'the lapsed entry stays lapsed';

    my ( $s2, $b2 ) = full_session();
    line_up( $s2, [ $ann_kid, $ann ] );
    free_seat($b2);
    my $left = $WAIT->offer_next( $db, $s2->id );
    $left->leave($db);
    $t->post_ok("/waitlist/@{[ $left->id ]}/decline")->status_is(409);
    $t->post_ok("/waitlist/@{[ $left->id ]}/accept")->status_is(409);
    is fresh($left)->state, 'left', 'a left entry stays left';
    is $s2->free_units($db), 1, 'and the seat is neither taken nor freed again';
};

subtest 'decline is refused while the offer is being paid for' => sub {
    my ( $s, $entry ) = offered_to_ann();
    my $run  = Registry::DAO::WorkflowRun->find( $db, { id => $entry->workflow_run_id } );
    my $wf   = $run->workflow($db);
    my $step = sub ($slug) { $wf->get_step( $db, { slug => $slug } ) };
    $run->process( $db, $step->('cart'), { action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } );
    $run->process( $db, $step->('hold'), {} );
    my $payment = started_charge( $db, $run, $step->('payment') );

    my $t = as($ann);
    $t->get_ok( '/waitlist/' . $entry->id )->status_is(200)
      ->element_exists_not( 'form[action$="/decline"]', 'the page offers no decline while the payment is pending' );
    $t->post_ok( '/waitlist/' . $entry->id . '/decline' )->status_is( 409, 'a pending payment refuses decline' )
      ->content_like( qr/payment for this offer is being processed/i, 'with a clear message' );
    is fresh($entry)->state, 'offered', 'the entry is still offered';
    is hold_of($entry)->{state}, 'held', 'the seat is still held';
    is entry_of( $s, $bo_kid )->state, 'waiting', 'and the next child is not offered it';

    $db->query( q{UPDATE payments SET status = 'processing' WHERE id = ?}, $payment->id );
    $t->post_ok( '/waitlist/' . $entry->id . '/decline' )->status_is( 409, 'a processing payment refuses it too' );
    is fresh($entry)->state, 'offered', 'still offered';

    $t->post_ok( '/waitlist/' . $entry->id . '/accept' )->status_is( 302, 'accepting, to finish paying, is still allowed' );

    $db->query( q{UPDATE payments SET status = 'failed' WHERE id = ?}, $payment->id );
    $t->post_ok( '/waitlist/' . $entry->id . '/decline' )->status_is( 200, 'a failed payment no longer blocks it' );
    is fresh($entry)->state, 'left', 'the entry is left';
    is entry_of( $s, $bo_kid )->state, 'offered', 'and the next child has the seat';
};

# An offered child with the pay page opened and left, the card never entered.
sub abandoned_offer () {
    my ( $s, $entry ) = offered_to_ann();
    my $run  = Registry::DAO::WorkflowRun->find( $db, { id => $entry->workflow_run_id } );
    my $wf   = $run->workflow($db);
    my $step = sub ($slug) { $wf->get_step( $db, { slug => $slug } ) };
    $run->process( $db, $step->('cart'), { action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } );
    $run->process( $db, $step->('hold'), {} );
    my $payment = started_charge( $db, $run, $step->('payment') );
    $db->query('ALTER TABLE payments DISABLE TRIGGER update_payments_updated_at');
    $db->query( q{UPDATE payments SET updated_at = now() - interval '31 minutes' WHERE id = ?}, $payment->id );
    $db->query('ALTER TABLE payments ENABLE TRIGGER update_payments_updated_at');
    return ( $s, $entry, $payment );
}

subtest 'decline retires a stale pay page\'s intent first' => sub {
    my ( $s, $entry, $payment ) = abandoned_offer();
    my @cancelled;
    no warnings 'redefine';
    local *Registry::Service::Stripe::cancel_payment_intent_async = sub ( $self, $id, $p = {} ) {
        push @cancelled, $id;
        Mojo::Promise->resolve( { id => $id, status => 'canceled' } );
    };
    as($ann)->post_ok( '/waitlist/' . $entry->id . '/decline' )->status_is(200);
    is_deeply \@cancelled, [ $payment->stripe_payment_intent_id ], 'the open intent is cancelled at Stripe';
    is Registry::DAO::Payment->find( $db, { id => $payment->id } )->status, 'cancelled', 'and the payment is cancelled';
    is fresh($entry)->state, 'left', 'the entry is left';
    is entry_of( $s, $bo_kid )->state, 'offered', 'and the next child has the seat';
};

subtest 'decline is refused when the stale intent had already succeeded' => sub {
    my ( $s, $entry, $payment ) = abandoned_offer();
    no warnings 'redefine';
    local *Registry::Service::Stripe::cancel_payment_intent_async = sub ( $self, $id, $p = {} ) {
        Mojo::Promise->reject('Stripe invalid_request_error: You cannot cancel this PaymentIntent because it has a status of succeeded.');
    };
    local *Registry::Service::Stripe::retrieve_payment_intent_async = sub ( $self, $id ) {
        Mojo::Promise->resolve( { id => $id, status => 'succeeded', amount => $payment->amount_cents,
            payment_method => 'pm_card', metadata => { payment_id => $payment->id, tenant_slug => $payment->metadata->{tenant_slug} } } );
    };
    as($ann)->post_ok( '/waitlist/' . $entry->id . '/decline' )->status_is( 409, 'refused' )
      ->content_like( qr/payment for this offer is being processed/i, 'with the in-flight message' );
    is fresh($entry)->state, 'offered', 'the entry is still offered';
    is hold_of($entry)->{state}, 'held', 'its seat is still held';
    is entry_of( $s, $bo_kid )->state, 'waiting', 'the next child is not offered it';
};

subtest 'an offer whose hold has ended is shown as ended' => sub {
    my ( $s, $entry ) = offered_to_ann();
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id = ?}, $entry->hold_id );
    my $t = as($ann);
    $t->get_ok( '/waitlist/' . $entry->id )->status_is(200)->content_like( qr/offer has ended/i, 'the page says so' )
      ->element_exists_not( 'main form', 'with nothing to accept or decline' );
    $t->get_ok('/waitlist/status')->status_is(200)->content_like( qr/offer has ended/i, 'and so does the status page' )
      ->element_exists_not( 'a[href="/waitlist/' . $entry->id . '"]', 'with no link to accept' );
};

subtest 'status never prints an offer end it does not have' => sub {
    my ( $s, $entry ) = offered_to_ann();
    $db->query( q{DELETE FROM events WHERE session_resource_id = ?}, $s->id );
    my $t = as($ann);
    $t->get_ok('/waitlist/status')->status_is(200)->content_unlike( qr/until \./, 'no dangling "until ."' );
};

done_testing;
