#!/usr/bin/env perl
# ABOUTME: The admin dashboard says how much of the 200 bulk-email allowance is used, until a verified domain lifts it.
# ABOUTME: The line is the data the step prepares, rendered by the dashboard's own partial.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::JSON qw( true );

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Notification;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Test::Registry::Helpers qw( own_run_right );
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'bd_admin', name => 'BD Admin', email => 'admin@bd.test', user_type => 'admin' } );
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'bd', slug => 'bd', users => [$admin] } );
accept_solo( $db, $tenant );
my $studio = $dao->connect_schema('bd')->db;

Registry::DAO::MeteringEvent->record( $studio, {
    meter_key => 'email_sends', resource => 'email sending', source_kind => 'notification',
    source_id => $db->query('SELECT gen_random_uuid()')->array->[0],
    labels => { type => 'message_announcement', bulk => true } } ) for 1 .. 140;

my $workflow = Registry::DAO::Workflow->create( $studio, { name => 'Dash', slug => 'dash-bulk', description => 'd' } );
own_run_right( $studio, $workflow );
Registry::DAO::WorkflowStep->create( $studio, {
    workflow_id => $workflow->id, slug => 'dashboard-overview',
    class => 'Registry::DAO::WorkflowSteps::AdminDashboardOverview', description => 'Overview' } );
$workflow->update( $studio, { first_step => 'dashboard-overview' }, { id => $workflow->id } );
$workflow = Registry::DAO::Workflow->find( $studio, { id => $workflow->id } );
my $step = $workflow->get_step( $studio, { slug => 'dashboard-overview' } );
my $run  = $workflow->new_run($studio);
$run->update_data( $studio, { __tenant_slug => 'bd' } );

my $t = Test::Registry::Mojo->new('Registry');
# The real dashboard page, rendered from the step's real data, for $who signed in on bd's host.
sub page ( $data, $who = $admin ) {
    my $c = $t->app->build_controller;
    $c->req->headers->host('bd.localhost');
    $c->stash( current_user => { id => $who->id } );
    return $c->render_to_string( template => 'admin-dashboard/dashboard-overview', %$data, run => $run ) // '';
}
sub line ($html) { $html =~ m{(<div class="alert" id="bulk-allowance">.*?</div>)}s ? $1 : '' }
sub text ($html) { $html =~ s/<[^>]+>//gr =~ s/\s+/ /gr =~ s/^ | $//gr }

subtest 'an unverified studio sees what it has used, queued mail included' => sub {
    Registry::DAO::Notification->create( $studio, {
        user_id => Registry::DAO::User->create( $studio, { username => "bd_q$_", name => 'Q', email => "q$_\@bd.test", user_type => 'parent' } )->id,
        type => 'message_announcement', channel => 'email', subject => 's', message => 'm' } ) for 1 .. 3;
    my $data = $step->prepare_template_data( $studio, $run );
    is_deeply $data->{bulk_allowance}, { used => 143, units => 200 }, '140 sent + 3 queued';
    my $html = line( page($data) );
    is text($html), '143 of 200 bulk emails used. Verify your domain to remove the limit.';
    like $html, qr{<a [^>]*href="/admin/domains"[^>]*>Verify your domain to remove the limit\.</a>}, 'the second sentence links to /admin/domains';
};

subtest 'staff see the line without the link they may not follow' => sub {
    my $staff = Registry::DAO::User->create( $db, { username => 'bd_staff', name => 'BD Staff', email => 'staff@bd.test', user_type => 'staff' } );
    $tenant->add_user( $db, $staff, 0, 'staff' );
    my $html = line( page( $step->prepare_template_data( $studio, $run ), $staff ) );
    is text($html), '143 of 200 bulk emails used. An admin can verify your domain to remove the limit.';
    unlike $html, qr{/admin/domains}, 'with no link to the admin-only domains page';
};

subtest 'a verified domain removes the line' => sub {
    $db->insert( 'tenant_domains', { tenant_id => $tenant->id, domain => 'bd.example.com', status => 'verified', verified_at => \'now()' } );
    my $data = $step->prepare_template_data( $studio, $run );
    ok !exists $data->{bulk_allowance}, 'no data';
    is line( page($data) ), '', 'and nothing rendered on the page';
};

subtest 'a tenant with no allowance has no line' => sub {
    my $platform_run = $workflow->new_run($studio);
    $platform_run->update_data( $studio, { __tenant_slug => 'registry' } );
    ok !exists $step->prepare_template_data( $studio, $platform_run )->{bulk_allowance};
};

done_testing;
