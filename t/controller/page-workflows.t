#!/usr/bin/env perl
# ABOUTME: The platform's screens are one-step page workflows: /platform-tenants, -revenue, -usage, -runbook and -settings.
# ABOUTME: Each keeps its route's authority, answers HTMX with a fragment, starts no run, and its old /platform/* GET redirects.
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
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

# Each page, the old path that redirects to it, and the guard its route held.
my %PAGE = (
    'platform-tenants'  => { old => '/platform/tenants',  guard => 'platform_admin' },
    'platform-revenue'  => { old => '/platform/revenue',  guard => 'operator' },
    'platform-usage'    => { old => '/platform/usage',    guard => 'operator' },
    'platform-runbook'  => { old => '/platform/runbook',  guard => 'platform_admin' },
    'platform-settings' => { old => '/platform/settings', guard => 'platform_admin' },
);
my @SLUGS = sort keys %PAGE;

my $platform = Registry::DAO::Tenant->platform($db);
my $alex     = $platform->primary_user($db);

# A second admin of the platform tenant: the row's roles admit any of its admins.
my $sam = Registry::DAO::User->create( $db,
    { username => 'pw_sam', name => 'Sam Platform', user_type => 'admin', email => 'sam@pw-platform.test' } );
$platform->add_user( $db, $sam, 0, 'admin' );

# Platform members whose role the rows do not admit.
my %member;
for my $role (qw( staff parent )) {
    $member{$role} = Registry::DAO::User->create( $db,
        { username => "pw_$role", name => "Platform \u$role", user_type => 'admin', email => "$role\@pw-platform.test" } );
    $platform->add_user( $db, $member{$role}, 0, $role );
}

# A tenant holding Solo, with its own admin.
my $slug   = 'pw_studio';
my $studio = Registry::DAO::Tenant->provision( $db, { name => 'PW Studio', slug => $slug, users => [] } );
accept_solo( $db, $studio );
my $morgan = Registry::DAO::User->create( $db,
    { username => 'pw_morgan', name => 'Morgan Studio', user_type => 'admin', email => 'morgan@pw-studio.test' } );
$studio->add_user( $db, $morgan, 0, 'admin' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $morgan->id );
my $tenant_host = { Host => "$slug.localhost" };

# A limit to change, as the usage page lists it.
my $zone = 'America/New_York';
$db->update( 'registry.resources', { limits => { -json => [ { meter => 'tenant_signups', counts => 'everyone', units => 10,
    when_full => 'waitlist', offer_hold_hours => 48, period => { kind => 'day', zone => $zone } } ] } },
    { name => 'new studio signup' } );
my $signup_id = Registry::DAO::Resource->find( $db, { name => 'new studio signup' } )->id;
sub signup_units () { Registry::DAO::Resource->find( $db, { name => 'new studio signup' } )->limit_for('tenant_signups')->{units} }

sub app_as ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}

# Runs of the platform pages' workflows, in registry.
sub page_runs () {
    $db->query( q{SELECT count(*) FROM registry.workflow_runs r JOIN registry.workflows w ON w.id = r.workflow_id
                   WHERE w.slug = ANY(?)}, \@SLUGS )->array->[0];
}

# A refusal: 403 (or 404 where the slug is unknown) and none of any platform page.
sub refused_ok ( $t, $what, @codes ) {
    @codes = (403) unless @codes;
    my $code = $t->tx->res->code;
    ok( ( grep { $code == $_ } @codes ), "$what: refused ($code)" );
    $t->content_unlike( qr/data-platform-page|platform-nav|\$\d/, "$what: no platform data" );
}

subtest 'each page renders for the admins its row admits, and creates no run' => sub {
    my $before = page_runs();
    for my $user ( $alex, $sam ) {
        my $t = app_as($user);
        for my $page (@SLUGS) {
            $t->get_ok("/$page")->status_is( 200, "$page serves @{[ $user->name ]}" )
              ->element_exists( qq{[data-platform-page="$page"]}, "$page is its page" )
              ->element_exists( 'header.shell-bar', 'on the shell' )
              ->element_exists( qq{#shell-sheet a[href="/$page"][aria-current="page"]}, 'its menu marking where we are' );
        }
    }
    is page_runs(), $before, 'no workflow_runs row written';
};

subtest 'each page answers HTMX with a fragment' => sub {
    my $t = app_as($alex);
    for my $page (@SLUGS) {
        $t->get_ok( "/$page" => { 'HX-Request' => 'true' } )->status_is(200)
          ->element_exists( qq{[data-platform-page="$page"]}, "$page: the page's body" )
          ->content_unlike( qr/<html|<head/i, "$page: without the layout" );
    }
};

subtest 'each old route redirects to its page' => sub {
    my $t = app_as($alex);
    for my $page (@SLUGS) {
        $t->get_ok( $PAGE{$page}{old} )->status_is(302)->header_is( Location => "/$page", "$PAGE{$page}{old} -> /$page" );
    }
    $t->get_ok('/platform')->status_is(302)->header_is( Location => '/platform-tenants', '/platform lands on the fleet' );
    $t->get_ok('/platform/jobs')->status_is( 200, '/platform/jobs stays the job queue' );
};

subtest 'platform non-admins refused' => sub {
    for my $role (qw( staff parent )) {
        my $t = app_as( $member{$role} );
        for my $page (@SLUGS) {
            $t->get_ok("/$page");
            refused_ok( $t, "$role at /$page" );
            $t->get_ok( "/$page" => { 'HX-Request' => 'true' } );
            refused_ok( $t, "$role at /$page with HX-Request" );
        }
    }
    my $t = app_as($morgan);
    for my $page (@SLUGS) {
        $t->get_ok("/$page");
        refused_ok( $t, "another tenant's admin at /$page on the platform" );
    }
    $t = app_as();
    for my $page (@SLUGS) {
        $t->get_ok("/$page")->status_is( 302, "anonymous at /$page is sent to sign in" )
          ->header_like( Location => qr{/auth/login\z} );
    }
};

subtest 'tenant admin gets no platform page' => sub {
    my $t = app_as($morgan);
    for my $page (@SLUGS) {
        $t->get_ok( "/$page" => $tenant_host );
        refused_ok( $t, "tenant admin at /$page on the tenant", 403, 404 );
    }
};

subtest 'revoked operator sees no revenue' => sub {
    my $held = revoke_operator($db);
    my $t    = app_as($alex);
    for my $page (qw( platform-revenue platform-usage )) {
        $t->get_ok("/$page")->status_is( 403, "$page is refused" );
        refused_ok( $t, "$page without the operator right" );
    }
    for my $page (qw( platform-tenants platform-runbook platform-settings )) {
        $t->get_ok("/$page")->status_is( 200, "$page is a platform-admin page and still served" )
          ->element_exists(qq{[data-platform-page="$page"]});
    }
    restore_operator( $db, $held );
};

subtest 'kept posts keep guards and errors' => sub {
    my $url = "/platform/usage/limits/$signup_id/tenant_signups";
    is signup_units(), 10, 'the limit starts at 10';

    my $t = app_as($morgan);
    $t->post_ok( $url => form => { units => 99 } )->status_is( 403, "a tenant admin's change is refused" );
    $t->post_ok( $url => $tenant_host => form => { units => 99 } )->status_is( 403, 'on their own host too' );
    is signup_units(), 10, 'and the limit is unchanged';

    $t = app_as($alex);
    $t->post_ok( $url => form => { units => 12 } )->status_is(302)->header_is( Location => '/platform-usage', 'a change returns to the page' );
    is signup_units(), 12, 'the operator changes it';
    $t->post_ok( $url => form => { units => -1 } )->status_is( 400, 'invalid units answer 400' )
      ->element_exists( '[data-platform-page="platform-usage"]', 'on the usage page' )
      ->text_like( '#usage-error', qr/whole number/, 'with the error' )
      ->element_exists( 'tr[data-limit-resource="new studio signup"]', 'beside the limits' );
    is signup_units(), 12, 'a refused value changes nothing';

    $t->post_ok( '/platform/settings/inert_tenant_days' => form => { value => '45' } )->status_is(302)
      ->header_is( Location => '/platform-settings', 'a setting returns to the page' );
    $t->post_ok( '/platform/settings/no_such_key' => form => { value => '5' } )->status_is( 400, 'an unknown key answers 400' )
      ->element_exists( '[data-platform-page="platform-settings"]', 'on the settings page' )
      ->text_like( '#settings-error', qr/no_such_key/, 'naming the key' )
      ->element_exists( 'tr[data-setting="inert_tenant_days"]', 'beside the settings' );
    $t->post_ok( '/platform/settings/inert_tenant_days' => form => { value => '  ' } )->status_is( 400, 'a blank answers 400' )
      ->text_like( '#settings-error', qr/needs a value/ );

    app_as($morgan)->post_ok( '/platform/settings/inert_tenant_days' => form => { value => '7' } )
      ->status_is( 403, "a tenant admin's setting is refused" );
    is $db->query(q{SELECT value FROM registry.platform_settings WHERE key = 'inert_tenant_days'})->array->[0], '45',
        'and the setting is unchanged';
};

subtest 'post to a platform slug does nothing' => sub {
    my $runs     = page_runs();
    my $units    = signup_units();
    my $settings = $db->query('SELECT md5(string_agg(key || coalesce(value, \'\'), \',\' ORDER BY key)) FROM registry.platform_settings')->array->[0];
    my $t = app_as($alex);
    for my $page (@SLUGS) {
        $t->post_ok( "/$page" => form => { units => 1, value => 'x', key => 'inert_tenant_days' } )
          ->status_is( 405, "POST /$page answers 405: the page is its GET" )
          ->header_is( Allow => 'GET' );
    }
    my $u = app_as($morgan);
    $u->post_ok("/$_")->status_is( 403, "a tenant admin's POST /$_ is refused" ) for @SLUGS;
    is page_runs(), $runs, 'no run was created';
    is signup_units(), $units, 'no limit changed';
    is $db->query('SELECT md5(string_agg(key || coalesce(value, \'\'), \',\' ORDER BY key)) FROM registry.platform_settings')->array->[0],
        $settings, 'no setting changed';
};

subtest 'new tenants get no platform slugs' => sub {
    my $late = Registry::DAO::Tenant->provision( $db, { name => 'PW Late', slug => 'pw_late', users => [] } );
    accept_solo( $db, $late );
    my $copied = $db->query( q{SELECT array_agg(slug ORDER BY slug) FROM pw_late.workflows WHERE slug = ANY(?)},
        [ @SLUGS, 'platform-dashboard' ] )->array->[0];
    is_deeply $copied // [], [], 'the tenant holds no platform page workflow';
    ok $db->query( q{SELECT count(*) FROM pw_late.workflows} )->array->[0], 'though it holds the workflows Solo grants';
    is $db->query( q{SELECT count(*) FROM registry.workflows WHERE slug = ANY(?)}, \@SLUGS )->array->[0], scalar @SLUGS,
        'registry holds every one';
    ok Registry::DAO::Tenant->holds( $db, $platform->id, "run:$_" ), "the platform holds run:$_" for @SLUGS;
};

done_testing;
