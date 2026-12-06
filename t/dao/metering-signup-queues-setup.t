#!/usr/bin/env perl
# ABOUTME: Tests that a studio signup queues one meter_billing_setup run after it commits, and never fails if it cannot.
# ABOUTME: Real Minion on real Postgres; the signup is the tenant-signup workflow's own payment step.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw( solo_current_id );
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowSteps::TenantPayment;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $t       = Test::Registry::Mojo->new('Registry');
my $minion  = $t->app->minion;
$dao->import_workflows( ['workflows/tenant-signup.yml'] );

my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'tenant-signup' } );
my $step     = Registry::DAO::WorkflowSteps::TenantPayment->create( $db, {
    workflow_id => $workflow->id, slug => 'queue-probe', description => 'probe',
    class => 'Registry::DAO::WorkflowSteps::TenantPayment',
} );
my $SOLO_CURRENT = solo_current_id($db);
my $queued = sub { $minion->jobs( { tasks => ['meter_billing_setup'], states => ['inactive'] } )->total };

sub signup ($slug) {
    my $run = Registry::DAO::WorkflowRun->create( $db, { workflow_id => $workflow->id, data => {
        name => "Studio $slug", subdomain => $slug, admin_name => 'Signup Admin',
        admin_email => "${slug}_admin\@test.example", admin_username => "${slug}_admin", admin_user_type => 'admin',
        profile => { name => "Studio $slug", slug => $slug },
    } } );
    return $run->process( $db, $step, { offer_version => $SOLO_CURRENT } );
}

subtest 'a signup queues one setup run, at once' => sub {
    my $before = $queued->();
    my $result = signup('queuedstudio');
    ok $result->{tenant}, 'the studio is provisioned';
    is $queued->(), $before + 1, 'one more setup run is waiting';
    my $job = $minion->jobs( { tasks => ['meter_billing_setup'], states => ['inactive'] } )->next;
    cmp_ok $job->{delayed}, '<=', $job->{created}, 'it is not delayed';
};

subtest 'a queue that cannot be reached never stops a signup' => sub {
    my $before = $queued->();
    no warnings qw( redefine once );
    local *Minion::enqueue = sub { die "the queue is down\n" };
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    my $result = signup('quietstudio');
    is scalar @warned, 1, 'one line is logged, not swallowed in silence';
    like $warned[0], qr/meter_billing_setup not queued for quietstudio: the queue is down/, 'naming the studio and the cause';
    ok $result->{tenant}, 'the studio is provisioned all the same';
    ok $db->query( q{SELECT 1 FROM registry.tenants WHERE slug = 'quietstudio'} )->rows, 'and committed';
    is $queued->(), $before, 'nothing was queued';
};

done_testing;
