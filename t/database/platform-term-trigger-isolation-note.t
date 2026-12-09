#!/usr/bin/env perl
# ABOUTME: The platform-term overlap trigger's function states, in the database, that it is race-safe only under READ COMMITTED.
# ABOUTME: The note is a COMMENT from its own migration, because the function's deploy script is not edited.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Test::Registry::Postgres;
use Mojo::Pg;

my $pgsql = test_postgresql() or plan skip_all => $Test::PostgreSQL::errstr;
my $uri   = $pgsql->uri;

lives_ok { capture { App::Sqitch->new->run( 'sqitch', 'deploy', '-t', $uri ) } } 'every change deploys';
my $db = Mojo::Pg->new($uri)->db;

like $db->query( q{SELECT obj_description('registry.entitlement_one_platform_term()'::regprocedure, 'pg_proc')} )->array->[0] // '',
    qr/READ COMMITTED.*REPEATABLE READ/s, 'the function carries the isolation assumption';

done_testing;
