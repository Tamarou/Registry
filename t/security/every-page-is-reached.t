#!/usr/bin/env perl
# ABOUTME: No orphan pages: every page in the route table and every workflow is reached from a home (its menu, its panels,
# ABOUTME: a continuation a menu page offers) for a role that may use it, or is not a page, or is an exception with a reason.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Mojo::URL;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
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

# ---- Who looks: every audience, each on the host it signs in on ----

my $platform = Registry::DAO::Tenant->platform($db);
my $alex     = $platform->primary_user($db);

my $slug   = 'orphan_tenant';
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Orphan Tenant', slug => $slug, users => [] } );
accept_solo( $db, $tenant );
my %on_tenant;
for my $role (qw( admin staff parent student )) {
    $on_tenant{$role} = Registry::DAO::User->create( $db,
        { username => "orph_$role", name => "Tenant \u$role", user_type => $role, email => "$role\@orphan-tenant.test" } );
    $tenant->add_user( $db, $on_tenant{$role}, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $on_tenant{$role}->id );
}

my $PLATFORM_HOST = 'localhost';
my $TENANT_HOST   = "$slug.localhost";
my @AUDIENCES = (
    [ 'platform admin',   $alex,                $PLATFORM_HOST ],
    [ 'tenant admin',     $on_tenant{admin},    $TENANT_HOST ],
    [ 'tenant staff',     $on_tenant{staff},    $TENANT_HOST ],
    [ 'tenant parent',    $on_tenant{parent},   $TENANT_HOST ],
    [ 'tenant student',   $on_tenant{student},  $TENANT_HOST ],
    [ 'visitor, platform', undef,               $PLATFORM_HOST ],
    [ 'visitor, tenant',  undef,                $TENANT_HOST ],
);

# ---- Pages no home reaches, each with its reason ----
# A path here must be in the inventory and must still be unreached: an entry that names nothing,
# or a page a home has since come to link, fails, so the list can only stay true.
my %EXCEPTION = (
    # Endpoints, not pages: a client or a redirect arrives here, never a person following a link.
    '/mcp'             => 'the MCP endpoint for connected apps; answers a bearer token, not a browser',
    '/oauth/authorize' => "a connected app's OAuth client sends the person here to grant it access",

    # Pages a step of a journey sends you to, not a home.
    '/auth/register-passkey' => 'where an invite or sign-in lands a person with no passkey yet, and signup\'s last step links it',
    '/auth/magic-link-sent'  => 'where the sign-in form sends you once it has mailed your link',
    '/terms'                 => 'linked from every form that asks you to agree to it (signup review, checkout, in-studio offer)',
);

# Pages no page links: orphans found by this check, kept visible until perigrin rules on each
# (reported with issue 01a2827b). The same drift rules hold: linking one fails until it is removed.
my %KNOWN_ORPHAN = (
    '/admin/dashboard' => 'a second address of the admin and staff home (/admin-dashboard); only program setup links it',
    '/program-location-assignment' => 'assigning a program to locations; no page links it, tests open it by address',
    '/platform-fee-refund-exception' => "the operator's fee-refund exception; no platform page links it",
    '/workflow-creation' => 'the workflow builder; no page links it',
);

# Paths under these prefixes are exceptions as a group.
my %EXCEPTION_PREFIX = (
    '/platform/jobs/' => "Minion::Admin's own pages, linked from its dashboard at /platform/jobs",
);

# ---- The inventory: the route table and the workflows ----

# Every GET route whose path names no placeholder, as its full path. A placeholder route names a
# record (/messages/:id, /teacher/attendance/:event_id) and is reached from the page listing it;
# /:workflow is inventoried below as one path per workflow.
sub static_get_paths ( $route, $prefix = '' ) {
    my $path = $prefix . ( $route->pattern->unparsed // '' );
    my @kids = @{ $route->children };
    return map { static_get_paths( $_, $path ) } @kids if @kids;
    my $via = $route->methods;
    return () if $via && !grep { $_ eq 'GET' } @$via;
    return () if $path =~ m{[:*<]};
    $path = '/' unless length $path;
    $path =~ s{(?<=.)/\z}{};
    return $path;
}

my $app = Test::Registry::Mojo->new('Registry')->app;
my %inventory = map { $_ => 'route' } map { static_get_paths($_) } @{ $app->routes->children };

# Every workflow a person may start, in the platform's schema and the tenant's: a background
# workflow (its job or endpoint starts it) is no page.
for my $schema ( 'registry', $slug ) {
    my $sdb = Registry::DAO->new( url => $test_db->uri, schema => $schema )->db;
    for my $row ( Registry::DAO::Workflow->rows_in_schema( $sdb, $schema ) ) {
        my $wf = Registry::DAO::Workflow->find( $sdb, { id => $row->{id} } );
        $inventory{"/$row->{slug}"} //= 'workflow' unless $wf->background($sdb);
    }
}
ok scalar( keys %inventory ) > 40, 'the inventory is the real route table and workflow list (' . scalar( keys %inventory ) . ' pages)';

# ---- What each audience's home reaches ----

# One signed-in client per audience, kept: each app holds its own database pool.
my %client;
sub app_as ( $who, $user ) {
    return $client{$who} //= do {
        my $t = Test::Registry::Mojo->new('Registry');
        $t->ua->max_redirects(0);
        authenticate_as( $t, $user ) if $user;
        $t;
    };
}

# A same-host path from an href, action or hx-get, without its query; undef for anything else.
sub local_path ($ref) {
    return undef unless defined $ref && length $ref;
    my $url = Mojo::URL->new($ref);
    return undef if $url->host || ( $url->scheme && $url->scheme ne 'http' && $url->scheme ne 'https' );
    my $path = $url->path->to_string;
    return undef unless $path =~ m{\A/};
    $path =~ s{(?<=.)/\z}{};
    return $path;
}

# Every same-host place the page in $t links, embeds or posts to, with the forms' continuations
# (/<slug>/<run>/callcc/<target>) as the target workflow's own path.
sub references ($t) {
    my $dom = $t->tx->res->dom;
    my @refs = (
        $dom->find('a[href]')->map( attr => 'href' )->each,
        $dom->find('[hx-get]')->map( attr => 'hx-get' )->each,
        $dom->find('form[action]')->map( attr => 'action' )->each,
    );
    my @paths = grep {defined} map { local_path($_) } @refs;
    push @paths, map { m{/callcc/([^/?#]+)} ? "/$1" : () } @paths;
    return @paths;
}

sub get_on ( $t, $host, $path, %headers ) { $t->get_ok( $path => { Host => $host, %headers } ) }

my %reached;    # path => [ audiences ]
my %menu_of;    # audience => [ menu paths ]
for my $audience (@AUDIENCES) {
    my ( $who, $user, $host ) = @$audience;
    my $t    = app_as( $who, $user );
    my $home = '/';
    if ($user) {
        my $c = $t->app->build_controller;
        $c->req->headers->host($host);
        my $tenant_slug = $host eq $PLATFORM_HOST ? 'registry' : $slug;
        my $role = $db->query( 'SELECT role FROM registry.tenant_users tu JOIN registry.tenants t ON t.id = tu.tenant_id
                                 WHERE t.slug = ? AND tu.user_id = ?', $tenant_slug, $user->id )->array;
        $home = $c->home_url( { user => { id => $user->id }, role => $role && $role->[0], tenant => $tenant_slug } );
    }
    get_on( $t, $host, $home )->status_is( 200, "$who: the home at $home renders" );
    my @menu = map { local_path($_) } $t->tx->res->dom->find('#shell-sheet a[data-menu-entry]')->map( attr => 'href' )->each;
    my @panels = map { local_path($_) } $t->tx->res->dom->find('[data-home-panel][hx-get]')->map( attr => 'hx-get' )->each;
    my @seen = ( $home, references($t) );

    # A panel's own links count as the home's: the panel is fetched into it.
    for my $panel (@panels) {
        get_on( $t, $host, $panel, 'HX-Request' => 'true' );
        push @seen, references($t) if $t->tx->res->code == 200;
    }

    # A menu page's continuations (callcc) start their workflow from the page the menu lists,
    # and return to it: the menu reaches them.
    for my $entry (@menu) {
        get_on( $t, $host, $entry );
        push @seen, map { m{/callcc/([^/?#]+)} ? "/$1" : () }
            grep {defined} map { local_path($_) } $t->tx->res->dom->find('form[action]')->map( attr => 'action' )->each;
    }
    my %once = map { $_ => 1 } @seen;

    # / is the host's storefront workflow, so reaching / reaches it under its own slug too.
    if ( $once{'/'} ) {
        my $storefront = $t->app->storefront_workflow( $db, $host eq $PLATFORM_HOST ? 'registry' : $slug );
        $once{"/$storefront"} = 1 if $storefront;
    }
    push @{ $reached{$_} }, $who for keys %once;
    $menu_of{$who} = \@menu;
}

# ---- What is left: pages, not redirects or fragments, that no audience who may use them reaches ----

my @WHO = map { $_->[0] } @AUDIENCES;

# $who's answer at $path, asked once: { code, page }, or undef for a refusal or a sign-in redirect.
my %answer;
sub answer ( $who, $path ) {
    return $answer{$who}{$path} if exists $answer{$who}{$path};
    my ($audience) = grep { $_->[0] eq $who } @AUDIENCES;
    my ( undef, $user, $host ) = @$audience;
    my $t = app_as( $who, $user );
    get_on( $t, $host, $path );
    my $res      = $t->tx->res;
    my $location = $res->headers->location // '';
    return $answer{$who}{$path} = undef
        if $res->code >= 400 || ( $res->is_redirect && $location =~ m{/auth/login} );
    return $answer{$who}{$path} = { code => $res->code, page => scalar( $res->body =~ /<html/i ) };
}

# Why $path is an orphan, or undef when it is not. $reached_by lists the audiences whose home
# reaches it; $answer_of->($who) is answer($who, $path). A page must be reached by an audience it
# is a page for: a link on the home of someone who cannot use it reaches no one who can. The
# audiences that reach it are asked first, and the first of them that gets a page settles it; the
# rest are asked only when none does.
sub orphan_reason ( $path, $kind, $reached_by, $answer_of ) {
    my %reaches = map { $_ => 1 } @$reached_by;
    my ( $usable, @users );
    for my $who ( ( grep { $reaches{$_} } @WHO ), ( grep { !$reaches{$_} } @WHO ) ) {
        my $answer = $answer_of->($who) or next;
        $usable = 1;
        # A redirect's target is inventoried itself; a fragment, JSON or a file is not a page.
        next unless $answer->{code} < 300 && $answer->{page};
        return undef if $reaches{$who};
        push @users, $who;
    }
    return "$path ($kind): no audience may use it" unless $usable;
    return undef unless @users;
    return "$path ($kind): a page for " . join( ', ', @users ) . ' that none of their homes reach';
}

# The orphans among @$paths, with what each listed path and exception prefix still covers:
# $reason_of->($path) is orphan_reason's answer for it. A prefix is used only by a path under it
# that is still unreached, so a prefix whose pages a home has come to link fails its guard.
sub sort_paths ( $paths, $reason_of ) {
    my ( @orphans, %prefix_used, %listed_reason );
    for my $path (@$paths) {
        my $reason = $reason_of->($path);
        if ( my ($prefix) = grep { index( $path, $_ ) == 0 } sort keys %EXCEPTION_PREFIX ) {
            $prefix_used{$prefix} = 1 if defined $reason;
            next;
        }
        if ( $EXCEPTION{$path} || $KNOWN_ORPHAN{$path} ) { $listed_reason{$path} = $reason; next }
        push @orphans, $reason if defined $reason;
    }
    return ( \@orphans, \%prefix_used, \%listed_reason );
}

# An answer_of for orphan_reason from a table of answers, counting the audiences it asks.
sub answers_from ( $table, $asked ) {
    return sub ($who) { push @$asked, $who; $table->{$who} };
}

subtest 'a page linked only for an audience that cannot use it is an orphan' => sub {
    my $staff_page = { 'tenant staff' => { code => 200, page => 1 } };
    like orphan_reason( '/p', 'route', ['platform admin'], answers_from( $staff_page, [] ) ), qr{a page for tenant staff that none},
        "linked only from the platform admin's home, used only by tenant staff: an orphan";
    is orphan_reason( '/p', 'route', [ 'platform admin', 'tenant staff' ], answers_from( $staff_page, [] ) ), undef,
        "linked from the staff home too: reached";
    like orphan_reason( '/p', 'route', ['tenant staff'], answers_from( {}, [] ) ), qr{no audience may use it}, 'a page nobody may use';
    is orphan_reason( '/p', 'route', [], answers_from( { 'tenant admin' => { code => 302, page => 0 } }, [] ) ), undef,
        'a redirect is not a page';
    is orphan_reason( '/p', 'route', [], answers_from( { 'tenant admin' => { code => 200, page => 0 } }, [] ) ), undef,
        'a fragment is not a page';
};

subtest 'audiences are asked lazily' => sub {
    my $page = { code => 200, page => 1 };
    my @asked;
    is orphan_reason( '/p', 'route', [ 'tenant parent', 'tenant staff' ],
        answers_from( { 'tenant staff' => $page, 'tenant parent' => $page, 'tenant admin' => $page }, \@asked ) ), undef,
        'reached by an audience that gets the page';
    is_deeply \@asked, ['tenant staff'], 'asking only the first reaching audience, which settles it';

    @asked = ();
    is orphan_reason( '/p', 'route', [ 'tenant staff', 'tenant parent' ],
        answers_from( { 'tenant parent' => $page }, \@asked ) ), undef, 'a reaching audience refused, the next one used';
    is_deeply \@asked, [ 'tenant staff', 'tenant parent' ], 'asked in turn, stopping there';

    @asked = ();
    like orphan_reason( '/p', 'route', ['tenant parent'],
        answers_from( { 'tenant admin' => $page, 'tenant staff' => $page }, \@asked ) ),
        qr{a page for tenant admin, tenant staff that none}, 'unreached by those it is a page for: an orphan';
    is_deeply \@asked, [ 'tenant parent', grep { $_ ne 'tenant parent' } @WHO ],
        'every audience asked, the reaching one first, so the reason names them all';
};

subtest 'an exception prefix counts only an unreached page' => sub {
    my ($prefix) = sort keys %EXCEPTION_PREFIX;
    my ( undef, $used ) = sort_paths( ["${prefix}reached"], sub ($path) {undef} );
    is_deeply $used, {}, 'a page under the prefix that a home reaches does not keep the prefix';
    ( undef, $used ) = sort_paths( [ "${prefix}reached", "${prefix}unreached" ],
        sub ($path) { $path =~ /unreached/ ? "$path: unreached" : undef } );
    is_deeply $used, { $prefix => 1 }, 'an unreached page under it does';
};

my ( $orphans, $prefix_used, $listed_reason ) = sort_paths( [ sort keys %inventory ], sub ($path) {
    orphan_reason( $path, $inventory{$path}, $reached{$path} // [], sub ($who) { answer( $who, $path ) } );
} );

is_deeply $orphans, [], 'every page is reached from a home of an audience that may use it, or is a listed exception'
    or diag explain $orphans;

for my $path ( sort keys %EXCEPTION, keys %KNOWN_ORPHAN ) {
    ok $inventory{$path}, "listed $path names a page in the inventory";
    ok defined $listed_reason->{$path}, "listed $path is still an orphan (a home that may use it reaches it now: drop it from the list)";
}
ok $prefix_used->{$_}, "the exception prefix $_ still covers an unreached page" for sort keys %EXCEPTION_PREFIX;

# The two pages ADR 008's amendment brought back: reached from a home panel, not a menu.
ok( ( grep { $_ eq 'tenant admin' } @{ $reached{'/program-creation'} || [] } ), 'the tenant admin reaches program creation' );
ok( !( grep { $_ eq '/program-creation' } @{ $menu_of{'tenant admin'} } ), 'from a panel, not the menu' );
ok( ( grep { $_ eq 'platform admin' } @{ $reached{'/template-editor'} || [] } ), 'the platform admin reaches the template editor' );

done_testing;
