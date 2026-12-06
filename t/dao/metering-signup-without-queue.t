#!/usr/bin/env perl
# ABOUTME: Tests that a studio signup still commits when no queue is there to take its meter_billing_setup run.
# ABOUTME: No app is built, so no Minion is registered and the real enqueue dies, as it would with the queue gone; the signup stays silent.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::SoloVersion qw( solo_current_id );
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowSteps::TenantPayment;
use Registry::Job::MeterBillingSetup;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$dao->import_workflows( ['workflows/tenant-signup.yml'] );

my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'tenant-signup' } );
my $step     = Registry::DAO::WorkflowSteps::TenantPayment->create( $db, {
    workflow_id => $workflow->id, slug => 'queue-probe', description => 'probe',
    class => 'Registry::DAO::WorkflowSteps::TenantPayment',
} );

ok !eval { Registry::Job::MeterBillingSetup->minion; 1 }, 'no queue is registered';
like $@, qr/not registered with any app/, 'so the enqueue cannot be made';

my $slug = 'quietstudio';
my $run  = Registry::DAO::WorkflowRun->create( $db, { workflow_id => $workflow->id, data => {
    name => "Studio $slug", subdomain => $slug, admin_name => 'Signup Admin',
    admin_email => "${slug}_admin\@test.example", admin_username => "${slug}_admin", admin_user_type => 'admin',
    profile => { name => "Studio $slug", slug => $slug },
} } );
my $result = $run->process( $db, $step, { offer_version => solo_current_id($db) } );
ok $result->{tenant}, 'the studio is provisioned all the same';
ok $db->query( q{SELECT 1 FROM registry.tenants WHERE slug = ?}, $slug )->rows, 'and committed';

done_testing;
