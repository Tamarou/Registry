#!/usr/bin/env perl
# ABOUTME: Nancy user journey: family account creation, child registration, and a child's place in a session
# ABOUTME: Tests magic-link authentication flow, family member creation, and the entitlement a place is

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw(make_session session_offer book_child);

use Registry::DAO::User;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::FamilyMember;
use Registry::DAO::Entitlement;

local $ENV{REGISTRY_BASE_DOMAINS} = q{localhost};

my $tdb = Test::Registry::DB->new;
my $db  = $tdb->db;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $db } );

# Create tenant for this test
my $tenant = Test::Registry::Fixtures::create_tenant( $db, {
    name => 'Nancy Booking School',
    slug => 'nancy_enroll',
} );

$db->schema( $tenant->slug );

# The session Nancy will book her child into, and the offer selling it
my $session = make_session( $db->db, name => 'Summer 2025 Coding', capacity => 20 );
my $version = session_offer( $db->db, $session, price_cents => 30000 );

# Create Nancy's parent account (passwordless)
my $nancy = Registry::DAO::User->create( $db->db, {
    username  => 'nancy.parent',
    name      => 'Nancy Parent',
    email     => 'nancy@family.example',
    user_type => 'parent',
} );
# A parent of this studio: signing in needs a role where she signs in.
$tenant->add_user( $db->db, $nancy, 0, q{parent} );

subtest 'Nancy parent account was created' => sub {
    ok( $nancy,                          'Nancy user created' );
    is( $nancy->email,     'nancy@family.example', 'Email correct' );
    is( $nancy->user_type, 'parent',               'User type is parent' );
    ok( !$nancy->passhash, 'No password hash (passwordless)' );
};

subtest 'Nancy authenticates via magic link' => sub {
    # Generate a magic link token directly (simulates email click)
    my ( $token_obj, $plaintext ) = Registry::DAO::MagicLinkToken->generate( $db->db, {
        user_id => $nancy->id,
        purpose => 'login',
    } );

    ok( $token_obj, 'Magic link token generated' );
    ok( $plaintext, 'Plaintext token returned' );

    # Phase 1: GET /auth/magic/:token (verify)
    # On her studio's host, as a parent signs in: her account is the studio's.
    my %studio = ( Host => q{nancy_enroll.localhost} );
    $t->get_ok( "/auth/magic/$plaintext" => \%studio )
      ->status_is(200, 'Verification page renders')
      ->content_like( qr/sign.?in/i, 'Confirmation page has sign-in content' );

    # Phase 2: POST /auth/magic/:token/complete (consume + establish session)
    $t->post_ok( "/auth/magic/$plaintext/complete" => \%studio )
      ->status_is(302, 'Redirects after successful login');
};

subtest 'Nancy adds a child to her family' => sub {
    my $child = Registry::DAO::FamilyMember->create( $db->db, {
        family_id   => $nancy->id,
        child_name  => 'Liam Parent',
        birth_date  => '2016-04-10',
        grade       => '3rd',
        medical_info => {},
    } );

    ok( $child,                         'Family member created' );
    is( $child->child_name, 'Liam Parent', 'Child name correct' );
    is( $child->grade,      '3rd',         'Grade correct' );
    is( $child->family_id,  $nancy->id,    'Linked to correct parent' );
};

subtest 'Nancy books Liam into the coding session' => sub {
    my $child = Registry::DAO::FamilyMember->find( $db->db, {
        child_name => 'Liam Parent',
        family_id  => $nancy->id,
    } );
    ok( $child, 'Child found in DB' );

    my $entitlement = book_child( $db->db, $session, $version, $nancy->id, $child->id );

    ok( $entitlement,                            'Entitlement created' );
    is( $entitlement->payer_user_id, $nancy->id, 'Parent linked correctly' );
    is( $entitlement->holder_family_member_id, $child->id, 'Child holds the place' );
};

subtest 'The place is held against the session' => sub {
    is( scalar $session->held_units( $db->db )->@*, 1, 'One seat of the session is held' );
};

done_testing;
