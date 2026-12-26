#!/usr/bin/env perl
# ABOUTME: theme-pages gives registry and every tenant schema the table theme_pages, and each tenant a theme version, 1 for those there before.
# ABOUTME: Verify names a schema that was missed; revert takes the table and both columns away everywhere.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Mojo::Pg;
use Registry::DAO;
use Registry::DAO::Tenant;
use Test::Registry::Postgres;

my $CHANGE = 'theme-pages';
my $pg     = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;

# Whether sqitch did it, and all that it said.
my sub sqitch ( $command, @args ) {
    my ( $out, $err, $ok ) = capture { eval { App::Sqitch->new->run( 'sqitch', $command, '-t', $pg->uri, @args ); 1 } };
    return ( $ok, "$out$err" );
}
my sub sqitch_ok ( $what, @args ) {
    my ( $ok, $said ) = sqitch(@args);
    ok $ok, $what or diag $said;
}
my @DEPLOY = ( 'deploy', '--to', $CHANGE );
my @REVERT = ( 'revert', '--to', "$CHANGE^", '-y' );

sqitch_ok( 'the changes before it deploy', 'deploy', '--to', "$CHANGE^" );

# Held only until the schema changes: a cached statement does not outlive that.
my sub db () { return Registry::DAO->new( url => $pg->uri )->db }

my $db = db();
$db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', $_, $_ ) for qw( was_there no_schema );
$db->query( 'SELECT registry.clone_schema(?)', 'was_there' );

# The columns, keys, checks and indexes of the schema's table, as PostgreSQL writes them, without the schema's name.
my sub table_in ($schema) {
    my $db    = db();
    my $table = $db->query( 'SELECT to_regclass(?)::oid', "$schema.theme_pages" )->array->[0] // return undef;
    my $rows  = $db->query( <<~'SQL', ($table) x 3 )->arrays->flatten->to_array;
        SELECT concat_ws(' ', a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull, pg_get_expr(d.adbin, d.adrelid)) AS line
          FROM pg_attribute a LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
         WHERE a.attrelid = ? AND a.attnum > 0 AND NOT a.attisdropped
        UNION ALL SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conrelid = ? AND contype <> 'n'
        UNION ALL SELECT pg_get_indexdef(indexrelid) FROM pg_index WHERE indrelid = ?
         ORDER BY line
        SQL
    return [ map {s/ ON \Q$schema\E\./ ON /r} @$rows ];
}
my sub theme_columns ($schema) {
    return db()->query( q{SELECT column_name FROM information_schema.columns
        WHERE table_schema = ? AND table_name = 'tenants' AND column_name LIKE 'theme%' ORDER BY 1}, $schema )->arrays->flatten->to_array;
}

subtest 'every schema has the table' => sub {
    is table_in('registry'), undef, 'before the change there is none';
    undef $db;
    sqitch_ok( 'it deploys, with a tenant that has no schema', @DEPLOY );
    Registry::DAO::Tenant->provision( db(), { name => 'Came Later', slug => 'came_later', users => [] } );

    is_deeply table_in('registry'), [
        'CHECK ((base_version > 0))',
        'CREATE INDEX theme_pages_page_saved_at_idx ON theme_pages USING btree (page, saved_at DESC)',
        'CREATE UNIQUE INDEX theme_pages_pkey ON theme_pages USING btree (id)',
        'PRIMARY KEY (id)',
        'base_version integer t',
        'id uuid t gen_random_uuid()',
        'page text t',
        'saved_at timestamp with time zone t clock_timestamp()',
        'saved_by uuid t',
        'source text t',
    ], q{registry's};
    is_deeply table_in($_), table_in('registry'), "$_: the same" for qw( was_there came_later );
    is db()->query(q{SELECT to_regnamespace('no_schema')})->array->[0], undef, 'the tenant without a schema got none';
    sqitch_ok( 'verify passes', 'verify' );
};

subtest 'a tenant that was there is on version 1' => sub {
    is_deeply db()->query('SELECT DISTINCT theme_version, theme_is_own FROM registry.tenants')->arrays->to_array, [ [ 1, 0 ] ],
        'each is, and none has a theme of its own';
    my $tenant = Registry::DAO::Tenant->find( db(), { slug => 'was_there' } );
    is_deeply [ $tenant->theme_version, $tenant->theme_is_own ], [ 1, 0 ], 'and says so';
    ok !eval { db()->query('UPDATE registry.tenants SET theme_version = 0'); 1 }, 'there is no version 0';
};

subtest 'verify finds a schema that was missed' => sub {
    my sub refused_ok ( $what, $break, $says ) {
        db()->query($break);
        my ( $ok, $said ) = sqitch('verify');
        ok !$ok, "$what: verify fails";
        like $said, $says, "$what: and says where";
    }
    my $of_table = 'theme_pages';
    refused_ok( "a tenant without $of_table", 'ALTER TABLE was_there.theme_pages RENAME TO gone', qr/schema was_there lacks the table theme_pages/ );
    refused_ok( "registry without $of_table too", 'ALTER TABLE registry.theme_pages RENAME TO gone', qr/schema registry lacks the table theme_pages/ );
    db()->query("ALTER TABLE $_.gone RENAME TO theme_pages") for qw( was_there registry );
    sqitch_ok( 'with both back it passes', 'verify' );

    for my $column (qw( id page source base_version saved_by saved_at )) {
        refused_ok( "without the column $column", "ALTER TABLE was_there.theme_pages RENAME $column TO gone", qr/schema was_there lacks the required column\(s\) $column\b/ );
        db()->query("ALTER TABLE was_there.theme_pages RENAME gone TO $column");
    }
    refused_ok( 'without the index', 'ALTER INDEX was_there.theme_pages_page_saved_at_idx RENAME TO gone', qr/schema was_there lacks its index/ );
    db()->query('ALTER INDEX was_there.gone RENAME TO theme_pages_page_saved_at_idx');
    for my $column (qw( theme_version theme_is_own )) {
        refused_ok( "tenants without $column", "ALTER TABLE registry.tenants RENAME $column TO gone", qr/registry\.tenants lacks the required column\(s\) $column\b/ );
        db()->query("ALTER TABLE registry.tenants RENAME gone TO $column");
    }

    # Gone and not only under another name.
    refused_ok( 'dropped', 'DROP TABLE was_there.theme_pages', qr/schema was_there lacks the table theme_pages/ );
    refused_ok( 'dropped in registry', 'DROP TABLE registry.theme_pages', qr/schema registry lacks the table theme_pages/ );
};

subtest 'it reverts and deploys again' => sub {
    is_deeply theme_columns('came_later'), [qw( theme_is_own theme_version )], 'a tenant made after it has the columns in its copy of tenants';
    sqitch_ok( 'it reverts', @REVERT );
    for my $schema (qw( registry was_there came_later )) {
        is table_in($schema), undef, "$schema: no table";
        is_deeply theme_columns($schema), [], "$schema: and neither column";
    }
    sqitch_ok( 'it deploys again', @DEPLOY );
    is_deeply table_in($_), table_in('registry'), "$_: the table is back" for qw( was_there came_later );
    is scalar @{ table_in('registry') }, 10, 'and in registry';
    sqitch_ok( 'verify passes', 'verify' );
};

done_testing;
