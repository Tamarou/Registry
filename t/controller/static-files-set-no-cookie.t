#!/usr/bin/env perl
# ABOUTME: A static file (public/) is answered without reading or writing the session, so it sets no cookie.
# ABOUTME: A favicon sent before sign-in and answered after it cannot put back the signed-out session.
use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Test::Registry::Mojo;
use Mojo::UserAgent::CookieJar;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant );
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::MagicLinkToken;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
my $member = connector_tenant( $dao, 'statics' );
accept_solo( $db, $member->{tenant} );
my $tdb = $dao->connect_schema('statics')->db;
my %H   = ( Host => 'statics.localhost' );

my @STATIC = qw( /favicon.svg /css/app.css /js/theme.js );

# A client that keeps no cookies, so each request carries only the Cookie header it is given.
sub client () {
    my $t = Test::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    $t->ua->cookie_jar( Mojo::UserAgent::CookieJar->new->ignore( sub { 1 } ) );
    return $t;
}

# The session cookie a browser would hold for %session, signed with the app's secret.
sub session_cookie ( $t, %session ) {
    my $c = $t->app->build_controller;
    $c->session(%session);
    $t->app->sessions->store($c);
    my ($cookie) = grep { $_->name eq $t->app->sessions->cookie_name } @{ $c->res->cookies };
    return $cookie->name . '=' . $cookie->value;
}

sub set_cookie ($t) { $t->tx->res->headers->header('Set-Cookie') }

# A tenant's host, and the platform's own address: the tenant helper reads the
# session only on the second, to see who is asking for another tenant.
sub on_each_host ( $name, $code ) {
    subtest "$name, on $_" => sub { $code->( Host => $_ ) } for $H{Host}, 'localhost';
}

on_each_host 'static files set no cookie' => sub (%H) {
    my $t = client();
    my @sessions = (
        [ 'no cookie'            => undef ],
        [ 'a signed-out session' => session_cookie( $t, csrf_token => 'x' ) ],
        [ 'a signed-in session'  => session_cookie( $t, user_id => $member->{admin}->id ) ],
    );
    for my $session (@sessions) {
        my ( $who, $cookie ) = @$session;
        for my $path (@STATIC) {
            for my $method (qw( get head )) {
                my $ok = "${method}_ok";
                $t->$ok( $path => { %H, ( defined $cookie ? ( Cookie => $cookie ) : () ) } )->status_is( 200, "$method $path with $who" );
                ok !defined set_cookie($t), "$method $path with $who: no Set-Cookie" or diag set_cookie($t);
            }
        }
    }
};

subtest 'a page still rolls the session' => sub {
    my $t = client();
    $t->get_ok( '/admin-dashboard' => { %H, Cookie => session_cookie( $t, user_id => $member->{admin}->id ) } )->status_is(200);
    ok defined set_cookie($t), 'a signed-in page writes the cookie back, so the static files not doing so is the mark';
};

subtest 'a stale static response cannot sign the browser out' => sub {
    # One browser: the favicon is asked with the signed-out cookie, and answered after sign-in.
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    my ( undef, $link ) = Registry::DAO::MagicLinkToken->generate( $tdb, { user_id => $member->{parent}->id, purpose => 'login' } );
    $t->get_ok( "/auth/magic/$link" => \%H )->status_is(200);
    my $signed_out = join '; ', map { $_->name . '=' . $_->value } @{ $t->tx->res->cookies };

    my $favicon = $t->ua->build_tx( GET => '/favicon.svg' => { %H, Cookie => $signed_out } );
    $t->post_ok( "/auth/magic/$link/complete" => \%H )->status_is( 302, 'signed in' );
    $t->ua->start($favicon);    # the response the browser would apply last
    is $favicon->res->code, 200, 'the favicon is served';
    ok !defined $favicon->res->headers->header('Set-Cookie'), 'with no cookie to overwrite the signed-in one';
    $t->get_ok( '/parent/dashboard/messages' => { %H, 'HX-Request' => 'true' } )->status_is( 200, 'still signed in' );
};

# Whether the last request $t made was marked sessionless: a hook on $t's app records the mark.
sub marks ($t) {
    my $marked;
    $t->app->hook( after_dispatch => sub ($c) { $marked = $c->stash('registry.sessionless') ? 1 : 0 } );
    return sub { $marked };
}

on_each_host 'a backslash path is not sessionless' => sub (%H) {
    # Mojolicious::Static refuses a path holding a backslash even when a file answers to it,
    # so the request reaches the routes, which read the session.
    my $t      = client();
    my $marked = marks($t);
    my $static = $t->app->static;
    $static->extra->{'css\\app.css'} = $static->file('css/app.css')->path;
    ok $static->file('css\\app.css'), 'a file answers to the backslash name';
    $t->get_ok( '/css%5Capp.css' => { %H, Cookie => session_cookie( $t, user_id => $member->{admin}->id ) } )
      ->status_isnt( 200, 'the dispatcher serves no file' );
    is $marked->(), 0, 'so the request is not marked sessionless';
    ok defined set_cookie($t), 'and its session was read and written back';
};

on_each_host 'the static prefix is honoured' => sub (%H) {
    my $t      = client();
    my $marked = marks($t);
    $t->app->static->prefix('/static');
    my $cookie = session_cookie( $t, user_id => $member->{admin}->id );
    $t->get_ok( '/static/css/app.css' => { %H, Cookie => $cookie } )->status_is( 200, 'a file under the prefix is served' );
    is $marked->(), 1, 'marked sessionless';
    ok !defined set_cookie($t), 'with no Set-Cookie' or diag set_cookie($t);
    $t->get_ok( '/css/app.css' => { %H, Cookie => $cookie } )->status_isnt( 200, 'the bare path is not a static file' );
    is $marked->(), 0, 'so it is not marked sessionless';
};

on_each_host 'a write to a static path is not sessionless' => sub (%H) {
    my $t      = client();
    my $marked = marks($t);
    my $cookie = session_cookie( $t, user_id => $member->{admin}->id );
    $t->post_ok( '/favicon.svg' => { %H, Cookie => $cookie } )->status_is( 403, 'a tokenless POST is refused' )
      ->content_is( 'CSRF token validation failed', 'by the CSRF check, which reads the session' );
    is $marked->(), 0, 'the request is not marked sessionless';
    ok defined set_cookie($t), 'and the session the check read is written back';
};

done_testing;
