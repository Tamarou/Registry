#!/usr/bin/env perl
# ABOUTME: workflow-requires-holding adds a nullable requires_holding to workflows in every schema, 'operator' on platform-fee-refund-exception.
# ABOUTME: copy_workflow carries it and keeps authored_by; the verify checks the data and the body; revert restores workflow-provenance's body.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::File qw( path tempfile );
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE = 'workflow-requires-holding';
my $SLUG   = 'platform-fee-refund-exception';
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

sub tenant ($slug) {
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES (?, ?)}, "Tenant $slug", $slug );
    $db->query( q{SELECT registry.clone_schema(?)}, $slug );
}

sub add_workflow ( $schema, $slug ) {
    $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description, first_step, roles, authored_by)
                   VALUES (?, ?, 'fixture', 'only', '{admin}', 'registry') RETURNING id}, ucfirst $slug, $slug )->array->[0];
}

sub registry_id ($slug) {
    $db->query( q{SELECT id FROM registry.workflows WHERE slug = ?}, $slug )->array->[0];
}

sub copy ( $schema, $slug ) {
    $db->query( q{SELECT registry.copy_workflow(?, ?)}, $schema, registry_id($slug) );
    $db->query( qq{SELECT requires_holding, authored_by FROM "$schema".workflows WHERE slug = ?}, $slug )->hash;
}

sub functiondef () {
    $db->query( q{SELECT pg_get_functiondef('registry.copy_workflow(text, uuid, text)'::regprocedure)} )->array->[0];
}

# Runs a sqitch command with its output captured: stderr is where psql prints
# NOTICEs and errors, and stdout carries sqitch's own "not ok" on a failed
# verify, which would otherwise read as TAP. Returns ( ok, output ).
sub sqitch_captured (@args) {
    my $file = tempfile;
    open my $out, '>&', \*STDOUT or die $!;
    open my $err, '>&', \*STDERR or die $!;
    open STDOUT, '>', "$file" or die $!;
    open STDERR, '>&', \*STDOUT or die $!;
    my $ok    = eval { $sqitch->run( 'sqitch', @args ); 1 };
    my $error = $@;
    open STDOUT, '>&', $out or die $!;
    open STDERR, '>&', $err or die $!;
    return ( $ok, $file->slurp . ( $ok ? '' : "$error" ) );
}

sub verify () { sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ) }

add_workflow( 'registry', $SLUG );
add_workflow( 'registry', 'plain-flow' );
tenant($_) for qw( rh_held rh_never );
add_workflow( 'rh_held', $SLUG );

# A tenant row whose schema has no workflows table at all.
$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'rh_bare')} );
$db->query( q{CREATE SCHEMA rh_bare} );

my ( $deployed, $deploy_out ) = sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE );

subtest 'schemas without the workflow deploy' => sub {
    ok $deployed, 'deploy succeeds with a schema lacking the workflow and one lacking the table' or diag $deploy_out;
    is $db->query( q{SELECT count(*) FROM rh_never.workflows WHERE requires_holding IS NOT NULL} )->array->[0], 0,
        'the schema without the workflow has no requirement anywhere';
    ok $db->query( q{SELECT 1 FROM information_schema.columns WHERE table_schema = 'rh_never'
                     AND table_name = 'workflows' AND column_name = 'requires_holding'} )->rows,
        'but has the column';
    ok !$db->query( q{SELECT 1 FROM pg_tables WHERE schemaname = 'rh_bare'} )->rows, 'the bare schema is skipped';
};

subtest 'every platform-fee-refund-exception row requires operator' => sub {
    for my $schema (qw( registry rh_held )) {
        is $db->query( qq{SELECT requires_holding FROM "$schema".workflows WHERE slug = ?}, $SLUG )->array->[0],
            'operator', "$schema: $SLUG requires operator";
    }
    is $db->query( q{SELECT requires_holding FROM registry.workflows WHERE slug = 'plain-flow'} )->array->[0],
        undef, 'another workflow requires nothing';
};

subtest 'copy_workflow names requires_holding and authored_by' => sub {
    my $def = functiondef();
    like $def, qr/\brequires_holding\b/, 'requires_holding';
    like $def, qr/\bauthored_by\b/,      'authored_by';
};

subtest 'a tenant provisioned after it keeps operator and authored_by' => sub {
    tenant('rh_late');
    is_deeply copy( 'rh_late', $SLUG ), { requires_holding => 'operator', authored_by => 'registry' },
        "the new tenant's copy requires operator and names its author";
    is_deeply copy( 'rh_late', 'plain-flow' ), { requires_holding => undef, authored_by => 'registry' },
        'a workflow with no requirement copies as NULL';
};

subtest 'verify passes' => sub {
    my ( $ok, $out ) = verify();
    ok $ok, 'on the deployed data' or diag $out;
};

subtest 'verify fails on a missing operator value' => sub {
    $db->query( q{UPDATE rh_held.workflows SET requires_holding = NULL WHERE slug = ?}, $SLUG );
    my ( $ok, $out ) = verify();
    ok !$ok, 'a NULL in one tenant schema fails the verify';
    like $out, qr/rh_held\.workflows: platform-fee-refund-exception does not require operator/, 'naming the schema';
    $db->query( q{UPDATE rh_held.workflows SET requires_holding = 'operator' WHERE slug = ?}, $SLUG );
    ( $ok, $out ) = verify();
    ok $ok, 'and passes once restored' or diag $out;
};

subtest 'verify fails when copy_workflow drops authored_by' => sub {
    my $current = functiondef();
    my ($roles_data) = path('sql/deploy/workflow-roles-data.sql')->slurp
        =~ /(CREATE OR REPLACE FUNCTION registry\.copy_workflow.*?COST 100;)/s;
    ok $roles_data, 'found the workflow-roles-data body';
    $db->query($roles_data);
    my ( $ok, $out ) = verify();
    ok !$ok, 'the workflow-roles-data body fails the verify';
    like $out, qr/copy_workflow does not copy authored_by/, 'naming authored_by';
    $db->query($current);
    ( $ok, $out ) = verify();
    ok $ok, 'and the deployed body passes again' or diag $out;
};

subtest 'revert keeps authored_by' => sub {
    my ( $ok, $out ) = sqitch_captured( 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" );
    ok $ok, 'reverts' or diag $out;
    ok !$db->query( q{SELECT 1 FROM information_schema.columns WHERE column_name = 'requires_holding'
                     AND table_name = 'workflows'} )->rows, 'the column is gone from every schema';
    unlike functiondef(), qr/requires_holding/, 'copy_workflow no longer names it';

    tenant('rh_after_revert');
    $db->query( q{SELECT registry.copy_workflow(?, ?)}, 'rh_after_revert', registry_id($SLUG) );
    is $db->query( q{SELECT authored_by FROM rh_after_revert.workflows WHERE slug = ?}, $SLUG )->array->[0],
        'registry', "a tenant provisioned after the revert still has authored_by on its copy";

    ( $ok, $out ) = sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE );
    ok $ok, 'deploys again' or diag $out;
    is $db->query( q{SELECT requires_holding FROM rh_after_revert.workflows WHERE slug = ?}, $SLUG )->array->[0],
        'operator', 'and the redeploy sets the value in the newer tenant too';
    ( $ok, $out ) = verify();
    ok $ok, 'which verifies' or diag $out;
};

done_testing;
