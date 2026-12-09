#!/usr/bin/env perl
# ABOUTME: The entitlement-change-adds-destination migration clears registry's stored change workflow, runs and their holds.
# ABOUTME: A run holding seats must not stop it (holds.workflow_run_id has no cascade); a tenant's copy is left alone.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::Pg;

my $change = 'entitlement-change-adds-destination';
my $pg     = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;
my $sqitch = App::Sqitch->new;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$change^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Old Copy', 'oldcopy')} );
$db->query( q{SELECT registry.clone_schema('oldcopy')} );

# The stored workflow as the importer left it, with a run that holds seats.
sub stored_change () {
    my $wf = $db->query( q{INSERT INTO registry.workflows (name, slug, roles)
        VALUES ('Entitlement Change', 'entitlement-change', ARRAY['parent']) RETURNING id} )->hash->{id};
    $db->query( q{INSERT INTO registry.workflow_steps (slug, workflow_id, class)
        VALUES ('choose-target', ?, 'Registry::DAO::WorkflowStep')}, $wf );
    my $run = $db->query( q{INSERT INTO registry.workflow_runs (workflow_id) VALUES (?) RETURNING id}, $wf )->hash->{id};
    my $res = $db->query( q{INSERT INTO registry.resources (name, kind, capacity) VALUES ('Seats', 'finite', 4) RETURNING id} )->hash->{id};
    $db->query( q{INSERT INTO registry.holds (resource_id, units, workflow_run_id, expires_at)
        VALUES (?, 1, ?, now() + interval '15 minutes')}, $res, $run );
    return $res;
}
sub count ($sql) { $db->query($sql)->array->[0] }

my $res = stored_change();
my $tenant_wf = $db->query( q{INSERT INTO oldcopy.workflows (name, slug, roles)
    VALUES ('Entitlement Change', 'entitlement-change', ARRAY['parent']) RETURNING id} )->hash->{id};

$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $change );
is count(q{SELECT count(*) FROM registry.workflows WHERE slug = 'entitlement-change'}), 0, 'registry\'s stored workflow is cleared';
is count('SELECT count(*) FROM registry.workflow_runs'), 0, 'with its runs';
is count('SELECT count(*) FROM registry.holds'), 0, 'and the seats those runs held';
is count(q{SELECT count(*) FROM oldcopy.workflows WHERE slug = 'entitlement-change'}), 1, 'a tenant\'s copy is left as it was';

stored_change();
$sqitch->run( 'sqitch', 'revert', '-y', '-t', $pg->uri, '--to', "$change^" );
is count('SELECT count(*) FROM registry.holds') + count('SELECT count(*) FROM registry.workflow_runs'), 0,
    'the revert clears a holding run too';

undef $db;
done_testing;
