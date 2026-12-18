#!/usr/bin/env perl
# ABOUTME: Playwright test helper that books an existing parent's child into a new session with a change policy; prints its names and id as JSON.
# ABOUTME: Usage: SCHEMA=<tenant> setup_dashboard_booking.pl PARENT_USER_ID CHILD_ID. Names are numbered from the process id, so seeds never collide.

use strict;
use warnings;
use 5.34.0;
use experimental 'signatures';

use lib qw(lib t/lib);

use Registry::DAO;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer book_child );
use JSON::PP qw( encode_json );

my ( $parent_id, $child_id ) = @ARGV;
die "usage: $0 PARENT_USER_ID CHILD_ID\n" unless $parent_id && $child_id;
my $db_url = $ENV{DB_URL} or die "DB_URL environment variable must be set\n";
my $schema = $ENV{SCHEMA} or die "SCHEMA (the tenant's slug) environment variable must be set\n";
my $db     = Registry::DAO->new( url => $db_url, schema => $schema )->db;
my $ts     = time() . '_' . $$;

sub days_from_now ($days) {
    my @t = localtime( time + $days * 86_400 );
    return sprintf '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3];
}

my $session = make_session( $db, name => "Booked Week $ts", days => [ map { days_from_now($_) } 20 .. 22 ],
    project_id  => Test::Registry::Fixtures::create_project( $db, { name => "Booked program $ts", slug => "booked-program-$ts" } )->id,
    location_id => Test::Registry::Fixtures::create_location( $db, { name => "Booked room $ts", slug => "booked-room-$ts", time_zone => 'America/New_York' } )->id,
    teacher_id  => Test::Registry::Fixtures::create_user( $db, { username => "booked_teacher_$ts", name => 'Booked Teacher', email => "booked_teacher_$ts\@example.com" } )->id );
my $version = session_offer( $db, $session, policies => {
    refund => { kind => 'none' },
    change => { kind => 'window', window_hours => 48, fee_cents => 0, targets => 'same_offer' } } );
my $booking = book_child( $db, $session, $version, $parent_id, $child_id );

print encode_json( { session_name => $session->name, entitlement_id => $booking->id } ), "\n";
