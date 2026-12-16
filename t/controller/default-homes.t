#!/usr/bin/env perl
# ABOUTME: The default homes render their listed menus, each entry the run gate admits and no other, for their own roles only.
# ABOUTME: Platform part: platform-dashboard, the platform admin's home, with its panels, Settings and messages links, refused elsewhere.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::OperatorRight qw( revoke_operator restore_operator );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $platform = Registry::DAO::Tenant->platform($db);
my $alex     = $platform->primary_user($db);

# Platform members the dashboard's row does not admit.
my %member;
for my $role (qw( staff parent )) {
    $member{$role} = Registry::DAO::User->create( $db,
        { username => "dh_$role", name => "Platform \u$role", user_type => 'admin', email => "$role\@dh-platform.test" } );
    $platform->add_user( $db, $member{$role}, 0, $role );
}

# A tenant holding Solo, with its own admin.
my $slug   = 'dh_tenant';
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'DH Tenant', slug => $slug, users => [] } );
accept_solo( $db, $tenant );
my $morgan = Registry::DAO::User->create( $db,
    { username => 'dh_morgan', name => 'Morgan Tenant', user_type => 'admin', email => 'morgan@dh-tenant.test' } );
$tenant->add_user( $db, $morgan, 0, 'admin' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $morgan->id );
my $tenant_host = { Host => "$slug.localhost" };

# The platform home's menu, listed here rather than read from its metadata: the five platform
# pages, then the platform's own people and payments pages.
my @PLATFORM_MENU = qw(
    /platform-tenants /platform-revenue /platform-usage /platform-runbook /platform-settings
    /user-creation /offer-publishing
);
my %NEEDS_OPERATOR = map { $_ => 1 } qw( /platform-revenue /platform-usage );

# The tenant-admin pages the platform admin reaches from the home's Settings panel and messages link.
my @SETTINGS_LINKS = qw( /admin/domains /admin/connections /admin/brand );

sub app_as ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}

sub menu_hrefs ($t) { $t->tx->res->dom->find('#home-menu a[data-menu-entry]')->map( attr => 'href' )->to_array }
sub panel_urls ($t) { $t->tx->res->dom->find('[data-home-panel][hx-get]')->map( attr => 'hx-get' )->to_array }

# Runs and metering events, everywhere a page could leave one.
sub run_count ()   { $db->query('SELECT count(*) FROM registry.workflow_runs')->array->[0] }
sub meter_count () { $db->query('SELECT count(*) FROM registry.metering_events')->array->[0] }

# A refusal: one of @codes (403 by default) and none of the dashboard or its panels.
sub refused_ok ( $t, $what, @codes ) {
    @codes = (403) unless @codes;
    my $code = $t->tx->res->code;
    ok( ( grep { $code == $_ } @codes ), "$what: refused ($code)" );
    $t->content_unlike( qr/data-home-panel|home-menu|data-platform-page|platform-nav/, "$what: no platform panel data" );
}

subtest 'the platform admin resolves the platform dashboard as home' => sub {
    my $c = app_as()->app->build_controller;
    $c->req->headers->host('localhost');
    my $requester = { user => { id => $alex->id }, role => 'admin', tenant => 'registry' };
    my $home      = $c->home_for($requester);
    is $home && $home->slug, 'platform-dashboard', "Alex's home is platform-dashboard";
    is $c->home_url($requester), '/platform-dashboard', 'at /platform-dashboard';
};

subtest "the platform admin's home renders its listed menu" => sub {
    my $t = app_as($alex);
    $t->get_ok('/platform-dashboard')->status_is(200)
      ->element_exists( '[data-home="platform-dashboard"]', 'the platform home' )
      ->element_exists( '#home-menu', 'with the shared home menu' );
    is_deeply menu_hrefs($t), \@PLATFORM_MENU, 'exactly the listed entries, in order';
    is_deeply panel_urls($t), [qw( /platform-tenants /platform-revenue /platform-usage )], 'the platform panels';
    $t->element_exists( 'a[href="/platform/jobs"]', 'a link to the job queue' );
    $t->element_exists( qq{#home-settings a[href="$_"]}, "the Settings panel links $_" ) for @SETTINGS_LINKS;
    $t->element_exists( 'a[href="/messages"]', 'a messages link' );
};

subtest 'each embedded panel answers 200 as a fragment' => sub {
    my $t = app_as($alex);
    $t->get_ok('/platform-dashboard')->status_is(200);
    my $panels = panel_urls($t);
    ok scalar @$panels, 'the home embeds panels';
    for my $url (@$panels) {
        $t->get_ok( $url => { 'HX-Request' => 'true' } )->status_is( 200, "$url answers" )
          ->element_exists( '[data-platform-page]', "$url: the page's body" )
          ->content_unlike( qr/<html|<head/i, "$url: without the layout" )
          ->element_exists_not( '#platform-nav', "$url: without a second nav inside the home" );
    }
    $t->get_ok('/platform-tenants')->status_is(200)->element_exists( '#platform-nav', 'the full page keeps its nav' );
};

subtest 'platform menu sweep leaves no runs' => sub {
    # Every entry is a page workflow with an index template, so its GET renders the landing page
    # and starts nothing: no run, and no metering event.
    # Counted after signing in: authenticate_as primes the session with a GET of / (the storefront).
    my $t = app_as($alex);
    my ( $runs, $meters ) = ( run_count(), meter_count() );
    for my $url ( @PLATFORM_MENU, @SETTINGS_LINKS, '/messages', '/platform/jobs' ) {
        $t->get_ok($url);
        cmp_ok $t->tx->res->code, '<', 400, "$url answers below 400 (@{[ $t->tx->res->code ]})";
    }
    is run_count(),   $runs,   'no workflow_runs row outlives the sweep';
    is meter_count(), $meters, 'no metering event either';
};

subtest 'revoked entries are hidden and refused' => sub {
    my $held = revoke_operator($db);
    my $t    = app_as($alex);
    $t->get_ok('/platform-dashboard')->status_is( 200, 'the home still renders without the operator right' );
    is_deeply menu_hrefs($t), [ grep { !$NEEDS_OPERATOR{$_} } @PLATFORM_MENU ], 'revenue and usage are not listed';
    is_deeply panel_urls($t), ['/platform-tenants'], 'nor embedded';
    $t->element_exists( qq{#home-settings a[href="$_"]}, "the Settings panel still links $_" ) for @SETTINGS_LINKS;
    for my $url ( sort keys %NEEDS_OPERATOR ) {
        $t->get_ok($url)->status_is( 403, "$url is refused" );
    }
    restore_operator( $db, $held );
};

subtest 'platform non-admins refused at the dashboard' => sub {
    for my $role (qw( staff parent )) {
        my $t = app_as( $member{$role} );
        $t->get_ok('/platform-dashboard');
        refused_ok( $t, "platform $role" );
        $t->get_ok( '/platform-dashboard' => { 'HX-Request' => 'true' } );
        refused_ok( $t, "platform $role with HX-Request" );
    }
    app_as()->get_ok('/platform-dashboard')->status_is( 302, 'anonymous is sent to sign in' )
      ->header_like( Location => qr{/auth/login\z} );
};

subtest 'tenant admin gets no platform dashboard' => sub {
    my $t = app_as($morgan);
    $t->get_ok( '/platform-dashboard' => $tenant_host );
    refused_ok( $t, 'tenant admin on the tenant host', 403, 404 );
    $t->get_ok('/platform-dashboard');
    refused_ok( $t, "another tenant's admin on the platform host" );
    is $db->query( "SELECT count(*) FROM $slug.workflows WHERE slug = 'platform-dashboard'" )->array->[0], 0,
        'the tenant holds no platform-dashboard';
};

done_testing;
