#!/usr/bin/env perl
# ABOUTME: Unit tests for OAuthAuthorizationCode: single use, PKCE S256, expiry, and reuse revoking the grant.
# ABOUTME: Every failure is an invalid_grant refusal; a replayed code takes its grant's tokens with it.
use 5.42.0;
use warnings;
use utf8;

use Test::More;
use Digest::SHA qw( sha256 sha256_hex );
use MIME::Base64 qw( encode_base64url );

use lib qw(lib t/lib);
use Test::Registry::DB;
use Registry::DAO::OAuthClient;
use Registry::DAO::OAuthAuthorizationCode;
use Registry::DAO::OAuthToken;
use Registry::DAO::User;

my $t  = Test::Registry::DB->new;
my $db = $t->db;

use constant { Code => 'Registry::DAO::OAuthAuthorizationCode', Token => 'Registry::DAO::OAuthToken' };

my $admin = Registry::DAO::User->create( $db, { username => 'oauth_code_admin', email => 'code@example.com', name => 'C', password => 'pw' } );
my $ok    = 'https://claude.ai/api/mcp/auth_callback';
my $client = Registry::DAO::OAuthClient->register( $db, { client_name => 'Claude', redirect_uris => [$ok] } );
my ( $tenant_id, $other_tenant_id ) = map { $db->db->query('SELECT gen_random_uuid()')->array->[0] } 1 .. 2;

my $verifier = 'v' x 43;
sub s256 ($v) { encode_base64url( sha256($v) ) }

my %bind = (
    client_id => $client->id, user_id => $admin->id, tenant_id => $tenant_id, redirect_uri => $ok,
    scopes => ['registry:read'], resource => 'https://example.com/mcp',
);
my %match = ( client_id => $client->id, redirect_uri => $ok, tenant_id => $tenant_id, code_verifier => $verifier );
sub fresh { Code->issue( $db, { %bind, code_challenge => s256($verifier) } ) }

# redeem runs in the caller's transaction, with the tokens its grant gets next; a refusal is kept too.
sub redeem ( $code, $args ) {
    my $tx = $db->begin;
    my $r  = eval { Code->redeem( $db, $code, $args ) };
    my $e  = $@;
    $tx->commit;
    die $e if $e;
    return $r;
}

sub refused ( $code, $error, $label ) {
    my $e = do { local $@; eval { $code->(); 1 } ? undef : $@ };
    isa_ok $e, 'Registry::DAO::OAuthClient::Refused', $label or return;
    is $e->error, $error, "  with $error";
}

subtest 'redeems once with the right verifier' => sub {
    my $code = fresh();
    like $code, qr/\Aroc_[A-Za-z0-9_-]{43}\z/;
    my $r = redeem( $code, \%match );
    is $r->{user_id}, $admin->id;
    is_deeply $r->{scopes}, ['registry:read'];
    is $r->{resource}, 'https://example.com/mcp';
    ok $r->{grant_id}, 'names a grant';
};

subtest 'refuses the wrong verifier, client, redirect uri, tenant or resource' => sub {
    my $other = Registry::DAO::OAuthClient->register( $db, { client_name => 'Other', redirect_uris => [$ok] } );
    my %wrong = (
        verifier     => { code_verifier => 'w' x 43 },
        client       => { client_id => $other->id },
        'redirect uri' => { redirect_uri => "$ok/" },
        tenant       => { tenant_id => $other_tenant_id },
        resource     => { resource => 'https://evil.example/mcp' },
    );
    for my $what ( sort keys %wrong ) {
        my $code = fresh();
        refused( sub { redeem( $code, { %match, %{ $wrong{$what} } } ) }, 'invalid_grant', "wrong $what" );
        ok redeem( $code, \%match ), "  and the code still redeems for the right caller";
    }
    refused( sub { redeem( 'roc_nosuchcode', \%match ) }, 'invalid_grant', 'unknown code' );
};

subtest 'refuses a verifier of the wrong shape and a plain challenge' => sub {
    # A plain challenge (the verifier itself) has a valid shape, so only redeeming can refuse it.
    my $plain = Code->issue( $db, { %bind, code_challenge => $verifier } );
    refused( sub { redeem( $plain, \%match ) }, 'invalid_grant', 'plain challenge' );
    refused( sub { Code->issue( $db, { %bind, code_challenge => 'a' x 42 } ) }, 'invalid_request', 'short challenge' );
    my $code = fresh();
    refused( sub { redeem( $code, { %match, code_verifier => 'short' } ) }, 'invalid_grant', 'short verifier' );
    refused( sub { redeem( $code, { %match, code_verifier => ( 'v' x 42 ) . '!' } ) }, 'invalid_grant', 'verifier with a bad character' );
    refused( sub { redeem( $code, { %match, code_verifier => 'v' x 129 } ) }, 'invalid_grant', 'long verifier' );
};

subtest 'an expired code is refused' => sub {
    my $code = fresh();
    my $row  = Code->find( $db, { code_hash => sha256_hex($code) } );
    $row->update( $db, { expires_at => \q{now() - interval '1 second'} } );
    refused( sub { redeem( $code, \%match ) }, 'invalid_grant', 'expired code' );
};

subtest 'redeem refuses to run outside a caller transaction' => sub {
    my $code = fresh();
    ok $db->db->dbh->{AutoCommit}, 'no transaction is open';
    ok !eval { Code->redeem( $db, $code, \%match ); 1 }, 'redeem dies';
    like $@, qr/transaction/;
    ok redeem( $code, \%match ), 'and the code was not consumed';
};

subtest 'a second redeem is refused and revokes the grant it issued' => sub {
    my $code = fresh();
    my $tx   = $db->begin;    # the redeem and the pair it buys share one transaction
    my $r    = Code->redeem( $db, $code, \%match );
    my $pair = Token->issue_pair( $db, { %$r, %bind } );
    $tx->commit;
    ok Token->authenticate( $db, $pair->{access_token}, $tenant_id ), 'live before the replay';
    refused( sub { redeem( $code, \%match ) }, 'invalid_grant', 'replayed code' );
    ok !Token->authenticate( $db, $pair->{access_token}, $tenant_id ), 'the grant is revoked';
};

done_testing;
