#!/usr/bin/env perl
# ABOUTME: Reverting priceops-entitlement-one-phase drops btree_gist only if nothing else uses it.
# ABOUTME: An index outside these tables that needs the extension survives the revert, extension and index both.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::Pg;

use constant CHANGE => 'priceops-entitlement-one-phase';

my $pgsql = test_postgresql() or plan skip_all => $Test::PostgreSQL::errstr;
my $uri   = $pgsql->uri;
my $sqitch = App::Sqitch->new();
my $db     = Mojo::Pg->new($uri)->db;
my $has    = sub { $db->query(q{SELECT count(*) FROM pg_extension WHERE extname = 'btree_gist'})->array->[0] };

lives_ok { $sqitch->run( 'sqitch', 'deploy', '-t', $uri, '--to', CHANGE ) } 'deploys to the one-phase change';
ok $has->(), 'which brings btree_gist';

$db->query('CREATE TABLE public.somebody_elses (a integer, r int4range)');
$db->query('CREATE INDEX somebody_elses_gist ON public.somebody_elses USING gist (a, r)');
lives_ok { $sqitch->run( 'sqitch', 'revert', '-t', $uri, '--to', CHANGE . '^', '-y' ) } 'the change reverts';
ok $has->(), 'btree_gist stays, as another index uses it';
is $db->query(q{SELECT count(*) FROM pg_indexes WHERE indexname = 'somebody_elses_gist'})->array->[0], 1,
    'and so does that index';

$db->query('DROP TABLE public.somebody_elses');
lives_ok { $sqitch->run( 'sqitch', 'deploy', '-t', $uri, '--to', CHANGE ) } 'it deploys again';
lives_ok { $sqitch->run( 'sqitch', 'revert', '-t', $uri, '--to', CHANGE . '^', '-y' ) } 'and reverts with nothing else using it';
ok !$has->(), 'btree_gist goes with it';

done_testing;
