#!/usr/bin/env perl
# ABOUTME: A page listed in Registry::Guard::%PAGE_AUTHORITY is refused whichever template handler serves it.
# ABOUTME: Every handler the renderer holds is registered with add_page_handler, bar epl and csv, which serve no page by name.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as );
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::Guard;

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

# A client signed in as $user, or nobody, for an app with a handler of its own and a route that
# renders any name through it.
sub client ( $user = undef ) {
    my $t   = Test::Registry::Mojo->new('Registry');
    my $app = $t->app;
    $t->ua->max_redirects(0);
    $app->add_page_handler( probe => sub ( $r, $c, $output, $options ) { $$output = 'PROBE' } );
    my $routes = $app->routes;
    $routes->get('/handler-probe/*name')
        ->to( cb => sub ($c) { $c->render( template => $c->param('name'), handler => 'probe' ) } );
    # Ahead of the /:workflow catch-alls.
    unshift $routes->children->@*, pop $routes->children->@*;
    authenticate_as( $t, $user ) if $user;
    return $t;
}

subtest 'a visitor is refused a listed page' => sub {
    client()->get_ok("/handler-probe/$LISTED")->status_is(403)->content_unlike(qr/PROBE/);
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

# The handlers $app's renderer holds that skip the check. epl compiles what ep hands it, and csv
# writes data from the stash, so neither serves a page by name.
sub unchecked ($app) {
    my %known = map { $_ => 1 } $app->page_handlers, qw( epl csv );
    return [ grep { !$known{$_} } sort keys $app->renderer->handlers->%* ];
}

subtest 'every handler is registered through the check' => sub {
    my $app = Test::Registry::Mojo->new('Registry')->app;
    is_deeply [ $app->page_handlers ], ['ep'], 'ep is';
    is_deeply unchecked($app), [], 'and no handler was added another way';
    $app->renderer->add_handler( stray => sub { } );
    is_deeply unchecked($app), ['stray'], 'one that is added another way is named';
};

done_testing;
