#!/usr/bin/env perl
# ABOUTME: A page listed in Registry::Guard::%PAGE_AUTHORITY is refused whichever template handler serves it.
# ABOUTME: Every handler the renderer holds is registered with add_page_handler, bar epl and csv, which serve no page by name.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Mojo::File qw( tempdir );
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as );
use Test::Registry::MadeTheme qw( make_theme );
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::Guard;
use Registry::Theme;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
$ENV{DB_URL} = $test_db->uri;

my $LISTED = 'platform-tenants/index';
is Registry::Guard::page_authority($LISTED), 'platform_admin', "$LISTED is a listed page";

my $platform_admin = Registry::DAO::Tenant->platform($db)->primary_user($db);

my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Handler Tenant', slug => 'handlertenant', users => [] } );
my $tenant_admin = Registry::DAO::User->create( $db,
    { username => 'handler_admin', name => 'Handler Admin', user_type => 'admin', email => 'handler_admin@handler.test' } );
$tenant->add_user( $db, $tenant_admin, 1, 'admin' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $tenant->slug, $tenant_admin->id );

# The renderer takes a variant into the file name only when that file is there.
my $variants = tempdir;
$variants->child("$LISTED.html+phone.probe")->tap( sub { $_->dirname->make_path } )->spew('');

# A client signed in as $user, or nobody, for an app with handlers of its own and routes that
# render any name through one of them.
sub client ( $user = undef ) {
    my $t   = Test::Registry::Mojo->new('Registry');
    my $app = $t->app;
    $t->ua->max_redirects(0);
    $app->add_page_handler( $_ => sub ( $r, $c, $output, $options ) { $$output = 'PROBE' } ) for qw( probe probe-two );
    # A page that is not listed, whose own content asks a guard.
    $app->add_page_handler( asks => sub ( $r, $c, $output, $options ) {
        $c->page_requires('platform_admin');
        $$output = 'PROBE';
    } );
    push $app->renderer->paths->@*, "$variants";
    $app->renderer->warmup;
    my $routes = $app->routes;
    $routes->get('/handler-probe/*name')->to( cb => sub ($c) {
        $c->render( template => $c->param('name'), handler => $c->param('handler') // 'probe', variant => $c->param('variant'),
            inline => $c->param('inline') );
    } );
    $routes->get('/not-included-probe')->to( cb => sub ($c) {
        $c->stash( handler => 'probe' );
        $c->render_not_included;
    } );
    # Ahead of the /:workflow catch-alls.
    unshift $routes->children->@*, splice( $routes->children->@*, -2 );
    authenticate_as( $t, $user ) if $user;
    return $t;
}

subtest 'a visitor is refused a listed page' => sub {
    client()->get_ok("/handler-probe/$LISTED")->status_is(403)->content_unlike(qr/PROBE/);
};

subtest 'the file name a handler or a variant makes does not hide the page' => sub {
    my $t = client();
    for my $query (qw( handler=probe-two variant=phone )) {
        $t->get_ok("/handler-probe/$LISTED?$query")->status_is( 403, "403 with $query" )
          ->content_unlike( qr/PROBE/, "none of the page with $query" );
    }
};

subtest 'a refusal page is not rendered by the handler of the page refused' => sub {
    my $t = client();
    $t->get_ok('/handler-probe/probe/open?handler=asks')->status_is( 403, 'an unlisted page that asks a guard' )
      ->element_exists( 'main.shell-main [data-refusal] h1', 'gets the 403 page' );
    $t->get_ok('/not-included-probe')->status_is( 403, 'a page the plan leaves out' )
      ->element_exists( 'main.shell-main .error-page h1', 'gets the not-included page' );
};

subtest 'an admin of another tenant is refused' => sub {
    my $t = client($tenant_admin);
    for my $host (qw( localhost handlertenant.localhost )) {
        $t->get_ok( "/handler-probe/$LISTED" => { Host => $host } )->status_is( 403, "403 on $host" )
          ->content_unlike( qr/PROBE/, "none of the page on $host" );
    }
    is( Registry::DAO::Tenant->role_in( $db, $tenant->slug, $tenant_admin->id ), 'admin', 'though an admin of their own tenant' );
};

subtest 'an admin of the platform tenant is served it' => sub {
    client($platform_admin)->get_ok("/handler-probe/$LISTED")->status_is(200)->content_is('PROBE');
};

subtest 'an unlisted page is served to a visitor' => sub {
    client()->get_ok('/handler-probe/probe/open')->status_is(200)->content_is('PROBE');
};

subtest 'a page of a theme is refused like any other' => sub {
    my $page = 'platform-fee-refund-exception/confirm';
    is Registry::Guard::page_authority($page), 'operator', "$page is a listed page";
    my $theme = Registry::Theme->version( 1, make_theme(
        { map { ( "pages/$_.md" => "# PROBE\n" ) } $page, 'probe/open' },
        contracts => qq[{ map { \$_ => { title => 'Probe', layout => 'app' } } '$page', 'probe/open' }],
    ) );
    for my $case ( [ 'a visitor', undef, 403 ], [ q{a tenant's admin}, $tenant_admin, 403 ], [ q{the platform's admin}, $platform_admin, 200 ] ) {
        my ( $who, $user, $status ) = @$case;
        my $t = client($user);
        $t->app->plugin( 'Registry::Plugin::Pages' => { theme => $theme } );
        for my $headers ( {}, { 'HX-Request' => 'true' }, { Host => 'handlertenant.localhost' } ) {
            $t->get_ok( "/handler-probe/$page?handler=page" => $headers )->status_is( $status, "$who: $status" );
            is $t->tx->res->dom->find('h1')->grep( sub { $_->text eq 'PROBE' } )->size, $status == 200 ? 1 : 0, "$who: " . ( $status == 200 ? 'the page' : 'none of it' );
        }
        $t->get_ok('/handler-probe/probe/open?handler=page')->status_is( 200, "$who: a page that is not listed" )->text_is( h1 => 'PROBE' );

        # The check does not look at a name that stands beside an inline template.
        $t->get_ok("/handler-probe/$page?handler=page&inline=x")->status_is( 500, "$who: no page beside an inline template" );
    }
};

# The handlers $app's renderer holds that skip the check. epl compiles what ep hands it, and csv
# writes data from the stash, so neither serves a page by name.
sub unchecked ($app) {
    my %known = map { $_ => 1 } $app->page_handlers, qw( epl csv );
    return [ grep { !$known{$_} } sort keys $app->renderer->handlers->%* ];
}

subtest 'every handler is registered through the check' => sub {
    my $app = Test::Registry::Mojo->new('Registry')->app;
    is_deeply [ $app->page_handlers ], [qw( ep page )], 'ep and page are';
    is_deeply unchecked($app), [], 'and no handler was added another way';
    $app->renderer->add_handler( stray => sub { } );
    is_deeply unchecked($app), ['stray'], 'one that is added another way is named';
    $app->add_page_handler( stray => sub { } );
    is_deeply unchecked($app), [], 'and is not once it is registered through the check';
    $app->renderer->add_handler( stray => sub { } );
    is_deeply unchecked($app), ['stray'], 'and one put back in place of a checked one is named';
};

done_testing;
