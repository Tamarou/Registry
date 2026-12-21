#!/usr/bin/env perl
# ABOUTME: Playwright test helper that seeds camp registration test data.
# ABOUTME: Creates location, program, session resources with offers and days, users in tenant SCHEMA (or, without it, a tenant row
# ABOUTME: of its own beside the platform's schema); outputs JSON.

use strict;
use warnings;
use 5.34.0;
use experimental 'signatures';

use lib qw(lib t/lib);

use Registry::DAO;
use Registry::DAO::User;
use Registry::DAO::Tenant;
use Registry::DAO::Location;
use Registry::DAO::Project;
use Registry::DAO::ProgramType;
use Registry::DAO::Resource;
use Registry::DAO::FamilyMember;
use Registry::DAO::MagicLinkToken;
use Test::Registry::Sessions qw( make_session session_offer book_child );
use JSON::PP qw(encode_json);

# Session dates are derived from the day the suite runs, never written down.
# The storefront lists a session only while end_date >= CURRENT_DATE, so a
# pinned date silently empties every screen built on this seed once it passes.
sub days_from_now ($days) {
    my @t = localtime( time + $days * 86_400 );
    return sprintf '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3];
}

my $db_url = $ENV{DB_URL}
    or die "DB_URL environment variable must be set\n";

# A signed-up tenant's slug: the seed's world is its schema, and its people are the
# schema's own accounts. Without it, the platform's schema and a tenant row of its own.
my $schema = $ENV{SCHEMA};
my $dao = Registry::DAO->new( url => $db_url, ( $schema ? ( schema => $schema ) : () ) );
my $db  = $dao->db;

# Unique per invocation (pid differs per seed run) so repeated runs against the
# shared E2E database don't collide on unique constraints. Specs reference
# entities by the ids returned below, not by name.
my $ts = time() . '_' . $$;

# ---------------------------------------------------------------------------
# Tenant
# ---------------------------------------------------------------------------
my $tenant_slug = $schema // 'super-awesome-cool-pottery';
my $tenant = Registry::DAO::Tenant->find($db, { slug => $tenant_slug });
unless ($tenant || $schema) {
    $tenant = Registry::DAO::Tenant->create($db, {
        name => 'Super Awesome Cool Pottery',
        slug => $tenant_slug,
    });
}

# ---------------------------------------------------------------------------
# Location
# ---------------------------------------------------------------------------
my $location = $dao->create( Location => { time_zone => 'America/New_York',
    name => "Super Awesome Cool Pottery Studio $ts",
    slug => "sacp-studio-$ts",
    address_info => {
        street_address => '930 Hoffner Ave',
        city           => 'Orlando',
        state          => 'FL',
        postal_code    => '32809',
    },
    metadata => {
        facilities => { kiln => 1, wheel_stations => 16 },
    },
});

# ---------------------------------------------------------------------------
# Program type (use existing summer-camp seed)
# ---------------------------------------------------------------------------
my $program_type = Registry::DAO::ProgramType->find_by_slug($db, 'summer-camp');
die "summer-camp program type not found; run sqitch deploy first\n" unless $program_type;

# ---------------------------------------------------------------------------
# Program (Project)
# ---------------------------------------------------------------------------
my $program = $dao->create( Project => {
    # Published, because ProgramListing requires p.status = 'published'. Without
    # it this seed cannot produce a storefront a parent could ever find.
    status => 'published',
    name  => "Potter's Wheel Art Camp $ts",
    notes => 'FULL Day Camp | M-F | 9am-4pm | Grades K to 5',
    program_type_slug => 'summer-camp',
    metadata => {
        age_range        => { min => 5, max => 11 },
        grade_range      => 'K-5',
        description      => 'Step up to the awesome experience of making pottery on the wheel!',
        requirements     => ['Students Must Wear Closed Toed Shoes at All Times'],
        what_to_bring    => ['Brown Bag Lunch', '2 Snacks', 'ReUsable Water Bottle'],
    },
});

# ---------------------------------------------------------------------------
# Sessions: PriceOps session resources, each with published days and an offer
# ---------------------------------------------------------------------------
my @session_configs = (
    # Week 1 is free: the e2e run has no Stripe keys, and only a $0 cart
    # completes without Stripe (a priced one is refused), so Nancy's journey
    # can reach the confirmation page.
    { key => 'week1', name => 'Week 1', start => 14, end => 18, capacity => 16, cents => 0 },
    { key => 'week2', name => 'Week 2', start => 21, end => 25, capacity => 16, cents => 30000 },
    { key => 'week3_full', name => 'Week 3', start => 28, end => 32, capacity => 2, cents => 30000,
      waitlist => { kind => 'queue', offer_hold_hours => 24 } },
);

my ( %sessions, %offers );
for my $cfg (@session_configs) {
    my $session = make_session( $db,
        project_id  => $program->id,
        location_id => $location->id,
        name        => "$cfg->{name} ($ts)",
        capacity    => $cfg->{capacity},
        days        => [ map { days_from_now($_) } $cfg->{start} .. $cfg->{end} ],
        ( $cfg->{waitlist} ? ( waitlist => $cfg->{waitlist} ) : () ),
    );
    $offers{ $cfg->{key} } = session_offer( $db, $session, price_cents => $cfg->{cents} );

    $sessions{ $cfg->{key} } = {
        id    => $session->id,
        name  => $session->name,
        start => days_from_now( $cfg->{start} ),
        end   => days_from_now( $cfg->{end} ),
    };
}

# ---------------------------------------------------------------------------
# Returning parent with existing child
# ---------------------------------------------------------------------------
my $parent_email = "nancy.returning_${ts}\@example.com";
my $returning_parent = $dao->create( User => {
    username  => "nancy_returning_$ts",
    email     => $parent_email,
    name      => 'Nancy Returning',
    user_type => 'parent',
});

# Link parent to tenant. Her family lives in the registry schema, so she is a
# parent of the platform tenant too, where authority is the membership role
# (ADR 005, ruling 4). An account of a tenant's own schema needs neither.
unless ($schema) {
    $db->insert('tenant_users', {
        tenant_id  => $tenant->id,
        user_id    => $returning_parent->id,
        is_primary => 0,
    });
    Registry::DAO::Tenant->platform($db)->add_user( $db, $returning_parent, 0, 'parent' );
}

my $child = Registry::DAO::FamilyMember->create($db, {
    family_id    => $returning_parent->id,
    child_name   => 'Emma Johnson',
    birth_date   => '2018-03-15',
    grade        => '3',
    medical_info => {
        allergies   => ['peanuts'],
        medications => [],
        notes       => '',
    },
    emergency_contact => {
        name         => 'Nancy Johnson',
        phone        => '407-555-0199',
        relationship => 'Mother',
    },
});

# Magic link for returning parent
my (undef, $parent_token) = Registry::DAO::MagicLinkToken->generate($db, {
    user_id    => $returning_parent->id,
    purpose    => 'login',
    expires_in => 24,
});

# ---------------------------------------------------------------------------
# Admin user
# ---------------------------------------------------------------------------
my $admin_email = "camp_admin_${ts}\@example.com";
my $admin_user = $dao->create( User => {
    username  => "camp_admin_$ts",
    email     => $admin_email,
    name      => 'Camp Admin',
    user_type => 'admin',
});

# Link admin to tenant
# The membership role is what grants admin (ruling 4), not user_type.
$db->insert('tenant_users', {
    tenant_id  => $tenant->id,
    user_id    => $admin_user->id,
    is_primary => 1,
    role       => 'admin',
}) unless $schema;

my (undef, $admin_token) = Registry::DAO::MagicLinkToken->generate($db, {
    user_id    => $admin_user->id,
    purpose    => 'login',
    expires_in => 24,
});

# ---------------------------------------------------------------------------
# Fill week3_full to capacity with 2 bookings
# ---------------------------------------------------------------------------
for my $i (1..2) {
    my $filler_parent = $dao->create( User => {
        username  => "filler_parent_${i}_$ts",
        email     => "filler_parent_${i}_${ts}\@example.com",
        name      => "Filler Parent $i",
        user_type => 'parent',
    });

    my $filler_child = Registry::DAO::FamilyMember->create($db, {
        family_id  => $filler_parent->id,
        child_name => "Filler Child $i",
        birth_date => '2018-01-01',
        grade      => '3',
    });

    my $session = Registry::DAO::Resource->find( $db, { id => $sessions{week3_full}{id} } );
    book_child( $db, $session, $offers{week3_full}, $filler_parent->id, $filler_child->id );
}

# ---------------------------------------------------------------------------
# Output JSON
# ---------------------------------------------------------------------------
print encode_json({
    tenant_slug  => $tenant_slug,
    program_name => $program->name,
    tenant_id   => $tenant->id,
    location_id => $location->id,
    program_id  => $program->id,
    sessions    => \%sessions,
    returning_parent => {
        token      => $parent_token,
        user_id    => $returning_parent->id,
        email      => $parent_email,
        child_id   => $child->id,
        child_name => 'Emma Johnson',
    },
    admin => {
        token   => $admin_token,
        user_id => $admin_user->id,
    },
});
print "\n";
