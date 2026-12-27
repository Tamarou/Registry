#!/usr/bin/env perl
# ABOUTME: Runs a real passkey ceremony over the endpoints: register while signed in, then sign in with it.
# ABOUTME: Served on a non-default port, as a development server is, so the origin must keep the port.
use 5.42.0;
use warnings;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Passkey;

use Registry::DAO::User;
use Registry::DAO::Passkey;
use Registry::DAO::Tenant;
use Registry::DAO::MagicLinkToken;

my $tdb = Test::Registry::DB->new;
my $db  = $tdb->db;

my $user = Registry::DAO::User->create( $db->db, {
    username => 'ceremony_user',
    email    => 'ceremony@example.com',
    name     => 'Ceremony User',
} );
Registry::DAO::Tenant->platform( $db->db )->add_user( $db->db, $user, 0, q{admin} );    # sign-in needs a role here

my $host = 'localhost:3001';
my %json = ( Host => $host, Accept => 'application/json' );

sub browser {
    my $b = Test::Registry::Mojo->new('Registry');
    $b->app->helper( dao => sub { $db } );
    return $b;
}

sub signed_in_browser {
    my $b = browser();
    my ( undef, $plaintext ) = Registry::DAO::MagicLinkToken->generate( $db->db, { user_id => $user->id, purpose => 'login' } );
    $b->get_ok( "/auth/magic/$plaintext" => { Host => $host } )->status_is(200);
    $b->post_ok( "/auth/magic/$plaintext/complete" => { Host => $host } )->status_is(302);
    return $b;
}

sub sign_in_with ( $b, $authenticator ) {
    $b->post_ok( '/auth/webauthn/auth/begin' => \%json => json => {} )->status_is(200);
    return $b->post_ok( '/auth/webauthn/auth/complete' => \%json => json => $authenticator->assertion( $b->tx->res->json ) );
}

my $key = Test::Registry::Passkey->new( origin => "http://$host", rp_id => 'localhost' );

subtest 'a passkey registers and then signs in' => sub {
    my $b = signed_in_browser();
    $b->post_ok( '/auth/webauthn/register/begin' => \%json )->status_is(200);
    $b->post_ok( '/auth/webauthn/register/complete' => \%json => json => $key->attestation( $b->tx->res->json ) )
      ->status_is(200)->json_has('/id');
    diag $b->tx->res->body unless $b->tx->res->code == 200;

    my $fresh = browser();
    sign_in_with( $fresh, $key )->status_is(200)->json_is( '/ok' => 1 );
    diag $fresh->tx->res->body unless $fresh->tx->res->code == 200;
    is $fresh->tx->res->json(q{/redirect_to}), q{/platform-dashboard}, q{and lands on their home};
};

# A password manager shows these, and people tell their passkeys apart by them.
subtest 'a passkey is named by the email address' => sub {
    my $b = signed_in_browser();
    my $save = sub ($profile) {
        $db->db->update( 'user_profiles', $profile, { user_id => $user->id } );
        $b->post_ok( '/auth/webauthn/register/begin' => \%json )->status_is(200);
        my $said = $b->tx->res->json('/user');
        is $said->{id}, $user->id, 'the id stays the account\'s';
        return [ $said->@{qw( name displayName )} ];
    };
    my ( $email, $name ) = ( 'ceremony@example.com', 'Ceremony User' );
    is_deeply $save->( { email => $email, name => $name } ), [ $email, $name ], 'the address, and the name to show';
    is_deeply $save->( { email => $email, name => $_ } ), [ $email, $email ], 'the address twice, with no name' for '', '  ';
    is_deeply $save->( { email => '', name => $name } ), [ 'ceremony_user', $name ], 'the username, with no address';
    is_deeply $save->( { email => '', name => '' } ), [ 'ceremony_user', 'ceremony_user' ], 'the username twice, with neither';
    $db->db->delete( 'user_profiles', { user_id => $user->id } );
    is_deeply $save->( { name => '' } ), [ 'ceremony_user', 'ceremony_user' ], 'and with no profile at all';
    $db->db->insert( 'user_profiles', { user_id => $user->id, email => $email, name => $name } );
};

# The passkey is the only proof there is, so whoever holds the device must also show that it is theirs.
subtest 'a device that was only touched is refused' => sub {
    my $touched = Test::Registry::Passkey->new( origin => "http://$host", rp_id => 'localhost', verifies_user => 0 );
    my $count   = sub { scalar( my @all = Registry::DAO::Passkey->for_user( $db->db, $user->id ) ) };
    my $before  = $count->();
    my $b       = signed_in_browser();
    $b->post_ok( '/auth/webauthn/register/begin' => \%json )->status_is(200)
      ->json_is( '/authenticatorSelection/userVerification' => 'required', 'the browser is told at registration' );
    $b->post_ok( '/auth/webauthn/register/complete' => \%json => json => $touched->attestation( $b->tx->res->json ) )->status_is(400);
    is $count->(), $before, 'and no passkey is added';

    # One that was added before, when a touch was enough: the same key, touched only.
    $touched->@{qw( id pk count )} = $key->@{qw( id pk count )};
    my $fresh = browser();
    sign_in_with( $fresh, $touched )->status_is(400)->json_hasnt('/ok');
    $fresh->get_ok( '/auth/register-passkey' => { Host => $host } )->status_is( 302, 'nobody is in' );
    browser()->post_ok( '/auth/webauthn/auth/begin' => \%json => json => {} )
      ->json_is( '/userVerification' => 'required', 'the browser is told at sign-in' );
    $touched->{verified} = 0x04;
    sign_in_with( browser(), $touched )->status_is( 200, 'and in, once verified' );
    $key->{count} = $touched->{count};
};

subtest 'the sign count is stored' => sub {
    sign_in_with( browser(), $key )->status_is(200);
    my ($passkey) = Registry::DAO::Passkey->for_user( $db->db, $user->id );
    is $passkey->sign_count, $key->{count}, 'as many as there were';
    cmp_ok $passkey->sign_count, '>', 1, 'more than one';
};

subtest 'an assertion from another origin is refused' => sub {
    my $evil = Test::Registry::Passkey->new( origin => 'http://evil.localhost:3001', rp_id => 'localhost' );
    $evil->{id} = $key->{id};    # claims the registered credential
    sign_in_with( browser(), $evil )->status_is(400);
};

subtest q{a Host naming the default port is the bare origin, as the browser sends it} => sub {
    # A proxy may forward Host with :80 or :443; the browser's origin never carries a default port.
    my $saved = $host;
    $host = q{localhost:80};
    $json{Host} = $host;
    my $plain = Test::Registry::Passkey->new( origin => q{http://localhost}, rp_id => q{localhost} );
    my $b = signed_in_browser();
    $b->post_ok( q{/auth/webauthn/register/begin} => \%json )->status_is(200);
    $b->post_ok( q{/auth/webauthn/register/complete} => \%json => json => $plain->attestation( $b->tx->res->json ) )->status_is(200);
    sign_in_with( browser(), $plain )->status_is(200)->json_is( q{/ok} => 1 );
    $host = $saved;
    $json{Host} = $host;
};

subtest q{behind a TLS-terminating proxy the origin is https} => sub {
    # Render ends TLS at its proxy, so the app sees http; a browser only offers
    # passkeys over https (or on localhost), so that is the origin it reports.
    my $saved = $host;
    $host = q{studio.example.test};
    $json{Host} = $host;
    my $secure = Test::Registry::Passkey->new( origin => q{https://studio.example.test}, rp_id => q{studio.example.test} );
    my $b = signed_in_browser();
    $b->post_ok( q{/auth/webauthn/register/begin} => \%json )->status_is(200);
    $b->post_ok( q{/auth/webauthn/register/complete} => \%json => json => $secure->attestation( $b->tx->res->json ) )
      ->status_is( 200, q{an https origin registers} );
    $host = $saved;
    $json{Host} = $host;
};

done_testing;
