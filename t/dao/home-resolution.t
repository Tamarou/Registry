#!/usr/bin/env perl
# ABOUTME: Workflow->homes_for_role: the schema's workflows whose first step's metadata claims a role, by rank then slug.
# ABOUTME: Malformed metadata is tolerated, rank sorts numerically, a tenant reads only its own rows; the Home step hands over its menu.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Test::More;
use Test::Exception;
use Test::Registry::DB;
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::WorkflowStepClasses;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

# Provisioned before any home exists, so it copies none of registry's.
Registry::DAO::Tenant->provision( $db, { name => 'Home Elsewhere', slug => 'home_elsewhere', users => [] } );
my $tdb = $dao->connect_schema('home_elsewhere')->db;

# A workflow in the schema $on is on, whose first step carries $first and second step $second.
sub workflow_with ( $on, $slug, $first, $second = {} ) {
    my $wf = Registry::DAO::Workflow->create( $on, { slug => $slug, name => $slug, description => 'x', roles => ['admin'] } );
    $wf->add_step( $on, { slug => 'landing', description => 'x', class => 'Registry::DAO::WorkflowStep', metadata => $first } );
    $wf->add_step( $on, { slug => 'next', description => 'x', class => 'Registry::DAO::WorkflowStep', metadata => $second } );
    return $wf;
}

sub homes ( $on, $role ) {
    return [ map { $_->slug } Registry::DAO::Workflow->homes_for_role( $on, $role ) ];
}

workflow_with( $db, 'home-b',      { home_for => [ 'admin', 'staff' ], home_rank => 5 } );
workflow_with( $db, 'home-a',      { home_for => ['admin'],            home_rank => 5 } );
workflow_with( $db, 'home-first',  { home_for => ['admin'],            home_rank => 0 } );
workflow_with( $db, 'family-home', { home_for => [ 'parent', 'student' ], home_rank => 1 } );
workflow_with( $db, 'second-step-claims', {}, { home_for => ['admin'], home_rank => -1 } );
workflow_with( $db, 'not-a-home', { menu => [] } );

subtest 'homes are ordered by rank then slug' => sub {
    is_deeply homes( $db, 'admin' ), [qw( home-first home-a home-b )], 'rank 0, then the two rank 5 homes by slug';
    is_deeply homes( $db, 'staff' ),   ['home-b'],      'only the homes claiming the role';
    is_deeply homes( $db, 'parent' ),  ['family-home'], 'a family role has its own';
    is_deeply homes( $db, 'nobody' ),  [],              'a role nobody claims has none';
    is_deeply homes( $db, undef ),     [],              'no role has none';
    isa_ok( ( Registry::DAO::Workflow->homes_for_role( $db, 'admin' ) )[0], 'Registry::DAO::Workflow' );
};

subtest 'only the first step metadata counts' => sub {
    ok !grep( { $_ eq 'second-step-claims' } @{ homes( $db, 'admin' ) } ), 'a later step claiming a role makes no home';
};

subtest 'malformed home metadata is tolerated' => sub {
    workflow_with( $db, 'aa-string-claim',  { home_for => 'admin', home_rank => -5 } );
    workflow_with( $db, 'aa-missing-rank',  { home_for => ['admin'] } );
    workflow_with( $db, 'aa-text-rank',     { home_for => ['admin'], home_rank => 'first' } );
    workflow_with( $db, 'aa-null-metadata', {} );
    $db->query( q{UPDATE workflow_steps SET metadata = NULL
                   WHERE workflow_id = (SELECT id FROM workflows WHERE slug = 'aa-null-metadata')} );
    my $homes;
    lives_ok { $homes = homes( $db, 'admin' ) } 'resolution does not die';
    ok !grep( { $_ eq 'aa-string-claim' } @$homes ), 'home_for as a string claims nothing';
    is_deeply [ @$homes[ 0 .. 2 ] ], [qw( home-first home-a home-b )], 'the well-formed homes still come first';
    is_deeply [ @$homes[ 3 .. $#$homes ] ], [qw( aa-missing-rank aa-text-rank )],
        'a missing or non-numeric rank sorts after every ranked home, by slug';
};

subtest 'rank sorts numerically' => sub {
    workflow_with( $tdb, 'rank-ten',  { home_for => ['staff'], home_rank => 10 } );
    workflow_with( $tdb, 'rank-nine', { home_for => ['staff'], home_rank => 9 } );
    workflow_with( $tdb, 'rank-half', { home_for => ['staff'], home_rank => 9.5 } );
    is_deeply homes( $tdb, 'staff' ), [qw( rank-nine rank-half rank-ten )], '9 before 9.5 before 10';
};

subtest 'a tenant reads only its own homes' => sub {
    workflow_with( $tdb, 'tenant-only-home', { home_for => ['admin'], home_rank => 0 } );
    is_deeply homes( $tdb, 'admin' ), ['tenant-only-home'], "the tenant's schema has its own home and none of registry's";
    ok !grep( { $_ eq 'tenant-only-home' } @{ homes( $db, 'admin' ) } ), "registry's schema has none of the tenant's";
    is_deeply homes( $dao, 'parent' ), ['family-home'], 'a Registry::DAO handle reads its own schema too';
};

subtest 'the Home step hands its template the menu' => sub {
    my $CLASS = 'Registry::DAO::WorkflowSteps::Home';
    use_ok $CLASS;
    ok Registry::WorkflowStepClasses::is_allowed($CLASS), 'the shipped tree admits it, with no allowlist edit';
    ok $CLASS->isa('Registry::DAO::WorkflowStep'), 'a WorkflowStep';

    my $menu = [ { label => 'Tenants', slug => 'platform-tenants' } ];
    my $wf   = Registry::DAO::Workflow->create( $db, { slug => 'home-step', name => 'Home step', description => 'x', roles => ['admin'] } );
    $wf->add_step( $db, { slug => 'index', description => 'x', class => $CLASS,
        metadata => { home_for => ['admin'], home_rank => 0, menu => $menu } } );
    my $step = $wf->first_step($db);
    isa_ok $step, $CLASS;
    is_deeply $step->landing_data( $db, {} ), { menu => $menu }, 'landing_data is the menu from its metadata';
    ok $step->page_only, 'a page only: nothing posted starts a run';
    is_deeply $step->process( $db, { anything => 1 } ), {}, 'process takes no input';

    my $bare = Registry::DAO::Workflow->create( $db, { slug => 'home-bare', name => 'Bare', description => 'x', roles => ['admin'] } );
    $bare->add_step( $db, { slug => 'index', description => 'x', class => $CLASS, metadata => { menu => 'not a list' } } );
    is_deeply $bare->first_step($db)->landing_data( $db, {} ), { menu => [] }, 'a menu that is not a list is an empty one';
};

done_testing;
