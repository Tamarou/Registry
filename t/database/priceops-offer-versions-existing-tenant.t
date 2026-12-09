#!/usr/bin/env perl
# ABOUTME: priceops-offer-versions deployed over a tenant schema that already existed builds its tables, index and a firing trigger there.
# ABOUTME: Its verify script fails when a tenant lacks the one-current-version index.

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Test::Registry::Postgres;
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE = 'priceops-offer-versions';

my $pgsql = test_postgresql() or plan skip_all => $Test::PostgreSQL::errstr;
my $uri   = $pgsql->uri;

sub sqitch (@args) {
    my ( undef, $err, $ok ) = capture { eval { App::Sqitch->new->run( 'sqitch', @args ); 1 } };
    die $err unless $ok;
}

lives_ok { sqitch( 'deploy', '-t', $uri, '--to', "$CHANGE^" ) } 'deploy to the parent succeeds';
my $db = Mojo::Pg->new($uri)->db;

# The tenant exists before the change, so only the migration's own loop can reach it.
$db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'older', 'older' );
$db->query( 'SELECT registry.clone_schema(dest_schema => ?)', 'older' );
ok !$db->query( q{SELECT to_regclass('older.offer_versions') IS NOT NULL} )->array->[0],
    'the existing tenant has no offer_versions yet';

lives_ok { sqitch( 'deploy', '-t', $uri, '--to', $CHANGE ) } 'deploy to the change succeeds';

subtest 'the existing tenant gets the tables and a firing trigger' => sub {
    ok $db->query( q{SELECT to_regclass(?) IS NOT NULL}, "older.$_" )->array->[0], "older.$_ exists"
        for qw( resources offers offer_versions );
    my $resource = $db->query( q{INSERT INTO older.resources (name, kind) VALUES ('seat', 'unbounded') RETURNING id} )->array->[0];
    my $offer    = $db->query( q{INSERT INTO older.offers (name) VALUES ('o') RETURNING id} )->array->[0];
    my $version  = $db->query( q{INSERT INTO older.offer_versions (offer_id, version, resource_id, published_at)
                                 VALUES (?, 1, ?, now()) RETURNING id}, $offer, $resource )->array->[0];
    throws_ok { $db->query( 'UPDATE older.offer_versions SET version = 2 WHERE id = ?', $version ) }
        qr/immutable once published/, 'a published version in the existing tenant cannot be edited';
    throws_ok { $db->query( 'DELETE FROM older.offer_versions WHERE id = ?', $version ) }
        qr/append-only once published/, 'nor deleted';
    throws_ok {
        $db->query( q{INSERT INTO older.offer_versions (offer_id, version, resource_id, published_at)
                      VALUES (?, 2, ?, now())}, $offer, $resource )
    } qr/offer_versions_one_current_per_offer/, 'the one-current index holds there too';
};

lives_ok { sqitch( 'verify', '-t', $uri, '--from', $CHANGE, '--to', $CHANGE ) } 'verify passes when every schema is complete';

$db->query('DROP INDEX older.offer_versions_one_current_per_offer');
throws_ok { sqitch( 'verify', '-t', $uri, '--from', $CHANGE, '--to', $CHANGE ) }
    qr/offer_versions_one_current_per_offer missing in schema older/,
    'verify names a tenant that lacks the one-current index';

done_testing;
