#!/usr/bin/env perl
# ABOUTME: The default homes render their listed menus, each entry the run gate admits and no other, for their own roles only.
# ABOUTME: platform-dashboard for the platform admin; admin-dashboard for a tenant's admin and staff, with its panels, Settings and messages.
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
use Test::Registry::Sessions qw( make_session );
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
# pages, then the platform's own people and payments pages.
my @PLATFORM_MENU = qw(
    /platform-tenants /platform-revenue /platform-usage /platform-runbook /platform-settings
    /user-creation /offer-publishing
);
my %NEEDS_OPERATOR = map { $_ => 1 } qw( /platform-revenue /platform-usage );

# The tenant-admin pages the platform admin reaches from the home's Settings panel and messages link.
my @SETTINGS_LINKS = qw( /admin/domains /admin/connections /admin/brand );

# The admin and staff home's menu, listed here rather than read from its metadata (D8): the
# admin task workflows a tenant runs, in order. Staff see those whose rows admit staff.
my @ADMIN_MENU = qw(
    /in-studio-day-view /makeup-booking /program-setup /in-studio-class-setup /in-studio-schedule
    /location-management /user-creation /offer-publishing /entitlement-decision /template-editor
);
my @STAFF_MENU = qw( /in-studio-day-view /makeup-booking /program-setup /location-management /user-creation );
my %STAFF_SEES = map { $_ => 1 } @STAFF_MENU;
my @HIDDEN_FROM_STAFF = grep { !$STAFF_SEES{$_} } @ADMIN_MENU;

# The home's panels, each the fragment route that serves it, and the ones only money-seers get.
my @ADMIN_PANELS = map {"/admin/dashboard/$_"}
    qw( pending_requests program_overview todays_events waitlist_management recent_notifications outstanding_instalments messages );
my @ADMIN_ONLY_PANELS = ('/admin/dashboard/outstanding_instalments');
my @STAFF_PANELS = grep { my $p = $_; !grep { $_ eq $p } @ADMIN_ONLY_PANELS } @ADMIN_PANELS;

# Settings by the guard on each route: staff reach connected apps and nothing else.
my @ADMIN_SETTINGS = qw( /admin/domains /admin/connections /admin/brand );
my @STAFF_SETTINGS = qw( /admin/connections );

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
      ->element_exists( '#home-menu', 'with the shared home menu' );
    is_deeply menu_hrefs($t), \@ADMIN_MENU, 'admin: exactly the listed entries, in order';
    is_deeply panel_urls($t), \@ADMIN_PANELS, 'admin: every panel';
    is_deeply settings_hrefs($t), \@ADMIN_SETTINGS, 'admin: domains, connected apps and brand';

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
    for my $url (qw( /admin/domains /admin/brand )) {
        $t->element_exists_not( qq{a[href="$url"]}, "no $url link anywhere on the staff home" );
    }
    $t->element_exists_not( qq{[hx-get="$_"]}, "no $_ panel" ) for @ADMIN_ONLY_PANELS;
    for my $url ( @ADMIN_ONLY_PANELS, qw( /admin/domains /admin/brand ) ) {
        tenant_get( $t, $url, 'HX-Request' => 'true' )->status_is( 403, "$url refuses staff asked directly" );
    }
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

done_testing;
