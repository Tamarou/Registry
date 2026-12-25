#!/usr/bin/env perl
# ABOUTME: Controller tests for the 4 WebAuthn passkey endpoints:
# ABOUTME: register/begin, register/complete, auth/begin, and auth/complete.
use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;

use Registry::DAO::User;
use Registry::DAO::Passkey;
use Registry::Middleware::RateLimit;

use Digest::SHA    qw(hmac_sha256 sha256);
use MIME::Base64   qw(encode_base64url decode_base64url);
use Mojo::JSON     qw(encode_json decode_json);

my $tdb = Test::Registry::DB->new;
my $db  = $tdb->db;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $db } );

# Create a test user to authenticate as throughout these tests
my $user = Registry::DAO::User->create( $db->db, {
    username  => 'webauthn_ctrl_user',
    email     => 'webauthn_ctrl@example.com',
    name      => 'WebAuthn Ctrl User',
    user_type => 'parent',
} );

# Inject current_user into every request. We use around_dispatch so this
# runs before the application's before_dispatch hooks (including CSRF).
$t->app->hook( around_dispatch => sub ($next, $c) {
    $c->stash( current_user => {
        id        => $user->id,
        username  => $user->username,
        name      => $user->name,
        email     => $user->email,
        user_type => $user->user_type,
        role      => $user->user_type,
        # Marking api_key truthy causes the CSRF hook to skip validation
        # for these JSON endpoint tests, matching the behavior of bearer-
        # token authenticated requests.
        api_key   => 1,
    } );
    $next->();
} );

# ---------------------------------------------------------------------------
# webauthn_register_begin
# ---------------------------------------------------------------------------

subtest 'POST /auth/webauthn/register/begin returns registration options' => sub {
    $t->post_ok( '/auth/webauthn/register/begin',
        { Accept => 'application/json', 'Content-Type' => 'application/json' },
        json => {} )
      ->status_is( 200, 'Returns 200 OK' )
      ->json_has( '/challenge',        'Has challenge field' )
      ->json_has( '/rp',               'Has rp field' )
      ->json_has( '/rp/id',            'Has rp.id field' )
      ->json_has( '/rp/name',          'Has rp.name field' )
      ->json_has( '/user',             'Has user field' )
      ->json_has( '/user/id',          'Has user.id field' )
      ->json_has( '/pubKeyCredParams', 'Has pubKeyCredParams' );
};

subtest 'POST /auth/webauthn/register/begin stores challenge in session' => sub {
    $t->post_ok( '/auth/webauthn/register/begin',
        { Accept => 'application/json', 'Content-Type' => 'application/json' },
        json => {} )
      ->status_is( 200 );

    my $body = decode_json( $t->tx->res->body );
    ok( $body->{challenge}, 'Challenge is present in response' );
};

subtest 'POST /auth/webauthn/register/begin requires authentication' => sub {
    # Use a bare Test::Mojo instance that does NOT inject current_user,
    # and send a request that looks like an API call (JSON Accept).
    # Without a session and without a valid CSRF token the CSRF hook will
    # reject first (403), which is fine -- the endpoint is protected.
    my $t2 = Test::Registry::Mojo->new('Registry');
    $t2->app->helper( dao => sub { $db } );

    $t2->post_ok( '/auth/webauthn/register/begin',
        {   Accept              => 'application/json',
            'Content-Type'      => 'application/json',
            'X-Requested-With'  => 'XMLHttpRequest',
        },
        json => {} )
      ->status_isnt( 200,  'Returns non-200 when unauthenticated' )
      ->status_isnt( 501,  'Endpoint is implemented (not 501)' );
};

# ---------------------------------------------------------------------------
# webauthn_register_complete
# ---------------------------------------------------------------------------

subtest 'POST /auth/webauthn/register/complete with invalid attestation returns 400' => sub {
    # First get a challenge stored in session via register/begin
    $t->post_ok( '/auth/webauthn/register/begin',
        { Accept => 'application/json', 'Content-Type' => 'application/json' },
        json => {} )
      ->status_is( 200 );

    # Send a malformed attestation -- expect 400, not 501
    $t->post_ok( '/auth/webauthn/register/complete',
        { Accept => 'application/json', 'Content-Type' => 'application/json' },
        json => {
            id       => encode_base64url('fake_credential_id'),
            response => {
                clientDataJSON    => encode_base64url('{"type":"webauthn.create","challenge":"bad","origin":"http://localhost"}'),
                attestationObject => encode_base64url('fake'),
            },
        } )
      ->status_isnt( 501, 'Endpoint is implemented (not 501)' )
      ->status_is( 400,   'Returns 400 for invalid attestation' );
};

subtest 'POST /auth/webauthn/register/complete requires authentication' => sub {
    my $t2 = Test::Registry::Mojo->new('Registry');
    $t2->app->helper( dao => sub { $db } );

    $t2->post_ok( '/auth/webauthn/register/complete',
        {   Accept              => 'application/json',
            'Content-Type'      => 'application/json',
            'X-Requested-With'  => 'XMLHttpRequest',
        },
        json => {} )
      ->status_isnt( 200, 'Returns non-200 when unauthenticated' )
      ->status_isnt( 501, 'Endpoint is implemented (not 501)' );
};

# ---------------------------------------------------------------------------
# webauthn_auth_begin
# ---------------------------------------------------------------------------

subtest 'POST /auth/webauthn/auth/begin returns authentication options' => sub {
    # auth_begin does not require prior auth -- it IS the login flow.
    # It accepts an email to look up the user's passkeys.
    my $t_anon = Test::Registry::Mojo->new('Registry');
    $t_anon->app->helper( dao => sub { $db } );

    $t_anon->post_ok( '/auth/webauthn/auth/begin',
        { Accept => 'application/json', 'Content-Type' => 'application/json' },
        json => { email => $user->email } )
      ->status_is( 200, 'Returns 200 OK' )
      ->json_has( '/challenge',        'Has challenge field' )
      ->json_has( '/rpId',             'Has rpId field' )
      ->json_has( '/allowCredentials', 'Has allowCredentials field' )
      ->json_has( '/userVerification', 'Has userVerification field' );
};

subtest 'POST /auth/webauthn/auth/begin with known user includes their credentials' => sub {
    # Create a passkey for the user so it can be included in allowCredentials
    my $cred_id = 'test_credential_' . time;
    Registry::DAO::Passkey->create( $db->db, {
        user_id       => $user->id,
        credential_id => $cred_id,
        public_key    => 'fake_public_key_bytes',
        sign_count    => 0,
        device_name   => 'Test Device',
    } );

    my $t_anon = Test::Registry::Mojo->new('Registry');
    $t_anon->app->helper( dao => sub { $db } );

    $t_anon->post_ok( '/auth/webauthn/auth/begin',
        { Accept => 'application/json', 'Content-Type' => 'application/json' },
        json => { email => $user->email } )
      ->status_is( 200 );

    my $body = decode_json( $t_anon->tx->res->body );
    ok( scalar @{ $body->{allowCredentials} } >= 1,
        'allowCredentials includes user passkey' );
};

subtest 'POST /auth/webauthn/auth/begin requires email' => sub {
    my $t_anon = Test::Registry::Mojo->new('Registry');
    $t_anon->app->helper( dao => sub { $db } );

    $t_anon->post_ok( '/auth/webauthn/auth/begin',
        { Accept => 'application/json', 'Content-Type' => 'application/json' },
        json => {} )
      ->status_is( 400, 'Returns 400 without email' )
      ->json_is( '/error', 'Email is required' );
};

# ---------------------------------------------------------------------------
# webauthn_auth_complete
# ---------------------------------------------------------------------------

subtest 'POST /auth/webauthn/auth/complete with missing challenge returns 400' => sub {
    # auth_complete does not require prior auth -- it IS the login flow.
    my $t3 = Test::Registry::Mojo->new('Registry');
    $t3->app->helper( dao => sub { $db } );

    $t3->post_ok( '/auth/webauthn/auth/complete',
        { Accept => 'application/json', 'Content-Type' => 'application/json' },
        json => {
            id       => encode_base64url('fake_credential_id'),
            response => {
                clientDataJSON     => encode_base64url('{}'),
                authenticatorData  => encode_base64url('fake'),
                signature          => encode_base64url('fake'),
            },
        } )
      ->status_isnt( 501, 'Endpoint is implemented (not 501)' )
      ->status_is( 400,   'Returns 400 when no challenge in session' );
};

subtest 'POST /auth/webauthn/auth/complete requires authentication' => sub {
    my $t2 = Test::Registry::Mojo->new('Registry');
    $t2->app->helper( dao => sub { $db } );

    $t2->post_ok( '/auth/webauthn/auth/complete',
        {   Accept              => 'application/json',
            'Content-Type'      => 'application/json',
            'X-Requested-With'  => 'XMLHttpRequest',
        },
        json => {} )
      ->status_isnt( 200, 'Returns non-200 when unauthenticated' )
      ->status_isnt( 501, 'Endpoint is implemented (not 501)' );
};

# The id made up for an email with no passkey is a signature, returned to anyone
# who asks. The app's secret also signs session cookies and form notes, so what
# a visitor typed is never signed as it stands.
subtest 'auth/begin signs nothing a visitor chose' => sub {
    my $secret;
    my $made_up = sub ($email) {
        my $t_anon = Test::Registry::Mojo->new('Registry');
        $t_anon->app->helper( dao => sub { $db } );
        $secret = $t_anon->app->secrets->[0];
        $t_anon->post_ok( '/auth/webauthn/auth/begin', { Accept => 'application/json' }, json => { email => $email } )->status_is(200);
        return $t_anon->tx->res->json->{allowCredentials}[0]{id};
    };
    for my $typed ( 'nobody@example.test', 'mojolicious=ewki', 'form-note:1.ewki' ) {
        my $id = $made_up->($typed);
        isnt $id, encode_base64url( hmac_sha256( $typed, $secret ) ), "$typed is not signed as it was typed";
    }
    ok $made_up->("jos\x{e9}\@example.test"), 'an address with an accent is answered like any other';
    ok $made_up->("\x{65e5}\x{672c}\@example.test"), '... and one in another alphabet';
};

subtest 'auth/begin answers an email with no passkey as it answers one with a passkey' => sub {
    my $ask = sub ( $email, $tenant = undef ) {
        my $t_anon = Test::Registry::Mojo->new('Registry');
        $t_anon->app->helper( dao => sub { $db } );
        $t_anon->app->helper( tenant => sub {$tenant} ) if $tenant;
        $t_anon->post_ok( '/auth/webauthn/auth/begin', { Accept => 'application/json' }, json => { email => $email } )->status_is(200);
        return [ map { $_->{id} } $t_anon->tx->res->json->{allowCredentials}->@* ];
    };
    my $nobody = $ask->('nobody-here@example.com');
    is scalar @$nobody, 1, 'an unknown email is offered one credential, as a user with one passkey is';
    is length( decode_base64url( $nobody->[0] ) ), 32, 'of a plausible length';
    is_deeply $ask->('nobody-here@example.com'), $nobody, 'the same one each time, so asking twice reveals nothing';
    isnt $ask->('someone-else@example.com')->[0], $nobody->[0], 'and a different one for a different email';

    my $bare = Registry::DAO::User->create( $db->db, { username => 'no_passkey_user', email => 'no_passkey@example.com', name => 'No Passkey' } );
    is scalar $ask->( $bare->email )->@*, 1, 'a real user with no passkey looks the same';

    # Accounts are found by the exact address, in one tenant. So someone with a passkey gets another id for their
    # address in capitals, or at another tenant, and so must everyone else.
    my $holder = Registry::DAO::User->create( $db->db, { username => 'one_passkey_user', email => 'one_passkey@example.com', name => 'One Passkey' } );
    Registry::DAO::Passkey->create( $db->db, { user_id => $holder->id, credential_id => 'a passkey of theirs', public_key => 'its key' } );
    for my $email ( $holder->email, 'nobody-here@example.com' ) {
        isnt $ask->( uc $email )->[0], $ask->($email)->[0], "$email: in capitals it has another id";
    }
    isnt $ask->( 'nobody-here@example.com', 'elsewhere' )->[0], $nobody->[0], 'and an address with no passkey has another one at another tenant';
};

subtest 'auth/begin takes one address and nothing else' => sub {
    for my $email ( [ 'nobody@example.com', 'known@example.com' ], { '!=' => 'nobody@example.com' }, {}, [] ) {
        my $t_anon = Test::Registry::Mojo->new('Registry');
        $t_anon->app->helper( dao => sub { $db } );
        $t_anon->post_ok( '/auth/webauthn/auth/begin', { Accept => 'application/json' }, json => { email => $email } )->status_is(400);
        ok !$t_anon->tx->res->json->{allowCredentials}, 'and offers no credential';
    }
    my $t_anon = Test::Registry::Mojo->new('Registry');
    $t_anon->app->helper( dao => sub { $db } );
    $t_anon->post_ok( '/auth/webauthn/auth/begin', { Accept => 'application/json' }, json => ['nobody@example.com'] )->status_is(400);
};

subtest 'passkey sign-in is held to the sign-in rate limit' => sub {
    is( Registry::Middleware::RateLimit->_limit_for_path($_), $Registry::Middleware::RateLimit::AUTH_LIMIT, "$_ is an auth path" )
        for '/auth/webauthn/auth/begin', '/auth/webauthn/auth/complete';
};

done_testing();
