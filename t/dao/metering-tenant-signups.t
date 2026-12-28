#!/usr/bin/env perl
# ABOUTME: Tests that every studio signup is a metered use of registry's own `new studio signup`.
# ABOUTME: Pins the one event per studio, its holder, that a refused accept records nothing, and that no IP is kept.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::SoloVersion qw( solo_current_id );
use Test::Registry::Metering qw( events_for );
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowSteps::TenantPayment;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db  = $dao->db;
$dao->import_workflows( ['workflows/tenant-signup.yml'] );

my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'tenant-signup' } );
my $step     = Registry::DAO::WorkflowSteps::TenantPayment->create( $db, {
    workflow_id => $workflow->id, slug => 'metering-probe', description => 'probe',
    class => 'Registry::DAO::WorkflowSteps::TenantPayment',
} );
my $SOLO_CURRENT = solo_current_id($db);    # Solo's current version when this test starts
my $registry_id = $db->query(q{SELECT id FROM registry.tenants WHERE slug = 'registry'})->array->[0];
my $signups     = sub { $db->query(q{SELECT count(*) FROM registry.metering_events WHERE meter_key = 'tenant_signups'})->array->[0] };

sub signup ( $slug, $offer, %extra ) {
    my $run = Registry::DAO::WorkflowRun->create( $db, { workflow_id => $workflow->id, data => {
        name => "Studio $slug", subdomain => $slug, admin_name => 'Signup Admin',
        admin_email => "${slug}_admin\@test.example", admin_username => "${slug}_admin", admin_user_type => 'admin',
        profile => { name => "Studio $slug", slug => $slug }, %extra,
    } } );
    return ( $run, $run->process( $db, $step, { terms_accepted => 1, offer_version => $offer } ) );
}

subtest 'a studio provisioned through signup is one tenant_signups event' => sub {
    my ( $run, $result ) = signup( 'claystudio', $SOLO_CURRENT, __remote_address => '203.0.113.7' );
    ok $result->{tenant}, 'the studio is provisioned';
    my ($e) = events_for( $db, source_kind => 'tenant', source_id => $result->{tenant} )->@*;
    is $e->{meter_key},        'tenant_signups',    'of the tenant_signups meter';
    is $e->{resource_name},    'new studio signup', 'on registry\'s new studio signup';
    is $e->{holder_tenant_id}, $registry_id,        'held by registry';
    is_deeply $e->{labels}, { counts_toward_allowance => JSON::PP::false }, 'with no labels';
    is $signups->(), 1, 'and it is the only one';
};

subtest 'a signup refused at the accept records nothing' => sub {
    # This is the early stale-offer check, before the transaction opens: process()
    # already refuses a plan nobody offers, so a run whose carried offer went
    # stale is handed to _provision_tenant directly. The in-transaction Refused
    # path (the catch around Tenant->provision) is safe because the record comes
    # after that catch, and the rollback subtest below covers the transaction.
    my $before = $signups->();
    my $run    = Registry::DAO::WorkflowRun->create( $db, { workflow_id => $workflow->id, data => {
        name => 'Stale Studio', subdomain => 'stalestudio', admin_name => 'Stale Admin', admin_email => 'stale@test.example',
        admin_username => 'stale_admin', profile => { name => 'Stale Studio', slug => 'stalestudio' },
        selected_offer_version => '00000000-0000-4000-8000-00000000dead',
    } } );
    my $result = $step->_provision_tenant( $db, $run );
    ok !$result->{tenant}, 'nothing is provisioned';
    ok scalar $result->{errors}->@*, 'the applicant is asked to accept again';
    is $signups->(), $before, 'no tenant_signups event';
};

subtest 'an exception after the record rolls the event back with the tenant' => sub {
    my $before = $signups->();
    my $run = Registry::DAO::WorkflowRun->create( $db, { workflow_id => $workflow->id, data => {
        name => 'Gone Studio', subdomain => 'gonestudio', admin_name => 'Gone Admin', admin_email => 'gone@test.example',
        admin_username => 'gone_admin', profile => { name => 'Gone Studio', slug => 'gonestudio' },
        selected_offer_version => $SOLO_CURRENT } } );
    $db->query( 'DELETE FROM registry.workflow_runs WHERE id = ?', $run->id );   # update_data, after the record, then croaks
    ok !eval { $step->_provision_tenant( $db, $run ); 1 }, 'provisioning dies after the record';
    like $@, qr/not found during update_data/, '...in update_data';
    is $signups->(), $before, 'no tenant_signups event survives';
    ok !Registry::DAO::Tenant->find( $db, { slug => 'gonestudio' } ), 'nor the tenant';
    is $db->query('SELECT current_schema()')->array->[0], 'registry', 'search_path is registry again';
};

subtest 'the event keeps no ip address' => sub {
    my $clay = Registry::DAO::Tenant->find( $db, { slug => 'claystudio' } )
        or BAIL_OUT 'the first subtest\'s studio claystudio is missing';
    my ($e) = events_for( $db, source_kind => 'tenant', source_id => $clay->id )->@*;
    ok $e, 'there is an event to look in';
    unlike join( ' ', map { $_ // '' } map { ref $_ ? %$_ : $_ } values %$e ), qr/203\.0\.113\.7/, 'no column or label holds the address';
};

done_testing;
