#!/usr/bin/env perl
# ABOUTME: Playwright test helper that seeds a full one-seat queue session whose freed seat is offered to a waiting child.
# ABOUTME: Makes its own families and magic links in tenant SCHEMA; prints the offer's run, entry and tokens as JSON.

use strict;
use warnings;
use 5.34.0;
use experimental 'signatures';

use lib qw(lib t/lib);

use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::WaitlistEntry;
use Test::Registry::Fixtures;
use Test::Registry::Helpers ();
use Test::Registry::Sessions qw( make_session session_offer );
use JSON::PP qw( encode_json );

my $db_url = $ENV{DB_URL} or die "DB_URL environment variable must be set\n";
my $schema = $ENV{SCHEMA}
    or die "SCHEMA (the tenant's slug) environment variable must be set\n";
my $dao    = Registry::DAO->new( url => $db_url, schema => $schema );
my $db     = $dao->db;
my $ts     = time() . '_' . $$;

sub days_from_now ($days) {
    my @t = localtime( time + $days * 86_400 );
    return sprintf '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3];
}

# A parent of the tenant's own schema, signed in by magic link.
sub parent ($tag) {
    my $user = Test::Registry::Fixtures::create_user( $db, {
        username => "wl_${tag}_$ts", name => "Waitlist \u$tag", email => "wl_${tag}_$ts\@example.com", user_type => 'parent' } );
    my ( undef, $token ) = Registry::DAO::MagicLinkToken->generate( $db, { user_id => $user->id, purpose => 'login', expires_in => 24 } );
    return ( $user, $token );
}

my ( $payer, $payer_token ) = parent('payer');
my ( undef, $stranger_token ) = parent('stranger');
my ($filler) = parent('filler');
my $child = Registry::DAO::FamilyMember->create( $db, { family_id => $payer->id, child_name => 'Emma Johnson', birth_date => '2018-03-15' } );

# One seat, booked; the child joins the queue; the booking ends and the seat is offered.
my $session = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 1,
    name => "Potters Week $ts",
    project_id  => Test::Registry::Fixtures::create_project( $db, { name => "Potters $ts", slug => "potters-$ts" } )->id,
    location_id => Test::Registry::Fixtures::create_location( $db, { name => "Potters Room $ts", slug => "potters-room-$ts", time_zone => 'America/New_York' } )->id,
    teacher_id  => Test::Registry::Fixtures::create_user( $db, { username => "potters_teacher_$ts", name => 'Potters Teacher', email => "potters_teacher_$ts\@example.com" } )->id,
    waitlist => { kind => 'queue', offer_hold_hours => 48 } );
my $price = session_offer( $db, $session, price_cents => 30000 );
my $booking = Registry::DAO::Entitlement->grant( $db, {
    holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
    starts_at => '2020-01-01T00:00:00Z', resource_id => $session->id, units => 1 } );
Registry::DAO::WaitlistEntry->join_and_tell( $db,
    { resource_id => $session->id, family_member_id => $child->id, payer_user_id => $payer->id } );
$booking->end( $db, 'refunded', "re_playwright_$ts" );
my $entry = Registry::DAO::WaitlistEntry->offer_next( $db, $session->id ) or die "no offer was made\n";

print encode_json( {
    waitlist_id    => $entry->id,
    run_id         => $entry->workflow_run_id,
    session_name   => $session->name,
    child_name     => 'Emma Johnson',
    payer_token    => $payer_token,
    stranger_token => $stranger_token,
} ), "\n";
