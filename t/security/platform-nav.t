#!/usr/bin/env perl
# ABOUTME: Every platform screen carries the shell, whose menu (the platform home's) reaches every platform page, so none is reachable only by URL.
# ABOUTME: The /platform routes are walked rather than listed and followed to the page each lands on; a tenant admin's shell lists no platform page.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
# The platform screens are page workflows, served from registry's rows.
import_all_workflows($dao);

my $alex = Registry::DAO::Tenant->platform($db)->primary_user($db);
ok $alex, 'the platform tenant came with its owner';

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );
authenticate_as( $t, $alex );

# The platform pages, as the platform home's menu lists them. Jobs is Minion::Admin's own
# page, which the plugin renders; the platform home links to it from a panel.
my @PLATFORM_PAGES = qw( platform-tenants platform-revenue platform-usage platform-runbook platform-settings );

# Walked, not listed. #472 happened because three screens were added one at a
# time and each was individually reachable while none linked to the others; a
# hardcoded list of three would have passed the whole way through that.
sub platform_screens ( $app ) {
    my @routes;
    my $walk;
    $walk = sub ( $r, $prefix ) {
        for my $child ( @{ $r->children } ) {
            my $path = $prefix . ( $child->pattern->unparsed // '' );
            my $name = $child->name // '';
            my @methods = @{ $child->methods // [] };

            push @routes, { path => $path, name => $name }
              if $path =~ m{^/platform/}
              && $name =~ /^platform_/
              && ( !@methods || grep { uc $_ eq 'GET' } @methods );

            $walk->( $child, $path );
        }
    };
    $walk->( $app->routes, '' );
    return @routes;
}

my @screens = platform_screens( $t->app );

subtest 'the walk finds the screens it is supposed to police' => sub {
    # If this ever reports zero, every assertion below would pass by vacuity --
    # the failure mode that makes a route-walking test worse than a list.
    ok scalar @screens, 'the route walk found platform screens at all';

    my %by_name = map { $_->{name} => $_->{path} } @screens;
    for my $expected (qw( platform_tenants platform_revenue platform_runbook platform_settings )) {
        ok $by_name{$expected}, "$expected is among them ($by_name{$expected})"
          or diag 'found: ' . join ', ', sort keys %by_name;
    }
};

subtest 'every platform page carries the shell' => sub {
    for my $screen (@screens) {
        # Minion::Admin mounts its own pages under /platform/jobs; the plugin
        # renders them, so they cannot carry the shell. The platform home links
        # into them, asserted below.
        next if $screen->{name} eq 'platform_jobs';

        # Each old GET redirects to its page workflow; the page is what must carry the shell.
        $t->ua->max_redirects(1);
        $t->get_ok( $screen->{path} )->status_is( 200, "$screen->{path} renders" )
          ->element_exists( 'body[data-layout="app"] .shell > header.shell-bar', "$screen->{path} carries the shell's bar" )
          ->element_exists( 'a.shell-brand[href="/platform-dashboard"]', "$screen->{path}: the brand links to the platform home" )
          ->element_exists_not( '#platform-nav', "$screen->{path}: no second, page-local nav" );
        for my $page (@PLATFORM_PAGES) {
            $t->element_exists( qq{#shell-sheet a.shell-link[href="/$page"][data-menu-entry="$page"]},
                "$screen->{path}: the menu links to $page" );
        }
    }

    $t->ua->max_redirects(0);
    $t->get_ok('/platform-dashboard')->status_is(200)
      ->element_exists( 'a[href="/platform/jobs"]', 'the platform home links to the job queue' );
};

subtest 'the screen you are on is marked, and only that one' => sub {
    # Without this a menu is five identical links and the operator cannot tell
    # where they are.
    $t->ua->max_redirects(0);
    $t->get_ok('/platform-revenue')->status_is(200);
    my $current = $t->tx->res->dom->find('[aria-current="page"]');
    is $current->size, 1, 'exactly one entry is current';
    is $current->first && $current->first->attr('href'), '/platform-revenue', 'and it is the current screen';
};

subtest 'tenant admin sees no platform nav' => sub {
    my $slug   = 'pn_tenant';
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'PN Tenant', slug => $slug, users => [] } );
    accept_solo( $db, $tenant );
    my $admin = Registry::DAO::User->create( $db,
        { username => 'pn_admin', name => 'PN Admin', user_type => 'admin', email => 'admin@pn-tenant.test' } );
    $tenant->add_user( $db, $admin, 0, 'admin' );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $admin->id );

    # The app's own dao, which follows the request's host to the tenant's schema.
    my $ta = Test::Registry::Mojo->new('Registry');
    authenticate_as( $ta, $admin );
    $ta->ua->max_redirects(0);
    my %h = ( Host => "$slug.localhost" );

    $ta->get_ok( '/admin-dashboard' => \%h )->status_is( 200, "the tenant admin's home renders" )
      ->element_exists( 'header.shell-bar', 'on the shell' )
      ->element_exists( '#shell-sheet [data-menu-entry]', 'with their menu' );
    my @entries = $ta->tx->res->dom->find('#shell-sheet [data-menu-entry]')->map( attr => 'data-menu-entry' )->each;
    ok scalar @entries, 'the menu has entries';
    is_deeply [ grep {/\Aplatform-/} @entries ], [], 'none of them a platform page';
    $ta->element_exists_not( '#platform-nav', 'no platform nav' )
      ->element_exists_not( 'a[href^="/platform"]', 'and no link into the platform' );

    for my $page (@PLATFORM_PAGES) {
        $ta->get_ok( "/$page" => \%h );
        isnt $ta->tx->res->code, 200, "$page is not served to a tenant admin";
    }
};

done_testing;
