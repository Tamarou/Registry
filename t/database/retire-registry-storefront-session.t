#!/usr/bin/env perl
# ABOUTME: retire-registry-storefront-session deletes the tiny-art-empire project, its registration event and the online location from registry and every tenant.
# ABOUTME: Other projects stay; the revert puts registry's three rows back.

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::PostgreSQL;
use Mojo::Pg;

my $CHANGE = 'retire-registry-storefront-session';
my $pg = Test::PostgreSQL->new( pg_config => "max_locks_per_transaction = 256\n" )
    or plan skip_all => $Test::PostgreSQL::errstr;
my $db     = Mojo::Pg->new( $pg->uri )->db;
my $sqitch = App::Sqitch->new();

sub counts ( $schema ) {
    return $db->query( qq{
        SELECT (SELECT count(*) FROM $schema.projects  WHERE slug = 'tiny-art-empire'),
               (SELECT count(*) FROM $schema.events    WHERE event_type = 'registration'),
               (SELECT count(*) FROM $schema.locations WHERE slug = 'online'),
               (SELECT count(*) FROM $schema.projects  WHERE slug = 'other')
    } )->array;
}

$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
# A tenant cloned before the change, carrying the same rows, and a project that must stay.
$db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'Old clone', 'old_clone' );
$db->query( q{SELECT registry.clone_schema('old_clone')} );
for my $schema (qw( registry old_clone )) {
    $db->query( qq{INSERT INTO $schema.projects (name, slug) VALUES ('Other', 'other') ON CONFLICT DO NOTHING} );
    $db->query( qq{INSERT INTO $schema.projects (name, slug) VALUES ('Tiny Art Empire', 'tiny-art-empire') ON CONFLICT DO NOTHING} );
}
is_deeply counts('registry'), [ 1, 1, 1, 1 ], 'before: registry holds the storefront project, event and location';
is_deeply counts('old_clone'), [ 1, 0, 0, 1 ], 'before: the clone holds a tiny-art-empire project';

$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE );
subtest 'deploy deletes the storefront rows everywhere and keeps other projects' => sub {
    is_deeply counts('registry'),  [ 0, 0, 0, 1 ], 'registry';
    is_deeply counts('old_clone'), [ 0, 0, 0, 1 ], 'the clone';
    ok $db->query(q{SELECT count(*) FROM registry.users WHERE username = 'system'})->array->[0], 'the system user stays';
};

$sqitch->run( 'sqitch', 'revert', '-t', $pg->uri, '--to', "$CHANGE^", '-y' );
subtest 'revert restores registry only' => sub {
    is_deeply counts('registry'),  [ 1, 1, 1, 1 ], 'registry has its project, event and location again';
    is_deeply counts('old_clone'), [ 0, 0, 0, 1 ], 'the clone does not';
};

done_testing;
