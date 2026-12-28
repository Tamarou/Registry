#!/usr/bin/env perl
# ABOUTME: layouts/app, the page shell: its merged head, the bar (brand to the viewer's home, Menu or Sign in), the footer,
# ABOUTME: and a menu equal to the viewer's home menu filtered by the run gate, escaped, marked current once, never cached.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use DBI;
use Mojo::File qw( tempdir tempfile );
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows own_run_right );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $platform = Registry::DAO::Tenant->platform($db);
my $alex     = $platform->primary_user($db);

# A tenant holding Solo, with an admin, a staff member and a parent.
my $slug   = 'al_tenant';
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'AL Tenant', slug => $slug, users => [] } );
accept_solo( $db, $tenant );
my %on_tenant;
for my $role (qw( admin staff parent )) {
    $on_tenant{$role} = Registry::DAO::User->create( $db,
        { username => "al_$role", name => "Tenant \u$role", user_type => $role, email => "$role\@al-tenant.test" } );
    $tenant->add_user( $db, $on_tenant{$role}, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $on_tenant{$role}->id );
}
my $tdb  = Registry::DAO->new( url => $test_db->uri, schema => $slug )->db;
my %HOST = ( tenant => "$slug.localhost", platform => 'localhost' );

# One app for every subtest, so nothing a request leaves behind can hide from the next.
my $app = Test::Registry::Mojo->new('Registry')->app;

# The probe page: any one-segment path renders a page on layouts/app, so the path can be a menu
# entry's own. Query flags set the layout's stash options. Routed ahead of /:workflow. Its
# template is a file in a directory of this test's own (an inline render takes no layout).
my $probe_templates = tempdir;
$probe_templates->child('al-probe.html.ep')->spew(<<~'EP');
    % layout 'app';
    % title 'Probe page';
    % content_for head => begin
    <meta name="probe-head" content="from the page">
    % end
    % content_for javascript => begin
    <script id="probe-javascript"></script>
    % end
    <p id="probe-body">The page</p>
    EP
push $app->renderer->paths->@*, "$probe_templates";
$app->routes->get( '/:probe' => [ probe => qr/[a-z0-9][a-z0-9_-]*/ ] )->to( cb => sub ($c) {
    $c->render( template => 'al-probe',
        map { $c->param($_) ? ( $_ => 1 ) : () } qw( enable_background_effects no_container own_main ) );
} );
unshift $app->routes->children->@*, pop $app->routes->children->@*;

# Who is asking: the X-Probe-User header names a user id, stashed as the app stashes a signed-in
# user, with their role in this request's tenant.
my %by_id = map { $_->id => $_ } $alex, values %on_tenant;
$app->hook( before_dispatch => sub ($c) {
    my $user = $by_id{ $c->req->headers->header('X-Probe-User') // '' } or return;
    my $stashed = { map { $_ => $user->$_ } qw( id username name email user_type ) };
    $c->stash( current_user => $stashed );
    $stashed->{role} = $c->tenant_role // '';
} );

sub client () {
    my $t = Test::Mojo->new($app);
    $t->ua->max_redirects(0);
    return $t;
}

sub probe ( $t, $path, %opt ) {
    my %headers = ( Host => $HOST{ $opt{host} // 'tenant' } );
    $headers{'X-Probe-User'} = $opt{user}->id if $opt{user};
    $t->get_ok( $path => \%headers )->status_is( 200, "$path renders" )->element_exists( '#probe-body', 'the page' );
    return $t;
}

sub menu_hrefs ($t) { $t->tx->res->dom->find('#shell-nav a[data-menu-entry]')->map( attr => 'href' )->to_array }

# What the menu should hold for $user on $host: their home's menu from its metadata, read from the
# database, each entry the run gate admits for them, asked on a controller of its own.
sub expected_menu ( $user, $host = 'tenant' ) {
    my $c = $app->build_controller;
    $c->req->headers->host( $HOST{$host} );
    my $schema    = $host eq 'tenant' ? $slug : 'registry';
    my $role      = Registry::DAO::Tenant->role_in( $db, $schema, $user->id );
    my $requester = { user => { id => $user->id }, role => $role, tenant => $schema };
    my $home      = $c->home_for($requester) or return [];
    my $sdb  = $host eq 'tenant' ? $tdb : $db;
    my $menu = Registry::DAO::Workflow->home_of( $sdb, $home->slug )->{menu} // [];
    return [ map {"/$_->{slug}"} grep { $c->may_start_workflow( $_->{slug}, $requester ) } @$menu ];
}

# The admin home's menu as stored, to put back after a subtest edits it.
my $admin_home = Registry::DAO::Workflow->home_of( $tdb, 'admin-dashboard' );
sub restore_admin_home () { Registry::DAO::Workflow->set_home( $tdb, 'admin-dashboard', $admin_home ) }

subtest 'the layout carries the merged head' => sub {
    my $t = probe( client(), '/al-probe' );
    $t->element_exists( 'head script[src$="/js/theme.js"]',          'the blocking theme script' )
      ->element_exists( 'head link[rel="stylesheet"][href$="/css/theme.css"]', 'the tokens' )
      ->element_exists( 'head link[rel="stylesheet"][href$="/css/app.css"]',   'the components' )
      ->element_exists( 'head meta[name="csrf-token"][content]',      'the CSRF meta' )
      ->element_exists( 'head script[src$="/js/vendor/htmx.min.js"]', 'HTMX' )
      ->element_exists( 'head meta[name="probe-head"]',               "the page's head content" )
      ->element_exists( 'body > script#probe-javascript',             "the page's javascript content" )
      ->element_exists( 'body script[src$="/js/components/nav-sheet.js"]', 'the sheet script' )
      ->element_exists( 'body[data-layout="app"]',                    'data-layout names the shell' )
      ->text_like( 'head title', qr/\AProbe page - AL Tenant\z/,      'the title from the brand' )
      ->element_exists( '.shell > a.shell-skip[href="#main"]:first-child', 'a skip link first' )
      ->text_is( 'a.shell-skip', 'Skip to content' )
      ->element_exists( '.shell > header.shell-bar',                  'the bar' )
      ->element_exists( '.shell > main#main',                         'the main it skips to' )
      ->element_exists( '.shell > main.shell-main #probe-body',       'the page in the main column' )
      ->element_exists_not( '.grid-background',                       'no background effects unless asked' );

    probe( client(), '/al-probe?enable_background_effects=1&no_container=1' )
      ->element_exists( 'body > .grid-background', 'background effects when asked' )
      ->element_exists( 'body > .floating-shapes', 'with the floating shapes' )
      ->element_exists( '.shell > main#main:not(.shell-main) > #probe-body', 'no_container: a bare main, full width' );

    probe( client(), '/al-probe?own_main=1' )
      ->element_exists_not( 'main', 'own_main: the page brings its own main, the shell adds none' )
      ->element_exists( '.shell > #probe-body', 'the page sits in the shell' );
};

# The addresses of the scripts at the end of <body>, in order, without the static site's.
sub body_scripts ($t) {
    return $t->tx->res->dom->find('body > script')->map( sub ($script) {
        ( $script->attr('src') // 'inline' ) =~ s{.*(?=/js/)}{}r;
    } )->to_array;
}

subtest 'the shell loads confirm.js before nav-sheet.js' => sub {
    my $scripts = body_scripts( probe( client(), '/al-probe' ) );
    is_deeply [ grep { m{/(?:confirm|nav-sheet)\.js\z} } @$scripts ],
        [ '/js/confirm.js', '/js/components/nav-sheet.js' ], 'each once, in that order';
};

subtest 'the shell loads csrf.js then confirm.js' => sub {
    my $t = probe( client(), '/al-probe' );
    is_deeply [ body_scripts($t)->@[ 0 .. 2 ] ], [ '/js/csrf.js', '/js/confirm.js', '/js/components/nav-sheet.js' ],
        'both before nav-sheet.js';
    $t->element_exists_not( 'body > script[src$="/js/csrf.js"]:is([defer], [async])', 'csrf.js runs in its place' )
      ->get_ok('/js/csrf.js')->status_is( 200, 'csrf.js is served' )
      ->content_like( qr/htmx:configRequest/,          'HTMX requests carry the CSRF token' )
      ->content_like( qr/X-CSRF-Token/,                'in the header the CSRF hook reads' )
      ->content_like( qr/input\.name = 'csrf_token'/,  'forms get the token injected' )
      ->content_like( qr/htmx:afterSwap/,              'swapped-in forms too' );
};

subtest 'the bar for the signed in' => sub {
    my $t = probe( client(), '/al-probe', user => $on_tenant{admin} );
    $t->element_exists( 'a.shell-brand[href="/admin-dashboard"][data-brand] .brand-name', "the brand links to the admin's home" )
      ->text_is( 'a.shell-brand .brand-name', 'AL Tenant', 'naming the tenant' )
      ->element_exists( 'button.shell-menu-button[aria-controls="shell-sheet"][aria-expanded="false"]', 'the Menu button' )
      ->text_is( 'button.shell-menu-button', 'Menu' )
      ->element_exists( 'button.shell-menu-button[hidden]', 'hidden until the sheet script shows it' )
      ->element_exists( 'header.shell-bar > div#shell-nav.shell-nav > nav[aria-label="Main"]', 'the menu is navigation in the bar' )
      ->element_exists_not( 'dialog nav, [role="dialog"] nav', 'in no dialog: only the open sheet holds it' )
      ->element_exists( 'header.shell-bar > dialog#shell-sheet.shell-sheet[aria-label="Menu"]:not([open])', 'the sheet, shut' )
      ->element_exists( 'dialog#shell-sheet > button.shell-sheet-close[type="button"]:first-child', 'with a Close button' )
      ->text_is( 'dialog#shell-sheet > button.shell-sheet-close', 'Close' )
      ->element_exists_not( 'a[href="/auth/login"]', 'no Sign in' );

    probe( client(), '/al-probe', user => $on_tenant{parent} )
      ->element_exists( 'a.shell-brand[href="/"]', "the brand links to the family's home, the storefront at /" );
};

subtest 'the menu is the home menu the gate admits' => sub {
    for my $role (qw( admin staff parent )) {
        my $t = probe( client(), '/al-probe', user => $on_tenant{$role} );
        my $expected = expected_menu( $on_tenant{$role} );
        ok scalar @$expected, "$role: their home lists entries the gate admits";
        is_deeply menu_hrefs($t), $expected, "$role: the menu is their home's menu, filtered by the gate, in order";
        $t->element_exists( "#shell-nav details.shell-group > summary", "$role: entries sit in groups" );
    }
    my $t = probe( client(), '/al-probe', host => 'platform', user => $alex );
    is_deeply menu_hrefs($t), expected_menu( $alex, 'platform' ), "the platform admin: the platform home's menu";
    $t->element_exists( 'a.shell-brand[href="/platform-dashboard"]', 'and the brand links to it' );
};

subtest 'menu hides refused entries' => sub {
    my $staff = probe( client(), '/al-probe', user => $on_tenant{staff} );
    my %shown = map { $_ => 1 } menu_hrefs($staff)->@*;
    my @admin_only = grep { !$shown{"/$_->{slug}"} } $admin_home->{menu}->@*;
    ok scalar @admin_only, "the staff home's metadata lists entries the gate refuses staff";
    for my $entry (@admin_only) {
        my $c = $app->build_controller;
        $c->req->headers->host( $HOST{tenant} );
        ok !$c->may_start_workflow( $entry->{slug},
            { user => { id => $on_tenant{staff}->id }, role => 'staff', tenant => $slug } ),
            "the gate refuses staff $entry->{slug}";
        $staff->element_exists_not( qq{a[href="/$entry->{slug}"]}, "staff are not shown $entry->{slug}" );
    }

    # The tenant's own workflow, run right held: shown until the tenant disables it. (A registry
    # copy's disabled_at follows its run right, which every request reconciles, so the fixture is
    # one the tenant authored.)
    my $own = Registry::DAO::Workflow->create( $tdb, {
        slug => 'al-own-task', name => 'Own task', description => 'x', roles => ['admin'], authored_by => $slug } );
    $own->add_step( $tdb, { slug => 'index', description => 'x', class => 'Registry::DAO::WorkflowSteps::Home' } );
    own_run_right( $tdb, $own );
    Registry::DAO::Workflow->set_home( $tdb, 'admin-dashboard', {
        %$admin_home,
        menu => [ $admin_home->{menu}->@*, { slug => 'al-own-task', label => 'Own task', group => 'Today' } ],
    } );
    probe( client(), '/al-probe', user => $on_tenant{admin} )
      ->element_exists( 'a.shell-link[href="/al-own-task"]', "the tenant's own workflow is shown while enabled" );

    # Then disabled, and an entry naming a slug this tenant lacks (written past set_home, as a
    # hand edit of the row would be).
    $tdb->update( 'workflows', { disabled_at => \'now()' }, { slug => 'al-own-task' } );
    $tdb->query( q{
        UPDATE workflow_steps s
           SET metadata = jsonb_set( s.metadata, '{menu}', (s.metadata -> 'menu') || ?::jsonb )
          FROM workflows w
         WHERE w.id = s.workflow_id AND s.slug = w.first_step AND w.slug = 'admin-dashboard'
    }, { json => [ { slug => 'al-no-such-workflow', label => 'Nowhere', group => 'Today' } ] } );

    my $admin = probe( client(), '/al-probe', user => $on_tenant{admin} );
    $admin->element_exists_not( 'a[href="/al-no-such-workflow"]', 'an entry naming no workflow here is not shown' )
          ->element_exists_not( 'a[href="/al-own-task"]', 'a disabled workflow is not shown' )
          ->element_exists( 'a.shell-link[href="/program-setup"]', 'the rest still are' );
    is_deeply menu_hrefs($admin), expected_menu( $on_tenant{admin} ), 'the menu still equals the gated home menu';

    restore_admin_home();
};

subtest 'menu labels are escaped' => sub {
    my $label = '<img src=x onerror=alert(1)>';
    Registry::DAO::Workflow->set_home( $tdb, 'admin-dashboard', {
        %$admin_home,
        menu => [ { slug => 'program-setup', label => $label, group => '<b onmouseover=alert(2)>Group</b>' } ],
    } );
    my $t = probe( client(), '/al-probe', user => $on_tenant{admin} );
    $t->element_exists_not( 'img[onerror]', 'no element from the label' )
      ->element_exists_not( 'b[onmouseover]', 'nor from the group' )
      ->content_like( qr/\Q&lt;img src=x onerror=alert(1)&gt;\E/, 'the label is shown as text' )
      ->text_is( 'a.shell-link[href="/program-setup"]', $label, 'as the entry reads it' )
      ->text_is( '#shell-nav summary', '<b onmouseover=alert(2)>Group</b>', 'the group too' );
    restore_admin_home();
};

subtest 'menu does not leak between requests' => sub {
    my $admin = probe( client(), '/al-probe', user => $on_tenant{admin} );
    my %admin_sees = map { $_ => 1 } menu_hrefs($admin)->@*;
    my $staff = probe( client(), '/al-probe', user => $on_tenant{staff} );
    my $staff_menu = menu_hrefs($staff);
    is_deeply $staff_menu, expected_menu( $on_tenant{staff} ), 'the staff page, after the admin page in one app, has the staff menu';
    my @admin_only = grep { my $h = $_; !grep { $_ eq $h } @$staff_menu } sort keys %admin_sees;
    ok scalar @admin_only, 'the admin saw entries staff may not start';
    $staff->element_exists_not( qq{a[href="$_"]}, "the staff page does not show $_" ) for @admin_only;

    probe( client(), '/al-probe' )->element_exists_not( '#shell-sheet', 'nor does an anonymous page after them' );
};

subtest 'anonymous gets no menu' => sub {
    my $t = probe( client(), '/al-probe' );
    $t->element_exists( 'a.shell-brand[href="/"]', 'the brand links to /' )
      ->element_exists( 'header.shell-bar a.shell-link[href="/auth/login"]', 'a Sign in link' )
      ->text_is( 'header.shell-bar a[href="/auth/login"]', 'Sign in' )
      ->element_exists_not( '.shell-menu-button', 'no Menu button' )
      ->element_exists_not( '#shell-sheet', 'no sheet' )
      ->element_exists_not( '[data-menu-entry]', 'no menu entries' );
    $t->content_unlike( qr/>\s*Menu\s*</, 'no Menu anywhere' );
};

subtest 'failed sign-in on the shell' => sub {
    my $t = Test::Registry::Mojo->new($app);
    $t->ua->max_redirects(0);
    my %h = ( Host => $HOST{tenant} );
    $t->get_ok( '/auth/login' => \%h )->status_is(200)
      ->element_exists( 'body[data-layout="app"] .shell > main.shell-main form[action="/auth/magic/request"]',
          'the sign-in page is on the shell' )
      ->text_is( 'main h1', 'Sign In', 'naming itself' );

    # Sign-in is passwordless: the wrong credential is a link that is no link. A failure is
    # answered with the page saying so (200, not a redirect), as sign-in-lands-on-home.t pins.
    $t->post_ok( '/auth/magic/not-a-real-token/complete' => \%h )->status_is( 200, 'the failure keeps its status' )
      ->header_is( Location => undef, 'and is not redirected' )
      ->element_exists( 'body[data-layout="app"] .shell > main.shell-main', 'the failure renders on the shell' )
      ->content_like( qr/This link is invalid/, 'saying the link is invalid' )
      ->element_exists( 'header.shell-bar a.shell-link[href="/auth/login"]', 'the bar offers Sign in' )
      ->element_exists_not( '.shell-menu-button', 'no Menu button' )
      ->element_exists_not( '#shell-sheet', 'no sheet' )
      ->element_exists_not( '[data-menu-entry]', 'no menu entries' );
};

subtest 'error page survives a failing brand lookup' => sub {
    # A page that dies after taking the database down with it: from then on this request's
    # database handle errors, so the shell's brand and home lookups fail inside the error page.
    my $dao_helper = $app->renderer->get_helper('dao');
    $app->helper( dao => sub ( $c, @args ) {
        die "the database is down\n" if $c->stash('al.db_down');
        return $c->$dao_helper(@args);
    } );
    $app->routes->get('/al-fail/now')->to( cb => sub ($c) {
        $c->stash( 'al.db_down' => 1 );
        die "the page failed\n";
    } );
    unshift $app->routes->children->@*, pop $app->routes->children->@*;

    my $mode = $app->mode;
    for my $as ( [ 'anonymous' => undef ], [ 'signed in' => $on_tenant{admin} ] ) {
        my ( $who, $user ) = @$as;
        for my $in (qw( development production )) {
            $app->mode($in);
            my %headers = ( Host => $HOST{tenant} );
            $headers{'X-Probe-User'} = $user->id if $user;
            my $t = client();
            $t->get_ok( '/al-fail/now' => \%headers )->status_is( 500, "$who, $in: a 500" )
              ->element_exists( 'body[data-layout="app"] .shell > header.shell-bar', "$who, $in: the error page is on the shell" )
              ->element_exists( 'header.shell-bar a.shell-brand .brand-name', "$who, $in: with a brand" )
              ->element_exists( 'main.shell-main .error-page', "$who, $in: and the error page in the main column" )
              ->text_is( 'main h1', $in eq 'production' ? 'Something went wrong' : 'Error', "$who, $in: naming itself" );
            $t->element_exists( '#shell-nav button[form=sign-out]', "$who, $in: and Sign out" ) if $user;
            $t->element_exists( 'main .error-page a.btn.btn-primary[href="/"]', "$who, $in: its link home falls back to /" )
                if $in eq 'production';
        }
    }
    $app->mode($mode);
};

subtest 'one aria-current' => sub {
    my $t = probe( client(), '/program-setup', user => $on_tenant{admin} );
    is $t->tx->res->dom->find('[aria-current="page"]')->size, 1, 'one entry is current on its own page';
    $t->element_exists( 'a.shell-link[href="/program-setup"][aria-current="page"]', 'the entry for this page' );

    probe( client(), '/al-probe', user => $on_tenant{admin} )
      ->element_exists_not( '[aria-current]', 'none on a page the menu does not list' );

    # The same slug listed twice, in two groups: still one current entry.
    Registry::DAO::Workflow->set_home( $tdb, 'admin-dashboard', {
        %$admin_home,
        menu => [
            { slug => 'program-setup', label => 'Setup',       group => 'Programs' },
            { slug => 'program-setup', label => 'Setup again', group => 'Again' },
        ],
    } );
    $t = probe( client(), '/program-setup', user => $on_tenant{admin} );
    is $t->tx->res->dom->find('a.shell-link[href="/program-setup"]')->size, 2, 'both entries are listed';
    is $t->tx->res->dom->find('[aria-current="page"]')->size, 1, 'only the first is current';
    restore_admin_home();
};

subtest 'a group listed twice renders once' => sub {
    # Groups gather their entries by name, in the order each name is first seen.
    Registry::DAO::Workflow->set_home( $tdb, 'admin-dashboard', {
        %$admin_home,
        menu => [
            { slug => 'program-setup',       label => 'Setup',     group => 'Programs' },
            { slug => 'location-management', label => 'Locations', group => 'Places' },
            { slug => 'admin-dashboard',     label => 'Home' },
            { slug => 'program-creation',    label => 'Create',    group => 'Programs' },
            { slug => 'user-creation',       label => 'People' },
        ],
    } );
    my $t   = probe( client(), '/al-probe', user => $on_tenant{admin} );
    my $nav = $t->tx->res->dom->at('nav[aria-label="Main"]');
    is_deeply $nav->find('details.shell-group > summary')->map('text')->to_array, [ 'Programs', 'Places', 'Account' ],
        'one <details> per group, in first-seen order, and the shell\'s own last';
    is_deeply $nav->find('details.shell-group')->first->find('a')->map( attr => 'href' )->to_array,
        [ '/program-setup', '/program-creation' ], 'holding every entry of its group, in order';
    is_deeply $nav->children('ul')->map( sub { $_->find('a')->map( attr => 'href' )->to_array } )->to_array,
        [ [ '/admin-dashboard', '/user-creation' ] ], 'and the ungrouped entries in one list';
    restore_admin_home();
};

subtest 'one lookup per menu entry' => sub {
    # Every statement the database is sent while the admin's page renders, through DBI's own trace.
    my $trace = tempfile;
    DBI->trace( 'SQL', "$trace" );
    probe( client(), '/al-probe', user => $on_tenant{admin} );
    DBI->trace(0);
    my @statements = split /^(?=EXECUTE )/m, $trace->slurp;
    my @background = grep {/metadata\s*->\s*'background'/} @statements;
    ok scalar @background, 'the gate asks whether each workflow is background';
    is_deeply [ grep { !/FROM\s+workflows\s+w\b/ } @background ], [],
        'in the query that finds the workflow, never one of its own';
    my %slugs = map { $_->{slug} => 1 } $admin_home->{menu}->@*;
    ok @background <= keys(%slugs) + 1, 'at most one lookup per menu entry and the home ('
        . scalar(@background) . ' for ' . scalar( keys %slugs ) . ' entries)';
};

subtest 'the footer on tenant hosts only' => sub {
    probe( client(), '/al-probe' )->text_like( '.shell > footer.shell-footer', qr/\APowered by Registry\z/, 'a tenant host: Powered by Registry' );
    probe( client(), '/al-probe', host => 'platform' )
      ->element_exists_not( 'footer', "the platform's host: no footer line" )
      ->content_unlike( qr/Powered by Registry/ );
};

done_testing;
