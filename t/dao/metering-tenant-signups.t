#!/usr/bin/env perl
# ABOUTME: Tests that every studio signup is a metered use of registry's own `new studio signup`.
# ABOUTME: Pins the one event per studio, its holder, that a refused accept records nothing, and that no IP is kept.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Metering qw( events_for );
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
my $SOLO_V4     = '8f6581c5-d82a-4bc8-146f-5366c29e6a86';
my $registry_id = $db->query(q{SELECT id FROM registry.tenants WHERE slug = 'registry'})->array->[0];
my $signups     = sub { $db->query(q{SELECT count(*) FROM registry.metering_events WHERE meter_key = 'tenant_signups'})->array->[0] };

sub signup ( $slug, $offer, %extra ) {
    my $run = Registry::DAO::WorkflowRun->create( $db, { workflow_id => $workflow->id, data => {
        name => "Studio $slug", subdomain => $slug, admin_name => 'Signup Admin',
        admin_email => "${slug}_admin\@test.example", admin_username => "${slug}_admin", admin_user_type => 'admin',
        profile => { name => "Studio $slug", slug => $slug }, %extra,
    } } );
    return ( $run, $run->process( $db, $step, { offer_version => $offer } ) );
}

subtest 'a studio provisioned through signup is one tenant_signups event' => sub {
    my ( $run, $result ) = signup( 'claystudio', $SOLO_V4, __remote_address => '203.0.113.7' );
    ok $result->{tenant}, 'the studio is provisioned';
    my ($e) = events_for( $db, source_kind => 'tenant', source_id => $result->{tenant} )->@*;
    is $e->{meter_key},        'tenant_signups',    'of the tenant_signups meter';
    is $e->{resource_name},    'new studio signup', 'on registry\'s new studio signup';
    is $e->{holder_tenant_id}, $registry_id,        'held by registry';
    is_deeply $e->{labels}, {}, 'with no labels';
    is $signups->(), 1, 'and it is the only one';
};

subtest 'a signup refused at the accept records nothing' => sub {
    # process() already refuses a plan nobody offers, so the accept's own re-check
    # (the _requote path) is reached with a run whose carried offer went stale.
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

subtest 'the event keeps no ip address' => sub {
    my ($e) = events_for( $db, source_kind => 'tenant', source_id => $db->query(q{SELECT id FROM registry.tenants WHERE slug = 'claystudio'})->array->[0] )->@*;
    ok $e, 'there is an event to look in';
    unlike join( ' ', map { $_ // '' } map { ref $_ ? %$_ : $_ } values %$e ), qr/203\.0\.113\.7/, 'no column or label holds the address';
};

done_testing;
