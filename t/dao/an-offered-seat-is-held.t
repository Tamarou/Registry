#!/usr/bin/env perl
# ABOUTME: A live waitlist offer holds its seat against every other cart, and a lapsed or declined one holds nothing.
# ABOUTME: The offered family's own cart takes the held seat; nobody else's does, whoever else is waiting.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Sessions qw( make_session session_offer cart_run add_cart_line );
use Registry::DAO::Entitlement;
use Registry::DAO::MeteringEvent;
use Test::Registry::Metering qw( events_for );
use Registry::DAO::FamilyMember;
use Registry::DAO::WaitlistEntry;
use Registry::DAO::WorkflowRun;
use Registry::Terms;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$dao->import_workflows( ['workflows/session-checkout.yml'] );

my $WAIT   = 'Registry::DAO::WaitlistEntry';
my $parent = Test::Registry::Fixtures::create_user( $db, { username => 'hold_parent', name => 'Hold Parent', email => 'hold@test.local' } );
my $other  = Test::Registry::Fixtures::create_user( $db, { username => 'hold_other', name => 'Other Parent', email => 'other@test.local' } );
my $filler = Test::Registry::Fixtures::create_user( $db, { username => 'hold_filler' } );

my $seq = 0;
sub a_child ($family) {
    $seq++;
    Registry::DAO::FamilyMember->create( $db, { family_id => $family->id, child_name => "Hold Kid $seq", birth_date => '2018-01-01' } );
}

# A one-seat queue session, its seat booked then freed, and its price.
sub freed_session () {
    my $s = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 1,
        waitlist => { kind => 'queue', offer_hold_hours => 48 } );
    my $price = session_offer( $db, $s, price_cents => 5000 );
    my $booking = Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } );
    return ( $s, $price, $booking );
}

sub waiting ( $s, $child, $payer = $parent ) {
    $WAIT->join_and_tell( $db, { resource_id => $s->id, family_member_id => $child->id, payer_user_id => $payer->id } );
}

# What cart_run's cart says to $payer's child $child taking a line in $s at $price.
sub tries ( $payer, $child, $s, $price ) {
    my ( $run, $step ) = cart_run( $dao, $payer->id, $child->id );
    return add_cart_line( $db, $run, $step, family_member_id => $child->id, resource_id => $s->id, choice => $price->id . '/pay' );
}

subtest 'a live offer holds the seat against another cart' => sub {
    my ( $s, $price, $booking ) = freed_session();
    my ( $mine, $theirs ) = ( a_child($parent), a_child($other) );
    waiting( $s, $mine );
    $booking->end( $db, 'refunded', 're_hold_a' );
    my $offered = $WAIT->offer_next( $db, $s->id );
    is $offered->family_member_id, $mine->id, 'the child in line is offered the seat';
    is $s->free_units($db), 0, 'whose hold counts against the session';

    # A different family arriving for the last seat: the offer promised it for
    # its window, and nothing but the hold stands between them and it.
    like tries( $other, $theirs, $s, $price )->{errors}[0], qr/is full/, 'the seat under offer is not available to somebody else';
    is $s->free_for_public($db), 0, 'to the public';
};

subtest 'an expired or declined offer holds nothing' => sub {
    my ( $s, $price, $booking ) = freed_session();
    my ( $lapses, $declines ) = ( a_child($parent), a_child($parent) );
    waiting( $s, $lapses );
    $booking->end( $db, 'refunded', 're_hold_b' );
    my $offered = $WAIT->offer_next( $db, $s->id );
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id = ?}, $offered->hold_id );
    is $s->free_units($db), 1, 'an offer past its expiry is not a hold';
    is_deeply $WAIT->lapse_expired($db), [ $offered->id ], 'and lapses';
    is $s->free_for_public($db), 1, 'so the public may take the seat';

    waiting( $s, $declines );
    my $second = $WAIT->offer_next( $db, $s->id );
    is $s->free_units($db), 0, 'a new offer holds it again';
    $second->leave($db);
    is $s->free_units($db), 1, 'and one declined holds nothing';
    is $s->free_for_public($db), 1, 'for anyone';
};

subtest 'queueing is not holding: only an offer reserves' => sub {
    my ( $s, $price, $booking ) = freed_session();
    waiting( $s, a_child($parent) );
    is $s->free_units($db), 0, 'a booked seat is still the booking\'s';
    $booking->end( $db, 'refunded', 're_hold_c' );
    is $s->free_units($db), 1, 'the freed seat is free until the sweep offers it';
};

subtest "a family's own offer does not block their own seat" => sub {
    my ( $s, $price, $booking ) = freed_session();
    my $mine = a_child($parent);
    waiting( $s, $mine );
    $booking->end( $db, 'refunded', 're_hold_d' );
    my $offered = $WAIT->offer_next( $db, $s->id );
    my ( $run, $step ) = ( Registry::DAO::WorkflowRun->find( $db, { id => $offered->workflow_run_id } ), undef );
    $step = $run->workflow($db)->get_step( $db, { slug => 'cart' } );
    my $out = $run->process( $db, $step, { action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } );
    ok !$out->{errors}, 'the cart that holds the offer can take the seat' or diag explain $out;
};

subtest 'a family that let its offer lapse cannot take the seat the next child was offered' => sub {
    my ( $s, $price, $booking ) = freed_session();
    my ( $first, $second ) = ( a_child($parent), a_child($other) );
    waiting( $s, $first );
    waiting( $s, $second, $other );
    $booking->end( $db, 'refunded', 're_hold_e' );
    my $offered = $WAIT->offer_next( $db, $s->id );
    my $run     = Registry::DAO::WorkflowRun->find( $db, { id => $offered->workflow_run_id } );
    my $cart    = $run->workflow($db)->get_step( $db, { slug => 'cart' } );
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id = ?}, $offered->hold_id );
    $WAIT->lapse_expired($db);
    my $next = $WAIT->offer_next( $db, $s->id );
    is $next->family_member_id, $second->id, 'the next child is offered the seat';

    # Nothing re-checked this once: the lapsed family's old link took the seat
    # the next child was offered, and the oversell showed up on a roster.
    my $late = add_cart_line( $db, $run, $cart, family_member_id => $first->id, resource_id => $s->id, choice => $price->id . '/pay' );
    like $late->{errors}[0], qr/is full/, 'the old link is refused';
    is $s->free_units($db), 0, 'and the seat is still the next child\'s';
};

subtest 'the waitlist offer runs with no live right, metered started_by system' => sub {
    my ( $s, $price, $booking ) = freed_session();
    my $child = a_child($parent);
    waiting( $s, $child );
    $booking->end( $db, 'refunded', 're_hold_sys' );
    my $me = $db->query(q{SELECT id FROM registry.tenants WHERE slug = current_schema()})->array->[0];
    $_->end( $db, 'refunded', 're_hold_sys_right' )
        for Registry::DAO::MeteringEvent->entitlements_for( $db, $me, 'run:session-checkout', 'workflow_runs', schema => 'registry' );
    ok !Registry::DAO::MeteringEvent->entitlement_for( $db, $me, 'run:session-checkout', 'workflow_runs', schema => 'registry' ),
        'the studio holds no live right to run session-checkout';
    my $offered = $WAIT->offer_next( $db, $s->id );
    is $offered->family_member_id, $child->id, 'the offer was made';
    my ($ev) = @{ events_for( $db, source_kind => 'workflow_run', source_id => $offered->workflow_run_id ) };
    is $ev->{labels}{started_by}, 'system', 'started_by system';
    is $ev->{entitlement_id}, undef, 'against no entitlement';
    is $ev->{reason}, 'no_entitlement', 'with the reason';
};

done_testing;
