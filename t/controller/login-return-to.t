#!/usr/bin/env perl
# ABOUTME: Controller tests for GET /auth/login?return_to= -- sign-in lands on a validated
# ABOUTME: same-host path, once, in the browser and tenant that asked, never on an off-host target.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;

use Registry::DAO::User;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::Tenant;
use Registry::DAO::Passkey;

use CBOR::XS     qw(encode_cbor);
use Crypt::PK::ECC;
use Digest::SHA  qw(sha256);
use Mojo::JSON   qw(encode_json);
use Mojo::Util   qw(url_escape encode);
use MIME::Base64 qw(encode_base64url);

my $tdb = Test::Registry::DB->new;
my $db  = $tdb->db;

my $n = 0;
my $user = Registry::DAO::User->create( $db->db, {
    username => 'return_to_user',
    email    => 'return_to@example.com',
    name     => 'Return To',
} );

# Sign-in needs a role here (the platform), and a platform admin with nowhere to
# return to lands on their home, the platform dashboard.
Registry::DAO::Tenant->platform( $db->db )->add_user( $db->db, $user, 0, q{admin} );
my $home = q{/platform-dashboard};

# A browser. A test may set the session's return_to behind the controller's back
# with these headers, as a tampered or stale cookie would.
sub browser {
    my $b = Test::Registry::Mojo->new('Registry');
    $b->app->helper( dao => sub { $db } );
    $b->app->hook( around_dispatch => sub ( $next, $c ) {
        my $h = $c->req->headers;
        $c->session( return_to        => $h->header('X-Set-Return-To') )        if defined $h->header('X-Set-Return-To');
        $c->session( return_to_tenant => $h->header('X-Set-Return-To-Tenant') ) if defined $h->header('X-Set-Return-To-Tenant');
        $next->();
    } );
    # What the session holds, readable from outside as a header.
    $b->app->hook( after_dispatch => sub ($c) {
        $c->res->headers->header( 'X-Session-Return-To' => $c->session('return_to') // '(none)' );
    } );
    return $b;
}

sub token ( $purpose = 'login' ) {
    my ( $obj, $plaintext ) = Registry::DAO::MagicLinkToken->generate( $db->db, {
        user_id => $user->id, purpose => $purpose,
    } );
    return ( $obj, $plaintext );
}

my $return_to = '/oauth/authorize?client_id=abc&state=xyz';
my $enc       = url_escape($return_to);

subtest 'a magic link completed in the requesting browser lands on return_to' => sub {
    my ( $t, $t2 ) = ( browser(), browser() );
    my ( $tok, $plaintext ) = token();
    $t->get_ok("/auth/login?return_to=$enc")->status_is(200);
    $t2->get_ok("/auth/magic/$plaintext")->status_is(200);    # the link opened elsewhere
    $tok->verify( $db->db );                                  # and the code typed there
    $t->post_ok( '/auth/magic/poll/' . $tok->token_hash . '/complete' )
      ->status_is(302)->header_is( Location => $return_to );
};

subtest 'a magic link completed by its own link lands on return_to in that browser' => sub {
    my $t = browser();
    my ( $tok, $plaintext ) = token();
    $t->get_ok("/auth/login?return_to=$enc")->status_is(200);
    $t->get_ok("/auth/magic/$plaintext")->status_is(200);
    $t->post_ok("/auth/magic/$plaintext/complete")
      ->status_is(302)->header_is( Location => $return_to );
};

subtest 'a browser that never asked is not sent anywhere else' => sub {
    my ( $t, $other ) = ( browser(), browser() );
    my ( $tok, $plaintext ) = token();
    $other->get_ok("/auth/login?return_to=$enc");
    $t->get_ok("/auth/magic/$plaintext")->status_is(200);
    $t->post_ok("/auth/magic/$plaintext/complete")->status_is(302)->header_is( Location => $home );
};

subtest 'passkey completion returns redirect_to' => sub {
    my $t = browser();
    my $pk = Crypt::PK::ECC->new;
    $pk->generate_key('secp256r1');
    my $raw = $pk->export_key_raw('public');    # 0x04 || x || y
    my $cred_id = 'return_to_cred_' . ++$n;
    my $cose = encode_cbor( { 1 => 2, 3 => -7, -1 => 1, -2 => substr( $raw, 1, 32 ), -3 => substr( $raw, 33, 32 ) } );
    Registry::DAO::Passkey->create( $db->db, { user_id => $user->id, credential_id => $cred_id, public_key => $cose } );

    $t->get_ok("/auth/login?return_to=$enc")->status_is(200);
    $t->post_ok( '/auth/webauthn/auth/begin', { Accept => 'application/json' }, json => {} )
      ->status_is(200);
    my ( $challenge, $rp_id ) = ( $t->tx->res->json->{challenge}, $t->tx->res->json->{rpId} );

    my $client_data = encode_json( { type => 'webauthn.get', challenge => $challenge, origin => 'http://' . $t->tx->req->url->to_abs->host_port } );
    my $auth_data   = sha256($rp_id) . pack( 'C N', 0x01, 1 );
    my $sig         = $pk->sign_message( $auth_data . sha256($client_data), q{SHA256} );
    $t->post_ok( '/auth/webauthn/auth/complete', { Accept => 'application/json' }, json => {
        id       => encode_base64url($cred_id),
        response => {
            clientDataJSON    => encode_base64url($client_data),
            authenticatorData => encode_base64url($auth_data),
            signature         => encode_base64url($sig),
        },
    } )->status_is(200)->json_is( '/ok' => 1 )->json_is( '/redirect_to' => $return_to );
};

subtest 'an off-host or absolute return_to falls back to their home' => sub {
    my @bad = (
        'https://evil.com/', '//evil.com/', '/\\evil.com', '\\\\evil.com', 'javascript:alert(1)',
        '/%2F%2Fevil.com', '/%2fevil.com', '/%5Cevil.com', "/x%0d%0aSet-Cookie:a", '/x%09y', '/a://evil.com',
        '/' . ( 'a' x 2048 ), "/a\x{FF0F}b", '/' . ( "\x{FF21}" x 2046 ), '/a%80',
    );
    for my $bad (@bad) {
        my $t = browser();
        my ( $tok, $plaintext ) = token();
        $t->get_ok( '/auth/login?return_to=' . url_escape( encode( 'UTF-8', $bad ) ) )->status_is(200)
          ->header_is( 'X-Session-Return-To' => '(none)', 'nothing unsafe was stored' );
        $t->get_ok("/auth/magic/$plaintext")->status_is(200);
        $t->post_ok("/auth/magic/$plaintext/complete")->status_is(302)
          ->header_is( Location => $home, 'refused: ' . substr( $bad, 0, 30 ) =~ s/([^\x20-\x7e])/?/gr );
    }
    # CR, LF and tab literally, which a URL can carry only encoded
    for my $bad ( "/x\r\nSet-Cookie: a", "/x\ty" ) {
        my $t = browser();
        my ( $tok, $plaintext ) = token();
        $t->get_ok( '/auth/login?return_to=' . url_escape($bad) )->status_is(200)
          ->header_is( 'X-Session-Return-To' => '(none)', 'nothing unsafe was stored' );
        $t->get_ok("/auth/magic/$plaintext");
        $t->post_ok("/auth/magic/$plaintext/complete")->status_is(302)->header_is( Location => $home, 'control character refused' );
    }
};

subtest 'a session return_to altered after login is checked again when used' => sub {
    for my $bad ( '//evil.com', 'https://evil.com/', '/\\evil.com', '/%2F%2Fevil.com' ) {
        my $t = browser();
        my ( $tok, $plaintext ) = token();
        $t->get_ok("/auth/login?return_to=$enc");
        $t->get_ok("/auth/magic/$plaintext");
        $t->post_ok( "/auth/magic/$plaintext/complete", { 'X-Set-Return-To' => $bad } )
          ->status_is(302)->header_is( Location => $home, "tampered $bad" );
    }
    # and through the by-hash completion
    my $t = browser();
    my ( $tok, $plaintext ) = token();
    $t->get_ok("/auth/login?return_to=$enc");
    $tok->verify( $db->db );
    $t->post_ok( '/auth/magic/poll/' . $tok->token_hash . '/complete', { 'X-Set-Return-To' => '//evil.com' } )
      ->status_is(302)->header_is( Location => $home );
};

subtest 'return_to asked of another tenant is not used here' => sub {
    my $t = browser();
    my ( $tok, $plaintext ) = token();
    $t->get_ok("/auth/login?return_to=$enc");
    $t->get_ok("/auth/magic/$plaintext");
    $t->post_ok( "/auth/magic/$plaintext/complete", { 'X-Set-Return-To-Tenant' => 'another_studio' } )
      ->status_is(302)->header_is( Location => $home );
};

subtest 'an invite still goes to passkey registration' => sub {
    my $t = browser();
    my ( $tok, $plaintext ) = token('invite');
    $t->get_ok("/auth/login?return_to=$enc");
    $t->get_ok("/auth/magic/$plaintext")->status_is(200);
    $t->post_ok("/auth/magic/$plaintext/complete")
      ->status_is(302)->header_is( Location => '/auth/register-passkey' );
    $t->get_ok('/auth/magic-link-sent')->header_is( 'X-Session-Return-To' => '(none)', 'the unused return_to is cleared' );

    $t = browser();
    ( $tok, $plaintext ) = token('invite');
    $t->get_ok("/auth/login?return_to=$enc");
    $tok->verify( $db->db );
    $t->post_ok( '/auth/magic/poll/' . $tok->token_hash . '/complete' )
      ->status_is(302)->header_is( Location => '/auth/register-passkey' );
    $t->get_ok('/auth/magic-link-sent')->header_is( 'X-Session-Return-To' => '(none)', 'cleared on the by-hash path too' );
};

subtest 'return_to is used once' => sub {
    my $t = browser();
    my ( $tok1, $p1 ) = token();
    my ( $tok2, $p2 ) = token();
    $t->get_ok("/auth/login?return_to=$enc");
    $t->get_ok("/auth/magic/$p1");
    $t->post_ok("/auth/magic/$p1/complete")->status_is(302)->header_is( Location => $return_to );
    $t->get_ok("/auth/magic/$p2");
    $t->post_ok("/auth/magic/$p2/complete")->status_is(302)->header_is( Location => $home );
};

subtest 'a later login without return_to clears an earlier one' => sub {
    my $t = browser();
    my ( $tok, $plaintext ) = token();
    $t->get_ok("/auth/login?return_to=$enc");
    $t->get_ok('/auth/login?return_to=https%3A%2F%2Fevil.com%2F');
    $t->get_ok("/auth/magic/$plaintext");
    $t->post_ok("/auth/magic/$plaintext/complete")->status_is(302)->header_is( Location => $home );
};

done_testing;
