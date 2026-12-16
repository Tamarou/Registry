#!/usr/bin/env perl
# ABOUTME: A parent's dashboard shows only that parent's children and the bookings that parent pays for.
# ABOUTME: Another family's children, bookings, marks, waitlist places and invoices never appear, and their ids start nothing.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Test::Registry::Sessions qw( make_session session_offer book_child makeup_use );

use Registry::DAO::Family;
use Registry::DAO::WaitlistEntry;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );

my $made = 0;
sub family_with_child ($tag) {
    my $user = $dao->create( User => {
        name => "Parent $tag", username => "parent_$tag", email => "parent_$tag\@example.com", user_type => 'parent',
    } );
    my $child = Registry::DAO::Family->add_child( $db, $user->id, {
        child_name => "Child $tag", birth_date => '2016-05-05', grade => '3',
        emergency_contact => { name => "EC $tag", phone => '555-0100' },
    } );
    return ( $user, $child );
}

my $teacher = Test::Registry::Fixtures::create_user( $db, { username => 'own-teacher' } );
my ( $payer,    $own_child )   = family_with_child('payer');
my ( $stranger, $their_child ) = family_with_child('stranger');
isnt $own_child->id, $their_child->id, 'two distinct children exist';

# The payer's own booking.
my $own_session = make_session( $db, name => 'Own Pottery', days => ['2027-06-07'], teacher_id => $teacher->id );
my $own_e = book_child( $db, $own_session, session_offer( $db, $own_session ), $payer->id, $own_child->id );

# The stranger's: a booking with an absence, a place in line, and a past due instalment.
my $their_session = make_session( $db, name => 'Their Secret Chess', days => ['2020-06-01'], teacher_id => $teacher->id,
    waitlist => { kind => 'queue', offer_hold_hours => 24 } );
my $their_e = book_child( $db, $their_session,
    session_offer( $db, $their_session, policies => { refund => { kind => 'none' }, use => makeup_use($db) } ),
    $stranger->id, $their_child->id );
$their_e->mark_day( $db, $their_session->session_days($db)->[0]{id}, 'absent', $teacher->id );
my $queue = make_session( $db, name => 'Their Waiting Art', waitlist => { kind => 'queue', offer_hold_hours => 24 }, teacher_id => $teacher->id );
Registry::DAO::WaitlistEntry->join( $db, { resource_id => $queue->id, family_member_id => $their_child->id, payer_user_id => $stranger->id } );
my $ic = instalment_checkout( $db, parent => $stranger->id );
$ic->{entitlement}->mark_past_due( $db, 'in_stranger_1' );

# Cross wiring that should never exist, and must show nothing if it does: the payer pays
# for the stranger's child, and the stranger pays for the payer's child.
# Their days are past and marked present, so a read that ignored whose child it is would show them.
my $attends = { refund => { kind => 'none' }, use => { kind => 'optional_attendance' } };
my $cross_session = make_session( $db, name => 'Crossed Wires', days => ['2020-06-01'], teacher_id => $teacher->id );
my $cross_e = book_child( $db, $cross_session, session_offer( $db, $cross_session, policies => $attends ), $payer->id, $their_child->id );
$cross_e->mark_day( $db, $cross_session->session_days($db)->[0]{id}, 'present', $teacher->id );
my $cross_session2 = make_session( $db, name => 'Crossed Wires Two', days => ['2020-06-01'], teacher_id => $teacher->id );
my $cross_e2 = book_child( $db, $cross_session2, session_offer( $db, $cross_session2, policies => $attends ), $stranger->id, $own_child->id );
$cross_e2->mark_day( $db, $cross_session2->session_days($db)->[0]{id}, 'present', $teacher->id );

join_tenant( $dao, $payer );
authenticate_as( $t, $payer );

subtest 'recent attendance lists only marks of the payer\'s own children' => sub {
    is_deeply Registry::DAO::Family->recent_attendance( $db, $payer->id, 100 ), [],
        'the payer paid for the stranger\'s child, and that child\'s mark is not theirs to see';
    is_deeply [ map { $_->{session_name} } Registry::DAO::Family->recent_attendance( $db, $stranger->id, 100 )->@* ],
        [ 'Their Secret Chess' ],
        'the stranger sees their own child\'s mark, not the payer\'s child\'s under a booking they paid for';
};

subtest 'another parent child never appears' => sub {
    my $dash = Registry::DAO::Family->dashboard( $db, $payer->id );
    is_deeply [ map { $_->{name} } $dash->{children}->@* ], ['Child payer'], 'only the payer\'s own child';
    is_deeply [ map { $_->{session} } $dash->{children}[0]{bookings}->@* ], ['Own Pottery'],
        'only the booking the payer pays for, for their own child';
    is $dash->{stats}{bookings}, 1, 'and only that booking is counted';
    is_deeply $dash->{children}[0]{waitlist}, [], 'no place in line of the stranger\'s';
    is $dash->{stats}{waitlist}, 0, 'and none counted';
    is_deeply Registry::DAO::Family->past_due_invoice_ids( $db, $payer->id ), [],
        'the stranger\'s past due invoice is not one to ask Stripe about for the payer';

    my $theirs = Registry::DAO::Family->dashboard( $db, $stranger->id );
    is_deeply [ map { $_->{session} } $theirs->{children}[0]{bookings}->@* ], [ 'Their Secret Chess' ],
        'the stranger sees their own booking, not the payer\'s, nor the crossed ones';

    $t->get_ok('/parent/dashboard/bookings')->status_is(200)
      ->content_like( qr/Own Pottery/, 'the payer sees their own booking' )
      ->content_unlike( qr/Child stranger|Their Secret Chess|Their Waiting Art|Crossed Wires|in_stranger_1|Instalment child/,
        'nothing of the stranger\'s is in the bookings panel' );
    $t->get_ok('/parent/dashboard/upcoming_events?days=999')->status_is(200)
      ->content_unlike( qr/Child stranger|Crossed Wires/, 'nor in the upcoming events' );
    $t->get_ok('/parent/dashboard/recent_attendance?limit=100')->status_is(200)
      ->content_unlike( qr/Child stranger|Their Secret Chess/, 'nor in the recent attendance' );
};

subtest "another parent's booking id starts nothing" => sub {
    for my $slug ( 'entitlement-refund', 'entitlement-change' ) {
        $t->reset_session;
        authenticate_as( $t, $payer );
        my $url = Mojo::URL->new("/$slug")->query( entitlement_id => $their_e->id, user_id => $stranger->id, 'user[id]' => $stranger->id );
        $t->get_ok($url)->status_is(200)->content_unlike( qr/Their Secret Chess/, "$slug shows nothing of another parent's booking" );

        my ($workflow) = $dao->find( Workflow => { slug => $slug } );
        my $run = $workflow->latest_run($db);
        is $run->data->{user}{id}, $payer->id, 'the run acts as the signed-in parent, not the owner the request named';
        ok !( $run->data->{refund_entitlement_id} || $run->data->{change_entitlement_id} ), 'and holds no booking';
    }
};

done_testing;
