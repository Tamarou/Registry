#!/usr/bin/env perl
# ABOUTME: Verifies that ProgramListing shows only published programs' sessions that are on sale.
# ABOUTME: Parents should only see programs where projects.status = 'published', and sessions that can still be bought.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now own_run_right );
use Test::Registry::Sessions qw(make_session session_offer);
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Registry::DAO::WorkflowSteps::ProgramListing;

my $tdb = Test::Registry::DB->new;
my $dao = $tdb->db;
my $db  = $dao->db;

my $tenant = Test::Registry::Fixtures::create_tenant($db, {
    name => 'Storefront Filter Tenant',
    slug => 'storefront_filter',
});
$db->query('SELECT clone_schema(?)', 'storefront_filter');

my $tenant_dao = Registry::DAO->new(url => $tdb->uri, schema => 'storefront_filter');
my $tdb_conn   = $tenant_dao->db;

my $location = Test::Registry::Fixtures::create_location($tdb_conn, {
    name => 'Downtown Studio', address_info => {},
});

my $published_program = Test::Registry::Fixtures::create_project($tdb_conn, {
    name => 'Published Art', notes => 'Visible to parents', status => 'published',
});
my $draft_program = Test::Registry::Fixtures::create_project($tdb_conn, {
    name => 'Draft STEM', notes => 'Not yet live', status => 'draft',
});

# A priced session of three days, $n days from now.
sub on_sale ( $program, $name, $n, %o ) {
    my $session = make_session($tdb_conn, project_id => $program->id, location_id => $location->id,
        name => $name, days => [ map { days_from_now( $n + $_ ) } 0 .. 2 ], %o);
    session_offer($tdb_conn, $session, price_cents => 10000);
    return $session;
}

on_sale($published_program, 'Published Art Fall', 10);
on_sale($draft_program,     'Draft STEM Fall',    11);

# A published program whose only session has a day that is not published yet.
my $partial = Test::Registry::Fixtures::create_project($tdb_conn, { name => 'Partial Publish', status => 'published' });
my $unready = on_sale($partial, 'Partial Publish Fall', 12);
$tdb_conn->update('events', { status => 'draft' }, { session_resource_id => $unready->id });

my $workflow = Registry::DAO::Workflow->create($tdb_conn, {
    name => 'Filter Test Workflow', slug => 'storefront_filter_test',
    description => 'Smoke test', first_step => 'program-listing',
});
own_run_right( $tdb_conn, $workflow );
$workflow->add_step($tdb_conn, {
    slug => 'program-listing', description => 'Browse',
    class => 'Registry::DAO::WorkflowSteps::ProgramListing',
});
my $step = Registry::DAO::WorkflowStep->find($tdb_conn, {
    workflow_id => $workflow->id, slug => 'program-listing',
});
my $run = $workflow->new_run($tdb_conn);

my $data = $step->prepare_template_data($tdb_conn, $run);

subtest 'only published programs appear in the listing' => sub {
    my @names = map { $_->{project}->name } @{ $data->{programs} };
    ok( (grep { $_ eq 'Published Art' } @names), 'Published program is listed');
    ok( !(grep { $_ eq 'Draft STEM' } @names),
        'Draft program is hidden (even with a session on sale)');
};

subtest 'sessions that are not on sale are hidden under published programs' => sub {
    ok( !(grep { $_->{project}->name eq 'Partial Publish' } @{ $data->{programs} }),
        'Published program with only an unpublished session is hidden');
};

subtest 'filter dropdown locations only include programs that are listed' => sub {
    my $draft_only_location = Test::Registry::Fixtures::create_location($tdb_conn, {
        name => 'Draft Only Studio', address_info => {},
    });
    on_sale($draft_program, 'Draft STEM Afternoon', 13, location_id => $draft_only_location->id);

    my $refreshed = $step->prepare_template_data($tdb_conn, $run);
    my @locations = map { $_->{name} } @{ $refreshed->{filter_locations} };
    ok( (grep { $_ eq 'Downtown Studio' } @locations), 'The location of a listed session is offered');
    ok( !(grep { $_ eq 'Draft Only Studio' } @locations),
        'Location only used by draft programs is not offered as a filter');
};

done_testing();
