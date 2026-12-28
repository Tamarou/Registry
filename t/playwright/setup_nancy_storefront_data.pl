#!/usr/bin/env perl
# ABOUTME: Playwright test helper seeding Nancy's world in tenant SCHEMA: a program with an open session, a full session with a waitlist, and a returning parent with a child.
# ABOUTME: Sessions are PriceOps session resources with published offer versions and published days; names are numbered from the process id.

use strict;
use warnings;
use 5.34.0;
use experimental 'signatures';

use lib qw(lib t/lib);

use Registry::DAO;
use Registry::DAO::FamilyMember;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::OfferVersion;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer book_child );
use JSON::PP qw( encode_json );

my $db_url = $ENV{DB_URL} or die "DB_URL environment variable must be set\n";
my $schema = $ENV{SCHEMA}
    or die "SCHEMA (the tenant's slug) environment variable must be set\n";
my $dao    = Registry::DAO->new( url => $db_url, schema => $schema );
my $db     = $dao->db;
my $ts     = time() . '_' . $$;

# Dates are derived from the day the suite runs: a started session is not on sale.
sub days_from_now ($days) {
    my @t = localtime( time + $days * 86_400 );
    return sprintf '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3];
}

my $program = Test::Registry::Fixtures::create_project( $db, {
    status            => 'published',
    name              => "Potter's Wheel Art Camp $ts",
    slug              => "nancy-camp-$ts",
    notes             => 'FULL Day Camp | M-F | 9am-4pm | Grades K to 5',
    program_type_slug => 'summer-camp',
} );
my $location = Test::Registry::Fixtures::create_location( $db,
    { name => "Nancy Studio $ts", slug => "nancy-studio-$ts", time_zone => 'America/New_York' } );

my %common = ( project_id => $program->id, location_id => $location->id );

my $open = make_session( $db, %common, name => "Week 1 ($ts)", capacity => 16,
    days => [ map { days_from_now($_) } 14 .. 16 ] );
my $open_offer = session_offer( $db, $open, price_cents => 25000 );

my $full = make_session( $db, %common, name => "Week 3 ($ts)", capacity => 1,
    waitlist => { kind => 'queue', offer_hold_hours => 24 },
    days     => [ map { days_from_now($_) } 28 .. 30 ] );
my $full_offer = session_offer( $db, $full, price_cents => 25000 );

# Another family holds the full session's one place.
my $filler = Test::Registry::Fixtures::create_user( $db, { username => "nancy_filler_$ts", name => 'Filler Parent', email => "nancy_filler_${ts}\@example.com" } );
book_child( $db, $full, $full_offer, $filler->id,
    Registry::DAO::FamilyMember->create( $db, { family_id => $filler->id, child_name => "Filler Child $ts", birth_date => '2018-01-01' } )->id );

# Nancy is a parent of the tenant's own schema, and signs in on its host.
my $parent = $dao->create( User => {
    username  => "nancy_returning_$ts",
    email     => "nancy.returning_${ts}\@example.com",
    name      => 'Nancy Returning',
    user_type => 'parent',
} );
my $child = Registry::DAO::FamilyMember->create( $db, {
    family_id         => $parent->id,
    child_name        => 'Emma Johnson',
    birth_date        => '2018-03-15',
    grade             => '3',
    emergency_contact => { name => 'Nancy Johnson', phone => '407-555-0199', relationship => 'Mother' },
} );
my ( undef, $token ) = Registry::DAO::MagicLinkToken->generate( $db,
    { user_id => $parent->id, purpose => 'login', expires_in => 24 } );

print encode_json( {
    program_name => $program->name,
    open_session => { id => $open->id, name => $open->name, price => '250' },
    full_session => { id => $full->id, name => $full->name },
    returning_parent => {
        token => $token, user_id => $parent->id, email => $parent->email,
        child_id => $child->id, child_name => 'Emma Johnson',
    },
} ), "\n";
