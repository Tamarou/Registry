#!/usr/bin/env perl
# ABOUTME: The default homes render their listed menus, each entry the run gate admits and no other, for their own roles only.
# ABOUTME: platform-dashboard for the platform admin; admin-dashboard for admin and staff; the storefront at / for the family, with its panels.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Mojo::DOM;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::OperatorRight qw( revoke_operator restore_operator );
use Test::Registry::SoloVersion qw( accept_solo );
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Family;
use Registry::DAO::Workflow;
use Registry::Controller::ParentDashboard;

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

# The tenant's other members: Sam on its staff, and a family.
my %on_tenant = ( admin => $morgan );
for my $role (qw( staff parent student )) {
    $on_tenant{$role} = Registry::DAO::User->create( $db,
        { username => "dh_t_$role", name => "Tenant \u$role", user_type => $role, email => "$role\@dh-tenant.test" } );
    $tenant->add_user( $db, $on_tenant{$role}, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $on_tenant{$role}->id );
}
my $sam = $on_tenant{staff};
my $tdb = Registry::DAO->new( url => $test_db->uri, schema => $slug )->db;

# The platform home's menu, listed here rather than read from its metadata: the five platform
# pages, then the platform's own people, payments and page editor.
my @PLATFORM_MENU = qw(
    /platform-tenants /platform-revenue /platform-usage /platform-runbook /platform-settings
    /user-creation /offer-publishing /page-editor
);
my %NEEDS_OPERATOR = map { $_ => 1 } qw( /platform-revenue /platform-usage );

# The tenant-admin pages the platform admin reaches from the home's Settings panel and messages link.
my @SETTINGS_LINKS = qw( /admin/domains /admin/connections /admin/brand );

# The admin and staff home's menu, listed here rather than read from its metadata (D8): the
# admin task workflows a tenant runs, in order. Staff see those whose rows admit staff.
my @ADMIN_MENU = qw(
    /in-studio-day-view /makeup-booking /program-setup /in-studio-class-setup /in-studio-schedule
    /location-management /user-creation /offer-publishing /entitlement-decision /page-editor
);
my @STAFF_MENU = qw( /in-studio-day-view /makeup-booking /program-setup /location-management /user-creation );
my %STAFF_SEES = map { $_ => 1 } @STAFF_MENU;
my @HIDDEN_FROM_STAFF = grep { !$STAFF_SEES{$_} } @ADMIN_MENU;

# The home's panels, each the fragment route that serves it, and the ones only money-seers get.
my @ADMIN_PANELS = map {"/admin/dashboard/$_"}
    qw( pending_requests program_overview todays_events waitlist_management recent_notifications outstanding_instalments messages );
my @ADMIN_ONLY_PANELS = ('/admin/dashboard/outstanding_instalments');
my @STAFF_PANELS = grep { my $p = $_; !grep { $_ eq $p } @ADMIN_ONLY_PANELS } @ADMIN_PANELS;

# Settings by the guard on each route: staff reach connected apps and nothing else. The admin's
# last link, the workflow builder, follows its run gate, which admits admins alone.
my @ADMIN_SETTINGS = qw( /admin/domains /admin/connections /admin/brand /admin/messaging /workflow-creation );
my @STAFF_SETTINGS = qw( /admin/connections );

sub app_as ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}

# A home's menu: the shell's sheet, which every home renders in.
sub menu_hrefs ($t) {
    $t->tx->res->dom->find('#shell-nav a[data-menu-entry]')->map( attr => 'href' )->to_array;
}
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
      ->element_exists( '#shell-nav nav[aria-label="Main"]', "with its menu in the shell's bar" )
      ->element_exists_not( '#home-menu', 'and no second menu in the page' );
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
          ->element_exists_not( '.shell-bar', "$url: without a second bar inside the home" );
    }
    $t->get_ok('/platform-tenants')->status_is(200)->element_exists( 'header.shell-bar', 'the full page is on the shell' );
};

subtest 'platform menu sweep leaves no runs' => sub {
    # Every entry but one is a page workflow with an index template, so its GET renders the landing page
    # and starts nothing: no run, and no metering event. The page editor has no landing page: its GET
    # starts a run, so it is left out here and asked for below.
    # Counted after signing in: authenticate_as primes the session with a GET of / (the storefront).
    my $t = app_as($alex);
    my ( $runs, $meters ) = ( run_count(), meter_count() );
    for my $url ( ( grep { $_ ne '/page-editor' } @PLATFORM_MENU ), @SETTINGS_LINKS, '/messages', '/platform/jobs' ) {
        $t->get_ok($url);
        cmp_ok $t->tx->res->code, '<', 400, "$url answers below 400 (@{[ $t->tx->res->code ]})";
    }
    is run_count(),   $runs,   'no workflow_runs row outlives the sweep';
    is meter_count(), $meters, 'no metering event either';

    $t->get_ok('/page-editor')->status_is( 200, 'the page editor opens' );
    is_deeply [ run_count(), meter_count() ], [ $runs + 1, $meters + 1 ], 'and starts one run, with one metering event';
    $t->get_ok('/page-editor')->status_is( 200, 'and again' );
    is_deeply [ run_count(), meter_count() ], [ $runs + 1, $meters + 1 ], 'which goes on with that run and is metered no more';
};

subtest 'revoked entries are hidden and refused' => sub {
    my $held = revoke_operator($db);
    my $c    = app_as()->app->build_controller;
    $c->req->headers->host('localhost');
    is $c->home_url( { user => { id => $alex->id }, role => 'admin', tenant => 'registry' } ), '/platform-dashboard',
        'without the operator right Alex still resolves the platform dashboard';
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

# ---- The tenant's admin and staff home: admin-dashboard ----

sub tenant_get ( $t, $url, %headers ) { $t->get_ok( $url => { %$tenant_host, %headers } ) }
sub settings_hrefs ($t) { $t->tx->res->dom->find('#home-settings a')->map( attr => 'href' )->to_array }

subtest 'admin and staff resolve admin-dashboard as home' => sub {
    for my $role (qw( admin staff )) {
        my $c = app_as()->app->build_controller;
        $c->req->headers->host("$slug.localhost");
        my $requester = { user => { id => $on_tenant{$role}->id }, role => $role, tenant => $slug };
        my $home = $c->home_for($requester);
        is $home && $home->slug, 'admin-dashboard', "$role: home is admin-dashboard";
        is $c->home_url($requester), '/admin-dashboard', "$role: at /admin-dashboard";
    }
};

subtest 'admin home menu is exact' => sub {
    my $t = app_as($morgan);
    tenant_get( $t, '/admin-dashboard' )->status_is(200)
      ->element_exists( '[data-home="admin-dashboard"]', 'the admin home' )
      ->element_exists( '#shell-nav nav[aria-label="Main"]', "with its menu in the shell's bar" )
      ->element_exists_not( '#home-menu', 'and no second menu in the page' );
    is_deeply menu_hrefs($t), \@ADMIN_MENU, 'admin: exactly the listed entries, in order';
    is_deeply panel_urls($t), \@ADMIN_PANELS, 'admin: every panel';
    is_deeply settings_hrefs($t), \@ADMIN_SETTINGS, 'admin: domains, connected apps, brand, messaging and workflows';

    my $s = app_as($sam);
    tenant_get( $s, '/admin-dashboard' )->status_is(200)->element_exists('[data-home="admin-dashboard"]');
    is_deeply menu_hrefs($s), \@STAFF_MENU, 'staff: exactly the entries that admit staff, in order';
    is_deeply panel_urls($s), \@STAFF_PANELS, 'staff: the panels their guards admit';
    is_deeply settings_hrefs($s), \@STAFF_SETTINGS, 'staff: connected apps only';
};

subtest 'admin and staff menu entries answer' => sub {
    for my $who ( [ $morgan, \@ADMIN_MENU, 'admin' ], [ $sam, \@STAFF_MENU, 'staff' ] ) {
        my ( $user, $menu, $role ) = @$who;
        for my $url ( @$menu, ( $role eq 'admin' ? @ADMIN_SETTINGS : @STAFF_SETTINGS ) ) {
            my $t = app_as($user);
            tenant_get( $t, $url );
            cmp_ok $t->tx->res->code, '<', 400, "$role: $url answers below 400 (@{[ $t->tx->res->code ]})";
        }
    }
};

subtest 'admin home panels answer as fragments' => sub {
    for my $who ( [ $morgan, \@ADMIN_PANELS, 'admin' ], [ $sam, \@STAFF_PANELS, 'staff' ] ) {
        my ( $user, $panels, $role ) = @$who;
        my $t = app_as($user);
        for my $url (@$panels) {
            tenant_get( $t, $url, 'HX-Request' => 'true' )->status_is( 200, "$role: $url answers" )
              ->content_unlike( qr/<html|<head/i, "$role: $url without the layout" );
        }
    }
};

subtest 'staff never see admin-only panels' => sub {
    my $t = app_as($sam);
    tenant_get( $t, '/admin-dashboard' )->status_is(200);
    for my $url (qw( /admin/domains /admin/brand /admin/messaging )) {
        $t->element_exists_not( qq{a[href="$url"]}, "no $url link anywhere on the staff home" );
    }
    $t->element_exists_not( qq{[hx-get="$_"]}, "no $_ panel" ) for @ADMIN_ONLY_PANELS;
    for my $url ( @ADMIN_ONLY_PANELS, qw( /admin/domains /admin/brand /admin/messaging ) ) {
        tenant_get( $t, $url, 'HX-Request' => 'true' )->status_is( 403, "$url refuses staff asked directly" );
    }
};

# The admin-only pages and panels keep their route guards on the shell: staff asking
# for them directly, as a page or as a fragment, are refused.
subtest 'moved pages keep their guards' => sub {
    my $t = app_as($sam);
    for my $url ( qw( /admin/domains /admin/brand /admin/messaging ), @ADMIN_ONLY_PANELS ) {
        tenant_get( $t, $url )->status_is( 403, "staff refused at $url" )
          ->element_exists( 'body[data-layout="app"] [data-refusal]', "$url: the refusal in the shell" );
        tenant_get( $t, $url, 'HX-Request' => 'true' )->status_is( 403, "$url refuses staff as a fragment" )
          ->content_unlike( qr/data-home="admin-dashboard"|<html/i, "$url: no page and no shell" );
    }
};

# Program creation is a page no menu lists (ADR 008 amendment): the programs panel links it,
# for whoever the run gate admits to start it. Its roles admit admins alone.
subtest 'the programs panel links program creation for an admin' => sub {
    my $t = app_as($morgan);
    tenant_get( $t, '/admin-dashboard' )->status_is(200)
      ->element_exists( '#home-programs a[href="/program-creation"]', 'the programs panel links program creation' );
    ok !( grep { $_ eq '/program-creation' } @{ menu_hrefs($t) } ), 'and the menu gains no entry';
    tenant_get( $t, '/program-creation' );
    cmp_ok $t->tx->res->code, '<', 400, "following it answers below 400 (@{[ $t->tx->res->code ]})";
};

subtest 'staff see no program creation link and are refused it' => sub {
    my $t = app_as($sam);
    tenant_get( $t, '/admin-dashboard' )->status_is( 200, 'the staff home renders' )
      ->element_exists( '#home-programs', 'with its programs panel' )
      ->element_exists_not( 'a[href="/program-creation"]', 'and no program creation link anywhere on it' );
    tenant_get( $t, '/program-creation' )->status_is( 403, 'staff are refused program creation' );
    tenant_get( $t, '/program-setup' )->status_is(200)
      ->element_exists_not( 'a[href="/program-creation"]', 'program setup links no program creation' )
      ->element_exists_not( 'form[action*="callcc/program-creation"]', 'nor offers it as a callcc' );
};

subtest "the platform home's Settings panel links its listed pages and no other" => sub {
    my $t = app_as($alex);
    $t->get_ok('/platform-dashboard')->status_is(200);
    is_deeply $t->tx->res->dom->find('#home-settings a')->map( attr => 'href' )->to_array,
        [ @SETTINGS_LINKS, '/workflow-creation' ], 'the settings pages, then the workflow builder';
};

subtest 'hidden staff entries are refused' => sub {
    ok scalar @HIDDEN_FROM_STAFF, 'the admin menu has entries staff do not see';
    for my $url (@HIDDEN_FROM_STAFF) {
        my $t = app_as($sam);
        tenant_get( $t, $url )->status_is( 403, "staff refused at $url" );
    }
};

subtest 'family refused at admin home' => sub {
    for my $role (qw( parent student )) {
        my $t = app_as( $on_tenant{$role} );
        tenant_get( $t, '/admin-dashboard' );
        refused_ok( $t, "tenant $role" );
        tenant_get( $t, '/admin-dashboard', 'HX-Request' => 'true' );
        refused_ok( $t, "tenant $role with HX-Request" );
    }
    my $anon = app_as();
    tenant_get( $anon, '/admin-dashboard' )->status_is( 302, 'anonymous is sent to sign in' )
      ->header_like( Location => qr{/auth/login\z} );
    $anon->content_unlike( qr/data-home-panel|home-menu/, 'with no home content' );
};

subtest 'messages panel is scoped to the viewer' => sub {
    my $message = sub ( $subject, $sent = 1 ) {
        $tdb->insert( 'messages', { sender_id => $morgan->id, subject => $subject, body => 'b', message_type => 'update',
            scope => 'tenant-wide', ( $sent ? ( sent_at => \'now()' ) : () ) }, { returning => 'id' } )->hash->{id};
    };
    my $to = sub ( $id, $user, $type, $read = 0 ) {
        $tdb->insert( 'message_recipients', { message_id => $id, recipient_id => $user->id, recipient_type => $type,
            ( $read ? ( read_at => \'now()' ) : () ) } );
    };
    my $for_sam      = $message->('For Sam');
    my $read_by_sam  = $message->('Read by Sam');
    my $for_parent   = $message->('For the family');
    my $unsent       = $message->( 'Not sent yet', 0 );
    $to->( $for_sam, $sam, 'teacher' );
    $to->( $read_by_sam, $sam, 'teacher', 1 );
    $to->( $for_parent, $on_tenant{parent}, 'parent' );
    $to->( $unsent, $sam, 'teacher' );
    # The same user, sent a message on another tenant: not this tenant's.
    $db->query( q{INSERT INTO registry.messages (id, sender_id, subject, body, message_type, scope, sent_at)
                  VALUES (gen_random_uuid(), ?, 'Elsewhere', 'b', 'update', 'tenant-wide', now())}, $morgan->id );
    $db->query( q{INSERT INTO registry.message_recipients (message_id, recipient_id, recipient_type)
                  SELECT id, ?, 'teacher' FROM registry.messages WHERE subject = 'Elsewhere'}, $sam->id );

    my $t = app_as($sam);
    tenant_get( $t, '/admin/dashboard/messages', 'HX-Request' => 'true' )->status_is(200)
      ->element_exists( '[data-messages-unread="1"]', "one unread: Sam's own, sent, in this tenant" );
    my $listed = $t->tx->res->dom->find('[data-message-id]')->map( attr => 'data-message-id' )->to_array;
    is_deeply [ sort @$listed ], [ sort $for_sam, $read_by_sam ], "lists Sam's sent messages and no one else's";
    $t->content_unlike( qr/For the family|Not sent yet|Elsewhere/, 'nothing addressed elsewhere or unsent' );

    my @links = ( '/messages', map {"/messages/$_"} @$listed );
    for my $url (@links) {
        tenant_get( $t, $url );
        cmp_ok $t->tx->res->code, '<', 400, "staff: $url answers below 400 (@{[ $t->tx->res->code ]})";
    }

    my $m = app_as($morgan);
    tenant_get( $m, '/admin/dashboard/messages', 'HX-Request' => 'true' )->status_is(200)
      ->element_exists( '[data-messages-unread="0"]', 'the admin has none of their own' )
      ->element_exists_not( '[data-message-id]', 'and lists none of Sam\'s' );
};

subtest 'the messages card links all messages once' => sub {
    my $t = app_as($morgan);
    tenant_get( $t, '/admin-dashboard' )->status_is(200);
    my $card = $t->tx->res->dom->find('#home-messages a[href="/messages"]')->size;
    tenant_get( $t, '/admin/dashboard/messages', 'HX-Request' => 'true' )->status_is(200);
    my $panel = $t->tx->res->dom->find('a[href="/messages"]')->size;
    is $card + $panel, 1, 'one link to /messages between the card and the panel it loads';
};

subtest "today's events link their registers; staff see their own and the week ahead" => sub {
    my $mine   = make_session( $tdb, teacher_id => $sam->id, days => [qw( 2027-06-07 2027-06-09 )] );
    my $theirs = make_session( $tdb, days => [qw( 2027-06-07 2027-06-10 )] );
    my ( $mine_today, $mine_later )     = map { $_->{id} } $mine->session_days($tdb)->@*;
    my ( $theirs_today, $theirs_later ) = map { $_->{id} } $theirs->session_days($tdb)->@*;
    my $registers = sub ($t) { $t->tx->res->dom->find('[data-register]')->map( attr => 'data-register' )->to_array };

    my $m = app_as($morgan);
    tenant_get( $m, '/admin/dashboard/todays_events?date=2027-06-07', 'HX-Request' => 'true' )->status_is(200);
    is_deeply [ sort @{ $registers->($m) } ], [ sort $mine_today, $theirs_today ], "the admin: every event that day";
    $m->element_exists_not( '#week-ahead', 'and no week ahead' );
    tenant_get( $m, "/teacher/attendance/$theirs_today" )->status_is( 200, "the admin opens any register" );

    my $s = app_as($sam);
    tenant_get( $s, '/admin/dashboard/todays_events?date=2027-06-07', 'HX-Request' => 'true' )->status_is(200);
    is_deeply $registers->($s), [ $mine_today, $mine_later ], "staff: their own day, then their week ahead";
    $s->element_exists( qq{#week-ahead [data-register="$mine_later"]}, 'the later day is in the week ahead' );
    tenant_get( $s, "/teacher/attendance/$_" )->status_is( 200, 'each register opens' ) for $mine_today, $mine_later;
};

subtest 'teacher routes land on the home' => sub {
    for my $who ( [ $morgan, 'admin' ], [ $sam, 'staff' ] ) {
        my ( $user, $role ) = @$who;
        for my $url (qw( /teacher/ /teacher/dashboard )) {
            my $t = app_as($user);
            tenant_get( $t, $url )->status_is( 302, "$role: $url redirects" )
              ->header_is( Location => '/admin-dashboard', "$role: to their home" );
        }
    }
};

subtest 'teacher redirect never grants admin home' => sub {
    for my $role (qw( parent student )) {
        my $t = app_as( $on_tenant{$role} );
        for my $url (qw( /teacher/ /teacher/dashboard )) {
            tenant_get( $t, $url );
            refused_ok( $t, "tenant $role at $url" );
            ok !$t->tx->res->headers->location, "tenant $role at $url: sent nowhere";
        }
    }
    my $anon = app_as();
    tenant_get( $anon, '/teacher/' )->status_is( 302, 'anonymous is sent to sign in' )
      ->header_like( Location => qr{/auth/login\z} );
};

# ---- The family's home: the storefront at / ----

# The family home's menu, listed here rather than read from its metadata (D8). Each entry's bare
# GET answers below 400 for a parent (measured; G12): refund and change open on the parent's own
# chooser. Students see those their rows admit.
my @PARENT_MENU  = qw( /session-checkout /in-studio-booking /entitlement-change /entitlement-refund );
my @STUDENT_MENU = qw( /session-checkout /in-studio-booking );

# The family panels, each the fragment route that serves it.
my @FAMILY_PANELS = qw(
    /parent/dashboard/bookings /parent/dashboard/upcoming_events /parent/dashboard/recent_attendance
    /waitlist/status /parent/dashboard/messages
);
my $FAMILY_HX = qr{hx-get="(?:/parent/dashboard|/waitlist/status|/messages)};

# Two families on the tenant, each with a child booked, and a third family on another tenant.
my $parent_a = $on_tenant{parent};
my $parent_b = Registry::DAO::User->create( $db,
    { username => 'dh_t_parent_b', name => 'Bailey Otherfamily', user_type => 'parent', email => 'b@dh-tenant.test' } );
$tenant->add_user( $db, $parent_b, 0, 'parent' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $parent_b->id );

my $family_session = make_session( $tdb, name => 'Clay Week' );
my $family_offer   = session_offer( $tdb, $family_session );
my %kid;
for my $who ( [ a => $parent_a, 'Ada Homechild' ], [ b => $parent_b, 'Bea Otherchild' ] ) {
    my ( $key, $payer, $name ) = @$who;
    my $child = Registry::DAO::Family->add_child( $tdb, $payer->id,
        { child_name => $name, birth_date => '2017-01-01', grade => '4', medical_info => {}, emergency_contact => { name => 'P', phone => '555' } } );
    $kid{$key} = { name => $name, booking => book_child( $tdb, $family_session, $family_offer, $payer->id, $child->id ) };
}

my $other_slug   = 'dh_other';
my $other_tenant = Registry::DAO::Tenant->provision( $db, { name => 'DH Other', slug => $other_slug, users => [] } );
accept_solo( $db, $other_tenant );
my $parent_c = Registry::DAO::User->create( $db,
    { username => 'dh_o_parent', name => 'Casey Elsewhere', user_type => 'parent', email => 'c@dh-other.test' } );
$other_tenant->add_user( $db, $parent_c, 0, 'parent' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $other_slug, $parent_c->id );
my $odb = Registry::DAO->new( url => $test_db->uri, schema => $other_slug )->db;
{
    my $session = make_session( $odb, name => 'Elsewhere Week' );
    my $child   = Registry::DAO::Family->add_child( $odb, $parent_c->id,
        { child_name => 'Cy Elsewhere', birth_date => '2017-01-01', grade => '4', medical_info => {}, emergency_contact => { name => 'P', phone => '555' } } );
    book_child( $odb, $session, session_offer( $odb, $session ), $parent_c->id, $child->id );
}
my $other_host = { Host => "$other_slug.localhost" };

sub family_names_unlike ( $t, $what, @names ) {
    @names = ( 'Ada Homechild', 'Bea Otherchild', 'Cy Elsewhere', 'Bailey Otherfamily', 'Casey Elsewhere', 'Tenant Parent' )
        unless @names;
    $t->content_unlike( qr/\Q$_\E/, "$what: no $_" ) for @names;
}

subtest 'parent and student resolve the storefront at / as home' => sub {
    for my $role (qw( parent student )) {
        my $c = app_as()->app->build_controller;
        $c->req->headers->host("$slug.localhost");
        my $requester = { user => { id => $on_tenant{$role}->id }, role => $role, tenant => $slug };
        my $home = $c->home_for($requester);
        is $home && $home->slug, 'tenant-storefront', "$role: home is tenant-storefront";
        is $c->home_url($requester), '/', "$role: at /";
    }
};

subtest 'parent home shows every family panel' => sub {
    my $t = app_as($parent_a);
    tenant_get( $t, '/' )->status_is(200)
      ->element_exists( '[data-home="tenant-storefront"]', 'the family home' )
      ->element_exists( '#shell-nav [data-menu-entry]', "with the family's menu in the shell" )
      ->element_exists_not( '#home-menu', 'and no second menu in the page' )
      ->element_exists( '#program-catalog', 'above the listing' );
    is_deeply menu_hrefs($t), \@PARENT_MENU, 'parent: exactly the listed entries, in order';
    is_deeply panel_urls($t), \@FAMILY_PANELS, 'parent: bookings, events, attendance, waitlist and messages';
    $t->element_exists( 'a[href="/messages"]', 'the messages panel links /messages' );

    for my $url (@FAMILY_PANELS) {
        tenant_get( $t, $url, 'HX-Request' => 'true' )->status_is( 200, "$url answers" )
          ->content_unlike( qr/<html|<head/i, "$url: a fragment, without the layout" );
    }
    tenant_get( $t, '/parent/dashboard/bookings', 'HX-Request' => 'true' )
      ->content_like( qr/Ada Homechild/, "the bookings panel lists the family's child" )
      ->content_like( qr/Clay Week/,     'and the booking' )
      ->element_exists( qq{a[href="/entitlement-change?entitlement_id=@{[ $kid{a}{booking}->id ]}"]}, 'with Transfer on its row' )
      ->element_exists( qq{a[href="/entitlement-refund?entitlement_id=@{[ $kid{a}{booking}->id ]}"]}, 'and Drop' );

    # /waitlist/status stays a route: a fragment for HX-Request, the full page without, never a redirect.
    tenant_get( $t, '/waitlist/status', 'HX-Request' => 'true' )->status_is( 200, '/waitlist/status is no redirect' )
      ->content_unlike( qr/<html/i, 'and answers HX-Request with a fragment' );
    ok !$t->tx->res->headers->location, 'sending nobody anywhere';
    tenant_get( $t, '/waitlist/status' )->status_is( 200, 'its full page still answers' )->content_like( qr/<html/i );

    for my $url ( @PARENT_MENU, '/messages' ) {
        my $p = app_as($parent_a);
        tenant_get( $p, $url );
        cmp_ok $p->tx->res->code, '<', 400, "parent: $url answers below 400 (@{[ $p->tx->res->code ]})";
    }
};

subtest 'student home menu is exact' => sub {
    my $t = app_as( $on_tenant{student} );
    tenant_get( $t, '/' )->status_is(200)->element_exists('[data-home="tenant-storefront"]');
    is_deeply menu_hrefs($t), \@STUDENT_MENU, 'student: exactly the entries that admit students, in order';
    for my $url (@STUDENT_MENU) {
        my $s = app_as( $on_tenant{student} );
        tenant_get( $s, $url );
        cmp_ok $s->tx->res->code, '<', 400, "student: $url answers below 400 (@{[ $s->tx->res->code ]})";
    }
};

subtest 'anonymous sees no family panel' => sub {
    my $t = app_as();
    tenant_get( $t, '/' )->status_is( 200, 'the storefront renders as today' )
      ->element_exists( '#program-catalog', 'with its listing' )
      ->element_exists_not( '[data-home="tenant-storefront"]', 'and no family home' )
      ->element_exists_not( '#home-menu', 'no menu' )
      ->element_exists_not( '[data-home-panel]', 'no panel' )
      ->content_unlike( $FAMILY_HX, 'no hx-get to a family panel' );
    family_names_unlike( $t, 'anonymous' );
};

subtest 'admin sees no family panels' => sub {
    for my $user ( $morgan, $sam ) {
        my $t = app_as($user);
        tenant_get( $t, '/' )->status_is(200)
          ->element_exists( '#program-catalog', 'the listing' )
          ->element_exists_not( '[data-home-panel]', 'and no family panel' )
          ->element_exists_not( '#home-menu', 'no family menu' )
          ->content_unlike( $FAMILY_HX, 'no hx-get to a family panel' );
        family_names_unlike( $t, $user->username );
    }
};

subtest 'parent dashboard redirects home' => sub {
    my $t = app_as($parent_a);
    tenant_get( $t, '/parent/dashboard' )->status_is( 302, 'the old dashboard redirects' )
      ->header_is( Location => '/', 'to the family home' );
    app_as()->get_ok( '/parent/dashboard' => $tenant_host )->status_is( 302, 'anonymous is sent to sign in' )
      ->header_like( Location => qr{/auth/login\z} );
};

subtest 'bookings fragment refuses non-family' => sub {
    my $anon = app_as();
    tenant_get( $anon, '/parent/dashboard/bookings', 'HX-Request' => 'true' )->status_is( 302, 'anonymous is sent to sign in' )
      ->header_like( Location => qr{/auth/login\z} );
    family_names_unlike( $anon, 'anonymous' );
    for my $user ( $morgan, $sam ) {
        my $t = app_as($user);
        tenant_get( $t, '/parent/dashboard/bookings', 'HX-Request' => 'true' )->status_is( 403, $user->username . ' is refused' );
        family_names_unlike( $t, $user->username );
        $t->content_unlike( qr/Clay Week/, $user->username . ': no booking' );
    }
};

subtest 'bookings stay with their family' => sub {
    my $a = app_as($parent_a);
    tenant_get( $a, '/parent/dashboard/bookings', 'HX-Request' => 'true' )->status_is(200)
      ->content_like( qr/Ada Homechild/, "parent A sees their own child" );
    family_names_unlike( $a, 'parent A', 'Bea Otherchild', 'Cy Elsewhere' );
    $a->element_exists_not( qq{[data-booking="@{[ $kid{b}{booking}->id ]}"]}, "and not B's booking" );

    my $b = app_as($parent_b);
    tenant_get( $b, '/parent/dashboard/bookings', 'HX-Request' => 'true' )->status_is(200)
      ->content_like( qr/Bea Otherchild/, 'parent B sees their own child' );
    family_names_unlike( $b, 'parent B', 'Ada Homechild', 'Cy Elsewhere' );

    my $c = app_as($parent_c);
    $c->get_ok( '/parent/dashboard/bookings' => { %$other_host, 'HX-Request' => 'true' } )->status_is(200)
      ->content_like( qr/Cy Elsewhere/, "the other tenant's parent sees their own child" );
    family_names_unlike( $c, 'parent C', 'Ada Homechild', 'Bea Otherchild' );
};

subtest 'booking actions refuse other families' => sub {
    my $theirs = $kid{b}{booking}->id;
    my $requests = sub { $tdb->query( 'SELECT count(*) FROM entitlement_requests WHERE entitlement_id = ?', $theirs )->array->[0] };
    my $state    = sub { $tdb->query( 'SELECT state FROM entitlements WHERE id = ?', $theirs )->array->[0] };
    my ( $before_requests, $before_state ) = ( $requests->(), $state->() );

    for my $action ( [ 'entitlement-refund', 'refund_entitlement_id' ], [ 'entitlement-change', 'change_entitlement_id' ] ) {
        my ( $wf, $key ) = @$action;
        my $t = app_as($parent_a);
        tenant_get( $t, "/$wf?entitlement_id=$theirs" );
        cmp_ok $t->tx->res->code, '<', 500, "$wf on B's booking answers without an error";
        my $run = Registry::DAO::Workflow->find( $tdb, { slug => $wf } )->latest_run($tdb);
        isnt $run && $run->data->{$key}, $theirs, "$wf: the run is not positioned on B's booking";
        family_names_unlike( $t, "$wf as parent A", 'Bea Otherchild' );
    }

    # A pay link is Stripe's, read for the asker's own past-due invoices only.
    my $owed = instalment_checkout( $tdb, parent => $parent_b->id, slug => $slug );
    $owed->{entitlement}->mark_past_due( $tdb, 'in_dh_b_owed' );
    is_deeply Registry::DAO::Family->past_due_invoice_ids( $tdb, $parent_a->id ), [], "B's invoice is never asked for on A's behalf";
    my $t = app_as($parent_a);
    tenant_get( $t, "/parent/dashboard/bookings?entitlement_id=$theirs&invoice_id=in_dh_b_owed", 'HX-Request' => 'true' )->status_is(200)
      ->content_unlike( qr/payment has been missed|in_dh_b_owed/, "A's panel shows nothing of B's missed payment" );
    family_names_unlike( $t, 'parent A', 'Bea Otherchild', 'Instalment child' );

    is $requests->(), $before_requests, "no request was opened on B's booking";
    is $state->(),    $before_state,    "and B's booking is unchanged";
};

subtest 'bookings render without stripe' => sub {
    my $owed = instalment_checkout( $tdb, parent => $parent_a->id, slug => $slug );
    $owed->{entitlement}->mark_past_due( $tdb, 'in_dh_a_owed' );
    local $Registry::Controller::ParentDashboard::PAY_LINK_WAIT = 1;

    {
        # No Stripe at all: the client cannot be built.
        local $ENV{STRIPE_SECRET_KEY};
        my $t = app_as($parent_a);
        tenant_get( $t, '/parent/dashboard/bookings', 'HX-Request' => 'true' )->status_is( 200, 'renders without a Stripe key' )
          ->content_like( qr/payment has been missed/, 'the missed payment is shown' )
          ->content_unlike( qr/Pay now/, 'without "Pay now"' )
          ->content_like( qr/pay link in the email/, 'pointing at the email' );
    }

    # A connected account Stripe cannot be asked about from here: the lookup fails or outlasts the wait.
    $db->query( q{UPDATE registry.tenants SET stripe_connect_account_id = 'acct_dhunreachable' WHERE slug = ?}, $slug );
    my $t = app_as($parent_a);
    tenant_get( $t, '/parent/dashboard/bookings', 'HX-Request' => 'true' )->status_is( 200, 'renders with Stripe unreachable' )
      ->content_like( qr/payment has been missed/, 'the missed payment is shown' )
      ->content_unlike( qr/Pay now/, 'without "Pay now"' );
    $db->query( q{UPDATE registry.tenants SET stripe_connect_account_id = NULL WHERE slug = ?}, $slug );
};

subtest 'a platform parent lands on a family home that answers' => sub {
    # On the platform host / serves registry-storefront, so the platform's tenant-storefront home
    # (registry's row, which new tenants copy) is not at /: home_url names its own slug.
    my $c = app_as()->app->build_controller;
    $c->req->headers->host('localhost');
    my $requester = { user => { id => $member{parent}->id }, role => 'parent', tenant => 'registry' };
    my $home = $c->home_for($requester);
    is $home && $home->slug, 'tenant-storefront', 'the platform parent resolves tenant-storefront';
    my $url = $c->home_url($requester);
    is $url, '/tenant-storefront', 'at its own slug, not /, which serves registry-storefront';

    my $t = app_as( $member{parent} );
    $t->get_ok($url);
    cmp_ok $t->tx->res->code, '<', 400, "$url answers below 400 (@{[ $t->tx->res->code ]})";
    $t->element_exists( '[data-home="tenant-storefront"]', 'the family home' );
    is_deeply panel_urls($t), \@FAMILY_PANELS, 'with every family panel';
};

subtest "the shell's brand link resolves a family member's home" => sub {
    # A family member's brand link in the shell's bar goes where their home is, not to a literal /.
    my %cases = (
        'a platform parent' => [ 'localhost',       $member{parent}, '/tenant-storefront' ],
        "a tenant's parent" => [ "$slug.localhost", $parent_a,       '/' ],
    );
    for my $who ( sort keys %cases ) {
        my ( $host, $user, $home ) = $cases{$who}->@*;
        my $c = app_as()->app->build_controller;
        $c->req->headers->host($host);
        $c->stash( current_user => { id => $user->id, name => $user->name, role => 'parent' } );
        my $html = $c->render_to_string( template => 'layouts/app' );
        my $link = Mojo::DOM->new("$html")->at('.shell-bar a.shell-brand');
        is $link && $link->attr('href'), $home, "$who: the brand links $home";
    }
};

# Every first step in $sdb's schema with metadata, as slug => the validator's complaint ('' when
# valid). A first step's metadata is its home and the background flag (Workflow->background), so
# all of it but that flag is validated: a misspelled top-level key (hom_for) fails rather than
# being sliced away or leaving its row unselected.
sub stored_homes ($sdb) {
    my $rows = $sdb->query( q{
        SELECT slug, metadata FROM (
            SELECT w.slug, CASE WHEN jsonb_typeof(s.metadata) = 'object' THEN s.metadata - 'background'
                                ELSE s.metadata END AS metadata
              FROM workflows w
              JOIN workflow_steps s ON s.workflow_id = w.id AND s.slug = w.first_step
        ) first_steps
         WHERE coalesce(metadata, '{}'::jsonb) <> '{}'::jsonb
         ORDER BY slug
    } )->expand->hashes;
    return { map {
        my $row = $_;
        ( $row->{slug} => eval { Registry::DAO::Workflow->validate_home( $sdb, $row->{metadata} ); 1 } ? '' : "$@" )
    } @$rows };
}

subtest 'every shipped home passes the home validator in every schema' => sub {
    # The shipped homes reach the database through YAML import and migrations, never through
    # set_home, so the same validator is run over what they stored, schema by schema.
    my @schemas = ( 'registry', $db->query(q{SELECT slug FROM registry.tenants WHERE slug != 'registry' ORDER BY slug})->arrays->map( sub { $_->[0] } )->to_array->@* );
    my %seen;
    for my $schema (@schemas) {
        my $sdb   = Registry::DAO->new( url => $test_db->uri, schema => $schema )->db;
        my $homes = stored_homes($sdb);
        is $homes->{$_}, '', "$schema: $_ is a valid home" for sort keys %$homes;
        $seen{$schema} = [ sort keys %$homes ] if %$homes;
    }
    is_deeply \%seen, {
        registry    => [qw( admin-dashboard platform-dashboard tenant-storefront )],
        $slug       => [qw( admin-dashboard tenant-storefront )],
        $other_slug => [qw( admin-dashboard tenant-storefront )],
    }, 'the shipped homes are exactly these, in registry and each provisioned tenant';
};

subtest 'a misspelled top-level home key fails the shipped-home check' => sub {
    my $sdb = Registry::DAO->new( url => $test_db->uri, schema => $slug )->db;
    my $tx  = $sdb->begin;    # rolled back when it leaves scope
    my $id  = $sdb->query( q{INSERT INTO workflows (name, slug, description, first_step, roles, authored_by)
                             VALUES ('Typo home', 'typo-home', 'fixture', 'landing', '{admin}', 'registry') RETURNING id} )->array->[0];
    $sdb->query( q{INSERT INTO workflow_steps (workflow_id, slug, description, class, metadata)
                   VALUES (?, 'landing', 'x', 'Registry::DAO::WorkflowStep', ?::jsonb)}, $id,
        '{"hom_for": ["admin"], "home_rank": 5, "menu": []}' );
    my $homes = stored_homes($sdb);
    ok exists $homes->{'typo-home'}, 'the row is checked, not skipped';
    like $homes->{'typo-home'}, qr/home takes no key: hom_for/, 'and fails on the misspelled key';

    $sdb->query( q{UPDATE workflow_steps SET metadata = '{"hom_for": ["admin"]}' WHERE workflow_id = ?}, $id );
    like stored_homes($sdb)->{'typo-home'}, qr/home takes no key: hom_for/, 'even with no correctly spelled key beside it';
};

done_testing;
