#!/usr/bin/env perl
# ABOUTME: program-creation-admin-only narrows program-creation's roles to [admin] in registry and every tenant schema.
# ABOUTME: An edited copy keeps its roles and is named in a NOTICE; verify fails on a row still admitting staff; revert widens every [admin] row.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::File qw( tempfile );
use Mojo::Pg;
use YAML::XS ();
use experimental 'signatures';

my $CHANGE = 'program-creation-admin-only';
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

sub tenant ($slug) {
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES (?, ?)}, "Tenant $slug", $slug );
    $db->query( q{SELECT registry.clone_schema(?)}, $slug );
}

sub workflow ( $schema, $slug, $roles ) {
    $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description, first_step, roles, authored_by)
                   VALUES (?, ?, 'fixture', 'first', ?, 'registry')}, $slug, $slug, $roles );
}

sub roles_of ( $schema, $slug = 'program-creation' ) {
    $db->query( qq{SELECT roles FROM "$schema".workflows WHERE slug = ?}, $slug )->array->[0];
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

my $DEFAULT = [qw( admin staff )];
my $EDITED  = [qw( admin staff parent )];

workflow( 'registry', 'program-creation', $DEFAULT );
workflow( 'registry', 'program-setup',    $DEFAULT );
tenant($_) for qw( pca_copy pca_reordered pca_edited pca_restricted pca_never );
workflow( 'pca_copy',       'program-creation', $DEFAULT );
workflow( 'pca_reordered',  'program-creation', [qw( staff admin )] );
workflow( 'pca_edited',     'program-creation', $EDITED );
# A tenant that restricted program creation to its admins before the deploy.
workflow( 'pca_restricted', 'program-creation', ['admin'] );

# A tenant row whose schema has no workflows table at all.
$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'pca_bare')} );
$db->query( q{CREATE SCHEMA pca_bare} );

subtest 'the YAML declares admin alone' => sub {
    my $yaml = YAML::XS::LoadFile('workflows/program-creation.yml');
    is_deeply $yaml->{roles}, ['admin'], 'workflows/program-creation.yml roles are [admin]';
};

my ( $deployed, $deploy_out ) = sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE );

subtest 'stored program-creation rows narrow to admin' => sub {
    ok $deployed, 'deploy succeeds with a schema lacking the workflow and one lacking the table' or diag $deploy_out;
    is_deeply roles_of($_), ['admin'], "$_: program-creation admits admin alone" for qw( registry pca_copy pca_reordered );
    is_deeply roles_of( 'registry', 'program-setup' ), $DEFAULT, 'another workflow keeps its roles';
    is_deeply roles_of('pca_edited'), $EDITED, 'an edited copy keeps its roles';
    like $deploy_out, qr/pca_edited\.program-creation/, 'and is named in a NOTICE';
    unlike $deploy_out, qr/pca_copy\.program-creation/, 'a narrowed copy is not named';
    is $db->query(q{SELECT count(*) FROM pca_never.workflows})->array->[0], 0, 'the schema without it gains nothing';
};

subtest 'verify passes' => sub {
    my ( $ok, $out ) = verify();
    ok $ok, 'on the deployed data' or diag $out;
};

subtest 'verify fails on a row still admitting admin and staff' => sub {
    $db->query( q{UPDATE pca_copy.workflows SET roles = '{staff,admin}' WHERE slug = 'program-creation'} );
    my ( $ok, $out ) = verify();
    ok !$ok, 'the default roles restored in one tenant schema fail the verify';
    like $out, qr/pca_copy\.program-creation.*admin and staff/, 'naming the schema';
    $db->query( q{UPDATE pca_copy.workflows SET roles = '{admin}' WHERE slug = 'program-creation'} );
    ( $ok, $out ) = verify();
    ok $ok, 'and passes once narrowed again' or diag $out;
};

subtest 'revert restores admin and staff' => sub {
    my ( $ok, $out ) = sqitch_captured( 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" );
    ok $ok, 'reverts' or diag $out;
    is_deeply roles_of($_), $DEFAULT, "$_: program-creation admits admin and staff again" for qw( registry pca_copy pca_reordered );
    is_deeply roles_of('pca_edited'), $EDITED, "the edited copy's roles are as they were";
    is_deeply roles_of( 'registry', 'program-setup' ), $DEFAULT, 'another workflow is untouched';

    # The documented limit (the revert script's header): the deploy recorded
    # nothing of which rows it moved, so a copy already admin alone before it
    # reads the same as one it narrowed, and the revert widens both.
    is_deeply roles_of('pca_restricted'), $DEFAULT,
      'a copy admin alone before the deploy is widened too: the revert cannot tell it from one the deploy narrowed';

    ( $ok, $out ) = sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE );
    ok $ok, 'deploys again' or diag $out;
    is_deeply roles_of('pca_copy'), ['admin'], 'and narrows the copy again';
    ( $ok, $out ) = verify();
    ok $ok, 'which verifies' or diag $out;
};

done_testing;
