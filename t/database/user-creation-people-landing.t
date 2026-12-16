#!/usr/bin/env perl
# ABOUTME: user-creation-people-landing moves user-creation's base-class first step to PeopleLanding in registry and every tenant schema.
# ABOUTME: An edited copy keeps its class; the verify fails on a base-class row; revert restores only what the deploy moved.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::File qw( tempfile );
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE  = 'user-creation-people-landing';
my $BASE    = 'Registry::DAO::WorkflowStep';
my $LANDING = 'Registry::DAO::WorkflowSteps::PeopleLanding';
my $EDITED  = 'Registry::DAO::WorkflowSteps::CreateUser';
my $sqitch  = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

sub tenant ($slug) {
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES (?, ?)}, "Tenant $slug", $slug );
    $db->query( q{SELECT registry.clone_schema(?)}, $slug );
}

# user-creation as the YAML stored it before PeopleLanding: a base-class landing first, then the rest.
sub user_creation ( $schema, $landing_class = $BASE ) {
    my $id = $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description, first_step, roles, authored_by)
                            VALUES ('User Creation', 'user-creation', 'fixture', 'landing', '{admin,staff}', 'registry')
                            RETURNING id} )->array->[0];
    $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, description, class) VALUES (?, ?, ?, ?)},
        $id, @$_ ) for [ 'landing', 'New User Landing page', $landing_class ], [ 'info', 'User Info', $BASE ],
        [ 'complete', 'User creation complete', $EDITED ];
}

# Another workflow whose base-class first step is also called landing: not user-creation, so not moved.
sub other_flow ($schema) {
    my $id = $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description, first_step, roles, authored_by)
                            VALUES ('Other', 'other-flow', 'fixture', 'landing', '{admin}', 'registry') RETURNING id} )->array->[0];
    $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, description, class) VALUES (?, 'landing', 'x', ?)},
        $id, $BASE );
}

sub class_of ( $schema, $step = 'landing', $wf = 'user-creation' ) {
    $db->query( qq{SELECT st.class FROM "$schema".workflow_steps st JOIN "$schema".workflows w ON w.id = st.workflow_id
                   WHERE w.slug = ? AND st.slug = ?}, $wf, $step )->array->[0];
}

# Runs a sqitch command with its output captured: stderr is where psql prints
# NOTICEs and errors, and stdout carries sqitch's own "not ok" on a failed
# verify, which would otherwise read as TAP. Returns ( ok, output ).
sub sqitch_captured (@args) {
    my $file = tempfile;
    open my $out, '>&', \*STDOUT or die $!;
    open my $err, '>&', \*STDERR or die $!;
    open STDOUT, '>', "$file" or die $!;
    open STDERR, '>&', \*STDOUT or die $!;
    my $ok    = eval { $sqitch->run( 'sqitch', @args ); 1 };
    my $error = $@;
    open STDOUT, '>&', $out or die $!;
    open STDERR, '>&', $err or die $!;
    return ( $ok, $file->slurp . ( $ok ? '' : "$error" ) );
}

sub verify () { sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ) }

user_creation('registry');
other_flow('registry');
tenant($_) for qw( ucp_copy ucp_edited ucp_never );
user_creation('ucp_copy');
user_creation( 'ucp_edited', $EDITED );

# A tenant row whose schema has no workflows table at all.
$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'ucp_bare')} );
$db->query( q{CREATE SCHEMA ucp_bare} );

is class_of($_), $BASE, "$_ starts on the base class" for qw( registry ucp_copy );

my ( $deployed, $deploy_out ) = sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE );

subtest 'stored user-creation rows move to PeopleLanding' => sub {
    ok $deployed, 'deploy succeeds with a schema lacking the workflow and one lacking the table' or diag $deploy_out;
    is class_of($_), $LANDING, "$_: user-creation's landing is PeopleLanding" for qw( registry ucp_copy );
    is class_of( 'registry', 'info' ), $BASE, 'a later base-class step is not the first step and stays';
    is class_of( 'registry', 'landing', 'other-flow' ), $BASE, "another workflow's landing stays";
    is class_of('ucp_edited'), $EDITED, 'an edited copy with another class is left alone';
    is $db->query( q{SELECT count(*) FROM ucp_never.workflows} )->array->[0], 0, 'the schema without it gains nothing';
};

subtest 'verify passes' => sub {
    my ( $ok, $out ) = verify();
    ok $ok, 'on the deployed data' or diag $out;
};

subtest 'verify fails on a base-class row' => sub {
    $db->query( q{UPDATE ucp_copy.workflow_steps SET class = ? WHERE id = (
                    SELECT st.id FROM ucp_copy.workflow_steps st JOIN ucp_copy.workflows w ON w.id = st.workflow_id
                     WHERE w.slug = 'user-creation' AND st.slug = 'landing')}, $BASE );
    my ( $ok, $out ) = verify();
    ok !$ok, 'a base-class landing restored in one tenant schema fails the verify';
    like $out, qr/ucp_copy\.user-creation.*still the base class/, 'naming the schema';
    $db->query( q{UPDATE ucp_copy.workflow_steps SET class = ? WHERE class = ? AND slug = 'landing'}, $LANDING, $BASE );
    ( $ok, $out ) = verify();
    ok $ok, 'and passes once restored' or diag $out;
};

subtest 'revert leaves edited copies alone' => sub {
    my ( $ok, $out ) = sqitch_captured( 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" );
    ok $ok, 'reverts' or diag $out;
    is class_of($_), $BASE, "$_: the moved landing is the base class again" for qw( registry ucp_copy );
    is class_of('ucp_edited'), $EDITED, "the edited copy's class is as it was";
    is class_of( 'registry', 'complete' ), $EDITED, 'a step the deploy never touched keeps its class';

    ( $ok, $out ) = sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE );
    ok $ok, 'deploys again' or diag $out;
    is class_of('ucp_copy'), $LANDING, 'and moves the copy again';
    ( $ok, $out ) = verify();
    ok $ok, 'which verifies' or diag $out;
};

done_testing;
