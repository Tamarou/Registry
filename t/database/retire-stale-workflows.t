#!/usr/bin/env perl
# ABOUTME: retire-stale-workflows deletes seven dead or superseded workflows, their steps, runs and templates.
# ABOUTME: It publishes Solo v6 without their run rights and moves each v5 holder onto it; revert restores v5.

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Capture::Tiny qw( capture_stderr capture_merged );
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::Pg;
use Registry::DAO::Tenant;
use experimental 'signatures';

my $CHANGE  = 'retire-stale-workflows';
my $SOLO    = '00000000-0000-0000-0002-000000000001';
my $V5      = md5_uuid('solo-v5-metering/version');
my @RETIRED = qw(
    __default__ event-creation location-creation outcome-definition-creation
    program-creation-enhanced project-creation workflow-step-creation
);

sub md5_uuid ($s) { require Digest::MD5; my $h = Digest::MD5::md5_hex($s); $h =~ s/^(.{8})(.{4})(.{4})(.{4})(.{12})$/$1-$2-$3-$4-$5/r }

my $sqitch = App::Sqitch->new();

sub at_parent () {
    my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
    return ( $pg, Mojo::Pg->new( $pg->uri )->db );
}

sub deploy ($pg) { $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE ) }

sub solo_current ($db) {
    return $db->query( q{SELECT * FROM registry.offer_versions
                          WHERE offer_id = ? AND published_at IS NOT NULL AND superseded_at IS NULL}, $SOLO )->hash;
}

sub set_names ( $db, $version_id ) {
    return $db->query( q{SELECT r.name FROM registry.offer_version_resources s
                           JOIN registry.resources r ON r.id = s.resource_id
                          WHERE s.offer_version_id = ? ORDER BY r.name}, $version_id )->arrays->flatten->to_array;
}

sub tenant_holding ( $db, $version_id, $slug ) {
    my $tenant = $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?) RETURNING id', "T $slug", $slug )
        ->array->[0];
    $db->query( 'SELECT registry.clone_schema(?)', $slug );
    my $e = $db->query( q{INSERT INTO registry.entitlements
                              (holder_tenant_id, offer_version_id, payment_plan_id, in_effect, terms_version)
                          VALUES (?, ?, 'revenue_share', tstzrange(now() - interval '1 day', NULL, '[)'), '2026-11-01')
                          RETURNING id}, $tenant, $version_id )->array->[0];
    return ( $tenant, $e );
}

# A workflow with one step, one template and one run in $schema.
sub workflow_in ( $db, $schema, $slug ) {
    my $tpl = $db->query( qq{INSERT INTO "$schema".templates (name, slug, content) VALUES (?, ?, 'x') RETURNING id},
        "$slug/one", "$slug-one" )->array->[0];
    my $wf = $db->query( qq{INSERT INTO "$schema".workflows (slug, name, first_step, authored_by) VALUES (?, ?, 'one', 'registry') RETURNING id},
        $slug, $slug )->array->[0];
    my $step = $db->query( qq{INSERT INTO "$schema".workflow_steps (slug, workflow_id, template_id) VALUES ('one', ?, ?) RETURNING id},
        $wf, $tpl )->array->[0];
    $db->query( qq{INSERT INTO "$schema".workflow_runs (workflow_id, latest_step_id) VALUES (?, ?)}, $wf, $step );
}

subtest 'no retired workflow, run or template remains in any schema' => sub {
    my ( $pg, $db ) = at_parent();
    tenant_holding( $db, solo_current($db)->{id}, 'old_studio' );
    for my $schema ( 'registry', 'old_studio' ) {
        workflow_in( $db, $schema, $_ ) for @RETIRED, 'program-creation';
    }

    lives_ok { deploy($pg) } 'the deploy runs';
    lives_ok { $sqitch->run( 'sqitch', 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ) } 'its verify passes';
    $db->query(q{INSERT INTO old_studio.workflows (slug, name, first_step, authored_by) VALUES ('event-creation', 'x', 'one', 'registry')});
    my $died;
    my $err = capture_merged { $died = !eval { $sqitch->run( 'sqitch', 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ); 1 } };
    ok $died, 'verify fails';
    like $err, qr/schema old_studio still holds 1 retired workflow/, 'naming the schema';
    $db->query(q{DELETE FROM old_studio.workflows WHERE slug = 'event-creation'});
    for my $schema ( 'registry', 'old_studio' ) {
        is_deeply $db->query(qq{SELECT slug FROM "$schema".workflows})->arrays->flatten->to_array, ['program-creation'],
            "$schema keeps only the surviving workflow";
        is_deeply $db->query(qq{SELECT name FROM "$schema".templates WHERE name LIKE '%/one'})->arrays->flatten->to_array, ['program-creation/one'],
            "$schema keeps only its template";
        is $db->query(qq{SELECT count(*) FROM "$schema".workflow_runs})->array->[0], 1, "$schema keeps its surviving run";
    }
    undef $db;
};

subtest 'a tenant\'s own workflow of a retired name survives' => sub {
    my ( $pg, $db ) = at_parent();
    tenant_holding( $db, solo_current($db)->{id}, 'own_studio' );
    workflow_in( $db, 'registry', 'location-creation' );
    workflow_in( $db, 'own_studio', 'location-creation' );
    $db->query(q{UPDATE registry.workflows SET authored_by = 'registry' WHERE slug = 'location-creation'});
    $db->query(q{UPDATE own_studio.workflows SET authored_by = 'own_studio' WHERE slug = 'location-creation'});
    lives_ok { deploy($pg) } 'the deploy runs';
    is $db->query(q{SELECT count(*) FROM registry.workflows WHERE slug = 'location-creation'})->array->[0], 0, 'registry\'s is gone';
    is $db->query(q{SELECT count(*) FROM own_studio.workflows WHERE slug = 'location-creation'})->array->[0], 1, 'the tenant\'s own survives';
    is $db->query(q{SELECT count(*) FROM own_studio.workflow_steps})->array->[0], 1, 'with its step';
    is $db->query(q{SELECT count(*) FROM own_studio.workflow_runs})->array->[0], 1, 'its run';
    is $db->query(q{SELECT count(*) FROM own_studio.templates WHERE name = 'location-creation/one'})->array->[0], 1, 'and its template';
    undef $db;
};

subtest 'the deploy refuses a surviving workflow that uses a deleted step class' => sub {
    my ( $pg, $db ) = at_parent();
    tenant_holding( $db, solo_current($db)->{id}, 'builder_studio' );
    workflow_in( $db, 'builder_studio', 'my-flow' );
    $db->query(q{UPDATE builder_studio.workflow_steps SET class = 'Registry::DAO::WorkflowSteps::CreateEvent'});
    my $died;
    my $err = capture_merged { $died = !eval { deploy($pg); 1 } };
    ok $died, 'the deploy fails';
    like $err, qr/workflow my-flow in schema builder_studio uses Registry::DAO::WorkflowSteps::CreateEvent/, 'naming schema, workflow and class';
    is solo_current($db)->{version}, 5, 'nothing was changed';
    undef $db;
};

subtest 'solo v6 lists no retired slug, and a v5 holder holds v6' => sub {
    my ( $pg, $db ) = at_parent();
    my $v5 = solo_current($db);
    is $v5->{version}, 5, 'Solo v5 is current at the parent';
    my ( $tenant_id, $old_id ) = tenant_holding( $db, $v5->{id}, 'holds_v5' );
    ok Registry::DAO::Tenant->holds( $db, $tenant_id, 'run:event-creation' ), 'v5 grants a retired slug';

    lives_ok { deploy($pg) } 'the deploy runs';
    my $v6 = solo_current($db) or return fail 'no current Solo version';
    is $v6->{version}, 6, 'Solo v6 is current';
    my %retired = map { ( "run:$_" => 1 ) } @RETIRED;
    is_deeply set_names( $db, $v6->{id} ), [ grep { !$retired{$_} } set_names( $db, $v5->{id} )->@* ],
        'its set is exactly v5\'s less the retired';
    is_deeply [ $v6->@{qw( price_cents currency policies conditions )} ],
        [ $v5->@{qw( price_cents currency policies conditions )} ], 'on v5\'s terms';
    is $db->query( q{SELECT count(*) FROM registry.offer_version_meters WHERE offer_version_id = ?}, $v6->{id} )->array->[0], 2,
        'with its meters';

    my $old = $db->query( 'SELECT * FROM registry.entitlements WHERE id = ?', $old_id )->hash;
    is $old->{state}, 'expired', 'the v5 entitlement ended';
    my $moved = $db->query( q{SELECT * FROM registry.entitlements WHERE holder_tenant_id = ? AND state = 'active'}, $tenant_id )->hash;
    is $moved->{offer_version_id}, $v6->{id}, 'the tenant holds v6';
    is $moved->{terms_version}, '2026-11-01', 'under the terms version it agreed to';
    ok Registry::DAO::Tenant->holds( $db, $tenant_id, 'run:program-creation' ), 'it may still run program-creation';
    ok !Registry::DAO::Tenant->holds( $db, $tenant_id, 'run:event-creation' ), 'and no longer event-creation';
    undef $db;
};

subtest 'revert restores v5 as current, and refuses once a tenant holds v6' => sub {
    my ( $pg, $db ) = at_parent();
    my $v5 = solo_current($db);
    deploy($pg);
    lives_ok { $sqitch->run( 'sqitch', 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" ) } 'the revert runs';
    is solo_current($db)->{id}, $v5->{id}, 'Solo v5 is current again';

    deploy($pg);
    tenant_holding( $db, solo_current($db)->{id}, 'holds_v6' );
    my $err = capture_stderr { dies_ok { $sqitch->run( 'sqitch', 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" ) } 'refuses' };
    like $err, qr/tenants \[holds_v6\] hold Solo v6/, 'naming the holder';
    undef $db;
};

done_testing;
