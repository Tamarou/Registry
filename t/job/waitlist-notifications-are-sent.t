#!/usr/bin/env perl
# ABOUTME: A payer whose child is offered a seat, or whose offer lapses, is sent the email by the notification drainer.
# ABOUTME: Both are queued with the move that made them, never sent inside it, and go to the payer alone.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Email::Sender::Simple;
use Mojo::Log;

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Sessions qw( make_session session_offer );
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::WaitlistEntry;
use Registry::Job::SendNotifications;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$dao->import_workflows( ['workflows/session-checkout.yml'] );

my $WAIT   = 'Registry::DAO::WaitlistEntry';
my $payer  = Test::Registry::Fixtures::create_user( $db, { username => 'wn_payer', name => 'Nora Notified', email => 'wn_payer@test.local' } );
my $filler = Test::Registry::Fixtures::create_user( $db, { username => 'wn_filler', name => 'WN Filler', email => 'wn_filler@test.local' } );
my $kid    = Registry::DAO::FamilyMember->create( $db, { family_id => $payer->id, child_name => 'WN Kid', birth_date => '2015-01-01' } );
my $log    = Mojo::Log->new( level => 'fatal' );

# A one-seat queue session with $kid waiting, its seat then freed and offered.
my $s     = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 1,
    waitlist => { kind => 'queue', offer_hold_hours => 48 } );
my $price = session_offer( $db, $s, price_cents => 5000 );
my $booking = Registry::DAO::Entitlement->grant( $db, {
    holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
    starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } );
$WAIT->join_and_tell( $db, { resource_id => $s->id, family_member_id => $kid->id, payer_user_id => $payer->id } );
$booking->end( $db, 'refunded', 're_wn' );

sub queued ($type) {
    $db->query( q{SELECT * FROM notifications WHERE user_id = ? AND type = ? AND metadata->>'resource_id' = ? ORDER BY created_at, id},
        $payer->id, $type, $s->id )->hashes->to_array;
}
sub drain () {
    Email::Sender::Simple->default_transport->clear_deliveries;
    my $counts = Registry::Job::SendNotifications->send_for_tenant( $dao, 'registry', $log );
    return ( $counts, Email::Sender::Simple->default_transport->deliveries );
}

subtest 'a payer whose child is offered a seat is sent the offer' => sub {
    my $entry = $WAIT->offer_next( $db, $s->id );
    my $queued = queued('waitlist_offer');
    is scalar @$queued, 1, 'one offer is queued with the offer' or return;
    ok !defined $queued->[0]{sent_at}, 'unsent: the move only wrote it';

    my ( $counts, @sent ) = drain();
    is scalar( grep { $_->{email}->get_header('Subject') =~ /A place is open/ } @sent ), 1, 'the drainer sends it';
    my ($offer) = grep { $_->{email}->get_header('Subject') =~ /A place is open/ } @sent;
    is_deeply $offer->{successes}, ['wn_payer@test.local'], 'to the payer';
    like $offer->{email}->as_string, qr{/session-checkout/\Q@{[ $entry->workflow_run_id ]}\E/cart}, 'with the checkout link';
    ok defined( queued('waitlist_offer')->[0]{sent_at} ), 'and marks it sent';

    ( $counts, @sent ) = drain();
    is scalar( grep { $_->{email}->get_header('Subject') =~ /A place is open/ } @sent ), 0, 'a second drain sends nothing again';
};

subtest 'a payer whose offer lapsed is sent the expiry' => sub {
    my $entry = $WAIT->find( $db, { resource_id => $s->id, family_member_id => $kid->id }, 'id' );
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id = ?}, $entry->hold_id );
    is_deeply $WAIT->lapse_expired($db), [ $entry->id ], 'the offer lapses';
    my $queued = queued('waitlist_expiration');
    is scalar @$queued, 1, 'one expiry is queued with the lapse' or return;
    ok !defined $queued->[0]{sent_at}, 'unsent: the move only wrote it';

    my ( $counts, @sent ) = drain();
    my ($lapse) = grep { $_->{email}->get_header('Subject') =~ /has lapsed/ } @sent;
    ok $lapse, 'the drainer sends it' or return;
    is_deeply $lapse->{successes}, ['wn_payer@test.local'], 'to the payer';
    like $lapse->{email}->as_string, qr/WN Kid/, 'naming the child';
    like $lapse->{email}->as_string, qr/Nothing has been charged/, 'and that nothing was charged';
};

done_testing;
