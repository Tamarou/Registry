#!/usr/bin/env perl
# ABOUTME: Each workflow row records who authored it and whether it is disabled, in registry and every tenant schema.
# ABOUTME: Covers the migration's backfill, copy_workflow, clone_schema and the DAO readers.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Mojo::File;

use Mojo::Pg;
use App::Sqitch;
use Test::Registry::DB;
use Test::Registry::Postgres;
use Registry::DAO::Workflow;
use Registry::DAO::Tenant;

# Rows written before the columns existed, carried forward by the migration
# alone. Its own database, deployed to the parent change.
{
    my $change = 'workflow-provenance';
    my $pg     = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;
    my $sqitch = App::Sqitch->new;
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$change^" );
    my $db = Mojo::Pg->new( $pg->uri )->db;
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'Backfill', 'backfilled' );
    $db->query( 'SELECT registry.clone_schema(?)', 'backfilled' );
    $db->query( 'INSERT INTO registry.workflows (name, slug) VALUES (?, ?)', 'Shared', 'shared-flow' );
    $db->query( 'INSERT INTO backfilled.workflows (name, slug) VALUES (?, ?)', $_, $_ )
      for qw(shared-flow own-flow);
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $change );

    my $by = sub ( $schema, $slug ) {
        $db->query( qq{SELECT authored_by, disabled_at FROM "$schema".workflows WHERE slug = ?}, $slug )->hash;
    };

    is_deeply $by->( registry => 'shared-flow' ), { authored_by => 'registry', disabled_at => undef },
      "registry rows are registry's, and enabled";
    is_deeply $by->( backfilled => 'shared-flow' ), { authored_by => 'registry', disabled_at => undef },
      "backfill marks copies as registry's";
    is_deeply $by->( backfilled => 'own-flow' ), { authored_by => 'backfilled', disabled_at => undef },
      "backfill marks the rest as the tenant's";
    $db->disconnect;    # before $pg goes, or the handle's cleanup warns
}

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

subtest 'a copy made after the change says registry' => sub {
    my $wf = Registry::DAO::Workflow->create( $dao, { name => 'Plat', slug => 'plat-flow', description => 'x' } );
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'Copy Target', 'copytarget' );
    $db->query( 'SELECT registry.clone_schema(?)', 'copytarget' );
    Registry::DAO::Tenant->_copy_platform_workflow( $db, 'copytarget', { id => $wf->id, slug => 'plat-flow' } );
    is_deeply $db->query( q{SELECT authored_by, disabled_at FROM copytarget.workflows WHERE slug = 'plat-flow'} )->hash,
      { authored_by => 'registry', disabled_at => undef }, 'registry authored it, and the copy is enabled';
};

subtest 'a new schema has both columns' => sub {
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'Fresh', 'fresh' );
    $db->query( 'SELECT registry.clone_schema(?)', 'fresh' );
    is_deeply [ map { $_->[0] } $db->query( q{
            SELECT column_name FROM information_schema.columns
             WHERE table_schema = 'fresh' AND table_name = 'workflows'
               AND column_name IN ('authored_by', 'disabled_at') ORDER BY column_name} )->arrays->each ],
      [qw(authored_by disabled_at)], 'authored_by and disabled_at are there';
};

subtest 'the DAO reads them' => sub {
    my $wf = Registry::DAO::Workflow->find( $dao, { slug => 'plat-flow' } );
    is $wf->authored_by, 'registry', 'authored_by';
    is $wf->disabled_at, undef,      'disabled_at';
};

subtest 'the deploy refuses a row another tenant authored' => sub {
    my $sql = Mojo::File->new('sql/verify/workflow-provenance.sql')->slurp;
    $sql =~ s/^(BEGIN|ROLLBACK);//mg;
    lives_ok { $db->query($sql) } 'verify passes on rows authored by registry or the schema itself';
    $db->query( q{INSERT INTO fresh.workflows (name, slug, authored_by) VALUES ('Stray', 'stray-flow', 'copytarget')} );
    throws_ok { $db->query($sql) } qr/fresh\.workflows has rows authored by another tenant: stray-flow by copytarget/,
      'verify fails, naming the schema, the workflow and its author';
    $db->query( q{DELETE FROM fresh.workflows WHERE slug = 'stray-flow'} );
};

done_testing;
