#!/usr/bin/env perl
# ABOUTME: Right after somebody signs in by email, the first full page of the shell offers once to set up Face ID or a fingerprint:
# ABOUTME: only to an account with no passkey, and never on a fragment, an error page or a connector's consent page.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Email::Sender::Simple;
use Mojo::Util qw(url_escape);
use MIME::QuotedPrint qw(decode_qp);
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Mojo;
use Test::Registry::Passkey;
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::MagicLinkToken;
use Registry::DAO::OAuthClient;
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $tdb = Test::Registry::DB->new;
my $dao = $tdb->db;
$ENV{DB_URL} = $tdb->uri;
import_all_workflows($dao);
my $tenant = Registry::DAO::Tenant->provision( $dao->db, { name => 'Offer House', slug => 'offerhouse', users => [] } );
accept_solo( $dao->db, $tenant );
my $admin = Registry::DAO::User->create( $dao->db, { username => 'offer_admin', name => 'Offer Admin', user_type => 'admin', email => 'admin@offer.test' } );
$tenant->add_user( $dao->db, $admin, 0, 'admin' );
$dao->db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'offerhouse', $admin->id );
my $own    = $dao->connect_schema('offerhouse');
my $db     = $own->db;
my $HOST   = { Host => 'offerhouse.localhost' };
my $OFFER  = '.shell > section#passkey-offer';

my sub browser () {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    return $t;
}
my sub by_link ( $t = browser(), $purpose = 'login' ) {
    my ( undef, $link ) = Registry::DAO::MagicLinkToken->generate( $db, { user_id => $admin->id, purpose => $purpose } );
    $t->get_ok( "/auth/magic/$link" => $HOST )->status_is(200)->element_exists_not($OFFER);
    return $t->post_ok( "/auth/magic/$link/complete" => $HOST )->status_is(302);
}

subtest 'the first page after the mail\'s button offers it, once' => sub {
    my $t = by_link();
    $t->header_is( Location => '/admin-dashboard', 'which leads where it always did' );
    $t->get_ok( '/admin-dashboard' => $HOST )->status_is(200)
      ->element_exists( "$OFFER\[hidden][aria-label]", 'hidden, until the browser says that the device can' )
      ->text_like( "$OFFER p", qr/Use Face ID or a fingerprint next time\?/ )
      ->text_is( "$OFFER a[href=\"/auth/register-passkey\"]", 'Set it up' )
      ->text_is( "$OFFER button[type=button]", 'Not now' )
      ->element_exists( '.shell > header + section#passkey-offer + script[src$="/js/passkey-offer.js"]', 'above the page, with its script before the page is read' );
    $t->get_ok( $_ => $HOST )->element_exists_not( $OFFER, "not again, on $_" ) for '/admin-dashboard', '/terms';
    by_link($t);
    $t->get_ok( '/terms' => $HOST )->element_exists( $OFFER, 'the next sign-in by email offers it once more' );
};

subtest 'and so does the first page after the code' => sub {
    my $t = browser();
    $t->post_ok( '/auth/magic/request' => $HOST => form => { email => $admin->email } )->status_is(200)
      ->element_exists( 'body > script[src$="/js/passkey-offer.js"]', 'this page asks the device beforehand' );
    my ($code) = decode_qp( ( Email::Sender::Simple->default_transport->deliveries )[-1]{email}->as_string ) =~ /^\s*(\d{6})\s*$/m;
    $t->post_ok( '/auth/magic/code' => $HOST => form => { code => $code } )->status_is(302);
    $t->get_ok( '/admin-dashboard' => $HOST )->element_exists($OFFER);
};

subtest 'it waits for a full page that is no error and no consent' => sub {
    my $t = by_link();
    $t->get_ok( '/admin-dashboard' => { %$HOST, 'HX-Request' => 'true' } )->status_is(200)->element_exists_not( '#passkey-offer', 'not in a fragment' );
    $t->get_ok( '/no/such/page' => $HOST )->status_is(404)->element_exists_not( '#passkey-offer', 'not on an error page' );
    $t->get_ok( '/platform-tenants' => $HOST );
    cmp_ok $t->tx->res->code, '>=', 400, 'refused';
    $t->element_exists_not( '#passkey-offer', 'not on a refusal' );
    my $client = Registry::DAO::OAuthClient->register( $db, { client_name => 'Claude', redirect_uris => ['http://127.0.0.1/cb'] } );
    my $ask    = '/oauth/authorize?response_type=code&client_id=' . $client->id . '&redirect_uri=' . url_escape('http://127.0.0.1/cb')
      . '&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256&state=x';
    $t->get_ok( $ask => $HOST )->status_is(200)->element_exists('button[name=decision]')->element_exists_not( '#passkey-offer', 'not on the consent page' );
    $t->get_ok( '/admin-dashboard' => $HOST )->element_exists( $OFFER, 'but on the next' );
};

subtest 'the page to set it up is not told to offer it' => sub {
    my $t = by_link();
    $t->get_ok( '/auth/register-passkey' => $HOST )->status_is(200)->element_exists_not('#passkey-offer')
      ->element_exists( 'main #passkey-go-on[hidden] a[href="/admin-dashboard"]', 'it has the way on, for when one was added' )
      ->text_is( '#passkey-go-on a', 'Go on' );
    $t->get_ok( '/admin-dashboard' => $HOST )->element_exists_not( '#passkey-offer', 'nor is it offered after that page' );

    $t = by_link( browser(), 'invite' );
    $t->header_is( Location => '/auth/register-passkey', 'an invite leads there itself' );
    $t->get_ok( '/admin-dashboard' => $HOST )->element_exists_not( '#passkey-offer', 'and offers it nowhere else' );
};

subtest 'who has a passkey is not offered one' => sub {
    my $t   = by_link();
    my $key = Test::Registry::Passkey->new( origin => 'http://offerhouse.localhost', rp_id => 'offerhouse.localhost' );
    my %h   = ( %$HOST, Accept => 'application/json' );
    $t->post_ok( '/auth/webauthn/register/begin' => \%h )->status_is(200);
    $t->post_ok( '/auth/webauthn/register/complete' => \%h => json => $key->attestation( $t->tx->res->json ) )->status_is(200);
    $t->get_ok( '/admin-dashboard' => $HOST )->element_exists_not( '#passkey-offer', 'added before the first page was seen' );

    $t = by_link();
    $t->get_ok( '/admin-dashboard' => $HOST )->element_exists_not( '#passkey-offer', 'signed in by email again' );

    $t = browser();
    $t->post_ok( '/auth/webauthn/auth/begin' => \%h => json => {} )->status_is(200);
    $t->post_ok( '/auth/webauthn/auth/complete' => \%h => json => $key->assertion( $t->tx->res->json ) )->status_is(200);
    $t->get_ok( '/admin-dashboard' => $HOST )->status_is(200)->element_exists_not( '#passkey-offer', 'signed in with it' );
};

done_testing;
