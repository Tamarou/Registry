#!/usr/bin/env perl
# ABOUTME: Tests GET /brand/logo/<sha>.<ext>: only the request tenant's current logo, immutable, with its own CSP
# ABOUTME: and no Set-Cookie for anyone; every other sha, extension, host or method is a 404 that is not cached.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Mojo::UserAgent::CookieJar;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant );

local $ENV{REGISTRY_BASE_DOMAINS} = 'localhost';
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

my $a_ = connector_tenant( $dao, 'logoa' );
my $b_ = connector_tenant( $dao, 'logob' );
my $c_ = connector_tenant( $dao, 'logoc' );
my ( $ta, $tb ) = ( $a_->{tenant}, $b_->{tenant} );
my $by = $a_->{admin}->id;

my $SVG_OLD = q{<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#000000"/></svg>};
my $SVG     = q{<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#bf349a"/></svg>};

sub png_chunk ( $type, $data ) { pack( 'N', length $data ) . $type . $data . "\0\0\0\0" }
my $PNG = "\x89PNG\r\n\x1a\n" . png_chunk( 'IHDR', pack( 'NNCCCCC', 1, 1, 8, 6, 0, 0, 0 ) )
        . png_chunk( 'IDAT', "\0" x 10 ) . png_chunk( 'IEND', '' );

my $stale = $ta->set_brand( $db, { logo => $SVG_OLD, logo_type => 'image/svg+xml' }, $by )->{logo_url};
my $url   = $ta->set_brand( $db, { logo => $SVG,     logo_type => 'image/svg+xml' }, $by )->{logo_url};
my $b_url = $tb->set_brand( $db, { logo => $PNG,     logo_type => 'image/png' },     $by )->{logo_url};
my ($sha) = $url =~ m{\A/brand/logo/([0-9a-f]{64})\.svg\z} or BAIL_OUT("unexpected logo url $url");
my $stored = $ta->logo_bytes( $db, $sha )->{bytes};

my %A    = ( Host => 'logoa.localhost' );
my %B    = ( Host => 'logob.localhost' );
my %C    = ( Host => 'logoc.localhost' );
my $CSP  = q{default-src 'none'; style-src 'unsafe-inline'; sandbox};
my $YEAR = 'public, max-age=31536000, immutable';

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

sub no_cookie ( $t, $what ) {
    ok !defined $t->tx->res->headers->header('Set-Cookie'), "$what: no Set-Cookie"
        or diag $t->tx->res->headers->header('Set-Cookie');
}

sub served ( $t, $what ) {
    $t->status_is( 200, "$what: 200" )
      ->header_is( 'Content-Type'            => 'image/svg+xml', "$what: the stored type" )
      ->header_is( 'Cache-Control'           => $YEAR,           "$what: immutable" )
      ->header_is( 'Content-Security-Policy' => $CSP,            "$what: its own CSP" )
      ->header_is( 'X-Content-Type-Options'  => 'nosniff',       "$what: nosniff" );
    no_cookie( $t, $what );
}

sub refused ( $t, $what ) {
    $t->status_is( 404, "$what: 404" );
    unlike $t->tx->res->headers->cache_control // '', qr/immutable|public/, "$what: not cached as immutable";
    no_cookie( $t, $what );
}

subtest 'the current sha is served, immutable, with its own CSP' => sub {
    my $t = client();
    $t->get_ok( $url => \%A );
    served( $t, 'anonymous' );
    is $t->tx->res->body, $stored, 'the stored bytes';

    my $tb_ = client();
    $tb_->get_ok( $b_url => \%B )->status_is(200)->header_is( 'Content-Type' => 'image/png' )
        ->header_is( 'Cache-Control' => $YEAR );
    is $tb_->tx->res->body, $PNG, 'a PNG is served as stored';
};

subtest 'stale, other-tenant and unknown shas are 404' => sub {
    my $t = client();
    refused( $t->get_ok( $stale => \%A ), 'stale sha' );
    refused( $t->get_ok( $b_url => \%A ), "another tenant's sha" );
    refused( $t->get_ok( '/brand/logo/' . ( 'a' x 64 ) . '.svg' => \%A ), 'unknown sha' );
};

subtest 'a tenant with no logo answers 404' => sub {
    refused( client()->get_ok( $url => \%C ), 'no logo' );
};

subtest 'wrong extension is 404' => sub {
    my $t = client();
    for my $path ( "$sha.png", "$sha.webp", "$sha.SVG", $sha, "$sha.svg.png" ) {
        refused( $t->get_ok( "/brand/logo/$path" => \%A ), $path );
    }
};

subtest 'malformed sha is 404' => sub {
    my $t = client();
    for my $bad ( '../../etc/passwd', '%2e%2e%2f', substr( $sha, 0, 8 ) . '.svg', "${sha}0.svg", uc($sha) . '.svg' ) {
        refused( $t->get_ok( "/brand/logo/$bad" => \%A ), $bad );
        unlike $t->tx->res->body, qr/root:/, "$bad: no file read";
    }
};

subtest 'signed-in logo request leaves the session alone' => sub {
    my $t      = client();
    my $cookie = session_cookie( $t, user_id => $a_->{admin}->id );

    $t->get_ok( $url => { %A, Cookie => $cookie } );
    served( $t, 'signed in' );

    $t->get_ok( '/admin/connections' => { %A, Cookie => $cookie } )
      ->status_is( 200, 'the same cookie is still signed in afterwards' );
    ok defined $t->tx->res->headers->header('Set-Cookie'),
        'a signed-in page rolls the expiry, so the logo request not doing so is the route, not the cookie';
};

subtest 'bad session cookie sets no cookie' => sub {
    my $t       = client();
    my $good    = session_cookie( $t, user_id => $a_->{admin}->id );
    my $expired = session_cookie( $t, user_id => $a_->{admin}->id, expires => time - 60 );
    ( my $tampered = $good ) =~ s/--(\w)/'--' . ( $1 eq 'a' ? 'b' : 'a' )/e;
    isnt $tampered, $good, 'the signature is altered';

    for my $case ( [ tampered => $tampered ], [ expired => $expired ] ) {
        my ( $name, $cookie ) = @$case;
        $t->get_ok( $url => { %A, Cookie => $cookie } );
        served( $t, $name );
        $t->head_ok( $url => { %A, Cookie => $cookie } );
        served( $t, "HEAD, $name" );
    }
    $t->head_ok( $url => \%A );
    served( $t, 'HEAD, anonymous' );
};

subtest '404 is not immutable' => sub {
    my $t = client();
    refused( $t->get_ok( '/brand/logo/' . ( 'b' x 64 ) . '.svg' => \%A ), 'unknown sha' );
    refused( $t->get_ok( '/brand/logo/' . ( 'b' x 64 ) . '.svg' => { %A, Cookie => session_cookie( $t, user_id => $a_->{admin}->id ) } ),
        'unknown sha, signed in' );
};

subtest 'svg keeps its own CSP and nosniff' => sub {
    my $t = client();
    $t->get_ok( $url => \%A );
    my $csp = $t->tx->res->headers->every_header('Content-Security-Policy');
    is_deeply $csp, [$CSP], 'exactly one policy, the route\'s own';
    unlike join( ',', @$csp ), qr/default-src 'self'/, 'the shared policy is not appended';
    $t->header_is( 'Content-Type' => 'image/svg+xml' )->header_is( 'X-Content-Type-Options' => 'nosniff' );
};

subtest 'png logo is served with nosniff' => sub {
    my $t = client();
    $t->get_ok( $b_url => \%B )->status_is(200)
      ->header_is( 'Content-Type'           => 'image/png', 'the stored type' )
      ->header_is( 'X-Content-Type-Options' => 'nosniff',   'nosniff, so a polyglot PNG is never sniffed as markup' );
};

subtest 'logo never crosses hosts' => sub {
    my $t = client();
    refused( $t->get_ok( $url => { Host => 'localhost' } ),        'platform host' );
    refused( $t->get_ok( $url => \%B ),                            "tenant B's host" );
    refused( $t->get_ok( $url => { Host => 'nosuch.localhost' } ), 'unknown subdomain' );
    refused( $t->get_ok( $url => { Host => 'example.invalid' } ),  'unknown host' );
};

subtest 'error pages keep the shared CSP' => sub {
    my $t = client();
    $t->get_ok( '/terms' => \%A )->status_is(200)->header_like( 'Content-Security-Policy' => qr/\Adefault-src 'self'/ );
    $t->get_ok( '/no-such-page-anywhere' => \%A )->status_is(404)
      ->header_like( 'Content-Security-Policy' => qr/\Adefault-src 'self'/ );
};

subtest 'post to logo route is refused' => sub {
    my $t      = client();
    my $before = $db->query( 'SELECT * FROM registry.tenant_brands WHERE tenant_id = ?', $ta->id )->hash;
    for my $cookie ( undef, session_cookie( $t, user_id => $a_->{admin}->id ) ) {
        $t->post_ok( $url => { %A, $cookie ? ( Cookie => $cookie ) : () } => form => { logo => 'x' } );
        my $code = $t->tx->res->code;
        ok $code == 404 || $code == 405, "not served (got $code)";
        isnt $t->tx->res->body, $stored, 'not the logo';
        no_cookie( $t, 'POST' );
    }
    is_deeply $db->query( 'SELECT * FROM registry.tenant_brands WHERE tenant_id = ?', $ta->id )->hash, $before,
        'the brand row is unchanged';
};

subtest 'brand helper is the request tenant brand, cached in the stash' => sub {
    my $t = client();
    my $c = $t->app->build_controller;
    $c->req->headers->host('logoa.localhost');
    my $brand = $c->brand;
    is $brand->{logo_url}, $url, "the request tenant's logo";
    is $brand->{display_name}, $ta->name, 'its name';
    $ta->set_brand( $db, { display_name => 'Changed Arts' }, $by );
    is $c->brand, $brand, 'the same hash on a second call: read once per request';

    my $p = $t->app->build_controller;
    $p->req->headers->host('localhost');
    is $p->brand->{logo_url}, undef, 'the platform host has its own brand';
};

done_testing;
