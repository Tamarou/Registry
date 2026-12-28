#!/usr/bin/env perl
# ABOUTME: "Is this Alex" becomes a question the app can ask, and the job queue is behind it.
# ABOUTME: Platform-ness is membership of the platform tenant with the admin role, not a user_type.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Mojo::File;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
# The platform screens are page workflows, served from registry's rows.
import_all_workflows($dao);

# The platform tenant and its primary user: the only person in the system who is
# Alex. Created the way create-default-pricing-relationships.sql does, because
# that migration is where the notion already lives.
my $platform = Registry::DAO::Tenant->platform($db);
ok $platform, 'the platform tenant is a thing the code can name';

# Alex is whoever the platform tenant's primary user already is.
# create-default-pricing-relationships.sql creates exactly one when the schema
# is built, so inventing a second here would test a fixture rather than the
# install -- and would have hidden that primary_user returns the first of
# however many is_primary rows exist.
my $alex = $platform->primary_user($db);
ok $alex, 'the platform tenant came with its owner';

# A tenant admin: every bit as much an 'admin' by user_type, and not Alex.
my $morgan = Registry::DAO::User->create( $db, {
    username => 'morgan', name => 'Morgan', user_type => 'admin',
    email => 'morgan@studio.test',
} );
my $studio = Test::Registry::Fixtures::create_tenant( $db, {
    name => 'Morgan Studio', slug => 'morgan_studio',
} );
$studio->add_user( $db, $morgan, 1 );

subtest 'the platform tenant is the registry row with the all-zeros id' => sub {
    # collapse-platform-tenant.sql folded the old `registry` row into the
    # all-zeros row and gave it the slug; the platform is that one row now.
    my $found = Registry::DAO::Tenant->platform($db);
    ok $found, 'the platform tenant is found';
    is $found && $found->slug, 'registry', 'by the slug registry';
    is $found && $found->id, '00000000-0000-0000-0000-000000000000',
        'and it is the all-zeros row';
};

subtest 'the platform tenant has one owner, and the DAO can say who' => sub {
    ok Registry::DAO::Tenant->is_platform_admin( $db, $alex->id ),
        'so he is the platform admin';
    ok !Registry::DAO::Tenant->is_platform_admin( $db, $morgan->id ),
        'and a tenant admin is not, despite being an admin';
    ok !Registry::DAO::Tenant->is_platform_admin( $db, undef ),
        'nor is nobody';
};

subtest 'a non-primary admin member of the platform tenant is a platform admin' => sub {
    # A second admin Tamarou adds to the platform is as much its admin as the
    # owner: membership plus the admin role, not being primary.
    my $second = Registry::DAO::User->create( $db, {
        username => 'second_platform_admin', name => 'Second Admin',
        user_type => 'admin', email => 'second@registry.test',
    } );
    $platform->add_user( $db, $second );

    ok Registry::DAO::Tenant->is_platform_admin( $db, $second->id ),
        'a second admin of the platform tenant is a platform admin';

    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $second );

    $t->get_ok('/platform/jobs')->status_is( 200, 'and is served the queue' );
};

subtest 'a staff member of the platform tenant is not a platform admin' => sub {
    my $staff = Registry::DAO::User->create( $db, {
        username => 'platform_staff', name => 'Platform Staff',
        user_type => 'staff', email => 'staff@registry.test',
    } );
    $platform->add_user( $db, $staff );

    ok !Registry::DAO::Tenant->is_platform_admin( $db, $staff->id ),
        'membership alone is not the admin role';

    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $staff );

    $t->get_ok('/platform/jobs')->status_is( 403, 'a staff member is refused' );
};

subtest 'a studio admin added to the platform tenant as staff is not a platform admin' => sub {
    # Ruling 4's case: an admin everywhere by user_type, added to the platform
    # as support. The membership's role is what counts, and here it is staff.
    my $support = Registry::DAO::User->create( $db, {
        username => 'studio_admin_support', name => 'Studio Admin',
        user_type => 'admin', email => 'support@studio.test',
    } );
    $platform->add_user( $db, $support, 0, 'staff' );

    ok !Registry::DAO::Tenant->is_platform_admin( $db, $support->id ),
        'an admin by user_type with a staff membership is not a platform admin';

    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $support );

    $t->get_ok('/platform/jobs')->status_is( 403, 'and is refused the queue' );
};

subtest 'an admin with no platform membership is refused' => sub {
    # The shape of every studio founder: created in registry.users as an
    # admin and copied out to the studio's schema, with no membership of the
    # platform tenant at all.
    my $founder = Registry::DAO::User->create( $db, {
        username => 'unaffiliated_admin', name => 'Unaffiliated Admin',
        user_type => 'admin', email => 'founder@elsewhere.test',
    } );
    is $db->select( 'registry.tenant_users', 'COUNT(*)',
        { user_id => $founder->id } )->array->[0], 0,
        'the admin has no membership anywhere';

    ok !Registry::DAO::Tenant->is_platform_admin( $db, $founder->id ),
        'and is not a platform admin';

    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $founder );

    $t->get_ok('/platform/jobs')->status_is( 403, 'so is refused the queue' );
};

subtest 'a parent member of the platform tenant is refused' => sub {
    my $parent = Registry::DAO::User->create( $db, {
        username => 'platform_parent', name => 'Platform Parent',
        user_type => 'parent', email => 'parent@registry.test',
    } );
    $platform->add_user( $db, $parent );

    ok !Registry::DAO::Tenant->is_platform_admin( $db, $parent->id ),
        'a parent membership is not the admin role';

    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $parent );

    $t->get_ok('/platform/jobs')->status_is( 403, 'a parent member is refused' );
};

subtest 'removing platform membership takes effect on the next request' => sub {
    # An admin of the platform as Alex is, but not Alex: the subtests after
    # this one still need him to be served.
    my $leaver = Registry::DAO::User->create( $db, {
        username => 'leaving_platform_admin', name => 'Leaving Admin',
        user_type => 'admin', email => 'leaver@registry.test',
    } );
    $platform->add_user( $db, $leaver );

    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $leaver );

    $t->get_ok('/platform/jobs')->status_is( 200, 'served while a member' );

    $db->delete( 'registry.tenant_users',
        { tenant_id => $platform->id, user_id => $leaver->id } );

    $t->get_ok('/platform/jobs')->status_is( 403,
        'and refused on the next request in the same session' );
};

subtest 'an unauthenticated request is not served the platform dashboard' => sub {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );

    $t->get_ok('/platform/jobs')->status_isnt( 200, 'not a success' )
      ->content_unlike( qr/minion/i, 'and not the Minion dashboard' );
};

subtest 'the job queue is not served to an anonymous visitor' => sub {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );

    $t->get_ok('/platform/jobs')->status_isnt( 200,
        'not served without signing in' );
};

subtest 'nor to a tenant admin' => sub {
    # The distinction that matters: Morgan runs a studio and is an 'admin'.
    # Minion's queue is every tenant's work, so it is not his to see.
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $morgan );

    $t->get_ok('/platform/jobs')->status_is( 403,
        'a tenant admin is refused' );
};

subtest 'and is served to Alex' => sub {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $alex );

    $t->get_ok('/platform/jobs')->status_is( 200, 'Alex gets the queue' )
      ->content_like( qr/minion|jobs/i, 'and it is the Minion dashboard' );
};

subtest 'every route the dashboard mounts is behind the guard' => sub {
    # Minion::Admin mounts its pages and its JSON API under the prefix it is
    # given, and the entry page being refused says nothing about the rest. A data route
    # that escaped the `under` would hand a tenant admin -- or anyone -- the
    # whole platform's job queue, arguments included.
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $morgan );

    for my $path (qw( / /jobs /locks /schedules /workers
        /api/history /api/jobs /api/locks /api/schedules /api/stats /api/workers )) {
        $t->get_ok("/platform/jobs$path")
          ->status_is( 403, "a tenant admin is refused /platform/jobs$path" );
    }
};

subtest 'the dashboard assets are static, and carry no data' => sub {
    # The plugin pushes its own directory onto the app's static paths, and
    # static files bypass routes entirely -- so these are served to anyone.
    # Asserted rather than assumed: what is in there is the dashboard's own
    # css/js and its fonts. No job data, nothing tenant-specific.
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );

    $t->get_ok('/minion/app/minion.css')->status_is( 200,
        'an asset is served without signing in, which is what static means' );

    # The plugin resolves this as path(__FILE__)->sibling('resources'), so the
    # directory sits beside Admin.pm -- not beside its parent, which is what my
    # first version guessed and why `ok scalar @files` is here: without it the
    # namespacing assertion below passed against an empty list.
    my $assets = Mojo::File->new( $INC{'Mojolicious/Plugin/Minion/Admin.pm'} )
        ->sibling('resources')->child('public');
    my @files = $assets->list_tree->map('to_string')->each;

    ok scalar @files, 'the asset directory is found where the plugin says';
    is scalar( grep { !m{/minion/} } @files ), 0,
        'and everything in it is namespaced under minion/, so nothing else is exposed';
};

subtest 'the tenant fleet screen is behind the same guard, and names what is broken' => sub {
    # #426 step 2. The screen exists to answer "is this customer actually
    # working" without a terminal, so the assertion that matters is that a
    # broken tenant is visible ON the page -- not merely that the page renders.
    Registry::DAO::Tenant->create( $db, {
        name => 'Never Provisioned', slug => 'never_provisioned',
    } );

    my $refused = Test::Registry::Mojo->new('Registry');
    $refused->app->helper( dao => sub { $dao } );
    authenticate_as( $refused, $morgan );
    $refused->get_ok('/platform-tenants')->status_is( 403,
        'a tenant admin cannot read the fleet' );

    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $alex );

    $t->get_ok('/platform-tenants')->status_is(200)
      ->content_like( qr/never_provisioned/,
          'the tenant that never provisioned is on the page' )
      ->content_like( qr/schema was never created/,
          'with the reason, rather than just a red mark' )
      ->content_like( qr/data-provisioning="broken"/,
          'and machine-readably, so a later digest can reuse it' );
};

subtest 'the revenue screen is behind the guard, and admits its gaps' => sub {
    # #426 step 3. The assertion that matters is not that a number renders --
    # it is that an unrecorded charge is declared on the page, so the total
    # reads as a floor. A screen that quietly omitted them would be the lie this
    # whole feature exists to avoid.
    my $earning = Test::Registry::Fixtures::create_tenant( $db, {
        name => 'Revenue Screen Studio', slug => 'revenue_screen' } );
    give_tenant_terms( $db, 'revenue_screen', { rate => '0.025' } );

    my $payer = Registry::DAO::User->create( $db, {
        username => 'screen_payer', name => 'Payer', user_type => 'parent',
        email => 'payer@screen.test' } );

    # The charges go into the tenant's own schema, which is the only place a
    # real one goes: payments were moved out of registry and
    # Registry::DAO::Payment's SQL is unqualified, so it writes through
    # whatever search_path its $db carries. Writing them through the registry
    # $db would put rows somewhere no code path puts them and then assert the
    # page can see them.
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)',
        'revenue_screen', $payer->id );
    my $tenant_db = $dao->connect_schema('revenue_screen')->db;

    require Registry::DAO::Payment;
    my $charged = Registry::DAO::Payment->create( $tenant_db, {
        user_id => $payer->id, amount_cents => 10000, status => 'completed',
        metadata => { tenant_slug => 'revenue_screen', enrollment_items => [] } } );
    $tenant_db->update( 'payments',
        { platform_fee_cents => 250 }, { id => $charged->id } );
    Registry::DAO::Payment->create( $tenant_db, {
        user_id => $payer->id, amount_cents => 50000, status => 'completed',
        metadata => { tenant_slug => 'revenue_screen', enrollment_items => [] } } );

    my $refused = Test::Registry::Mojo->new('Registry');
    $refused->app->helper( dao => sub { $dao } );
    authenticate_as( $refused, $morgan );
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $alex );

    # A server that starts brings every tenant's workflows up to date, and warns of
    # a schema that has none. So both start before there is one, and it goes again.
    $_->ua->server->url for $refused, $t;

    # A tenant whose schema exists without its payments table: the total has to
    # declare it rather than absorb it as zero.
    Registry::DAO::Tenant->create( $db, {
        name => 'Half Provisioned Screen', slug => 'half_screen' } );
    $db->query('CREATE SCHEMA IF NOT EXISTS half_screen');

    $refused->get_ok('/platform-revenue')->status_is( 403,
        'a tenant admin cannot read the platform books' );

    $t->get_ok('/platform-revenue')->status_is(200)
      ->content_like( qr/\$2\.50/, 'the recorded fee is shown as money' )
      ->content_like( qr/id="unrecorded-warning"/,
          'the unrecorded charge is declared, so the total reads as a floor' )
      ->content_unlike( qr/id="arrears"/, 'and no billing arrears are listed: the platform bills no subscription' )
      ->content_like( qr/data-rate="2\.5/,
          'with the rate read from the plan row rather than a constant' )
      ->content_like( qr/id="unreadable-warning"/,
          'and a tenant whose schema cannot be read is declared, not absorbed' );

    $db->query('DROP SCHEMA half_screen');
};

subtest 'the runbook queue is behind the guard, and names the family owed' => sub {
    # #426 step 4. A refund debt was recorded and nothing read it, so a family
    # could be owed their money and invisible.
    # The assertion that matters is that BOTH kinds of row reach the page: one
    # with money still owed, and one with nothing computably owed that is held
    # by an unresolved manual-review flag. A reader keyed on the money alone
    # would drop the second kind, which is the kind nobody has decided about.
    my $owing = Test::Registry::Fixtures::create_tenant( $db, {
        name => 'Runbook Studio', slug => 'runbook_studio' } );

    my $family = Registry::DAO::User->create( $db, {
        username => 'owed_family', name => 'Owed Family', user_type => 'parent',
        email => 'owed@screen.test' } );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)',
        'runbook_studio', $family->id );
    my $tenant_db = $dao->connect_schema('runbook_studio')->db;

    require Registry::DAO::Payment;
    my $owed = Registry::DAO::Payment->create( $tenant_db, {
        user_id => $family->id, amount_cents => 12000,
        status => 'refund_pending',
        metadata => { enrollment_items => [] } } );
    $tenant_db->update( 'payments',
        { refund_owed_cents => 4500, refunded_cents => 0 }, { id => $owed->id } );

    my $undecided = Registry::DAO::Payment->create( $tenant_db, {
        user_id => $family->id, amount_cents => 9000,
        status => 'refund_pending',
        metadata => { enrollment_items => [],
                      refund_manual_review => [ { child_id => 'x' } ] } } );
    $tenant_db->update( 'payments',
        { refund_owed_cents => 0 }, { id => $undecided->id } );

    my $refused = Test::Registry::Mojo->new('Registry');
    $refused->app->helper( dao => sub { $dao } );
    authenticate_as( $refused, $morgan );
    $refused->get_ok('/platform-runbook')->status_is( 403,
        'a tenant admin cannot read every tenant\'s unpaid obligations' );

    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $alex );

    $t->get_ok('/platform-runbook')->status_is(200)
      ->content_like( qr/Owed Family/,
          'the family owed money is named, because the next step is contacting them' )
      ->content_like( qr/\$45\.00/, 'with what is still owed, as money' )
      ->content_like( qr/data-owed="4500"/,
          'and machine-readably, so a digest can reuse it' )
      ->content_like( qr/data-undecided="1"/,
          'the row held by an unresolved share is on the page too' )
      ->content_like( qr/id="undecided-total"/,
          'counted separately, since it cannot be ranked by amount' );
};

# Last, because it takes the platform row out from under everything above.
subtest 'with the platform tenant row renamed away the guard refuses with 403' => sub {
    # Renamed, not deleted: the ledger's rows (append-only) name the platform
    # tenant and its entitlements. Nothing is left at the slug `registry`.
    my $tx = $db->begin;
    for my $table (qw( tenant_users tenant_profiles tenant_domains subscription_events )) {
        $db->query( "DELETE FROM registry.$table WHERE tenant_id = ?", $platform->id );
    }
    $db->update( 'registry.tenants', { slug => 'former-platform' }, { id => $platform->id } );
    $tx->commit;

    is Registry::DAO::Tenant->platform($db), undef, 'there is no platform tenant to find';

    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $alex );

    $t->get_ok('/platform/jobs')->status_is( 403,
        'Alex is refused rather than served a 500' );
};

done_testing;
