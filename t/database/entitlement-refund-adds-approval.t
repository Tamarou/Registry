#!/usr/bin/env perl
# ABOUTME: The entitlement-refund-adds-approval migration clears registry's stored refund workflow, its runs and their requests.
# ABOUTME: A run with a request, hold or waitlist offer must not stop it (their workflow_run_id has no cascade); a tenant's copy is left alone.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::Pg;

my $change = 'entitlement-refund-adds-approval';
my $pg     = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;
my $sqitch = App::Sqitch->new;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$change^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Old Copy', 'oldcopy')} );
$db->query( q{SELECT registry.clone_schema('oldcopy')} );

# The stored workflow as the importer left it, with a run that has a pending request.
# The request's booking and asker are not rows here: the foreign keys are set aside for the insert.
sub stored_refund () {
    my $wf = $db->query( q{INSERT INTO registry.workflows (name, slug, roles)
        VALUES ('Entitlement Refund', 'entitlement-refund', ARRAY['parent']) RETURNING id} )->hash->{id};
    $db->query( q{INSERT INTO registry.workflow_steps (slug, workflow_id, class)
        VALUES ('apply', ?, 'Registry::DAO::WorkflowStep')}, $wf );
    my $run = $db->query( q{INSERT INTO registry.workflow_runs (workflow_id) VALUES (?) RETURNING id}, $wf )->hash->{id};
    my $tx = $db->begin;
    $db->query(q{SET LOCAL session_replication_role = replica});
    $db->query( q{INSERT INTO registry.entitlement_requests (entitlement_id, kind, workflow_run_id, outcome, requested_by)
        VALUES (gen_random_uuid(), 'refund', ?, '{}', gen_random_uuid())}, $run );
    $db->query( q{INSERT INTO registry.waitlist_entries (resource_id, family_member_id, payer_user_id, workflow_run_id)
        VALUES (gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), ?)}, $run );
    my $res = $db->query( q{INSERT INTO registry.resources (name, kind, capacity) VALUES ('Seats', 'finite', 4) RETURNING id} )->hash->{id};
    $db->query( q{INSERT INTO registry.holds (resource_id, units, workflow_run_id, expires_at)
        VALUES (?, 1, ?, now() + interval '15 minutes')}, $res, $run );
    $tx->commit;
}
sub count ($sql) { $db->query($sql)->array->[0] }

stored_refund();
my $tenant_wf = $db->query( q{INSERT INTO oldcopy.workflows (name, slug, roles)
    VALUES ('Entitlement Refund', 'entitlement-refund', ARRAY['parent']) RETURNING id} )->hash->{id};

$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $change );
is count(q{SELECT count(*) FROM registry.workflows WHERE slug = 'entitlement-refund'}), 0, 'registry\'s stored workflow is cleared';
is count('SELECT count(*) FROM registry.workflow_runs'), 0, 'with its runs';
is count('SELECT count(*) FROM registry.entitlement_requests'), 0, 'and their requests';
is count('SELECT count(*) FROM registry.holds') + count('SELECT count(*) FROM registry.waitlist_entries'), 0, 'and any hold or waitlist offer naming them';
is count(q{SELECT count(*) FROM oldcopy.workflows WHERE slug = 'entitlement-refund'}), 1, 'a tenant\'s copy is left as it was';

stored_refund();
$sqitch->run( 'sqitch', 'revert', '-y', '-t', $pg->uri, '--to', "$change^" );
is count('SELECT count(*) FROM registry.entitlement_requests') + count('SELECT count(*) FROM registry.workflow_runs'), 0,
    'the revert clears a run with a request too';

undef $db;
done_testing;
