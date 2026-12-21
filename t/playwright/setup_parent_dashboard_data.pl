#!/usr/bin/env perl
# ABOUTME: Playwright test helper that seeds a parent with a booked child, a child in a waitlist line, and a stranger with a booking.
# ABOUTME: Makes its own families, session and magic links in tenant SCHEMA; prints names, ids and tokens as JSON.

use strict;
use warnings;
use 5.34.0;
use experimental 'signatures';

use lib qw(lib t/lib);

use Registry::DAO;
use Registry::DAO::FamilyMember;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::Message;
use Registry::DAO::WaitlistEntry;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer book_child );
use JSON::PP qw( encode_json );

my $db_url = $ENV{DB_URL} or die "DB_URL environment variable must be set\n";
my $schema = $ENV{SCHEMA} or die "SCHEMA (the tenant's slug) environment variable must be set\n";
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
        username => "pd_${tag}_$ts", name => "Dashboard \u$tag", email => "pd_${tag}_$ts\@example.com", user_type => 'parent' } );
    my ( undef, $token ) = Registry::DAO::MagicLinkToken->generate( $db, { user_id => $user->id, purpose => 'login', expires_in => 24 } );
    return ( $user, $token );
}

sub child ( $parent, $name ) {
    return Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => $name, birth_date => '2018-03-15' } );
}

my ( $parent,   $token )          = parent('parent');
my ( $stranger, $stranger_token ) = parent('stranger');
my $teacher = Test::Registry::Fixtures::create_user( $db, { username => "pd_teacher_$ts", name => 'Dash Teacher', email => "pd_teacher_$ts\@example.com" } );

sub session ($name) {
    return make_session( $db, days => [ map { days_from_now($_) } 10 .. 12 ], name => "$name $ts",
        project_id  => Test::Registry::Fixtures::create_project( $db, { name => "$name program $ts", slug => lc( $name =~ s/\W+/-/gr ) . "-$ts" } )->id,
        location_id => Test::Registry::Fixtures::create_location( $db, { name => "$name room $ts", slug => lc( $name =~ s/\W+/-/gr ) . "-room-$ts", time_zone => 'America/New_York' } )->id,
        teacher_id  => $teacher->id,
        waitlist    => { kind => 'queue', offer_hold_hours => 48 } );
}

my $booked = session('Dash Pottery');
my $ana    = child( $parent, "Ana Booked $ts" );
book_child( $db, $booked, session_offer( $db, $booked, price_cents => 30000 ), $parent->id, $ana->id );

my $full  = session('Dash Chess');
my $ben   = child( $parent, "Ben Waiting $ts" );
Registry::DAO::WaitlistEntry->join( $db, { resource_id => $full->id, family_member_id => $ben->id, payer_user_id => $parent->id } );

my $secret = session('Dash Secret');
my $zed    = child( $stranger, "Zed Stranger $ts" );
book_child( $db, $secret, session_offer( $db, $secret ), $stranger->id, $zed->id );

Registry::DAO::Message->send_message( $db, {
    sender_id => $teacher->id, subject => 'Welcome to the studio', body => 'Term starts next week.',
    message_type => 'announcement', scope => 'tenant-wide',
}, [ $parent->id ], send_now => 1 );

print encode_json( {
    token          => $token,
    parent_id      => $parent->id,
    stranger_token => $stranger_token,
    booked   => { child => "Ana Booked $ts",   session => $booked->name },
    waiting  => { child => "Ben Waiting $ts",  session => $full->name },
    stranger => { child => "Zed Stranger $ts", session => $secret->name },
} ), "\n";
