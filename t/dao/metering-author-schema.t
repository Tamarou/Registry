#!/usr/bin/env perl
# ABOUTME: MeteringEvent reads and writes the schema that authored a workflow: its right, its allowance and its ledger.
# ABOUTME: Also pins that a holder may be a user or a tenant, that a user's right is preferred, and that a use from another site lands in the author's ledger.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Offer;
use Registry::DAO::Resource;
use Registry::DAO::OfferVersion;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $admin   = Test::Registry::Fixtures::create_user( $dao,
    { username => 'mas_admin', name => 'Admin', email => 'mas@x.test', user_type => 'admin' } );

sub studio ($slug) {
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => $slug, slug => $slug, users => [$admin] } );
    return ( $tenant, $dao->connect_schema($slug)->db );
}
sub count ( $d, $sql, @bind ) { $d->query( $sql, @bind )->array->[0] }
sub uuid () { $db->query('SELECT gen_random_uuid()')->array->[0] }
sub use_of ( $slug, %o ) {
    +{ meter_key => 'workflow_runs', resource => "run:$slug", source_kind => 'workflow_run', source_id => uuid(),
       labels => { workflow => $slug }, %o };
}

# T authors intake: a run:intake resource and the tenant's own $0 right, all in T's schema.
my ( $t, $tdb ) = studio('masauthor');
my $wf = Registry::DAO::Workflow->create( $tdb, { name => 'Intake', slug => 'intake', description => '' } );
Registry::DAO::Workflow->grant_own_run_right( $tdb, $t, $wf );
my $own = Registry::DAO::MeteringEvent->entitlement_for( $tdb, $t->id, 'run:intake', 'workflow_runs', schema => 'masauthor' );

subtest 'entitlement_for finds the right in the author schema' => sub {
    ok $own, 'the tenant holds its own right';
    is $own->holder_tenant_id, $t->id, 'held by the tenant';
    is(Registry::DAO::MeteringEvent->entitlement_for( $tdb, $t->id, 'run:intake', 'workflow_runs' ), undef, 'registry has none');
    is(Registry::DAO::MeteringEvent->entitlement_for( $tdb, { tenant_id => $t->id }, 'run:intake', 'workflow_runs', schema => 'masauthor' )->id,
        $own->id, 'a holder hash with a tenant works');
};

subtest 'record in an author schema writes there' => sub {
    my $args = use_of('intake');
    my $e    = Registry::DAO::MeteringEvent->record( $tdb, $args, schema => 'masauthor' );
    is $e->entitlement_id, $own->id, 'against the author-schema right';
    is $e->holder_tenant_id, $t->id, 'by the tenant';
    is count( $tdb, 'SELECT count(*) FROM masauthor.metering_events WHERE source_id = ?', $args->{source_id} ), 1, 'in the author ledger';
    is count( $db, 'SELECT count(*) FROM registry.metering_events WHERE source_id = ?', $args->{source_id} ), 0, 'nothing in registry';
    is(Registry::DAO::MeteringEvent->record( $tdb, $args, schema => 'masauthor' )->id, $e->id, 'a replay returns the stored row');
};

subtest 'a use from another site lands in the author ledger against a right held there' => sub {
    my ( $other, $odb ) = studio('masother');
    # The other tenant holds its own right to run intake, in T's schema.
    my $irid  = $tdb->select( 'resources', 'id', { name => 'run:intake' } )->hash->{id};
    my $offer = Registry::DAO::Offer->create( $tdb, { name => 'Intake, for masother' } );
    my $v     = Registry::DAO::OfferVersion->draft( $tdb, $offer->id, {
        resource_id => $irid, price_cents => 0, units_per_acceptance => 1, per_booking_cap => 1,
        policies => { refund => { kind => 'none' } }, conditions => [],
        meters => [ { meter_key => 'workflow_runs', unit_price_cents => 0 } ],
        payment_plans => [ { id => 'one_time', kind => 'one_time' } ],
    } )->publish($tdb);
    my $theirs = Registry::DAO::Entitlement->create( $tdb, { holder_tenant_id => $other->id, offer_version_id => $v->id,
        payment_plan_id => 'one_time', starts_at => '2020-01-01T00:00:00Z' } );
    my $e = Registry::DAO::MeteringEvent->record( $odb,
        { %{ use_of('intake') }, entitlement_id => $theirs->id }, schema => 'masauthor' );
    is $e->holder_tenant_id, $other->id, 'the tenant that ran it is the holder';
    is $e->entitlement_id, $theirs->id, 'against its own right, not the author\'s';
    is count( $db, 'SELECT count(*) FROM masauthor.metering_events WHERE id = ?', $e->id ), 1, 'in the author ledger';
    is count( $db, 'SELECT count(*) FROM masother.metering_events', ), 0, 'and not in its own';
};

subtest 'an ungranted use is kept with its reason' => sub {
    my $e = Registry::DAO::MeteringEvent->record( $tdb, use_of('nothing-here'), schema => 'masauthor' );
    is $e->reason, 'no_resource', 'no such resource in the author schema';
    $tdb->insert( 'resources', { name => 'run:bare', kind => 'unbounded' } );
    is(Registry::DAO::MeteringEvent->record( $tdb, use_of('bare'), schema => 'masauthor' )->reason, 'no_entitlement', 'a resource nobody holds');
};

subtest 'unattributed records no_entitlement and looks up no right' => sub {
    my $e = Registry::DAO::MeteringEvent->record( $tdb, use_of('intake'), schema => 'masauthor', unattributed => 1 );
    is $e->entitlement_id, undef, 'the tenant holds a right to run:intake, and it is not used';
    is $e->reason, 'no_entitlement', 'with the reason';
    ok defined $e->resource_id, 'the resource is known';
    $e = Registry::DAO::MeteringEvent->record( $tdb, use_of('no-such-run'), schema => 'masauthor', unattributed => 1 );
    is $e->reason, 'no_resource', 'a run:<slug> missing from the author schema stays no_resource: the table\'s check ties no resource to that reason';
};

# A capped right: 3 runs of run:capped, from a version published in T's schema.
my $res = $tdb->insert( 'resources', { name => 'run:capped', kind => 'unbounded' }, { returning => '*' } )->hash;
my $offer = Registry::DAO::Offer->create( $tdb, { name => 'Capped, internal use' } );
my $ver = Registry::DAO::OfferVersion->draft( $tdb, $offer->id, {
    resource_id => $res->{id}, price_cents => 0, units_per_acceptance => 1, per_booking_cap => 1,
    policies => { refund => { kind => 'none' }, allowances => [ { resource => 'run:capped', units => 3 } ] },
    conditions => [ { kind => 'holder_is_offerer' } ],
    meters => [ { meter_key => 'workflow_runs', unit_price_cents => 0 } ],
    payment_plans => [ { id => 'one_time', kind => 'one_time' } ],
} )->publish($tdb);
my $capped = Registry::DAO::Entitlement->create( $tdb, { holder_tenant_id => $t->id, offer_version_id => $ver->id,
    payment_plan_id => 'one_time', starts_at => '2020-01-01T00:00:00Z' } );

subtest 'remaining reads the author allowance' => sub {
    my $left = sub { Registry::DAO::MeteringEvent->remaining( $tdb, $capped, 'run:capped', {}, schema => 'masauthor' ) };
    is $left->(), 3, 'nothing used';
    Registry::DAO::MeteringEvent->record( $tdb, use_of( 'capped', labels => {} ), schema => 'masauthor' ) for 1 .. 2;
    is $left->(), 1, 'two runs recorded in the author ledger are counted';
    is_deeply Registry::DAO::MeteringEvent->allowance( $tdb, $capped, 'run:capped', {}, schema => 'masauthor' ), { units => 3, used => 2 }, 'allowance';
    is(Registry::DAO::MeteringEvent->remaining( $tdb, $own, 'run:intake', {}, schema => 'masauthor' ), undef, 'a right with no allowance has no limit');
};

subtest 'a user right is preferred to the tenant right' => sub {
    my $user = Registry::DAO::User->create( $tdb, { username => 'mas_user', name => 'U', email => 'u@mas.test', user_type => 'parent' } );
    my $uoffer = Registry::DAO::Offer->create( $tdb, { name => 'Intake, personal' } );
    my $irid = $tdb->select( 'resources', 'id', { name => 'run:intake' } )->hash->{id};
    my $uver = Registry::DAO::OfferVersion->draft( $tdb, $uoffer->id, {
        resource_id => $irid, price_cents => 0, units_per_acceptance => 1, per_booking_cap => 1,
        policies => { refund => { kind => 'none' } }, conditions => [],
        meters => [ { meter_key => 'workflow_runs', unit_price_cents => 0 } ],
        payment_plans => [ { id => 'one_time', kind => 'one_time' } ],
    } )->publish($tdb);
    my $ue = Registry::DAO::Entitlement->create( $tdb, { holder_user_id => $user->id, offer_version_id => $uver->id,
        payment_plan_id => 'one_time', starts_at => '2020-01-01T00:00:00Z' } );
    my $both = { tenant_id => $t->id, user_id => $user->id };
    is(Registry::DAO::MeteringEvent->entitlement_for( $tdb, $both, 'run:intake', 'workflow_runs', schema => 'masauthor' )->id,
        $ue->id, 'the user\'s when both match');
    is(Registry::DAO::MeteringEvent->entitlement_for( $tdb, { tenant_id => $t->id }, 'run:intake', 'workflow_runs', schema => 'masauthor' )->id,
        $own->id, 'the tenant\'s when only the tenant is given');
    is(Registry::DAO::MeteringEvent->entitlement_for( $tdb, { user_id => $user->id }, 'run:intake', 'workflow_runs', schema => 'masauthor' )->id,
        $ue->id, 'the user\'s alone');
};

subtest 'a user right with an allowance is limited' => sub {
    my $user = Registry::DAO::User->create( $tdb, { username => 'mas_capped', name => 'U', email => 'c@mas.test', user_type => 'parent' } );
    my $r    = $tdb->insert( 'resources', { name => 'run:userlimited', kind => 'unbounded' }, { returning => '*' } )->hash;
    my $mk   = sub ($name, $uid, $start) {
        my $o = Registry::DAO::Offer->create( $tdb, { name => $name } );
        my $v = Registry::DAO::OfferVersion->draft( $tdb, $o->id, {
            resource_id => $r->{id}, price_cents => 0, units_per_acceptance => 1, per_booking_cap => 1,
            policies => { refund => { kind => 'none' }, allowances => [ { resource => 'run:userlimited', units => 1 } ] },
            conditions => [], meters => [ { meter_key => 'workflow_runs', unit_price_cents => 0 } ],
            payment_plans => [ { id => 'one_time', kind => 'one_time' } ],
        } )->publish($tdb);
        Registry::DAO::Entitlement->create( $tdb, { holder_user_id => $uid, offer_version_id => $v->id,
            payment_plan_id => 'one_time', starts_at => $start } );
    };
    my $ue = $mk->( 'Limited, personal', $user->id, '2020-01-01T00:00:00Z' );
    my $left = sub { Registry::DAO::MeteringEvent->remaining( $tdb, $ue, 'run:userlimited', {}, schema => 'masauthor' ) };
    is $left->(), 1, 'one run left';
    my $e = Registry::DAO::MeteringEvent->record( $tdb,
        { %{ use_of( 'userlimited', labels => {} ) }, entitlement_id => $ue->id }, schema => 'masauthor' );
    ok $e->labels->{counts_toward_allowance}, 'the use counts toward it';
    is $left->(), 0, 'none left after one';

    subtest 'a given entitlement must be in effect and grant the resource' => sub {
        my $future  = $mk->( 'Limited, later', $user->id, '2999-01-01T00:00:00Z' );
        my $future_e = Registry::DAO::MeteringEvent->record( $tdb,
            { %{ use_of( 'userlimited', labels => {} ) }, entitlement_id => $future->id }, schema => 'masauthor' );
        is $future_e->reason, 'no_entitlement', 'one not yet in effect is not granted';
        is $future_e->entitlement_id, undef, 'and not recorded against';
        my $unrelated = Registry::DAO::MeteringEvent->record( $tdb,
            { %{ use_of('capped') }, entitlement_id => $ue->id }, schema => 'masauthor' );
        is $unrelated->reason, 'no_entitlement', 'one for another resource is not granted';
    };
};

subtest 'a person\'s pack does not spend the studio\'s allowance' => sub {
    my ( $st, $sdb ) = studio('massharedallow');
    my $slug = 'shared';
    my $r = Registry::DAO::Resource->create( $sdb, { name => "run:$slug", kind => 'unbounded' } );
    my $mk = sub ( $name, %holder ) {
        my $o = Registry::DAO::Offer->create( $sdb, { name => $name } );
        my $v = Registry::DAO::OfferVersion->draft( $sdb, $o->id, {
            resource_id => $r->id, price_cents => 0, units_per_acceptance => 1, per_booking_cap => 1,
            policies => { refund => { kind => 'none' }, allowances => [ { resource => "run:$slug", units => 3 } ] },
            conditions => [], meters => [ { meter_key => 'workflow_runs', unit_price_cents => 0 } ],
            payment_plans => [ { id => 'one_time', kind => 'one_time' } ],
        } )->publish($sdb);
        Registry::DAO::Entitlement->create( $sdb, { %holder, offer_version_id => $v->id, payment_plan_id => 'one_time',
            starts_at => '2020-01-01T00:00:00Z' } );
    };
    my $studio = $mk->( 'Shared, studio', holder_tenant_id => $st->id );
    my $parent = Registry::DAO::User->create( $sdb, { username => 'mas_parent', name => 'P', email => 'p@mas.test', user_type => 'parent' } );
    my $pack   = $mk->( 'Shared, pack', holder_user_id => $parent->id );
    my $left   = sub { Registry::DAO::MeteringEvent->remaining( $sdb, $studio, "run:$slug", {}, schema => 'massharedallow' ) };
    is $left->(), 3, 'three left';
    Registry::DAO::MeteringEvent->record( $sdb, { %{ use_of( $slug, labels => {} ) }, entitlement_id => $pack->id },
        schema => 'massharedallow' ) for 1 .. 2;
    is $left->(), 3, 'the parent\'s runs on her pack leave the studio\'s allowance alone';
    Registry::DAO::MeteringEvent->record( $sdb, { %{ use_of( $slug, labels => {} ) }, entitlement_id => $studio->id },
        schema => 'massharedallow' );
    is $left->(), 2, 'a run on the studio\'s own right spends it';
};

done_testing;
