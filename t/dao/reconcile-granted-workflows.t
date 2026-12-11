#!/usr/bin/env perl
# ABOUTME: Tenant->reconcile_granted_workflows copies granted platform workflows, disables the copies whose right lapsed, and re-enables them on renewal.
# ABOUTME: A lapse never deletes a copy, so past runs and edits survive; tenant-authored workflows are never touched.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;

use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows own_run_right );
use Registry::DAO::Tenant;
use Registry::DAO::Entitlement;
use Registry::DAO::Workflow;
use Registry::PriceOps::PlatformTerms ();

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

import_all_workflows( $dao, rights => 0 );
my $solo = $db->query( q{SELECT id FROM registry.offer_versions
                          WHERE offer_id = ? AND published_at IS NOT NULL AND superseded_at IS NULL},
    $Registry::PriceOps::PlatformTerms::SOLO_OFFER_ID )->array->[0];

my $made = 0;
# A studio on Solo: the schema, the accepted offer, and its copies.
sub studio () {
    my $slug   = 'recstudio' . ++$made;
    my $tenant = Registry::DAO::Tenant->create( $db, { name => $slug, slug => $slug } );
    $db->query( 'SELECT clone_schema(dest_schema => ?)', $slug );
    $db->query('SET search_path = registry, public');
    my $e = Registry::DAO::Entitlement->accept( $db,
        { offer_version_id => $solo, payment_plan_id => 'revenue_share', holder_tenant_id => $tenant->id } );
    Registry::DAO::Tenant->reconcile_granted_workflows($db);
    return ( $tenant, $e );
}
sub lapse ( $e ) {
    $db->query( q{UPDATE registry.entitlements SET state = 'refunded', ended_at = now(), ended_reason = 'refunded',
                         in_effect = tstzrange(lower(in_effect), now()) WHERE id = ?}, $e->id );
}
sub renew ( $t ) {
    Registry::DAO::Entitlement->accept( $db,
        { offer_version_id => $solo, payment_plan_id => 'revenue_share', holder_tenant_id => $t->id } );
}
sub disabled ( $t ) {
    my $q = $db->dbh->quote_identifier( $t->slug );
    return $db->query( "SELECT slug FROM $q.workflows WHERE authored_by = 'registry' AND disabled_at IS NOT NULL ORDER BY slug" )
        ->arrays->flatten->to_array;
}
sub copies ( $t ) {
    my $q = $db->dbh->quote_identifier( $t->slug );
    return $db->query( "SELECT slug FROM $q.workflows WHERE authored_by = 'registry' ORDER BY slug" )->arrays->flatten->to_array;
}

subtest 'lapse disables the copy' => sub {
    my ( $t, $e ) = studio();
    my @held = @{ copies($t) };
    ok scalar @held, 'the studio has copies';
    is_deeply disabled($t), [], 'none disabled while the right is held';
    lapse($e);
    my $r = Registry::DAO::Tenant->reconcile_granted_workflows($db);
    is_deeply disabled($t), \@held, 'every copy is disabled';
    is_deeply copies($t), \@held, 'and none was deleted';
    cmp_ok $r->{disabled}, '>=', scalar @held, 'the result counts them';
    my $tdb = $dao->connect_schema( $t->slug )->db;
    my $wf  = Registry::DAO::Workflow->find( $tdb, { slug => 'session-setup' } );
    ok $wf->disabled_at, 'disabled_at is set';
    is( ( Registry::DAO::Workflow->can_run( $tdb, $wf, { tenant_id => $t->id } ) )[1], 'disabled', 'and can_run refuses it' );
    is Registry::DAO::Tenant->reconcile_granted_workflows($db)->{disabled}, 0, 'a second reconcile disables nothing more';
};

subtest 'renewal re-enables it' => sub {
    my ( $t, $e ) = studio();
    lapse($e);
    Registry::DAO::Tenant->reconcile_granted_workflows($db);
    ok scalar @{ disabled($t) }, 'disabled after the lapse';
    renew($t);
    my $r = Registry::DAO::Tenant->reconcile_granted_workflows($db);
    is_deeply disabled($t), [], 'enabled again';
    cmp_ok $r->{enabled}, '>=', 1, 'the result counts them';
    is $r->{copied}, 0, 'and nothing was copied afresh';
    my $tdb = $dao->connect_schema( $t->slug )->db;
    my $wf  = Registry::DAO::Workflow->find( $tdb, { slug => 'session-setup' } );
    ok( ( Registry::DAO::Workflow->can_run( $tdb, $wf, { tenant_id => $t->id } ) )[0], 'and can_run admits it' );
};

subtest 'past runs and edits survive' => sub {
    my ( $t, $e ) = studio();
    my $tdb = $dao->connect_schema( $t->slug )->db;
    my $wf  = Registry::DAO::Workflow->find( $tdb, { slug => 'session-setup' } );
    my $run = $wf->new_run( $tdb, { started_by => 'staff' } );
    $tdb->query( q{UPDATE workflows SET description = 'edited by the studio' WHERE slug = 'session-setup'} );
    lapse($e);
    Registry::DAO::Tenant->reconcile_granted_workflows($db);
    renew($t);
    Registry::DAO::Tenant->reconcile_granted_workflows($db);
    my $after = Registry::DAO::Workflow->find( $tdb, { slug => 'session-setup' } );
    is $after->id, $wf->id, 'the same row';
    is $after->description, 'edited by the studio', 'the edit is kept';
    is $tdb->query( 'SELECT workflow_id FROM workflow_runs WHERE id = ?', $run->id )->array->[0], $wf->id, 'the past run still points at it';
};

subtest 'tenant-authored rows untouched' => sub {
    my ( $t, $e ) = studio();
    my $tdb = $dao->connect_schema( $t->slug )->db;
    my $own = Registry::DAO::Workflow->create( $tdb, { name => 'Mine', slug => 'my-own-flow', description => '', authored_by => $t->slug } );
    own_run_right( $tdb, $own );
    lapse($e);
    Registry::DAO::Tenant->reconcile_granted_workflows($db);
    ok !Registry::DAO::Workflow->find( $tdb, { slug => 'my-own-flow' } )->disabled_at, 'the studio\'s own workflow is not disabled';
    $tdb->query( q{UPDATE workflows SET disabled_at = now() WHERE slug = 'my-own-flow'} );
    renew($t);
    Registry::DAO::Tenant->reconcile_granted_workflows($db);
    ok( Registry::DAO::Workflow->find( $tdb, { slug => 'my-own-flow' } )->disabled_at, 'nor is one it disabled re-enabled' );
};

subtest 're-accepting through accept_platform_offer enables the copy at once' => sub {
    my ( $t, $e ) = studio();
    lapse($e);
    Registry::DAO::Tenant->reconcile_granted_workflows($db);
    ok scalar @{ disabled($t) }, 'disabled after the lapse';
    my $grant = { offer_version_id => $solo, payment_plan_id => 'revenue_share' };
    Registry::DAO::Tenant->accept_platform_offer( $db, $t, $grant );
    is_deeply disabled($t), [], 'enabled, with no reconcile of ours';
    my $tdb = $dao->connect_schema( $t->slug )->db;
    my $wf  = Registry::DAO::Workflow->find( $tdb, { slug => 'session-setup' } );
    ok( ( Registry::DAO::Workflow->can_run( $tdb, $wf, { tenant_id => $t->id } ) )[0], 'and can_run admits it' );
};

subtest 'a failing tenant is named in the result' => sub {
    my ( $t ) = studio();
    $db->query( "ALTER TABLE @{[ $t->slug ]}.workflows RENAME COLUMN authored_by TO authored_by_x" );
    my @w;
    my $r = do { local $SIG{__WARN__} = sub { push @w, @_ }; Registry::DAO::Tenant->reconcile_granted_workflows($db) };
    is_deeply $r->{failed}, [ $t->slug ], 'it is listed';
    like $w[0], qr/reconcile.*\Q@{[ $t->slug ]}\E/, 'and warned about';
    $db->query( "ALTER TABLE @{[ $t->slug ]}.workflows RENAME COLUMN authored_by_x TO authored_by" );
};

done_testing;
