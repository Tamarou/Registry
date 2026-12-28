#!/usr/bin/env perl
# ABOUTME: A tenant that cannot take payment must not look like an offline-payment offer to a parent.
# ABOUTME: And the tenant has to be told, rather than finding out when a parent gives up.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Registry::DAO;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Registry::DAO::Tenant;
use Test::Registry::Sessions qw( make_session session_offer held_cart );
use Test::Registry::Helpers qw( days_from_now own_run_right );
use Test::Registry::Async qw( settle );
use Registry::DAO::FamilyMember;

my $test_db     = Test::Registry::DB->new;
my $registry    = $test_db->db;
my $registry_db = $registry->db;

my $tenant = Test::Registry::Fixtures::create_tenant( $registry_db, {
    name => 'No Payments Studio', slug => 'no_payments',
} );
$registry_db->query( 'SELECT clone_schema(?)', 'no_payments' );
my $dao = Registry::DAO->new( url => $test_db->uri, schema => 'no_payments' );
my $db  = $dao->db;

# The tenant has no Connect account at all, which is the state every tenant
# starts in and the one the publish gate exists for.
ok !$tenant->stripe_connect_ready, 'the fixture tenant cannot take payment';

# Something priced and published, which is the only state worth warning about:
# a tenant running free programmes legitimately has no Connect account, and the
# publish gate lets them publish without one.
sub a_priced_published_session () {
    my $session = make_session( $db );
    session_offer( $db, $session, price_cents => 5000 );
    return $session;
}

# The tenant-facing half. A parent should never be the first to find out.
subtest 'the dashboard warns the tenant that a paid session cannot sell' => sub {
    a_priced_published_session();
    my $workflow = Registry::DAO::Workflow->create( $db, {
        name => 'Dash', slug => 'dash-unsellable', description => 'd',
    } );
    own_run_right( $db, $workflow );
    Registry::DAO::WorkflowStep->create( $db, {
        workflow_id => $workflow->id, slug => 'dashboard-overview',
        class => 'Registry::DAO::WorkflowSteps::AdminDashboardOverview',
        description => 'Overview',
    } );
    $workflow->update( $db, { first_step => 'dashboard-overview' }, { id => $workflow->id } );
    $workflow = Registry::DAO::Workflow->find( $db, { id => $workflow->id } );
    my $step = $workflow->get_step( $db, { slug => 'dashboard-overview' } );

    my $run = $workflow->new_run($db);
    $run->update_data( $db, { __tenant_slug => 'no_payments' } );

    my $data = $step->prepare_template_data( $db, $run );

    ok $data->{payments_blocked},
        'the dashboard is told that payments are not set up';
    is $data->{payments_blocked}{sessions}, 1,
        'and how many published sessions cannot take money';
    like $data->{payments_blocked}{action_url}, qr{/offer-publishing},
        'and where to go about it';
};

subtest 'a tenant with nothing priced is not nagged about Connect' => sub {
    # Free programmes do not need a Connect account, and the publish gate agrees.
    my $free = Test::Registry::Fixtures::create_tenant( $registry_db, {
        name => 'Free Studio', slug => 'free_studio',
    } );
    $registry_db->query( 'SELECT clone_schema(?)', 'free_studio' );
    my $free_dao = Registry::DAO->new( url => $test_db->uri, schema => 'free_studio' );

    my $workflow = Registry::DAO::Workflow->create( $free_dao->db, {
        name => 'Dash', slug => 'dash-free', description => 'd',
    } );
    own_run_right( $free_dao->db, $workflow );
    Registry::DAO::WorkflowStep->create( $free_dao->db, {
        workflow_id => $workflow->id, slug => 'dashboard-overview',
        class => 'Registry::DAO::WorkflowSteps::AdminDashboardOverview',
        description => 'Overview',
    } );
    $workflow->update( $free_dao->db, { first_step => 'dashboard-overview' },
        { id => $workflow->id } );
    $workflow = Registry::DAO::Workflow->find( $free_dao->db, { id => $workflow->id } );
    my $step = $workflow->get_step( $free_dao->db, { slug => 'dashboard-overview' } );

    my $run = $workflow->new_run( $free_dao->db );
    $run->update_data( $free_dao->db, { __tenant_slug => 'free_studio' } );

    ok !$step->prepare_template_data( $free_dao->db, $run )->{payments_blocked},
        'no Connect account and nothing priced is not a problem';
};

subtest 'a tenant that can take payment is not warned' => sub {
    my $ready = Test::Registry::Fixtures::create_tenant( $registry_db, {
        name => 'Paid Up Studio', slug => 'paid_up',
    } );
    $registry_db->query(
        'UPDATE registry.tenants SET stripe_connect_account_id = ?,
            stripe_charges_enabled = TRUE, stripe_details_submitted = TRUE
          WHERE id = ?', 'acct_test_paid_up', $ready->id );

    my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'dash-unsellable' } );
    my $step = $workflow->get_step( $db, { slug => 'dashboard-overview' } );
    my $run  = $workflow->new_run($db);
    $run->update_data( $db, { __tenant_slug => 'paid_up' } );

    ok !$step->prepare_template_data( $db, $run )->{payments_blocked},
        'no warning when there is nothing to warn about';
};

subtest 'the checkout refusal does not offer a route that records nothing' => sub {
    local $ENV{STRIPE_SECRET_KEY} = 'sk_test_placeholder_not_real';
    my $parent = Test::Registry::Fixtures::create_user( $db, { username => 'unsellable_parent',
        name => 'Unsellable Parent', email => 'unsellable_parent@test.example' } );
    my $kid = Registry::DAO::FamilyMember->create( $db, {
        family_id => $parent->id, child_name => 'Kid', birth_date => '2016-01-01' } );
    my $session = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ] );
    my ( $run, $pay ) = held_cart( $dao, $parent->id,
        [ $kid->id, $session->id, session_offer( $db, $session, price_cents => 5000 )->id, 'pay' ] );

    my @logged;
    my $out = do { local $SIG{__WARN__} = sub { push @logged, @_ }; settle( $run->process( $db, $pay, {} ) ) };
    my $message = $out->{errors}[0] // '';

    # An earlier wording ended "Please contact the program organizer to complete
    # enrollment", which describes collecting money at the event -- something
    # Registry cannot record, so nobody knew the parent had tried. #410 settled
    # that the Stripe gate stays, so the refusal must not imply a way around it.
    like "@logged", qr/not Stripe Connect ready/, 'it was refused for want of a Connect account';
    like $message, qr/nothing has been charged/i, 'it says no money moved';
    unlike $message, qr/contact|organi[sz]er|in person|at the event|cash|cheque|check/i,
        'and does not send the parent to an off-platform arrangement';
};

done_testing;
