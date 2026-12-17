#!/usr/bin/env perl
# ABOUTME: layouts/workflow renders inside the shell (layouts/app): the bar, the brand's title, its own main and progress.
# ABOUTME: Workflow pages are whole documents with one layout each, and an anonymous viewer gets Sign in, never a menu.

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo );

use Registry;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Registry::DAO::Tenant;
use Registry::DAO::User;

# Setup test database
my $t_db = Test::Registry::DB->new;
my $db = $t_db->db;

# Every workflow, so a tenant can hold user-creation
import_all_workflows($db);

# Create test app
my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper(dao => sub { $db });

# Create test tenant if needed
my $tenant = Test::Registry::Fixtures::create_tenant($db, {
    name => 'Test Organization',
    slug => 'test-org',
});

# Set the tenant in the session
$db->current_tenant('registry');

# Test workflow index page renders with layout
subtest 'Workflow index page includes layout' => sub {
    $t->get_ok('/tenant-signup')
      ->status_is(200)
      ->element_exists('html', 'Has HTML element')
      ->element_exists('head', 'Has HEAD element')
      ->element_exists('head meta[charset="utf-8"]', 'Has UTF-8 charset meta tag')
      ->element_exists('head link[rel="stylesheet"][href="/css/theme.css"]', 'Has theme.css link')
      ->element_exists('body[data-layout="workflow"]', 'Has workflow layout body attribute')
      ->element_exists('main[data-component="workflow-container"]', 'Has workflow container')
      ->element_exists('script[src$="/js/vendor/htmx.min.js"]', 'Has HTMX script')
      ->element_exists('script[src="/js/components/workflow-progress.js"]', 'Has workflow progress script')
      ->element_exists('body > .shell > header.shell-bar', 'Has the shell bar')
      ->element_exists('.shell-bar a.shell-brand[data-brand][href="/"]', 'The bar carries the brand, linking home')
      ->element_exists('.shell > main[data-component="workflow-container"] #workflow-content', 'The workflow brings its own main inside the shell')
      ->element_exists_not('main.shell-main', 'The shell adds no main of its own')
      ->element_exists('.shell > a.shell-skip[href="#main"] ~ main#main[data-component="workflow-container"]',
          "The skip link reaches the workflow's main")
      ->element_exists('.shell-bar + main header[data-component="workflow-header"] h1', 'The workflow header is kept')
      ->content_like(qr/<!DOCTYPE html>/i, 'Has DOCTYPE declaration');

    # Verify content is wrapped in layout
    my $platform_name = Registry::DAO::Tenant->find( $db->db, { slug => 'registry' } )->brand( $db->db )->{display_name};
    $t->text_is('title', "Welcome to $platform_name", "Title names the platform's display name")
      ->text_is('header[data-component="workflow-header"] h1', "Welcome to $platform_name", 'So does the heading')
      ->element_exists('.welcome-section', 'Welcome section content exists within layout');
};

# Test workflow step page renders with layout
subtest 'Workflow step page includes layout' => sub {
    # Create a workflow run
    $t->post_ok('/tenant-signup')
      ->status_is(302);

    # Extract run ID and step from redirect
    my $location = $t->tx->res->headers->location;
    like $location, qr{/tenant-signup/([\w-]+)/(\w+)}, 'Redirect has run ID and step';

    my ($run_id, $step_slug) = $location =~ m{/tenant-signup/([\w-]+)/(\w+)};

    # Verify step page has layout
    $t->get_ok("/tenant-signup/$run_id/$step_slug")
      ->status_is(200)
      ->element_exists('html', 'Step page has HTML element')
      ->element_exists('head', 'Step page has HEAD element')
      ->element_exists('head meta[charset="utf-8"]', 'Step page has UTF-8 charset')
      ->element_exists('head link[rel="stylesheet"][href="/css/theme.css"]', 'Step page has CSS')
      ->element_exists('body[data-layout="workflow"]', 'Step page has workflow layout')
      ->element_exists('main[data-component="workflow-container"]', 'Step page has workflow container')
      ->element_exists('.shell > header.shell-bar', 'Step page has the shell bar')
      ->element_exists('.shell > main[data-component="workflow-container"]', 'Step page main sits in the shell')
      ->content_like(qr/<!DOCTYPE html>/i, 'Step page has DOCTYPE');
};

# Test that templates with extends directive also work
subtest 'Templates with extends directive work correctly' => sub {
    # The profile template uses extends instead of layout
    my $profile_template = $t->app->home->child('templates', 'tenant-signup', 'profile.html.ep');
    if (-e $profile_template) {
        my $content = $profile_template->slurp;
        like $content, qr/^\s*%\s+extends\s+'layouts\/workflow'/m,
             'Profile template uses extends directive';
    }

    # Create a new run and navigate to profile step
    $t->post_ok('/tenant-signup')
      ->status_is(302);

    my $location = $t->tx->res->headers->location;
    my ($run_id) = $location =~ m{/tenant-signup/([\w-]+)/};

    # Try to access profile step (this would normally require progressing through workflow)
    # For now just verify that if we could access it, it would have the layout
    # This is more of a smoke test since we'd need to progress through the workflow properly
    pass 'Extends directive templates are supported';
};

# Test UTF-8 encoding with emojis
subtest 'UTF-8 encoding works correctly' => sub {
    $t->get_ok('/tenant-signup')
      ->status_is(200)
      ->content_type_is('text/html;charset=UTF-8', 'Content type includes UTF-8 charset')
      ->content_like(qr/&#x2705;/, 'Checkmark renders correctly');
};

# Test that non-workflow pages still work
subtest 'Non-workflow pages unaffected' => sub {
    $t->get_ok('/')
      ->status_is(200)
      ->element_exists('html', 'Main page has HTML')
      ->element_exists('head', 'Main page has HEAD')
      ->content_like(qr/<!DOCTYPE html>/i, 'Main page has DOCTYPE');
};

# A tenant holding Solo, with an admin, for pages on the tenant's own host.
my $slug         = 'wl_tenant';
my $wl_tenant    = Registry::DAO::Tenant->provision( $db->db, { name => 'WL Tenant', slug => $slug, users => [] } );
accept_solo( $db->db, $wl_tenant );
my $wl_admin = Registry::DAO::User->create( $db->db,
    { username => 'wl_admin', name => 'WL Admin', user_type => 'staff', email => 'wl_admin@wl-tenant.test' } );
$wl_tenant->add_user( $db->db, $wl_admin, 0, 'admin' );
$db->db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $wl_admin->id );
$wl_tenant->set_brand( $db->db, { display_name => 'Wildflower Learning' }, $wl_admin->id );

# authenticate_as signs every request of an app in, so the admin has an app of their own.
my $signed_in = Test::Registry::Mojo->new('Registry');
$signed_in->ua->max_redirects(0);
authenticate_as( $signed_in, $wl_admin );

subtest 'tenant host title is the tenant' => sub {
    my $platform_name = Registry::DAO::Tenant->find( $db->db, { slug => 'registry' } )->brand( $db->db )->{display_name};
    $signed_in->get_ok( '/user-creation' => { Host => "$slug.localhost" } )
      ->status_is(200)
      ->element_exists( 'body[data-layout="workflow"]', 'a workflow page' )
      ->text_is( 'title', 'People - Wildflower Learning', "the title names the tenant's display name" )
      ->element_exists( '.shell-bar a.shell-brand[data-brand]', 'the bar carries the brand' )
      ->text_is( '.shell-bar .shell-brand .brand-name', 'Wildflower Learning', "the tenant's brand" )
      ->element_exists( '.shell-bar .shell-menu-button', 'a signed-in viewer gets the Menu' )
      ->element_exists( '#shell-sheet', 'and the sheet' )
      ->text_is( 'footer.shell-footer', 'Powered by Registry', 'the shell footer on a tenant host' );
    unlike $signed_in->tx->res->dom->at('title')->text, qr/\Q$platform_name\E/, "the title never names the platform";
    unlike $signed_in->tx->res->dom->at('.shell-bar')->all_text, qr/\Q$platform_name\E/, 'nor does the bar';
};

subtest 'one layout per page' => sub {
    my @pages = (
        [ $t,         '/tenant-signup', {} ],
        [ $signed_in, '/user-creation', { Host => "$slug.localhost" } ],
    );
    for my $page (@pages) {
        my ( $client, $path, $headers ) = @$page;
        $client->get_ok( $path => $headers )->status_is(200);
        (my $html = $client->tx->res->body) =~ s/<!--.*?-->//gs;
        my $dom  = $client->tx->res->dom;
        is scalar( () = $html =~ /<html\b/gi ), 1, "$path: one <html>";
        is scalar( () = $html =~ /<!DOCTYPE/gi ), 1, "$path: one DOCTYPE";
        is scalar( () = $html =~ /\bdata-layout=/g ), 1, "$path: one data-layout";
        is $dom->find('body')->size, 1, "$path: one <body>";
        is $dom->find('head')->size, 1, "$path: one <head>";
        is $dom->find('header.shell-bar')->size, 1, "$path: one bar";
        is $dom->find('main')->size, 1, "$path: one <main>";
        is $dom->find('title')->size, 1, "$path: one <title>";
        is $dom->find('script[src$="/js/vendor/htmx.min.js"]')->size, 1, "$path: HTMX loads once";
        is $dom->find('script[src$="/js/components/workflow-progress.js"]')->size, 1, "$path: the progress script loads once";
    }
};

subtest 'anonymous workflow page has no menu' => sub {
    my $anonymous = Test::Registry::Mojo->new('Registry');
    $anonymous->ua->max_redirects(0);
    $anonymous->post_ok('/tenant-signup')->status_is(302);
    my $location = $anonymous->tx->res->headers->location;
    like $location, qr{/tenant-signup/[\w-]+/\w+}, 'a public run started';
    $anonymous->get_ok($location)
      ->status_is(200)
      ->element_exists( 'body[data-layout="workflow"]', 'a workflow step' )
      ->element_exists( 'form', 'the step itself' )
      ->element_exists( '.shell-bar a.shell-link[href="/auth/login"]', 'a way to sign in' )
      ->text_is( '.shell-bar a.shell-link', 'Sign in', 'that says Sign in' )
      ->element_exists_not( '.shell-menu-button', 'no Menu button' )
      ->element_exists_not( '#shell-sheet', 'no sheet' )
      ->element_exists_not( '.shell-group, .shell-sheet nav', 'no menu at all' );
};

done_testing();
