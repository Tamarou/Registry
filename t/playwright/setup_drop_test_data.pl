#!/usr/bin/env perl
# ABOUTME: Playwright test helper that seeds drop/transfer test data: a parent with a booked child, an admin, and magic link tokens.
# ABOUTME: The booking is an entitlement in a session with a change window; `pending-request` adds a refund request waiting for the admin.

use strict;
use warnings;
use 5.34.0;
use experimental 'signatures';

use lib qw(lib t/lib);

use Registry::DAO;
use Registry::DAO::User;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::Tenant;
use Registry::DAO::FamilyMember;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Test::Registry::AdminData qw( pending_request );
use JSON::PP qw(encode_json);

# Session dates are derived from the day the suite runs, never written down.
sub days_from_now ($days) {
    my @t = localtime( time + $days * 86_400 );
    return sprintf '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3];
}

my $db_url = $ENV{DB_URL}
    or die "DB_URL environment variable must be set\n";

my $dao = Registry::DAO->new(url => $db_url);
my $db  = $dao->db;

my $ts = time() . '_' . $$;

my $session = make_session( $db, name => "Drop Test Week 1 $ts", days => [ map { days_from_now($_) } 14 .. 16 ],
    project_id  => Test::Registry::Fixtures::create_project( $db, { name => "Drop Test Camp $ts", slug => "drop-camp-$ts" } )->id,
    location_id => Test::Registry::Fixtures::create_location( $db, { name => "Drop Test Studio $ts", slug => "drop-studio-$ts", time_zone => 'America/New_York' } )->id,
    teacher_id  => Test::Registry::Fixtures::create_user( $db, { username => "drop_teacher_$ts", email => "drop_teacher_${ts}\@test.com", name => 'Drop Teacher', user_type => 'staff' } )->id );
my $version = session_offer( $db, $session, policies => {
    refund => { kind => 'none' },
    change => { kind => 'window', window_hours => 48, fee_cents => 0, targets => 'same_offer' } } );

# Parent with a booked child
my $parent = Registry::DAO::User->create($db, {
    username  => "drop_parent_$ts",
    email     => "drop_parent_${ts}\@test.com",
    name      => 'Drop Test Parent',
    user_type => 'parent',
});

my $child = Registry::DAO::FamilyMember->create($db, {
    family_id    => $parent->id,
    child_name   => "Drop Test Kid $ts",
    birth_date   => '2018-01-01',
    grade        => '3',
    medical_info => {},
});

my $booking = book_child( $db, $session, $version, $parent->id, $child->id );

# A refund the offer's policy sent to an admin, waiting for the one approval queue.
my $request = ( $ARGV[0] // '' ) eq 'pending-request' ? pending_request( $db, $booking, $parent, run_data => { refund_entitlement_id => $booking->id } ) : undef;

# Admin user
my $admin = Registry::DAO::User->create($db, {
    username  => "drop_admin_$ts",
    email     => "drop_admin_${ts}\@test.com",
    name      => 'Drop Admin',
    user_type => 'admin',
});

# The browser signs in on the platform host, where authority is the
# membership role (ADR 005, ruling 4): make the accounts platform members.
Registry::DAO::Tenant->platform($db)->add_user( $db, $parent, 0, $parent->user_type );
my (undef, $parent_token) = Registry::DAO::MagicLinkToken->generate($db, {
    user_id => $parent->id, purpose => 'login', expires_in => 24,
});

Registry::DAO::Tenant->platform($db)->add_user( $db, $admin, 0, $admin->user_type );
my (undef, $admin_token) = Registry::DAO::MagicLinkToken->generate($db, {
    user_id => $admin->id, purpose => 'login', expires_in => 24,
});

print encode_json({
    parent_token   => $parent_token,
    admin_token    => $admin_token,
    entitlement_id => $booking->id,
    request_id     => $request ? $request->id : undef,
    child_name     => $child->child_name,
    session_name   => $session->name,
});
print "\n";
