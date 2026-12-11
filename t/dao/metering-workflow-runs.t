#!/usr/bin/env perl
# ABOUTME: Tests that every workflow run is a metered use, recorded against the run right that admits it.
# ABOUTME: Pins the labels (workflow, provenance, started_by), the closed started_by vocabulary and the refusal of a run nothing grants.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Metering qw( events_for );
use Test::Registry::OperatorRight qw( grant_in_schema );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
import_all_workflows($dao);
my $db = $dao->db;

my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'run_admin', name => 'Run Admin', email => 'admin@runs.test', user_type => 'admin' } );
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Run Studio', slug => 'runstudio', users => [$admin] } );
my $solo   = accept_solo( $dao, $tenant );
my $tdb    = $dao->connect_schema('runstudio')->db;

my $checkout = Registry::DAO::Workflow->find( $tdb, { slug => 'session-checkout' } )
    or die 'the studio has no session-checkout copy';
my $events = sub ($run) { events_for( $db, source_kind => 'workflow_run', source_id => $run->id ) };

subtest 'a run is recorded against the run right that admits it' => sub {
    my $run = $checkout->new_run( $tdb, { started_by => 'parent' } );
    my ($e) = $events->($run)->@*;
    is $e->{resource_name}, 'run:session-checkout', 'on the workflow run right';
    is $e->{meter_key}, 'workflow_runs', 'of the workflow_runs meter';
    is $e->{holder_tenant_id}, $tenant->id, 'held by the studio';
    is $e->{entitlement_id}, $solo->{entitlement}->id, 'against the Solo entitlement';
    is_deeply $e->{labels}, { workflow => 'session-checkout', provenance => 'registry', started_by => 'parent', counts_toward_allowance => JSON::PP::false }, 'labelled, with its author';
    ok !exists $run->data->{started_by}, 'started_by is not stored on the run';
    is scalar $tdb->select( 'workflow_runs', 'id', { id => $run->id } )->rows, 1, 'and the run exists';
};

subtest 'a tenant-written workflow counts under its own run right, in its own ledger' => sub {
    my $own = Registry::DAO::Workflow->create( $tdb, { slug => 'my-own-flow', name => 'Mine', description => 'tenant written' } );
    my $right = Registry::DAO::Workflow->grant_own_run_right( $tdb, $tenant, $own );
    my $run = $own->new_run($tdb);
    my $e = $tdb->query( q{SELECT e.*, r.name AS resource_name FROM metering_events e JOIN resources r ON r.id = e.resource_id
                            WHERE e.source_id = ?}, $run->id )->expand->hash;
    is $e->{resource_name}, 'run:my-own-flow', 'on its own resource, not workflow-creation';
    is $e->{entitlement_id}, $right->id, 'against its own entitlement';
    is_deeply $e->{labels}, { workflow => 'my-own-flow', provenance => 'runstudio', started_by => 'anonymous', counts_toward_allowance => JSON::PP::false }, 'labelled with its author';
    is scalar $events->($run)->@*, 0, 'and nothing in registry\'s ledger';
};

subtest 'a run from a job is anonymous' => sub {
    my $run = $checkout->new_run($tdb);
    is $events->($run)->[0]{labels}{started_by}, 'anonymous', 'no started_by is anonymous';
};

subtest 'an unknown started_by is refused' => sub {
    my $before = $db->query('SELECT count(*) FROM registry.metering_events')->array->[0];
    my $runs   = $tdb->query('SELECT count(*) FROM workflow_runs')->array->[0];
    throws_ok { $checkout->new_run( $tdb, { started_by => 'robot' } ) } qr/started_by/, 'croaks naming started_by';
    is $db->query('SELECT count(*) FROM registry.metering_events')->array->[0], $before, 'no event';
    is $tdb->query('SELECT count(*) FROM workflow_runs')->array->[0], $runs, 'and no run';
};

subtest 'a workflow nothing grants a right to is refused, with no run and no event' => sub {
    # A studio's own workflow whose slug only differs in case from registry's: it is the studio's, and the
    # studio holds no `run:SESSION-CHECKOUT` right.
    my $fixture = Registry::DAO::Workflow->create( $tdb, { slug => 'SESSION-CHECKOUT', name => 'Shouting', description => 'x' } );
    my $runs    = $tdb->query('SELECT count(*) FROM workflow_runs')->array->[0];
    throws_ok { $fixture->new_run($tdb) } 'Registry::DAO::Entitlement::Refused', 'refused';
    is $tdb->query('SELECT count(*) FROM workflow_runs')->array->[0], $runs, 'no run';
    is $tdb->query(q{SELECT count(*) FROM metering_events WHERE labels->>'workflow' = 'SESSION-CHECKOUT'})->array->[0], 0, 'no event';
};

subtest 'a right the studio holds from registry runs a copy registry no longer ships' => sub {
    grant_in_schema( $dao, 'registry', $tenant->id, 'run:held-retired' );
    my $copy = Registry::DAO::Workflow->create( $tdb, { slug => 'held-retired', name => 'Held', description => 'x', authored_by => 'registry' } );
    my ($e) = $events->( $copy->new_run($tdb) )->@*;
    is $e->{resource_name}, 'run:held-retired', 'the held right';
    ok $e->{entitlement_id}, 'granted by it';
};

subtest 'an operator started run is labelled operator' => sub {
    my $run = $checkout->new_run( $tdb, { started_by => 'operator' } );
    is $events->($run)->[0]{labels}{started_by}, 'operator', 'the vocabulary has operator';
};

done_testing;
