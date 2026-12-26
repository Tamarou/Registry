# ABOUTME: A tenant that gains tenant-storefront gets none of registry's stored templates,
# ABOUTME: not even the marketing page that registry's program-listing step is linked to.
use 5.42.0;
use lib qw(lib t/lib);
use experimental qw(defer keyword_any);
use Test::More import => [qw(done_testing is like ok)];
defer { done_testing };

use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Test::Registry::DB;
use Test::Registry::Helpers qw(import_all_workflows link_stored_templates);
use Test::Registry::SoloVersion qw(accept_solo);

my $t_db = Test::Registry::DB->new;
my $dao  = $t_db->db;
$ENV{DB_URL} = $t_db->uri;
my $db = $dao->db;

import_all_workflows($dao);

# Registry's program-listing step is linked to a stored template that holds the platform's landing page
# ("Your art deserves a real business"), as in production. Copied into a tenant, it once took the place of
# the catalog (refs #173 #229).
link_stored_templates($db);
my ($listing_step) = $dao->find( WorkflowStep => { slug => 'program-listing' } );
ok $listing_step, 'program-listing step exists';
like $db->query( 'SELECT content FROM templates WHERE id = ?', $listing_step->template_id )->array->[0], qr/Your art deserves a real business/,
    'and is linked to the marketing template';

# Now provision a tenant, and accept Solo, which calls copy_workflow.
my $admin = Registry::DAO::User->create($db, {
    username  => 'storefront_prov_admin',
    user_type => 'admin',
    email     => 'storefront_prov_admin@test.com',
    name      => 'Storefront Prov Admin',
});

my $tenant = Registry::DAO::Tenant->provision($db, {
    name  => 'Storefront Provision Test',
    slug  => 'storefront_prov1',
    users => [ $admin ],
});
ok $tenant, 'provision returned a tenant';
accept_solo( $db, $tenant );    # which copies tenant-storefront, as signup does

my $tenant_dao = Registry::DAO->new(url => $ENV{DB_URL}, schema => $tenant->slug);
my $tenant_db  = $tenant_dao->db;

is $tenant_db->query('SELECT count(*) FROM templates')->array->[0], 0,
    'the tenant holds no stored template, so not the marketing page either';

my ($tenant_storefront_wf) = $tenant_dao->find(Workflow => { slug => 'tenant-storefront' });
ok $tenant_storefront_wf, 'tenant-storefront workflow still exists after provision';

my ($tenant_listing_step) = $tenant_dao->find(WorkflowStep => { slug => 'program-listing' });
ok $tenant_listing_step, 'program-listing workflow step still exists';

ok !$tenant_listing_step->template_id, 'and is linked to none: its page is found by name';
