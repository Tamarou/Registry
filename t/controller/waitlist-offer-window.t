#!/usr/bin/env perl
# ABOUTME: Controller test for the waitlist offer's response window: the offer's cart says when its held place ends.
# ABOUTME: The window is the session's offer_hold_hours, as held; nothing in the page or the email hard-codes 48 hours.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows days_from_now );
use Test::Registry::Sessions qw( make_session session_offer );
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::WaitlistEntry;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $parent = Test::Registry::Fixtures::create_user( $db, { username => 'ow_parent_a', name => 'OW Parent A', email => 'ow_a@example.com' } );
my $filler = Test::Registry::Fixtures::create_user( $db, { username => 'ow_filler' } );
my $child  = Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => 'OW Child A', birth_date => '2018-01-01' } );

sub offered_for ($hours) {
    my $s = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 1,
        waitlist => { kind => 'queue', offer_hold_hours => $hours } );
    my $price = session_offer( $db, $s, price_cents => 5000 );
    my $booking = Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } );
    Registry::DAO::WaitlistEntry->join_and_tell( $db,
        { resource_id => $s->id, family_member_id => $child->id, payer_user_id => $parent->id } );
    $booking->end( $db, 'refunded', 're_offer_window' );
    return ( $s, Registry::DAO::WaitlistEntry->offer_next( $db, $s->id ) );
}

subtest 'offer page shows the computed response window, not a hard-coded 48 hours' => sub {
    my ( $s, $entry ) = offered_for(24);
    is $entry->state, 'offered', 'the entry is offered';
    ok $db->query( q{SELECT h.expires_at - h.placed_at BETWEEN interval '23 hours 59 minutes' AND interval '24 hours 1 minute'
                       FROM holds h WHERE h.id = ?}, $entry->hold_id )->array->[0],
        'its place is held for the 24 hours the session sets';

    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $parent );
    $t->get_ok( '/session-checkout/' . $entry->workflow_run_id . '/cart' )->status_is( 200, 'the offer opens' );

    my $until = $entry->facts($db)->{deadline};
    $t->content_like( qr/OW Child A has a place held in \Q@{[ $s->name ]}\E until \Q$until\E/,
        'the page says until when the place is held, in the location\'s zone' );
    $t->content_like( qr/\(America\/New_York\)/, 'naming the zone' );
    $t->content_unlike( qr/(?<!\d)48 hours/, 'and does not show a hard-coded 48 hours' );

    my $offer = $db->query( q{SELECT metadata->>'deadline' FROM notifications WHERE type = 'waitlist_offered' AND metadata->>'resource_id' = ?},
        $s->id )->array->[0];
    is $offer, $until, 'the email gives the same expiry';
};

subtest 'a cart that is not an offer has no held place to describe' => sub {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $parent );
    $t->get_ok('/session-checkout')->status_is(200);
    $t->content_unlike( qr/has a place held in/, 'no held place is claimed' );
};

done_testing;
