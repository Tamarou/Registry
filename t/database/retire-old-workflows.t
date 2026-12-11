#!/usr/bin/env perl
# ABOUTME: retire-old-workflows deletes the old camp, pricing-plan, session and drop/transfer workflows, steps and runs in every schema.
# ABOUTME: It publishes Solo v4 without their run rights and moves each v3 holder onto it on identical terms; revert restores v3.

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Capture::Tiny qw( capture_stderr );
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::Pg;
use Registry::DAO::Entitlement;
use Registry::DAO::Tenant;
use experimental 'signatures';

my $CHANGE  = 'retire-old-workflows';
my $SOLO    = '00000000-0000-0000-0002-000000000001';
my $V3      = md5_uuid('solo-grants-session-workflows/version');
my @RETIRED = qw(
    summer-camp-registration pricing-plan-creation session-creation parent-drop-request
    parent-transfer-request admin-drop-approval admin-transfer-approval drop-request-processing
    transfer-request-processing
);

sub md5_uuid ($s) { require Digest::MD5; my $h = Digest::MD5::md5_hex($s); $h =~ s/^(.{8})(.{4})(.{4})(.{4})(.{12})$/$1-$2-$3-$4-$5/r }

my $sqitch = App::Sqitch->new();

# A database deployed to the change's parent, where Solo v3 is current.
sub at_parent () {
    my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
    return ( $pg, Mojo::Pg->new( $pg->uri )->db );
}

sub deploy ($pg) { $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE ) }

sub solo_current ($db) {
    return $db->query( q{SELECT v.*, p.fraction FROM registry.offer_versions v
                           JOIN registry.offer_version_payment_plans p
                             ON p.offer_version_id = v.id AND p.id = 'revenue_share'
                          WHERE v.offer_id = ? AND v.published_at IS NOT NULL AND v.superseded_at IS NULL}, $SOLO )
        ->hash;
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

# A workflow with one step and one run in $schema.
sub workflow_in ( $db, $schema, $slug ) {
    my $wf = $db->query( qq{INSERT INTO "$schema".workflows (slug, name, first_step) VALUES (?, ?, 'one') RETURNING id},
        $slug, $slug )->array->[0];
    my $step = $db->query( qq{INSERT INTO "$schema".workflow_steps (slug, workflow_id) VALUES ('one', ?) RETURNING id}, $wf )
        ->array->[0];
    $db->query( qq{INSERT INTO "$schema".workflow_runs (workflow_id, latest_step_id) VALUES (?, ?)}, $wf, $step );
}

sub workflow_slugs ( $db, $schema ) {
    return $db->query(qq{SELECT slug FROM "$schema".workflows ORDER BY slug})->arrays->flatten->to_array;
}

subtest 'no retired workflow rows remain in any schema' => sub {
    my ( $pg, $db ) = at_parent();
    my $v3 = solo_current($db);
    tenant_holding( $db, $v3->{id}, 'camp_studio' );
    for my $schema ( 'registry', 'camp_studio' ) {
        workflow_in( $db, $schema, $_ ) for @RETIRED, 'session-checkout';
    }
    # A run of a surviving workflow that continues a retired run is kept, with nothing to continue.
    my ($retired_run) = $db->query(
        q{SELECT r.id FROM registry.workflow_runs r JOIN registry.workflows w ON w.id = r.workflow_id
           WHERE w.slug = 'admin-drop-approval'} )->array->@*;
    $db->query( q{UPDATE registry.workflow_runs SET continuation_id = ?
                   WHERE workflow_id = (SELECT id FROM registry.workflows WHERE slug = 'session-checkout')}, $retired_run );

    lives_ok { deploy($pg) } 'the deploy runs';
    lives_ok { $sqitch->run( 'sqitch', 'verify', '-t', $pg->uri ) } 'every verify passes';

    for my $schema ( 'registry', 'camp_studio' ) {
        is_deeply workflow_slugs( $db, $schema ), ['session-checkout'], "$schema keeps only the surviving workflow";
        is $db->query( qq{SELECT count(*) FROM "$schema".workflow_runs} )->array->[0],  1, "$schema keeps its surviving run";
        is $db->query( qq{SELECT count(*) FROM "$schema".workflow_steps} )->array->[0], 1, "$schema keeps its surviving step";
    }
    is $db->query( q{SELECT continuation_id FROM registry.workflow_runs} )->array->[0], undef,
        'a surviving run no longer continues a deleted one';

    # A tenant cloned afterwards starts with none either.
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Later', 'later')} );
    $db->query(q{SELECT registry.clone_schema('later')});
    is_deeply workflow_slugs( $db, 'later' ), [], 'a tenant made later has none';
    undef $db;
};

subtest 'no retired templates or outcome definitions remain' => sub {
    my ( $pg, $db ) = at_parent();
    my $v3 = solo_current($db);
    tenant_holding( $db, $v3->{id}, 'form_studio' );
    my $json = '{"fields": []}';
    for my $schema ( 'registry', 'form_studio' ) {
        my $q = sub ($sql) { $sql =~ s/\$S/"$schema"/gr };
        # Used by retired steps alone, or named for a retired workflow and used by none.
        my $tpl_of = sub ( $name, $slug ) {
            $db->query( $q->(q{INSERT INTO $S.templates (name, slug, content) VALUES (?, ?, 'x') RETURNING id}), $name, $slug )->array->[0];
        };
        my $gone_tpl   = $tpl_of->( 'pricing-plan-creation/plan-basics', 'pricing-plan-creation-plan-basics' );
        my $unused_tpl = $tpl_of->( 'summer-camp-registration/landing',  'summer-camp-registration-landing' );
        my $kept_tpl   = $tpl_of->( 'session-checkout/shared',           'session-checkout-shared' );
        my $shared_tpl = $tpl_of->( 'pricing-plan-creation/shared',      'pricing-plan-creation-shared' );
        my $od = sub ($name) {
            $db->query( $q->(q{INSERT INTO $S.outcome_definitions (name, schema) VALUES (?, ?::jsonb) RETURNING id}), $name, $json )->array->[0];
        };
        my $gone_od   = $od->('Plan Basics');
        my $shared_od = $od->('Shared Form');
        my $loose_od  = $od->('Unreferenced Form');

        for my $slug ( 'pricing-plan-creation', 'session-checkout' ) {
            my $wf = $db->query( $q->(q{INSERT INTO $S.workflows (slug, name, first_step) VALUES (?, ?, 'one') RETURNING id}), $slug, $slug )->array->[0];
            my $retired = $slug eq 'pricing-plan-creation';
            $db->query( $q->(q{INSERT INTO $S.workflow_steps (slug, workflow_id, template_id, outcome_definition_id) VALUES ('one', ?, ?, ?)}),
                $wf, $retired ? ( $gone_tpl, $gone_od ) : ( $kept_tpl, $shared_od ) );
            # A retired step and a surviving one both use the shared rows.
            $db->query( $q->(q{INSERT INTO $S.workflow_steps (slug, workflow_id, template_id, outcome_definition_id) VALUES ('two', ?, ?, ?)}),
                $wf, $shared_tpl, $shared_od );
        }
    }

    lives_ok { deploy($pg) } 'the deploy runs';
    for my $schema ( 'registry', 'form_studio' ) {
        is_deeply $db->query( qq{SELECT name FROM "$schema".templates WHERE name ~ '^(pricing-plan-creation|summer-camp-registration|session-checkout)/' ORDER BY name} )->arrays->flatten->to_array,
            [ 'pricing-plan-creation/shared', 'session-checkout/shared' ],
            "$schema keeps only the templates a surviving step uses";
        is_deeply $db->query( qq{SELECT name FROM "$schema".outcome_definitions WHERE name IN ('Plan Basics', 'Shared Form', 'Unreferenced Form') ORDER BY name} )->arrays->flatten->to_array,
            [ 'Shared Form', 'Unreferenced Form' ], "$schema keeps the forms a surviving step uses, and ones no retired step used";
    }
    undef $db;
};

subtest 'solo v4 lists no retired slug' => sub {
    my ( $pg, $db ) = at_parent();
    my $v3 = solo_current($db);
    is $v3->{version}, 3, 'Solo v3 is current at the parent';
    ok scalar( grep { $_ eq "run:$RETIRED[0]" } set_names( $db, $v3->{id} )->@* ), 'v3 lists a retired slug';

    lives_ok { deploy($pg) } 'the deploy runs';
    my $v4 = solo_current($db) or return fail 'no current Solo version';
    is $v4->{version}, 4, 'Solo v4 is current';
    ok $db->query( 'SELECT superseded_at IS NOT NULL FROM registry.offer_versions WHERE id = ?', $v3->{id} )->array->[0],
        'Solo v3 is superseded';
    my %retired = map { ( "run:$_" => 1 ) } @RETIRED;
    is_deeply [ grep { $retired{$_} } set_names( $db, $v4->{id} )->@* ], [], 'v4 lists no retired slug';
    is_deeply set_names( $db, $v4->{id} ), [ grep { !$retired{$_} } set_names( $db, $v3->{id} )->@* ],
        'its set is exactly v3\'s less the retired';
    is_deeply [ $v4->@{qw( price_cents fraction )} ], [ 0, '0.025' ], 'price 0 and fraction 0.025';
    is_deeply [ $v4->@{qw( currency policies conditions units_per_acceptance per_booking_cap )} ],
        [ $v3->@{qw( currency policies conditions units_per_acceptance per_booking_cap )} ], 'the rest of v3\'s terms';
    undef $db;
};

subtest 'a v3 holder holds v4' => sub {
    my ( $pg, $db ) = at_parent();
    my $v3 = solo_current($db);
    my ( $tenant_id, $old_id ) = tenant_holding( $db, $v3->{id}, 'holds_v3' );
    ok Registry::DAO::Tenant->holds( $db, $tenant_id, "run:" . 'session-checkout' ), 'v3 grants session-checkout';
    ok Registry::DAO::Tenant->holds( $db, $tenant_id, "run:" . 'summer-camp-registration' ), 'and the retired camp';

    lives_ok { deploy($pg) } 'the deploy runs';
    my $v4  = solo_current($db);
    my $old = $db->query( 'SELECT * FROM registry.entitlements WHERE id = ?', $old_id )->hash;
    is $old->{state},        'expired',               'the v3 entitlement ended expired';
    is $old->{ended_reason}, 'superseded by Solo v4', 'superseded by Solo v4';

    my $moved = $db->query( q{SELECT *, lower(in_effect) = ? AS from_end FROM registry.entitlements
                               WHERE holder_tenant_id = ? AND state = 'active'}, $old->{ended_at}, $tenant_id )->hash;
    is $moved->{offer_version_id}, $v4->{id},       'the tenant holds v4';
    is $moved->{payment_plan_id},  'revenue_share', 'on the same plan';
    is $moved->{terms_version},    '2026-11-01',    'under the terms version it agreed to';
    ok $moved->{from_end}, 'from the instant v3 ended';
    ok Registry::DAO::Tenant->holds( $db, $tenant_id, "run:" . 'session-checkout' ), 'it may still run session-checkout';
    ok !Registry::DAO::Tenant->holds( $db, $tenant_id, "run:" . 'summer-camp-registration' ), 'and no longer the retired camp';
    undef $db;
};

subtest 'revert restores v3 as current' => sub {
    my ( $pg, $db ) = at_parent();
    my $v3 = solo_current($db);
    deploy($pg);
    is solo_current($db)->{version}, 4, 'Solo v4 is current after the deploy';

    lives_ok { $sqitch->run( 'sqitch', 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" ) } 'the revert runs';
    is solo_current($db)->{id}, $v3->{id}, 'Solo v3 is current again';
    is $db->query( q{SELECT count(*) FROM registry.offer_versions WHERE id = ?}, md5_uuid('retire-old-workflows/version') )
        ->array->[0], 0, 'Solo v4 is gone';

    # A holder of v4 cannot be put back: its ended v3 entitlement cannot be reopened.
    deploy($pg);
    tenant_holding( $db, solo_current($db)->{id}, 'holds_v4' );
    my $err = capture_stderr { dies_ok { $sqitch->run( 'sqitch', 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" ) } 'refuses' };
    like $err, qr/tenants \[holds_v4\] hold Solo v4/, 'naming the holder';
    undef $db;
};

subtest 'refuses when v3 and v4 terms differ' => sub {
    my ( $pg, $db ) = at_parent();
    my $v3 = solo_current($db);
    tenant_holding( $db, $v3->{id}, 'still_v3' );
    # Stands in for a migration that copied v3's terms wrongly: v4's draft is priced.
    $db->query( q{CREATE FUNCTION reprice() RETURNS trigger LANGUAGE plpgsql AS $$
                  BEGIN NEW.price_cents := 100; RETURN NEW; END $$} );
    $db->query( q{CREATE TRIGGER reprice BEFORE INSERT ON registry.offer_versions FOR EACH ROW
                  WHEN (NEW.id = md5('retire-old-workflows/version')::uuid)
                  EXECUTE FUNCTION reprice()} );
    my $err = capture_stderr { dies_ok { deploy($pg) } 'the deploy fails' };
    like $err, qr/Solo v4 must keep v3's price, fee and policies/, 'naming why';
    is solo_current($db)->{id}, $v3->{id}, 'Solo v3 is still current';
    is $db->query( q{SELECT count(*) FROM registry.entitlements e JOIN registry.tenants t ON t.id = e.holder_tenant_id
                      WHERE t.slug = 'still_v3' AND e.state = 'active' AND e.offer_version_id = ?}, $v3->{id} )
        ->array->[0], 1, 'its holder still holds v3';
    undef $db;
};

done_testing;
