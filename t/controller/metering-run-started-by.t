#!/usr/bin/env perl
# ABOUTME: A run started over HTTP is labelled with who started it: staff, parent or anonymous.
# ABOUTME: The label comes from the signed-in user's role in this tenant, never from the request.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Test::Registry::Metering qw( events_for );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my %user;
for my $role (qw( admin parent )) {
    $user{$role} = Test::Registry::Fixtures::create_user( $dao,
        { username => "sb_$role", name => "SB $role", email => "$role\@startedby.test", user_type => $role } );
    join_tenant( $dao, $user{$role}, $role );
}

# A public workflow, so each caller reaches it and the label is the only difference.
my $slug = 'tenant-signup';

# The started_by label of the run a client starting $slug as $user made.
sub started_by ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user ) if $user;
    my %seen = map { $_->{id} => 1 } events_for( $db, meter_key => 'workflow_runs' )->@*;
    $t->post_ok("/$slug");
    my @new = grep { !$seen{ $_->{id} } && $_->{labels}{workflow} eq $slug } events_for( $db, meter_key => 'workflow_runs' )->@*;
    return $new[0] && $new[0]{labels}{started_by};
}

subtest 'an admin, a parent and a visitor start runs as staff, parent and anonymous' => sub {
    is started_by( $user{admin} ),  'staff',     'an admin';
    is started_by( $user{parent} ), 'parent',    'a parent';
    is started_by(),                'anonymous', 'a visitor';
};

# A studio with Solo, and in it two workflows of its own anyone may walk into:
# one that runs, one whose first step dies.
my $studio = Registry::DAO::Tenant->provision( $db, { name => 'SB Studio', slug => 'sbstudio', users => [ $user{admin} ] } );
accept_solo( $dao, $studio );
join_tenant( $dao, $user{parent}, 'parent', 'sbstudio' );
my $tdb = $dao->connect_schema('sbstudio')->db;
for my $w ( [ 'sb-open', 'Registry::DAO::WorkflowStep' ], [ 'sb-dies', 'Registry::DAO::WorkflowSteps::CreateWorkflow' ] ) {
    my $wf = Registry::DAO::Workflow->create( $tdb, { slug => $w->[0], name => $w->[0], description => 'x', first_step => 'go', public => 1 } );
    $wf->add_step( $tdb, { slug => 'go', description => 'go', class => $w->[1] } );
    # The studio wrote them, so each runs on the studio's own $0 right, metered in the studio's ledger.
    Registry::DAO::Workflow->grant_own_run_right( $tdb, $studio, $wf );
}

# The studio's own ledger: what it authored is metered where its run right lives.
sub studio_ledger () { $tdb->query(q{SELECT * FROM metering_events WHERE meter_key = 'workflow_runs'})->expand->hashes->to_array }

# The events of workflow $wf in the studio, recorded by a request as $user with %headers.
sub studio_events ( $wf, $user, $method = 'post_ok', $form = {} ) {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user ) if $user;
    my %seen = map { $_->{id} => 1 } studio_ledger()->@*;
    $t->$method( "/$wf" => { 'X-As-Tenant' => 'sbstudio' } => form => $form );
    return [ grep { !$seen{ $_->{id} } && $_->{labels}{workflow} eq $wf } studio_ledger()->@* ];
}

subtest 'an operator acting as a studio starts runs as operator' => sub {
    my $operator = Test::Registry::Fixtures::create_user( $dao,
        { username => 'sb_operator', name => 'SB Op', email => 'op@startedby.test', user_type => 'admin' } );
    join_tenant( $dao, $operator, 'admin' );    # admin of registry, which holds operator
    my $events = studio_events( 'sb-open', $operator );
    is scalar @$events, 1, 'one event';
    is $events->[0]{labels}{started_by}, 'operator', 'labelled operator, not parent';
    is $events->[0]{holder_tenant_id}, $studio->id, 'in the studio they acted as';
    is studio_events( 'sb-open', $user{admin} )->[0]{labels}{started_by}, 'staff', 'the studio\'s own admin is still staff';
};

subtest 'a client cannot choose its own started_by' => sub {
    is studio_events( 'sb-open', $user{parent}, 'post_ok', { started_by => 'staff' } )->[0]{labels}{started_by}, 'parent', 'started_by=staff';
    is studio_events( 'sb-open', $user{parent}, 'post_ok', { 'started_by[x]' => 'staff' } )->[0]{labels}{started_by}, 'parent', 'started_by[x]=staff';
};

subtest 'a run whose first step dies is one run and one event' => sub {
    my $runs = sub { $tdb->query( q{SELECT count(*) FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id WHERE w.slug = 'sb-dies'} )->array->[0] };
    my $before = $runs->();
    my $events = studio_events( 'sb-dies', $user{parent} );
    is $runs->() - $before, 1, 'one run';
    is scalar @$events, 1, 'one event';
};

done_testing;
