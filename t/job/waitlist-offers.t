#!/usr/bin/env perl
# ABOUTME: A freed seat goes to the next child in line: a held seat and a checkout link for the payer, lapsing on to the next.
# ABOUTME: Run by the waitlist_offers sweep on real Minion and Postgres; the offer run opens for its payer alone.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Email::Sender::Simple;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Fixtures;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::Helpers qw( authenticate_as import_all_workflows days_from_now );
use Test::Registry::Offers qw( offer_terms instalment_plan );
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::SessionCheckout qw( started_charge post_succeeded drive );
use POSIX ();
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::Notification;
use Registry::DAO::Offer;
use Registry::DAO::Payment;
use Mojo::Promise;
use Registry::DAO::Resource;
use Registry::DAO::WaitlistEntry;
use Registry::DAO::WorkflowSteps::SessionCart;
use Registry::DAO::WorkflowRun;
use Registry::Terms;

local $ENV{STRIPE_SECRET_KEY}             = 'sk_test_placeholder_waitlist_offers';
local $ENV{STRIPE_WEBHOOK_SECRET}         = 'whsec_waitlist_offers';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_waitlist_offers_connect';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

# registry sells its own sessions here, on a ready account under Solo's 2.5%.
my $seller = Test::Registry::Fixtures::platform_seller($db);
$db->query( q{UPDATE registry.tenants SET stripe_charges_enabled = TRUE, stripe_details_submitted = TRUE
               WHERE slug = ?}, $seller );
state_platform_terms( $db, $seller, { rate => '0.025' } );
my $account = 'acct_platform_test';

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub ( $c, $tenant = undef ) { $dao } );
$t->app->log->level('fatal');
my $minion = $t->app->minion;

my $QUEUE = { kind => 'queue', offer_hold_hours => 48 };
my $WAIT  = 'Registry::DAO::WaitlistEntry';
my $CART  = 'Registry::DAO::WorkflowSteps::SessionCart';

my $ann    = Test::Registry::Fixtures::create_user( $db, { username => 'wo_ann', name => 'Ann Payer', email => 'wo_ann@test.example' } );
my $bo     = Test::Registry::Fixtures::create_user( $db, { username => 'wo_bo', name => 'Bo Payer', email => 'wo_bo@test.example' } );
my $filler = Test::Registry::Fixtures::create_user( $db, { username => 'wo_filler' } );
sub child ( $family, $name ) {
    Registry::DAO::FamilyMember->create( $db, { family_id => $family->id, child_name => $name, birth_date => '2016-01-01' } );
}
my ( $ann_kid, $bo_kid ) = ( child( $ann, 'Ann Kid' ), child( $bo, 'Bo Kid' ) );

# A one-seat queue session, its seat booked: ( $session, $price, $booking ).
sub full_session () {
    my $s = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 1, waitlist => $QUEUE );
    my $price = session_offer( $db, $s, price_cents => 30000 );
    my $booking = Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } );
    return ( $s, $price, $booking );
}

sub line_up ( $s, @pairs ) {    # [ child, payer ] in turn
    $WAIT->join_and_tell( $db, { resource_id => $s->id, family_member_id => $_->[0]->id, payer_user_id => $_->[1]->id } ) for @pairs;
}
sub free_seat ($booking) { $booking->end( $db, 'refunded', 're_waitlist_offers' ) }
sub entry_of ( $s, $child ) {
    $WAIT->find( $db, { resource_id => $s->id, family_member_id => $child->id }, 'id' );
}
sub hold_of ($entry) { $db->select( 'holds', '*', { id => $entry->hold_id } )->hash }
sub run_of ($entry)  { Registry::DAO::WorkflowRun->find( $db, { id => $entry->workflow_run_id } ) }
sub notes ( $user, $type, $s ) {
    $db->query( q{SELECT * FROM notifications WHERE user_id = ? AND type = ? AND metadata->>'resource_id' = ? ORDER BY created_at, id},
        $user->id, $type, $s->id )->expand->hashes->to_array;
}
sub sweep () {
    my $id = $minion->enqueue('waitlist_offers');
    $minion->perform_jobs_in_foreground( { id => $id } );
    return $minion->job($id)->info;
}

subtest 'a freed seat makes one held offer owned by the payer' => sub {
    my ( $s, $price, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ], [ $bo_kid, $bo ] );
    is $WAIT->offer_next( $db, $s->id ), undef, 'a full session offers nothing';
    free_seat($booking);
    is $s->free_for_public($db), 0, 'the freed seat is closed to the public while children wait';

    my $info = sweep();
    is $info->{state}, 'finished', 'the sweep finished';
    my $entry = entry_of( $s, $ann_kid );
    is $entry->state, 'offered', 'the first in line is offered the seat';
    is entry_of( $s, $bo_kid )->state, 'waiting', 'the second still waits: one offer for one seat';
    is $s->free_units($db), 0, 'the hold counts in free_units';

    my $hold = hold_of($entry);
    is $hold->{state}, 'held', 'the seat is held';
    is $hold->{workflow_run_id}, $entry->workflow_run_id, 'for the offer run';
    is $hold->{units}, 1, 'one seat';
    ok $db->query( q{SELECT ?::timestamptz - ?::timestamptz BETWEEN interval '47 hours 59 minutes' AND interval '48 hours 1 minute'},
        $hold->{expires_at}, $hold->{placed_at} )->array->[0], 'for the offer window of 48 hours';
    ok $db->query( q{SELECT lifetime = interval '15 minutes' FROM holds WHERE id = ?}, $hold->{id} )->array->[0],
        'recorded with a 15 minute lifetime, so the payment extension adds nothing';

    my $run = run_of($entry);
    my $data = $run->data;
    is $data->{user_id}, $ann->id, 'the run is the payer\'s';
    is $data->{waitlist_entry_id}, $entry->id, 'and names the entry it was made for';
    is $data->{cart_holds}{ $ann_kid->id . ':' . $s->id }, $hold->{id}, 'its cart holds the offered seat for the child';
    is $run->workflow($db)->slug, 'session-checkout', 'a session checkout';

    my $offers = notes( $ann, 'waitlist_offered', $s );
    is scalar @$offers, 1, 'the payer is told once' or return;
    is $offers->[0]{channel}, 'email', 'by email';
    like $offers->[0]{metadata}{run_url}, qr{/session-checkout/\Q@{[ $run->id ]}\E/cart\z}, 'with the checkout link';
    like $offers->[0]{metadata}{deadline}, qr/ \(America\/New_York\)\z/, 'and the expiry in the location\'s zone';
    ok !defined $offers->[0]{sent_at}, 'queued with the commit; the drainer sends it';
    is scalar @{ notes( $bo, 'waitlist_offered', $s ) }, 0, 'nobody else is told';

    is $WAIT->offer_next( $db, $s->id ), undef, 'asked again, the one seat is not offered twice';
    is scalar @{ notes( $ann, 'waitlist_offered', $s ) }, 1, 'and no second email';
    is_deeply $info->{result}{offered}{registry}, [ $entry->id ], 'the sweep reports the offer';

    Email::Sender::Simple->default_transport->clear_deliveries;
    Registry::DAO::Notification->find( $db, { id => $offers->[0]{id} } )->send($db);
    my @sent = Email::Sender::Simple->default_transport->deliveries;
    is_deeply $sent[0]{successes}, ['wo_ann@test.example'], 'the email goes to the payer only';
    my $body = $sent[0]{email}->as_string;
    like $body, qr{/session-checkout/\Q@{[ $run->id ]}\E/cart}, 'and carries the link';
    like $body, qr/Ann Kid/, 'naming the child';
};

subtest 'two sweeps at once offer one seat once' => sub {
    my ( $s, $price, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ], [ $bo_kid, $bo ] );
    free_seat($booking);
    my $uri = $test_db->uri;
    pipe( my $parent_reads, my $child_writes ) or die "pipe: $!";
    my $adb = Registry::DAO->new( url => $uri )->db;
    my $tx  = $adb->begin;
    my $mine = $WAIT->offer_next( $adb, $s->id );
    my $holder = $adb->query('SELECT pg_backend_pid()')->array->[0];
    my $pid = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        close $parent_reads;
        my $bdb = Registry::DAO->new( url => $uri )->db;
        my $got = eval { $WAIT->offer_next( $bdb, $s->id ) };
        print $child_writes ( $@ ? "died: $@" : $got ? 'offered' : 'nothing' );
        close $child_writes;
        POSIX::_exit(0);
    }
    close $child_writes;
    my ( $blocked, $deadline ) = ( 0, time + 30 );
    until ( $blocked || waitpid( $pid, POSIX::WNOHANG() ) || time > $deadline ) {
        select undef, undef, undef, 0.05;
        $blocked = $db->query( 'SELECT count(*) FROM pg_stat_activity WHERE ? = ANY (pg_blocking_pids(pid))', $holder )->array->[0];
    }
    ok $blocked, 'the second sweep waits on the session lock';
    $tx->commit;
    reap($pid);
    is do { local $/; readline $parent_reads }, 'nothing', 'and finds the seat already held';
    is $mine->state, 'offered', 'the first made the offer';
    is scalar @{ notes( $ann, 'waitlist_offered', $s ) }, 1, 'one email';
    is entry_of( $s, $bo_kid )->state, 'waiting', 'the next child is not offered the same seat';
};

subtest 'a lapsed offer goes to the next child' => sub {
    my ( $s, $price, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ], [ $bo_kid, $bo ] );
    free_seat($booking);
    sweep();
    my $first = entry_of( $s, $ann_kid );
    is $first->state, 'offered', 'the first child is offered the seat';
    is sweep()->{result}{lapsed}{registry}, undef, 'a live offer does not lapse';

    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id = ?}, $first->hold_id );
    my $info = sweep();
    is entry_of( $s, $ann_kid )->state, 'lapsed', 'the offer lapses with its hold';
    is hold_of($first)->{state}, 'released', 'its hold is released';
    my $second = entry_of( $s, $bo_kid );
    is $second->state, 'offered', 'the next child is offered the seat at once';
    isnt $second->hold_id, $first->hold_id, 'under a hold of its own';
    is $s->free_units($db), 0, 'the seat is held again';
    is_deeply $info->{result}{lapsed}{registry}, [ $first->id ], 'the sweep reports the lapse';
    is_deeply $info->{result}{offered}{registry}, [ $second->id ], 'and the new offer';

    my $told = notes( $ann, 'waitlist_lapsed', $s );
    is scalar @$told, 1, 'the lapsed family is told, once' or return;
    is $told->[0]{channel}, 'email', 'by email';
    my $offer = notes( $bo, 'waitlist_offered', $s );
    is scalar @$offer, 1, 'and the next family gets its offer';
    is scalar @{ notes( $ann, 'waitlist_offered', $s ) }, 1, 'the lapsed family had its own offer earlier';
    is scalar @{ notes( $bo, 'waitlist_lapsed', $s ) }, 0, 'and the next is not told of a lapse';
    sweep();
    is scalar @{ notes( $ann, 'waitlist_lapsed', $s ) }, 1, 'sweeping again lapses nothing twice';

    Email::Sender::Simple->default_transport->clear_deliveries;
    Registry::DAO::Notification->find( $db, { id => $told->[0]{id} } )->send($db);
    my ($sent) = Email::Sender::Simple->default_transport->deliveries;
    is_deeply $sent->{successes}, ['wo_ann@test.example'], 'the lapse email goes to the payer';
    like $sent->{email}->as_string, qr/Ann Kid/, 'naming the child';
};

subtest 'declining an offer gives the seat back at once' => sub {
    my ( $s, $price, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ], [ $bo_kid, $bo ] );
    free_seat($booking);
    my $offered = $WAIT->offer_next( $db, $s->id );
    $offered->leave($db);
    is hold_of($offered)->{state}, 'released', 'the declined offer\'s hold is released';
    is $s->free_units($db), 1, 'so the seat is free';
    is $WAIT->offer_next( $db, $s->id )->family_member_id, $bo_kid->id, 'and goes to the next child';
};

# Ann's offer for the seat, its cart chosen and held and paid for.
sub cart_of ($entry) {
    my $run    = run_of($entry);
    my $wf     = $run->workflow($db);
    my $step   = sub ($slug) { $wf->get_step( $db, { slug => $slug } ) };
    return ( $run, $step );
}

subtest 'checkout holds the offered seat once and leaves its window alone' => sub {
    my ( $s, $price, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ] );
    free_seat($booking);
    my $entry = $WAIT->offer_next( $db, $s->id );
    my ( $run, $step ) = cart_of($entry);
    my $before = hold_of($entry)->{expires_at};

    my $shown = $step->('cart')->prepare_template_data( $db, $run )->{children}[0]{sessions};
    my ($line) = grep { $_->{id} eq $s->id } @$shown;
    ok !$line->{full}, 'the offered session is not full for its own family' or diag explain $line;
    ok $line->{in_cart}, 'its line is already in the cart';
    is_deeply $run->data->{cart_lines}, [ { family_member_id => $ann_kid->id, resource_id => $s->id,
        offer_version_id => $price->id, payment_plan_id => 'pay' } ], 'the cart opens with the offered line ready';
    my $out = $run->process( $db, $step->('cart'), { action => 'checkout', agree_to_terms => 1,
        terms_version_shown => Registry::Terms::VERSION } );
    ok !$out->{errors}, 'checked out' or diag explain $out;
    $out = $run->process( $db, $step->('hold'), {} );
    ok !$out->{errors}, 'held' or diag explain $out;

    is $db->query( q{SELECT count(*) FROM holds WHERE workflow_run_id = ?}, $run->id )->array->[0], 1,
        'no second hold was placed';
    is $run->data->{owed_payment}{lines}[0]{hold_id}, $entry->hold_id, 'the line is held by the offer\'s hold';

    my $payment = started_charge( $db, $run, $step->('payment') );
    is hold_of($entry)->{expires_at}, $before, 'starting the charge neither shortens nor stretches the offer window';
    is hold_of($entry)->{state}, 'held', 'the seat is still held';
};

subtest 'a refused cart keeps the offered seat' => sub {
    my ( $s, $price, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ] );
    free_seat($booking);
    my $entry = $WAIT->offer_next( $db, $s->id );
    my ( $run, $step ) = cart_of($entry);
    my $out = $run->process( $db, $step->('hold'), {} );
    ok $out->{errors}, 'a cart that agreed to nothing is refused at the hold';
    is hold_of($entry)->{state}, 'held', 'but the offered seat is still held for the family';
    is $run->data->{cart_holds}{ $ann_kid->id . ':' . $s->id }, $entry->hold_id, 'and still its cart\'s';
};

subtest 'an accepted checkout marks the entry accepted' => sub {
    my ( $s, $price, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ], [ $bo_kid, $bo ] );
    free_seat($booking);
    my $entry = $WAIT->offer_next( $db, $s->id );
    my ( $run, $step ) = cart_of($entry);
    $run->process( $db, $step->('cart'), { action => 'checkout', agree_to_terms => 1,
        terms_version_shown => Registry::Terms::VERSION } );
    my $held = $run->process( $db, $step->('hold'), {} );
    ok !$held->{errors}, 'held' or diag explain $held;
    my $payment = started_charge( $db, $run, $step->('payment') );
    is $WAIT->find( $db, { id => $entry->id }, 'id' )->state, 'offered', 'offered until the payment lands';
    post_succeeded( $t, $payment, $account )->status_is(200);
    drive($minion);

    is $WAIT->find( $db, { id => $entry->id }, 'id' )->state, 'accepted', 'the entry is accepted once paid';
    my ($e) = $db->select( 'entitlements', '*', { payment_id => $payment->id } )->hashes->each;
    is $e->{holder_family_member_id}, $ann_kid->id, 'the child holds the seat';
    is hold_of($entry)->{state}, 'converted', 'the offered hold became the entitlement';
    is entry_of( $s, $bo_kid )->state, 'waiting', 'the next child still waits';
    is sweep()->{result}{lapsed}{registry}, undef, 'and an accepted entry never lapses';
};

subtest 'the offer uses the version current at offer time' => sub {
    my ( $s, $old, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ] );
    # A new version of the same offer, published while the child waits.
    my $offer = Registry::DAO::Offer->find( $db, { id => $old->offer_id } );
    my $new   = $offer->draft( $db, offer_terms( $s->id, price_cents => 25000 ) )->publish($db);
    free_seat($booking);
    my $entry = $WAIT->offer_next( $db, $s->id );
    my ( $run, $step ) = cart_of($entry);
    is $run->data->{cart_lines}[0]{offer_version_id}, $new->id, 'the offered line is the version current at the offer, not at joining';
    my $shown = $step->('cart')->prepare_template_data( $db, $run );
    is $shown->{lines}[0]{price}, '250.00', 'the cart lists it at its price';

    # Published after the offer: the family still holds the line it was offered.
    $offer->draft( $db, offer_terms( $s->id, price_cents => 20000 ) )->publish($db);
    is_deeply [ map { $_->{offer_version_id} } $run->data->{cart_lines}->@* ], [ $new->id ],
        'a version published after the offer does not change the offered line';
    is $step->('cart')->prepare_template_data( $db, $run )->{lines}[0]{price}, '250.00', 'nor its price';

    ok $step->('cart')->prepare_template_data( $db, $run )->{lines}[0]{is_promised}, 'and the cart has no button to remove it';
    my $drop = { action => 'remove_line', family_member_id => $ann_kid->id, resource_id => $s->id };
    like $run->process( $db, $step->('cart'), $drop )->{errors}[0], qr/held for you at the price you were offered/, 'nor does it take one that is sent';
    is_deeply [ map { $_->{offer_version_id} } Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data->{cart_lines}->@* ], [ $new->id ], 'so it stays';

    # And it is paid for as offered, though a newer version is now the one on sale.
    my $now = $db->query( q{SELECT to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')} )->array->[0];
    my ($current) = $CART->choosable( $db, $s->id, $bo_kid->id, [], $now )->@*;
    isnt $current->id, $new->id, 'a public cart for the session now lists a newer version only';
    is scalar $CART->choosable( $db, $s->id, $bo_kid->id, [], $now )->@*, 1, 'and just the one';
    my $out = $run->process( $db, $step->('cart'), { action => 'checkout', agree_to_terms => 1,
        terms_version_shown => Registry::Terms::VERSION } );
    ok !$out->{errors}, 'the offered line checks out' or diag explain $out;
    $out = $run->process( $db, $step->('hold'), {} );
    ok !$out->{errors}, 'and is held' or diag explain $out;
    is $run->data->{owed_payment}{amount_cents}, 25000, 'charged exactly the offered price';
    is $run->data->{owed_payment}{lines}[0]{offer_version_id}, $new->id, 'for the offered version';
    is hold_of($entry)->{id}, $run->data->{owed_payment}{lines}[0]{hold_id}, 'on the offer\'s own hold';

    my $other = { %{ $run->data->{cart_lines}[0] }, offer_version_id => $old->id };
    is $CART->refusal( $db, $run->data, [$other], $run->id ), $CART->unlisted, 'a different line in the same run keeps the rule';
};

subtest 'a waiting child who already has a place is not offered the seat' => sub {
    my $s = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 2, waitlist => $QUEUE );
    my $price = session_offer( $db, $s, price_cents => 30000 );
    my @fill = map { Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } ) } 1 .. 2;
    line_up( $s, [ $ann_kid, $ann ], [ $bo_kid, $bo ] );
    free_seat($_) for @fill;
    # Ann's child bought a place meanwhile, by another road.
    Registry::DAO::Entitlement->grant( $db, {
        holder_family_member_id => $ann_kid->id, payer_user_id => $ann->id, offer_version_id => $price->id,
        payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } );

    my $offered = $WAIT->offer_next( $db, $s->id );
    is $offered->family_member_id, $bo_kid->id, 'the next child is offered the seat';
    is entry_of( $s, $ann_kid )->state, 'left', 'the child who has a place is taken off the queue';
    is scalar @{ notes( $ann, 'waitlist_offered', $s ) }, 0, 'and is sent no offer';
    is scalar @{ notes( $bo, 'waitlist_offered', $s ) }, 1, 'the next family is';
};

# A session whose only price is for families already holding a place somewhere
# (so $bo_kid cannot buy it and $ann_kid, whose family holds one, can), its seat booked.
sub picky_session () {
    my $s = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 1, waitlist => $QUEUE );
    my $price = session_offer( $db, $s, price_cents => 27000, conditions => [ { kind => 'family_holds_entitlement' } ] );
    my $booking = Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } );
    return ( $s, $price, $booking );
}
my $ann_sib;
sub ann_holds_a_place () {
    return if $ann_sib;
    $ann_sib = child( $ann, 'Ann Sib' );
    my $other = scalar make_session( $db, days => [ map { days_from_now($_) } 40 .. 41 ], capacity => 5 );
    my $op    = session_offer( $db, $other, price_cents => 1000 );
    Registry::DAO::Entitlement->grant( $db, { holder_family_member_id => $ann_sib->id, payer_user_id => $ann->id,
        offer_version_id => $op->id, payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z',
        resource_id => $other->id, units => 1 } );
}

subtest 'a child who cannot buy any price does not stick the seat from the child behind' => sub {
    ann_holds_a_place();
    my ( $s, $price, $booking ) = picky_session();
    ok !@{ $CART->choosable( $db, $s->id, $bo_kid->id, [], $CART->now_instant ) }, 'Bo Kid may not buy the seat';
    line_up( $s, [ $bo_kid, $bo ], [ $ann_kid, $ann ] );
    free_seat($booking);
    sweep();
    is entry_of( $s, $ann_kid )->state, 'offered', 'the child behind who can buy it is offered the seat';
    is entry_of( $s, $bo_kid )->state, 'waiting', 'the child ahead who cannot is left waiting, unchanged';
    is scalar @{ notes( $bo, 'waitlist_offered', $s ) }, 0, 'and is sent no offer';
};

subtest 'a seat no waiting child can buy tells the admins once and makes no offer' => sub {
    my ( $s, $price, $booking ) = picky_session();
    my $admin = Test::Registry::Fixtures::create_user( $db, { username => 'wo_admin_' . $s->id, name => 'WO Admin',
        email => 'wo_admin@test.example', user_type => 'admin' } );
    line_up( $s, [ $bo_kid, $bo ] );
    free_seat($booking);
    my $info = sweep();
    is $info->{state}, 'finished', 'the sweep finished';
    is entry_of( $s, $bo_kid )->state, 'waiting', 'nobody is offered the seat';
    my $alerts = sub { $db->query( q{SELECT count(*) FROM notifications WHERE user_id = ? AND metadata->>'stuck_resource_id' = ?},
        $admin->id, $s->id )->array->[0] };
    is $alerts->(), 1, 'the admins are told the seat is free and no child in line can buy it';
    sweep();
    is $alerts->(), 1, 'and only once for the resource';
};

subtest 'a session that no longer keeps a queue is open to the public and does not stop the sweep' => sub {
    my ( $s, $price, $booking ) = full_session();
    my ( $t2, undef, $booking2 ) = full_session();
    line_up( $s, [ $ann_kid, $ann ] );
    line_up( $t2, [ $bo_kid, $bo ] );
    free_seat($booking);
    $booking2->end( $db, 'refunded', 're_waitlist_offers_2' );
    $db->query( q{UPDATE resources SET waitlist = '{"kind":"none"}' WHERE id = ?}, $s->id );
    is Registry::DAO::Resource->find( $db, { id => $s->id } )->free_for_public($db), 1,
        'its waiting entries no longer close the freed seat to the public';
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    my $info = sweep();
    is entry_of( $s, $ann_kid )->state, 'waiting', 'nothing is offered for it';
    is entry_of( $t2, $bo_kid )->state, 'offered', 'but the next session in the sweep is still offered its seat';
    is_deeply \@warned, [], 'with no warnings';
};

subtest 'joining is refused for a child who could buy no price' => sub {
    my ( $s, $price, $booking ) = picky_session();
    my $why = $CART->join_waitlist( $db, { user_id => $bo->id }, $bo_kid->id, $s->id );
    like $why, qr/cannot buy any price/, 'the cart says why';
    is scalar $db->select( 'waitlist_entries', '*', { resource_id => $s->id, family_member_id => $bo_kid->id } )->hashes->each, 0, 'and nothing is joined';
};

subtest 'an offer is not lapsed while its payment is in flight' => sub {
    my ( $s, $price, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ] );
    free_seat($booking);
    my $entry = $WAIT->offer_next( $db, $s->id );
    my ( $run, $step ) = cart_of($entry);
    $run->process( $db, $step->('cart'), { action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } );
    $run->process( $db, $step->('hold'), {} );
    my $payment = started_charge( $db, $run, $step->('payment') );
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id = ?}, $entry->hold_id );
    is_deeply $WAIT->lapse_expired($db), [], 'a lapsed hold with a charge pending does not lapse the offer';
    is entry_of( $s, $ann_kid )->state, 'offered', 'it stays offered';
};

subtest 'a seat whose payer is paying is not offered on' => sub {
    my ( $s, $price, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ], [ $bo_kid, $bo ] );
    free_seat($booking);
    my $entry = $WAIT->offer_next( $db, $s->id );
    my ( $run, $step ) = cart_of($entry);
    $run->process( $db, $step->('cart'), { action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } );
    $run->process( $db, $step->('hold'), {} );
    my $payment = started_charge( $db, $run, $step->('payment') );
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id = ?}, $entry->hold_id );
    sweep();
    is entry_of( $s, $bo_kid )->state, 'waiting', 'the child behind is not offered the seat being paid for';
    is $s->free_units($db), 0, 'it counts as taken';
    is Registry::DAO::Resource->find( $db, { id => $s->id }, 'id' )->free_for_public($db), 0, 'and is not open to the public';
    post_succeeded( $t, $payment, $account )->status_is(200);
    drive($minion);
    is entry_of( $s, $ann_kid )->state, 'accepted', 'the payer is booked and the entry accepted';
    is entry_of( $s, $bo_kid )->state, 'waiting', 'the child behind keeps waiting';

    my ( $s2, undef, $booking2 ) = full_session();
    line_up( $s2, [ $ann_kid, $ann ], [ $bo_kid, $bo ] );
    free_seat($booking2);
    my $e2 = $WAIT->offer_next( $db, $s2->id );
    my ( $run2, $step2 ) = cart_of($e2);
    $run2->process( $db, $step2->('cart'), { action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } );
    $run2->process( $db, $step2->('hold'), {} );
    my $pay2 = started_charge( $db, $run2, $step2->('payment') );
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id = ?}, $e2->hold_id );
    sweep();
    $db->query( q{UPDATE payments SET status = 'failed' WHERE id = ?}, $pay2->id );
    sweep();
    is entry_of( $s2, $ann_kid )->state, 'lapsed', 'a payment that failed lets the offer lapse';
    is entry_of( $s2, $bo_kid )->state, 'offered', 'and the seat goes on to the next child';
};

# An abandoned pay page leaves a pending payment; this puts it past the window, as the clock would.
sub age_payment ( $payment, $minutes = 31 ) {
    $db->query('ALTER TABLE payments DISABLE TRIGGER update_payments_updated_at');
    $db->query( q{UPDATE payments SET updated_at = now() - make_interval(mins => ?) WHERE id = ?}, $minutes, $payment->id );
    $db->query('ALTER TABLE payments ENABLE TRIGGER update_payments_updated_at');
}

# An offered child with the pay page opened, the card never entered, the hold long gone.
sub abandoned_offer ( @behind ) {
    my ( $s, $price, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ], @behind );
    free_seat($booking);
    my $entry = $WAIT->offer_next( $db, $s->id );
    my ( $run, $step ) = cart_of($entry);
    $run->process( $db, $step->('cart'), { action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } );
    $run->process( $db, $step->('hold'), {} );
    my $payment = started_charge( $db, $run, $step->('payment') );
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '30 days' WHERE id = ?}, $entry->hold_id );
    return ( $s, $entry, $payment, $run );
}

subtest 'an abandoned pay page lapses the offer after the window and cancels its intent' => sub {
    my ( $s, $entry, $payment ) = abandoned_offer( [ $bo_kid, $bo ] );
    my @cancelled;
    no warnings 'redefine';
    local *Registry::Service::Stripe::cancel_payment_intent_async = sub ( $self, $id, $p = {} ) {
        push @cancelled, $id;
        Mojo::Promise->resolve( { id => $id, status => 'canceled' } );
    };
    age_payment( $payment, 10 );
    sweep();
    is entry_of( $s, $ann_kid )->state, 'offered', 'a pending payment inside the window keeps the seat';
    is entry_of( $s, $bo_kid )->state, 'waiting', 'and the child behind waits';
    is_deeply \@cancelled, [], 'with nothing cancelled';
    age_payment($payment);
    sweep();
    sweep();
    is_deeply \@cancelled, [ $payment->stripe_payment_intent_id ], 'past it, the intent is cancelled once';
    is entry_of( $s, $ann_kid )->state, 'lapsed', 'the offer lapses';
    is scalar @{ notes( $ann, 'waitlist_lapsed', $s ) }, 1, 'with one lapse email';
    is entry_of( $s, $bo_kid )->state, 'offered', 'and the seat goes on to the next child';
    is Registry::DAO::Payment->find( $db, { id => $payment->id } )->status, 'cancelled', 'the abandoned payment is cancelled';
};

subtest 'an abandoned payment that succeeded at cancel time books the child instead of lapsing' => sub {
    my ( $s, $entry, $payment, $run ) = abandoned_offer( [ $bo_kid, $bo ] );
    age_payment($payment);
    no warnings 'redefine';
    local *Registry::Service::Stripe::cancel_payment_intent_async = sub ( $self, $id, $p = {} ) {
        Mojo::Promise->reject('Stripe invalid_request_error: You cannot cancel this PaymentIntent because it has a status of succeeded.');
    };
    local *Registry::Service::Stripe::retrieve_payment_intent_async = sub ( $self, $id ) {
        Mojo::Promise->resolve( { id => $id, status => 'succeeded', amount => $payment->amount_cents,
            payment_method => 'pm_card', metadata => { payment_id => $payment->id, tenant_slug => $payment->metadata->{tenant_slug} } } );
    };
    sweep();
    is entry_of( $s, $ann_kid )->state, 'offered', 'not lapsed';
    is entry_of( $s, $bo_kid )->state, 'waiting', 'and the seat is not offered on';
    is Registry::DAO::Payment->find( $db, { id => $payment->id } )->status, 'completed', 'the payment is settled';
    drive($minion);
    is entry_of( $s, $ann_kid )->state, 'accepted', 'the checkout books her and accepts the entry';
    is entry_of( $s, $bo_kid )->state, 'waiting', 'the child behind keeps waiting';
};

subtest 'a sibling\'s fresh hold does not hide the offered child\'s seat while the payer pays' => sub {
    my $s = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 2, waitlist => $QUEUE );
    my $price = session_offer( $db, $s, price_cents => 30000 );
    my @b = map { Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } ) } 1, 2;
    my $sib = child( $ann, 'Ann Sib' );
    line_up( $s, [ $ann_kid, $ann ] );
    free_seat( $b[0] );
    my $entry = $WAIT->offer_next( $db, $s->id );
    free_seat( $b[1] );
    my ( $run, $step ) = cart_of($entry);
    my $r = $run->process( $db, $step->('cart'), { action => 'add_line', family_member_id => $sib->id, resource_id => $s->id,
        choice => $price->id . '/pay' } );
    ok !$r->{errors}, 'a sibling is added' or diag explain $r;
    $run = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } );
    $run->process( $db, $step->('cart'), { action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } );
    ok !$run->process( $db, $step->('hold'), {} )->{errors}, 'both held';
    my $payment = started_charge( $db, $run, $step->('payment') );
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id = ?}, $entry->hold_id );
    is $s->free_units($db), 0, 'the offered child\'s seat is still counted while paid for';
    line_up( $s, [ $bo_kid, $bo ] );
    sweep();
    is entry_of( $s, $bo_kid )->state, 'waiting', 'it is not offered on';
    post_succeeded( $t, $payment, $account )->status_is(200);
    drive($minion);
    is $db->query( q{SELECT count(*) FROM entitlements WHERE payment_id = ?}, $payment->id )->array->[0], 2, 'both children are booked';
};

subtest 'a paid run whose checkout never ran is driven again, not lapsed' => sub {
    my ( $s, $entry, $payment ) = abandoned_offer( [ $bo_kid, $bo ] );
    post_succeeded( $t, $payment, $account )->status_is(200);    # paid; its continue job is not run
    age_payment($payment);
    my $queued = sub { scalar @{ $minion->backend->list_jobs( 0, 100, { tasks => ['continue_workflow_run'], states => ['inactive'] } )->{jobs} } };
    my $before = $queued->();
    sweep();
    is entry_of( $s, $ann_kid )->state, 'offered', 'the offer is not lapsed';
    is entry_of( $s, $bo_kid )->state, 'waiting', 'the seat is not offered on';
    is $queued->(), $before + 1, 'its checkout is queued again';
    sweep();
    is $queued->(), $before + 1, 'but once only, so the driver\'s own alert is not repeated';
    drive($minion);
    is entry_of( $s, $ann_kid )->state, 'accepted', 'and books her';
};

subtest 'a checkout that completes after the offer lapsed books the child and accepts the entry' => sub {
    my ( $s, $price, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ] );
    free_seat($booking);
    my $entry = $WAIT->offer_next( $db, $s->id );
    my ( $run, $step ) = cart_of($entry);
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id = ?}, $entry->hold_id );
    # Not yet swept: the hold step places a fresh hold and the cart points at it, not at the dead one.
    $run->process( $db, $step->('cart'), { action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } );
    my $held = $run->process( $db, $step->('hold'), {} );
    ok !$held->{errors}, 'held again' or diag explain $held;
    my $fresh = $run->data->{owed_payment}{lines}[0]{hold_id};
    isnt $fresh, $entry->hold_id, 'under a new hold';
    is $run->data->{cart_holds}{ $ann_kid->id . ':' . $s->id }, $fresh, 'which is the one the cart points at';
    my $payment = started_charge( $db, $run, $step->('payment') );
    # The sweep must not lapse it from under the payer; with the payment done, it may be late.
    post_succeeded( $t, $payment, $account )->status_is(200);
    drive($minion);
    is entry_of( $s, $ann_kid )->state, 'accepted', 'the entry is accepted';

    my ( $s2, undef, $booking2 ) = full_session();
    line_up( $s2, [ $ann_kid, $ann ] );
    free_seat($booking2);
    my $late = $WAIT->offer_next( $db, $s2->id );
    my ( $run2, $step2 ) = cart_of($late);
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id = ?}, $late->hold_id );
    is_deeply $WAIT->lapse_expired($db), [ $late->id ], 'an offer lapsed before the payer paid';
    $run2->process( $db, $step2->('cart'), { action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } );
    my $h2 = $run2->process( $db, $step2->('hold'), {} );
    ok !$h2->{errors}, 'the payer, with nobody else waiting, takes the seat again' or diag explain $h2;
    my $pay2 = started_charge( $db, $run2, $step2->('payment') );
    post_succeeded( $t, $pay2, $account )->status_is(200);
    drive($minion);
    is entry_of( $s2, $ann_kid )->state, 'accepted', 'and the lapsed entry is marked accepted once booked';
};

subtest 'the offered version may be paid by any of its plans that fit' => sub {
    my $s = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 1, waitlist => $QUEUE );
    my %terms = ( policies => { refund => { kind => 'none' }, missed_payment => { kind => 'end' } },
        payment_plans => [ { id => 'pay', kind => 'one_time' }, instalment_plan( id => 'parts', count => 3, cadence => 'weekly' ) ] );
    my $v1 = session_offer( $db, $s, price_cents => 30000, %terms );
    my $booking = Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $filler->id, offer_version_id => $v1->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } );
    line_up( $s, [ $ann_kid, $ann ] );
    free_seat($booking);
    my $entry = $WAIT->offer_next( $db, $s->id );
    my ( $run, $step ) = cart_of($entry);
    # A newer version is published after the offer.
    my $v2 = Registry::DAO::Offer->find( $db, { id => $v1->offer_id } )
        ->draft( $db, offer_terms( $s->id, price_cents => 20000, %terms ) )->publish($db);
    my $v3 = Registry::DAO::Offer->find( $db, { id => $v1->offer_id } )
        ->draft( $db, offer_terms( $s->id, price_cents => 15000, %terms ) )->publish($db);
    my %line = $run->data->{cart_lines}[0]->%*;
    my $other_plan = $line{payment_plan_id} eq 'pay' ? 'parts' : 'pay';
    is $CART->refusal( $db, $run->data, [ { %line, payment_plan_id => $other_plan } ], $run->id ), undef,
        'the family may pay the offered version by its other plan';
    is $CART->refusal( $db, $run->data, [ { %line, offer_version_id => $v2->id, payment_plan_id => 'pay' } ], $run->id ),
        $CART->unlisted, 'but not by a superseded version other than the one offered';
};

subtest 'an old-model waitlist offer email still renders as it did' => sub {
    Email::Sender::Simple->default_transport->clear_deliveries;
    my $note = Registry::DAO::Notification->create( $db, { user_id => $ann->id, type => 'waitlist_offer', channel => 'email',
        subject => 'Spot Available', message => 'old', metadata => { session_id => 'x', waitlist_id => 'y' } } );
    $note->send($db);
    my ($sent) = Email::Sender::Simple->default_transport->deliveries;
    my $body = $sent->{email}->as_string;
    unlike $body, qr/href=""/, 'no empty link';
    unlike $body, qr/A place has opened up/, 'and none of the new model\'s words';
};

subtest 'another user opening the offer run gets 404' => sub {
    my ( $s, $price, $booking ) = full_session();
    line_up( $s, [ $ann_kid, $ann ] );
    free_seat($booking);
    my $entry = $WAIT->offer_next( $db, $s->id );
    my $url   = '/session-checkout/' . $entry->workflow_run_id . '/cart';

    my $mine = Test::Registry::Mojo->new('Registry');
    authenticate_as( $mine, $ann );
    $mine->get_ok($url)->status_is( 200, 'the payer opens the offer' );

    my $other = Test::Registry::Mojo->new('Registry');
    authenticate_as( $other, $bo );
    $other->get_ok($url)->status_is( 404, 'another signed-in user gets 404' );
    $other->post_ok( $url => form => { action => 'checkout' } )->status_is( 404, 'and cannot post to it' );

    my $anon = Test::Registry::Mojo->new('Registry');
    $anon->get_ok($url)->status_is( 404, 'nor can a visitor who has not signed in' );
    is run_of($entry)->data->{user_id}, $ann->id, 'the run is unchanged';
};

done_testing;
