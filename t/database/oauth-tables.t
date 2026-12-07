#!/usr/bin/env perl
# ABOUTME: oauth-connector builds the client, code and token tables in registry and every tenant, including one cloned later.
# ABOUTME: An access token cannot carry a refresh-only column, and reverting drops every copy.

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Test::PostgreSQL;
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE = 'oauth-connector';

my $pgsql = Test::PostgreSQL->new() or plan skip_all => $Test::PostgreSQL::errstr;
my $uri   = $pgsql->uri;

sub sqitch (@args) {
    my ( undef, $err, $ok ) = capture { eval { App::Sqitch->new->run( 'sqitch', @args ); 1 } };
    die $err unless $ok;
}

sub provision ($slug) {
    state $db = Mojo::Pg->new($uri)->db;
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', $slug, $slug );
    $db->query( 'SELECT registry.clone_schema(dest_schema => ?)', $slug );
}

lives_ok { sqitch( 'deploy', '-t', $uri, '--to', "$CHANGE^" ) } 'deploy to the parent succeeds';
my $db = Mojo::Pg->new($uri)->db;
provision('early');
lives_ok { sqitch( 'deploy', '-t', $uri, '--to', $CHANGE ) } 'deploy to the change succeeds';
provision('late');

sub has_table ($schema) {
    return $db->query( q{SELECT to_regclass(format('%I.oauth_tokens', ?::text)) IS NOT NULL}, $schema )->array->[0];
}

subtest 'the oauth tables exist in registry and in a tenant provisioned after the change' => sub {
    ok has_table($_), "$_ has oauth_tokens" for qw( registry early late );
    my $fk = $db->query( q{
        SELECT DISTINCT f.relnamespace::regnamespace::text
          FROM pg_constraint c JOIN pg_class f ON f.oid = c.confrelid
         WHERE c.conrelid = 'late.oauth_tokens'::regclass AND c.contype = 'f'
    } )->arrays->flatten->to_array;
    is_deeply $fk, ['late'], 'the cloned copy refers only to its own tables';
};

subtest 'a refresh-only column on an access token is refused' => sub {
    my $user   = $db->query( q{INSERT INTO registry.users (username, passhash) VALUES ('oa', 'x') RETURNING id} )->hash->{id};
    my $client = $db->query( q{INSERT INTO registry.oauth_clients (client_name, redirect_uris) VALUES ('c', '{https://x.test/cb}') RETURNING id} )->hash->{id};
    my sub insert_token ( $kind, $rotated ) {
        $db->query( qq{
            INSERT INTO registry.oauth_tokens
                (token_hash, kind, grant_id, client_id, user_id, tenant_id, scopes, resource, expires_at, rotated_at)
            VALUES (?, ?, gen_random_uuid(), ?, ?, gen_random_uuid(), '{registry:read}', 'r', now(), $rotated)
        }, "h-$kind-$rotated", $kind, $client, $user );
    }
    throws_ok { insert_token( 'access', 'now()' ) } qr/check/i, 'access with rotated_at is refused';
    lives_ok  { insert_token( 'refresh', 'now()' ) } 'refresh with rotated_at is stored';
};

subtest 'revert drops them from every schema' => sub {
    lives_ok { sqitch( 'revert', '-t', $uri, '--to', "$CHANGE^", '-y' ) } 'the revert runs';
    ok !has_table($_), "$_ has no oauth_tokens" for qw( registry early late );
    lives_ok { sqitch( 'deploy', '-t', $uri, '--to', $CHANGE ) } 'the redeploy runs';
};

done_testing;
