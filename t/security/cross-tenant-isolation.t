#!/usr/bin/env perl
# ABOUTME: Security tests for cross-tenant data isolation.
# ABOUTME: Verifies that tenants cannot see each other's bookings, users, or sessions.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;

use Registry::DAO;
use Registry::DAO::User;
use Registry::DAO::Resource;
use Registry::DAO::Entitlement;
use Registry::DAO::Location;
use Registry::DAO::Project;
use Registry::DAO::Family;
use Test::Registry::Sessions qw( make_session session_offer book_child );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;

# ============================================================
# Create two tenants with separate schemas
# ============================================================

my $tenant_a = Test::Registry::Fixtures::create_tenant($dao, {
    name => 'Tenant Alpha',
    slug => 'tenant_alpha',
});

my $tenant_b = Test::Registry::Fixtures::create_tenant($dao, {
    name => 'Tenant Beta',
    slug => 'tenant_beta',
});

ok $tenant_a, 'Tenant Alpha created';
ok $tenant_b, 'Tenant Beta created';

# Create DAOs scoped to each tenant
my $dao_a = Registry::DAO->new(url => $test_db->uri, schema => 'tenant_alpha');
my $dao_b = Registry::DAO->new(url => $test_db->uri, schema => 'tenant_beta');

# ============================================================
# Populate Tenant A with data
# ============================================================

my $prog_a = Registry::DAO::Project->create($dao_a->db, {
    name => 'Alpha Camp', metadata => {},
});

my $session_a = make_session($dao_a->db, name => 'Alpha Week 1', capacity => 16, project_id => $prog_a->id);

my $parent_a = Registry::DAO::User->create($dao_a->db, {
    username => 'alpha_parent', name => 'Alpha Parent',
    user_type => 'parent', email => 'alpha@test.com',
});

my $child_a = Registry::DAO::Family->add_child($dao_a->db, $parent_a->id, {
    child_name => 'Alpha Kid', birth_date => '2018-01-01', grade => '3',
    medical_info => {}, emergency_contact => { name => 'P', phone => '555' },
});

my $version_a     = session_offer($dao_a->db, $session_a);
my $entitlement_a = book_child($dao_a->db, $session_a, $version_a, $parent_a->id, $child_a->id);

# ============================================================
# Populate Tenant B with different data
# ============================================================

my $prog_b = Registry::DAO::Project->create($dao_b->db, {
    name => 'Beta Camp', metadata => {},
});

my $session_b = make_session($dao_b->db, name => 'Beta Week 1', capacity => 10, project_id => $prog_b->id);

my $parent_b = Registry::DAO::User->create($dao_b->db, {
    username => 'beta_parent', name => 'Beta Parent',
    user_type => 'parent', email => 'beta@test.com',
});

my $child_b = Registry::DAO::Family->add_child($dao_b->db, $parent_b->id, {
    child_name => 'Beta Kid', birth_date => '2018-02-02', grade => '3',
    medical_info => {}, emergency_contact => { name => 'P', phone => '555' },
});

my $entitlement_b = book_child($dao_b->db, $session_b, session_offer($dao_b->db, $session_b), $parent_b->id, $child_b->id);

# ============================================================
# Tests: Tenant A cannot see Tenant B's data
# ============================================================

subtest 'Tenant A cannot see Tenant B sessions' => sub {
    my $found = Registry::DAO::Resource->find($dao_a->db, { name => 'Beta Week 1' });
    ok !$found, 'Tenant A cannot find Tenant B session by name';

    my $by_id = Registry::DAO::Resource->find($dao_a->db, { id => $session_b->id });
    ok !$by_id, 'Tenant A cannot find Tenant B session by ID';
};

subtest 'Tenant B cannot see Tenant A sessions' => sub {
    my $found = Registry::DAO::Resource->find($dao_b->db, { name => 'Alpha Week 1' });
    ok !$found, 'Tenant B cannot find Tenant A session by name';
};

subtest 'Tenant A cannot see Tenant B users' => sub {
    my $found = Registry::DAO::User->find($dao_a->db, { username => 'beta_parent' });
    ok !$found, 'Tenant A cannot find Tenant B user';
};

subtest 'Tenant B cannot see Tenant A users' => sub {
    my $found = Registry::DAO::User->find($dao_b->db, { username => 'alpha_parent' });
    ok !$found, 'Tenant B cannot find Tenant A user';
};

subtest 'Tenant A cannot see Tenant B locations' => sub {
    my $found = Registry::DAO::Location->find($dao_a->db, { slug => 'beta-studio' });
    ok !$found, 'Tenant A cannot find Tenant B location';
};

subtest 'Tenant A cannot see Tenant B bookings' => sub {
    ok +Registry::DAO::Entitlement->find($dao_b->db, { id => $entitlement_b->id }), 'Tenant B has the booking';

    my $found = Registry::DAO::Entitlement->find($dao_a->db, { payer_user_id => $parent_b->id });
    ok !$found, 'Tenant A cannot find Tenant B bookings by payer';

    my $by_id = Registry::DAO::Entitlement->find($dao_a->db, { id => $entitlement_b->id });
    ok !$by_id, 'Tenant A cannot find Tenant B booking by ID';
};

subtest 'Tenant B cannot see Tenant A bookings' => sub {
    my $found = Registry::DAO::Entitlement->find($dao_b->db, { id => $entitlement_a->id });
    ok !$found, 'Tenant B cannot find Tenant A booking by ID';
};

subtest 'Tenant A programs isolated from Tenant B' => sub {
    my $found = Registry::DAO::Project->find($dao_a->db, { name => 'Beta Camp' });
    ok !$found, 'Tenant A cannot find Tenant B program';
};

subtest 'Seats held are tenant-scoped' => sub {
    is scalar $session_a->held_units($dao_a->db)->@*, 1, 'Tenant A sees 1 seat held in Alpha session';

    my $in_b = Registry::DAO::Resource->find($dao_b->db, { id => $session_a->id });
    ok !$in_b, 'Tenant B cannot reach the Alpha session at all (different schema)';
};

subtest 'Family members isolated between tenants' => sub {
    my $children_a = Registry::DAO::Family->list_children($dao_a->db, $parent_a->id);
    ok scalar @$children_a >= 1, 'Tenant A parent has children';

    # Parent A ID doesn't exist in Tenant B schema
    my $children_cross = Registry::DAO::Family->list_children($dao_b->db, $parent_a->id);
    is scalar @$children_cross, 0, 'Tenant B has no children for Tenant A parent ID';
};

done_testing;
