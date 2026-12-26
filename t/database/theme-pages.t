#!/usr/bin/env perl
# ABOUTME: theme-pages gives registry and every tenant schema the tables theme_pages and theme_settings, and those there before version 1.
# ABOUTME: Verify names a schema that was missed; revert takes both tables away everywhere.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Capture::Tiny qw( capture );
use File::Temp ();
use Mojo::File qw(path);
use Mojo::Pg;
use POSIX qw(WNOHANG);
use Time::HiRes qw( sleep time );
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

my @TABLES = qw( theme_pages theme_settings );

# The columns, keys, checks and indexes of the schema's table, as PostgreSQL writes them, without the schema's name.
my sub table_in ( $schema, $name ) {
    my $db    = db();
    my $table = $db->query( 'SELECT to_regclass(?)::oid', "$schema.$name" )->array->[0] // return undef;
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
my sub tables_in ($schema) { return [ map { table_in( $schema, $_ ) } @TABLES ] }
my sub settings_in ($schema) { return db()->query("SELECT version, is_own FROM $schema.theme_settings")->arrays->to_array }

subtest 'every schema has the table' => sub {
    is_deeply tables_in('registry'), [ undef, undef ], 'before the change there is none';
    my $tenants = db()->query( 'SELECT * FROM registry.tenants LIMIT 0' )->columns;
    undef $db;
    sqitch_ok( 'it deploys, with a tenant that has no schema', @DEPLOY );
    Registry::DAO::Tenant->provision( db(), { name => 'Came Later', slug => 'came_later', users => [] } );

    is_deeply tables_in('registry'), [
        [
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
        ],
        [
            'CHECK ((version > 0))',
            'CHECK (only_row)',
            'CREATE UNIQUE INDEX theme_settings_pkey ON theme_settings USING btree (only_row)',
            'PRIMARY KEY (only_row)',
            'is_own boolean t false',
            'only_row boolean t true',
            'version integer t',
        ],
    ], q{registry's};
    is_deeply tables_in($_), tables_in('registry'), "$_: the same" for qw( was_there came_later );
    is db()->query(q{SELECT to_regnamespace('no_schema')})->array->[0], undef, 'the tenant without a schema got none';
    is_deeply db()->query('SELECT * FROM registry.tenants LIMIT 0')->columns, $tenants, 'registry.tenants is as it was';
    sqitch_ok( 'verify passes', 'verify' );
};

subtest 'a tenant that was there is on version 1' => sub {
    is_deeply settings_in($_), [ [ 1, 0 ] ], "$_ is, and has no theme of its own" for qw( registry was_there );
};

subtest 'verify finds a schema that was missed' => sub {
    my sub refused_ok ( $what, $break, $says ) {
        db()->query($break);
        my ( $ok, $said ) = sqitch('verify');
        ok !$ok, "$what: verify fails";
        like $said, $says, "$what: and says where";
    }
    my %columns = ( theme_pages => [qw( id page source base_version saved_by saved_at )], theme_settings => [qw( only_row version is_own )] );
    for my $table (@TABLES) {
        for my $schema (qw( was_there registry )) {
            refused_ok( "$schema without $table", "ALTER TABLE $schema.$table RENAME TO gone", qr/schema $schema lacks the table $table/ );
            db()->query("ALTER TABLE $schema.gone RENAME TO $table");
        }
        for my $column ( $columns{$table}->@* ) {
            refused_ok( "$table without $column", "ALTER TABLE was_there.$table RENAME $column TO gone", qr/$table in schema was_there lacks the required column\(s\) $column\b/ );
            db()->query("ALTER TABLE was_there.$table RENAME gone TO $column");
        }
    }
    refused_ok( 'without the index', 'ALTER INDEX was_there.theme_pages_page_saved_at_idx RENAME TO gone', qr/schema was_there lacks its index/ );
    db()->query('ALTER INDEX was_there.gone RENAME TO theme_pages_page_saved_at_idx');
    refused_ok( 'registry without the row', 'DELETE FROM registry.theme_settings', qr/theme_settings in schema registry has no row/ );
    db()->query('INSERT INTO registry.theme_settings (version) VALUES (1)');
    sqitch_ok( 'with all of it back it passes', 'verify' );

    # The release that still serves during the deploy makes tenants without the row.
    db()->query('DELETE FROM was_there.theme_settings');
    sqitch_ok( 'a tenant without the row passes', 'verify' );

    # Gone and not only under another name.
    refused_ok( 'dropped', 'DROP TABLE was_there.theme_pages', qr/schema was_there lacks the table theme_pages/ );
    refused_ok( 'dropped in registry', 'DROP TABLE registry.theme_pages', qr/schema registry lacks the table theme_pages/ );
};

subtest 'it reverts and deploys again' => sub {
    sqitch_ok( 'it reverts', @REVERT );
    is_deeply tables_in($_), [ undef, undef ], "$_: neither table" for qw( registry was_there came_later );
    sqitch_ok( 'it deploys again', @DEPLOY );
    is_deeply tables_in($_), tables_in('registry'), "$_: the tables are back" for qw( was_there came_later );
    is_deeply [ map { scalar @$_ } tables_in('registry')->@* ], [ 10, 7 ], 'and in registry';
    is_deeply settings_in($_), [ [ 1, 0 ] ], "$_ is on version 1" for qw( registry was_there came_later );
    sqitch_ok( 'verify passes', 'verify' );
};

subtest 'a signup that overlaps the deploy gets the tables' => sub {
    my $LIMIT = 60;    # seconds, for each wait here
    sqitch_ok( 'the change is not there yet', @REVERT );
    my $signup = db();
    my $tx     = $signup->begin;
    $signup->query(q{INSERT INTO registry.tenants (name, slug) VALUES ('signing_up', 'signing_up')});
    $signup->query(q{SELECT registry.clone_schema('signing_up')});

    # A process of its own, which gives up when it waits too long for the lock.
    my $log = File::Temp->new;
    my $pid = fork // die "Cannot fork: $!";
    if ( !$pid ) {
        $ENV{PGOPTIONS} = "-c lock_timeout=${LIMIT}s";
        open STDOUT, '>',  "$log" or POSIX::_exit(1);
        open STDERR, '>&', \*STDOUT or POSIX::_exit(1);
        exec $^X, '-MApp::Sqitch', '-e', 'App::Sqitch->new->run(@ARGV)', 'sqitch', $DEPLOY[0], '-t', $pg->uri, @DEPLOY[ 1 .. $#DEPLOY ] or POSIX::_exit(1);
    }

    # Asks again until $code gives something, the deploy ends or the time is up.
    my $status;
    my sub wait_for ($code) {
        my $end = time + $LIMIT;
        while ( time < $end ) {
            my $found = $code->();
            return $found if $found;
            return 0      if defined $status;
            $status = $? if waitpid( $pid, WNOHANG ) == $pid;
            sleep 0.05;
        }
        return 0;
    }
    my $watch = db();
    ok wait_for( sub { $watch->query(q{SELECT count(*) FROM pg_locks WHERE relation = 'registry.tenants'::regclass AND NOT granted})->array->[0] } ),
        'the deploy waits for the signup';
    $tx->commit;
    ok wait_for( sub { defined $status } ), 'then it ends';
    if ( !defined $status ) {
        kill KILL => $pid;
        waitpid $pid, 0;
        $status = $?;
    }
    is( $status, 0, 'and has deployed' ) or diag path("$log")->slurp;
    is_deeply tables_in('signing_up'), tables_in('registry'), 'the new tenant has both tables';
    is_deeply [ map { $_ && scalar @$_ } tables_in('signing_up')->@* ], [ 10, 7 ], 'which are there';
    is_deeply scalar( eval { settings_in('signing_up') } ), [ [ 1, 0 ] ], 'with the row';
};

done_testing;
