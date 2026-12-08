#!/usr/bin/env perl
# ABOUTME: Playwright test helper that seeds admin dashboard test data.
# ABOUTME: An admin with a magic link, a session running today, a child with a paid booking, and a pending refund request.

use strict;
use warnings;
use 5.34.0;
use experimental 'signatures';

use lib qw(lib t/lib);

use DateTime;
use Registry::DAO;
use Registry::DAO::User;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::Tenant;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking pending_request );
use JSON::PP qw(encode_json);

my $db_url = $ENV{DB_URL}
    or die "DB_URL environment variable must be set\n";

my $dao = Registry::DAO->new(url => $db_url);
my $db  = $dao->db;

# Every name is numbered from the clock and the process id: Chromium and Firefox
# runs seed one database, and a name that repeats is a unique key that fails.
my $ts = time() . '_' . $$;

my $admin = Registry::DAO::User->create($db, {
    username  => "admin_pw_$ts",
    email     => "admin_pw_${ts}\@test.com",
    name      => 'Admin User',
    user_type => 'admin',
});

# The browser signs in on the platform host, where authority is the
# membership role (ADR 005, ruling 4): make the account a platform member.
Registry::DAO::Tenant->platform($db)->add_user( $db, $admin, 0, $admin->user_type );

my (undef, $token) = Registry::DAO::MagicLinkToken->generate($db, {
    user_id    => $admin->id,
    purpose    => 'login',
    expires_in => 24,
});

# A published program with a session that has a day today where the studio is.
# The dashboard's whole question is what is happening now, and a literal date
# here would answer "nothing" however right the rest was.
my $prog = Test::Registry::Fixtures::create_project($db, {
    status => 'published', name => "Admin Camp $ts", slug => "admin-camp-$ts",
});
my $loc = Test::Registry::Fixtures::create_location($db, {
    name => "Admin Studio $ts", slug => "admin-studio-$ts", time_zone => 'America/New_York',
});
my $today = DateTime->now( time_zone => 'America/New_York' )->ymd;
my $sess  = make_session($db,
    name => "Admin Week 1 $ts", days => [$today], capacity => 16,
    project_id => $prog->id, location_id => $loc->id, teacher_id => $admin->id,
);
my $version = session_offer($db, $sess, price_cents => 30000);

# A child with a paid place in it, and a refund request about that booking waiting for a decision.
my ($parent, $child) = family_with_child($db, parent_name => 'Dashboard Parent', child_name => "Dashboard Kid $ts");
my ($booking) = paid_booking($db, $sess, $version, $parent, $child, 30000, ends_at => '2099-01-01T00:00:00Z');
my $request = pending_request($db, $booking, $parent, kind => 'refund');

print encode_json({
    token          => $token,
    admin_id       => $admin->id,
    program_id     => $prog->id,
    program_name   => $prog->name,
    session_id     => $sess->id,
    session_name   => $sess->name,
    child_name     => $child->child_name,
    parent_id      => $parent->id,
    child_id       => $child->id,
    entitlement_id => $booking->id,
    request_id     => $request->id,
});
print "\n";
