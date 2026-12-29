#!/usr/bin/env perl
# ABOUTME: Tests that a studio signup still commits when no queue is there to take its meter_billing_setup run, and says so at warn when there is a log.
# ABOUTME: First no Minion is registered (silent), then one whose tables are gone (warned in its app log); each real enqueue dies and the signup goes on.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojolicious;
use Minion;
use Mojo::Pg;
use Mojo::Log;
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

sub signup ($slug) {
    my $run = Registry::DAO::WorkflowRun->create( $db, { workflow_id => $workflow->id, data => {
        name => "Studio $slug", subdomain => $slug, admin_name => 'Signup Admin',
        admin_email => "${slug}_admin\@test.example", admin_username => "${slug}_admin", admin_user_type => 'admin',
        profile => { name => "Studio $slug", slug => $slug },
    } } );
    return $run->process( $db, $step, { terms_accepted => 1, offer_version => solo_current_id($db) } );
}
sub committed ($slug) { $db->query( q{SELECT 1 FROM registry.tenants WHERE slug = ?}, $slug )->rows }

subtest 'no queue is registered: the signup goes on, silently, with no log to write to' => sub {
    my @warned;
    my $result = do { local $SIG{__WARN__} = sub { push @warned, @_ }; signup('quietstudio') };
    ok $result->{tenant}, 'the studio is provisioned all the same';
    ok committed('quietstudio'), 'and committed';
    is_deeply \@warned, [], 'and prints nothing';
};

subtest 'the queue is registered but its tables are gone: the app log says so at warn' => sub {
    my $app    = Mojolicious->new;
    # A queue of its own in a scratch schema, then taken away: the real enqueue meets a missing table.
    $db->query('CREATE SCHEMA minion_probe');
    my $minion = Minion->new( Pg => Mojo::Pg->new( $test_db->uri )->search_path( ['minion_probe'] ) );
    $db->query('DROP SCHEMA minion_probe CASCADE');
    $minion->app($app);
    $app->helper( minion => sub { $minion } );
    open my $fh, '>', \my $logged or die $!;
    $app->log( Mojo::Log->new( handle => $fh, level => 'debug' ) );
    Registry::Job::MeterBillingSetup->register($app);
    ok !eval { Registry::Job::MeterBillingSetup->minion->enqueue('meter_billing_setup'); 1 }, 'the real enqueue fails';

    my @warned;
    my $result = do { local $SIG{__WARN__} = sub { push @warned, @_ }; signup('loudstudio') };
    ok $result->{tenant}, 'the studio is provisioned all the same';
    ok committed('loudstudio'), 'and committed';
    like $logged, qr/\[warn\] .*could not queue meter_billing_setup.*(?:minion_probe|relation|does not exist)/s, 'the app log has it at warn, with the cause';
    is_deeply \@warned, [], 'and nothing else is printed';
};

done_testing;
