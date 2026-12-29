#!/usr/bin/env perl
# ABOUTME: Workflow->can_run: one rule for every workflow author, read from the author's own PriceOps schema.
# ABOUTME: Own rights, platform rights, lapse, spent allowance, disabled, tenant-sold rights and anonymous runners.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Offer;
use Registry::DAO::OfferVersion;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $admin   = Test::Registry::Fixtures::create_user( $dao,
    { username => 'cr_admin', name => 'Admin', email => 'cr@x.test', user_type => 'admin' } );

my $made = 0;
sub studio () {
    my $slug   = 'crstudio' . ++$made;
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => $slug, slug => $slug, users => [$admin] } );
    return ( $tenant, $dao->connect_schema($slug)->db );
}

# A workflow row in $d (a handle on its schema) authored by $author.
sub workflow ( $d, $slug, $author ) {
    Registry::DAO::Workflow->create( $d, { name => ucfirst $slug, slug => $slug, description => '', authored_by => $author } );
}

# In the PriceOps site of $d, a version buying run:$slug (made if missing), with an allowance of $units if given.
sub version ( $d, $slug, $units = undef, $labels = undef, %policy ) {
    my $r = Registry::DAO::Resource->find( $d, { name => "run:$slug" } )
        // Registry::DAO::Resource->create( $d, { name => "run:$slug", kind => 'unbounded' } );
    return Registry::DAO::Offer->create( $d, { name => "Run $slug " . ++$made } )->draft( $d, {
        resource_id => $r->id, price_cents => 0, units_per_acceptance => 1, per_booking_cap => 1,
        policies => { refund => { kind => 'none' }, %policy, ( $units ? ( allowances => [ { resource => "run:$slug", units => $units, ( $labels ? ( labels => $labels ) : () ) } ] ) : () ) },
        conditions => [], meters => [ { meter_key => 'workflow_runs', unit_price_cents => 0, currency => 'usd' } ],
        payment_plans => [ { id => 'one_time', kind => 'one_time' } ],
    } )->publish($d);
}
sub hold ( $d, $version, %holder ) {
    Registry::DAO::Entitlement->create( $d, { %holder, offer_version_id => $version->id,
        payment_plan_id => 'one_time', starts_at => '2020-01-01T00:00:00Z' } );
}
sub uuid () { $db->query('SELECT gen_random_uuid()')->array->[0] }
sub can_run ( $d, $w, $t, $u = undef, $by = undef ) {
    Registry::DAO::Workflow->can_run( $d, $w, { tenant_id => $t->id, user_id => $u, ( $by ? ( started_by => $by ) : () ) } );
}

subtest 'own workflow runs on its default right' => sub {
    my ( $t, $tdb ) = studio();
    my $w = workflow( $tdb, 'intake', $t->slug );
    my $own = Registry::DAO::Workflow->grant_own_run_right( $tdb, $t, $w );
    my ( $e, $schema ) = can_run( $tdb, $w, $t );
    is $e && $e->id, $own->id, 'the tenant\'s own entitlement';
    is $schema, $t->slug, 'in the author\'s schema';
};

subtest 'own workflow survives registry gaining the slug' => sub {
    my ( $t, $tdb ) = studio();
    my $w = workflow( $tdb, 'clash', $t->slug );
    Registry::DAO::Workflow->grant_own_run_right( $tdb, $t, $w );
    workflow( $db, 'clash', 'registry' );
    version( $db, 'clash' );    # registry sells it, but not to this tenant
    my ( $e, $schema ) = can_run( $tdb, $w, $t );
    ok $e, 'still runs';
    is $schema, $t->slug, 'on its own right, not registry\'s';
};

subtest 'losing workflow-creation keeps own workflows, refuses the builder' => sub {
    my ( $t, $tdb ) = studio();
    my $builder = workflow( $tdb, 'workflow-creation', 'registry' );
    my $right   = hold( $db, version( $db, 'workflow-creation' ), holder_tenant_id => $t->id );
    my $mine    = workflow( $tdb, 'built-by-me', $t->slug );
    Registry::DAO::Workflow->grant_own_run_right( $tdb, $t, $mine );
    ok( ( can_run( $tdb, $builder, $t ) )[0], 'the builder runs while the right is held' );

    $right->end( $db, 'expired', 'lapsed' );
    is_deeply [ can_run( $tdb, $builder, $t ) ], [ undef, 'no_right' ], 'the builder is refused';
    ok( ( can_run( $tdb, $mine, $t ) )[0], 'what the tenant built still runs' );
};

subtest 'platform workflow refused once the right lapses' => sub {
    my ( $t, $tdb ) = studio();
    my $w     = workflow( $tdb, 'platform-flow', 'registry' );
    is_deeply [ can_run( $tdb, $w, $t ) ], [ undef, 'no_right' ], 'refused before it is granted';
    my $right = hold( $db, version( $db, 'platform-flow' ), holder_tenant_id => $t->id );
    my ( $e, $schema ) = can_run( $tdb, $w, $t );
    is $e && $e->id, $right->id, 'runs on registry\'s grant';
    is $schema, 'registry', 'in registry\'s schema';
    $right->end( $db, 'expired', 'lapsed' );
    is_deeply [ can_run( $tdb, $w, $t ) ], [ undef, 'no_right' ], 'refused with no delay';
};

subtest 'allowance spent refuses' => sub {
    my ( $t, $tdb ) = studio();
    my $w = workflow( $tdb, 'capped-flow', 'registry' );
    hold( $db, version( $db, 'capped-flow', 1 ), holder_tenant_id => $t->id );
    ok( ( can_run( $tdb, $w, $t ) )[0], 'one run left' );
    Registry::DAO::MeteringEvent->record( $tdb, { meter_key => 'workflow_runs', resource => 'run:capped-flow',
        source_kind => 'workflow_run', source_id => uuid(), labels => {} }, schema => 'registry' );
    is_deeply [ can_run( $tdb, $w, $t ) ], [ undef, 'allowance_spent' ], 'none left';
};

subtest 'disabled refuses' => sub {
    my ( $t, $tdb ) = studio();
    my $w = workflow( $tdb, 'switched-off', $t->slug );
    Registry::DAO::Workflow->grant_own_run_right( $tdb, $t, $w );
    $tdb->update( 'workflows', { disabled_at => \'now()' }, { id => $w->id } );
    $w = Registry::DAO::Workflow->find( $tdb, { slug => 'switched-off' } );
    is_deeply [ can_run( $tdb, $w, $t ) ], [ undef, 'disabled' ], 'refused though the right is live';
};

subtest 'parent holding a tenant-sold right runs it; parent without is refused' => sub {
    my ( $t, $tdb ) = studio();
    my $w = workflow( $tdb, 'class-pack', $t->slug );
    my $own = hold( $tdb, version( $tdb, 'class-pack', undef, undef, run_audience => ['staff'] ), holder_tenant_id => $t->id );
    my $buyer = Registry::DAO::User->create( $tdb, { username => 'cr_buyer', name => 'B', email => 'b@cr.test', user_type => 'parent' } );
    my $other = Registry::DAO::User->create( $tdb, { username => 'cr_other', name => 'O', email => 'o@cr.test', user_type => 'parent' } );
    my $theirs = hold( $tdb, version( $tdb, 'class-pack' ), holder_user_id => $buyer->id );

    my ( $e, $schema ) = can_run( $tdb, $w, $t, $buyer->id, 'parent' );
    is $e && $e->id, $theirs->id, 'the parent runs it on the right it bought';
    is $schema, $t->slug, 'in the tenant\'s schema';
    is_deeply [ can_run( $tdb, $w, $t, $other->id, 'parent' ) ], [ undef, 'no_right' ], 'a parent without it is refused';
    is_deeply [ can_run( $tdb, $w, $t ) ], [ undef, 'no_right' ], 'and so is a visitor';
    is( ( can_run( $tdb, $w, $t, undef, 'staff' ) )[0]->id, $own->id, 'staff run on the studio\'s right' );
};

subtest 'a spent person right falls back to the instance right its audience covers' => sub {
    my ( $t, $tdb ) = studio();
    my $user = Registry::DAO::User->create( $tdb, { username => 'cr_fall', name => 'F', email => 'fall@cr.test', user_type => 'parent' } );
    my $spend = sub ( $slug, $eid ) {
        Registry::DAO::MeteringEvent->record( $tdb, { meter_key => 'workflow_runs', resource => "run:$slug",
            source_kind => 'workflow_run', source_id => uuid(), labels => {}, entitlement_id => $eid }, schema => $t->slug );
    };

    my $open = workflow( $tdb, 'fall-open', $t->slug );
    my $inst = hold( $tdb, version( $tdb, 'fall-open' ), holder_tenant_id => $t->id );
    $spend->( 'fall-open', hold( $tdb, version( $tdb, 'fall-open', 1 ), holder_user_id => $user->id )->id );
    is( ( can_run( $tdb, $open, $t, $user->id, 'parent' ) )[0]->id, $inst->id, 'admitted on the instance\'s right, audience everyone' );

    my $staff = workflow( $tdb, 'fall-staff', $t->slug );
    hold( $tdb, version( $tdb, 'fall-staff', undef, undef, run_audience => ['staff'] ), holder_tenant_id => $t->id );
    $spend->( 'fall-staff', hold( $tdb, version( $tdb, 'fall-staff', 1 ), holder_user_id => $user->id )->id );
    is_deeply [ can_run( $tdb, $staff, $t, $user->id, 'parent' ) ], [ undef, 'allowance_spent' ], 'audience staff: spent, not admitted';
    ok( ( can_run( $tdb, $staff, $t, undef, 'staff' ) )[0], 'staff still run' );
};

subtest 'an anonymous runner is outside a staff and parent audience' => sub {
    my ( $t, $tdb ) = studio();
    my $w = workflow( $tdb, 'aud-sp', $t->slug );
    hold( $tdb, version( $tdb, 'aud-sp', undef, undef, run_audience => [ 'staff', 'parent' ] ), holder_tenant_id => $t->id );
    is_deeply [ can_run( $tdb, $w, $t, undef, 'anonymous' ) ], [ undef, 'no_right' ], 'anonymous refused';
    is_deeply [ can_run( $tdb, $w, $t ) ], [ undef, 'no_right' ], 'no started_by counts as anonymous';
    ok( ( can_run( $tdb, $w, $t, undef, 'parent' ) )[0], 'a parent is in it' );
};

subtest 'run_audience is validated' => sub {
    my ( $t, $tdb ) = studio();
    my $r = Registry::DAO::Resource->create( $tdb, { name => 'run:aud-check', kind => 'unbounded' } );
    for my $bad ( [], ['bogus'], [ 'staff', 'staff' ], 'staff' ) {
        throws_ok { version( $tdb, 'aud-check', undef, undef, run_audience => $bad ) } qr/run_audience/, 'refused: ' . ( ref $bad ? '[' . join( ',', @$bad ) . ']' : $bad );
    }
    lives_ok { version( $tdb, 'aud-check', undef, undef, run_audience => [ 'staff', 'anonymous' ] ) } 'a good one is accepted';
};

subtest 'anonymous uses the instance\'s right' => sub {
    my ( $t, $tdb ) = studio();
    my $w     = workflow( $tdb, 'session-checkout', 'registry' );
    my $right = hold( $db, version( $db, 'session-checkout' ), holder_tenant_id => $t->id );
    my ( $e, $schema ) = can_run( $tdb, $w, $t, undef );
    is $e && $e->id, $right->id, 'no user: the instance\'s right';
    is $schema, 'registry', 'from the author';
};

subtest 'an allowance labelled by who started the run is judged by started_by' => sub {
    my ( $t, $tdb ) = studio();
    my $w = workflow( $tdb, 'parent-capped', 'registry' );
    hold( $db, version( $db, 'parent-capped', 1, { started_by => 'parent' } ), holder_tenant_id => $t->id );
    Registry::DAO::MeteringEvent->record( $tdb, { meter_key => 'workflow_runs', resource => 'run:parent-capped',
        source_kind => 'workflow_run', source_id => uuid(), labels => { started_by => 'parent' } }, schema => 'registry' );
    is_deeply [ can_run( $tdb, $w, $t, undef, 'parent' ) ], [ undef, 'allowance_spent' ], 'a parent\'s run is refused';
    ok( ( can_run( $tdb, $w, $t, undef, 'staff' ) )[0], 'a staff run is not under that allowance' );
};

subtest 'an author schema that does not exist refuses' => sub {
    my ( $t, $tdb ) = studio();
    my $w = workflow( $tdb, 'orphan', 'no_such_tenant_schema' );
    is_deeply [ can_run( $tdb, $w, $t ) ], [ undef, 'no_right' ], 'refused, not an error';
};

subtest 'the person\'s right is returned when the instance holds one too' => sub {
    my ( $t, $tdb ) = studio();
    my $w    = workflow( $tdb, 'both-hold', $t->slug );
    my $own  = Registry::DAO::Workflow->grant_own_run_right( $tdb, $t, $w );
    my $user = Registry::DAO::User->create( $tdb, { username => 'cr_both', name => 'B', email => 'both@cr.test', user_type => 'parent' } );
    my $mine = hold( $tdb, version( $tdb, 'both-hold' ), holder_user_id => $user->id );
    is( ( can_run( $tdb, $w, $t, $user->id ) )[0]->id, $mine->id, 'the person\'s' );
    is( ( can_run( $tdb, $w, $t ) )[0]->id, $own->id, 'the instance\'s for a visitor' );
};

subtest 'a user-held right\'s spent allowance refuses' => sub {
    my ( $t, $tdb ) = studio();
    my $w    = workflow( $tdb, 'user-capped', $t->slug );
    my $user = Registry::DAO::User->create( $tdb, { username => 'cr_ucap', name => 'U', email => 'ucap@cr.test', user_type => 'parent' } );
    my $mine = hold( $tdb, version( $tdb, 'user-capped', 1 ), holder_user_id => $user->id );
    ok( ( can_run( $tdb, $w, $t, $user->id ) )[0], 'one run left' );
    Registry::DAO::MeteringEvent->record( $tdb, { meter_key => 'workflow_runs', resource => 'run:user-capped',
        source_kind => 'workflow_run', source_id => uuid(), labels => {}, entitlement_id => $mine->id }, schema => $t->slug );
    is_deeply [ can_run( $tdb, $w, $t, $user->id ) ], [ undef, 'allowance_spent' ], 'none left';
};

subtest 'a missing started_by is judged as anonymous by the allowance too' => sub {
    my ( $t, $tdb ) = studio();
    my $w = workflow( $tdb, 'anon-capped', 'registry' );
    hold( $db, version( $db, 'anon-capped', 1, { started_by => 'anonymous' } ), holder_tenant_id => $t->id );
    Registry::DAO::MeteringEvent->record( $tdb, { meter_key => 'workflow_runs', resource => 'run:anon-capped',
        source_kind => 'workflow_run', source_id => uuid(), labels => { started_by => 'anonymous' } }, schema => 'registry' );
    is_deeply [ can_run( $tdb, $w, $t ) ], [ undef, 'allowance_spent' ], 'refused with no started_by';
};

subtest 'every in-effect instance right is considered, not just the earliest' => sub {
    my ( $t, $tdb ) = studio();
    my $w = workflow( $tdb, 'two-rights', $t->slug );
    my $old = hold( $tdb, version( $tdb, 'two-rights', 1 ), holder_tenant_id => $t->id );    # everyone, one run
    my $new = hold( $tdb, version( $tdb, 'two-rights', undef, undef, run_audience => ['staff'] ), holder_tenant_id => $t->id );
    is( ( can_run( $tdb, $w, $t, undef, 'parent' ) )[0]->id, $old->id, 'a parent is admitted on the live everyone right' );
    Registry::DAO::MeteringEvent->record( $tdb, { meter_key => 'workflow_runs', resource => 'run:two-rights',
        source_kind => 'workflow_run', source_id => uuid(), labels => {}, entitlement_id => $old->id }, schema => $t->slug );
    is_deeply [ can_run( $tdb, $w, $t, undef, 'parent' ) ], [ undef, 'allowance_spent' ], 'once it is spent a parent is refused';
    is( ( can_run( $tdb, $w, $t, undef, 'staff' ) )[0]->id, $new->id, 'staff are admitted on the staff-only right' );
};

subtest 'a stored run_audience that is not a list covers no one' => sub {
    my ( $t, $tdb ) = studio();
    my $w = workflow( $tdb, 'bad-aud', $t->slug );
    my $v = version( $tdb, 'bad-aud' );
    hold( $tdb, $v, holder_tenant_id => $t->id );
    # A published version is immutable and draft refuses a bad audience, so only a hand-edit makes one.
    my $tx = $tdb->begin;
    $tdb->query('SET LOCAL session_replication_role = replica');
    $tdb->update( 'offer_versions', { policies => { -json => { refund => { kind => 'none' }, run_audience => 'staff' } } }, { id => $v->id } );
    $tx->commit;
    is_deeply [ can_run( $tdb, $w, $t, undef, 'staff' ) ], [ undef, 'no_right' ], 'refused, not an error';
};

subtest 'a second run pack is a fresh allowance when the allowance is per entitlement' => sub {
    my ( $t, $tdb ) = studio();
    my $user = Registry::DAO::User->create( $tdb, { username => 'cr_pack', name => 'P', email => 'pack@cr.test', user_type => 'parent' } );
    my $run = sub ($w) {
        my ($ent) = can_run( $tdb, $w, $t, $user->id, 'parent' );
        Registry::DAO::MeteringEvent->record( $tdb, { meter_key => 'workflow_runs', resource => 'run:' . $w->slug,
            source_kind => 'workflow_run', source_id => uuid(), labels => {}, entitlement_id => $ent->id }, schema => $t->slug );
        return $ent;
    };
    my $pack = sub ( $slug, %per ) {
        version( $tdb, $slug, undef, undef, allowances => [ { resource => "run:$slug", units => 2, %per } ] );
    };

    my $packed = workflow( $tdb, 'pack-flow', $t->slug );
    my $ten    = $pack->( 'pack-flow', per => 'entitlement' );
    my $first  = hold( $tdb, $ten, holder_user_id => $user->id );
    is $run->($packed)->id, $first->id, 'the first pack pays for a run' for 1 .. 2;
    is_deeply [ can_run( $tdb, $packed, $t, $user->id, 'parent' ) ], [ undef, 'allowance_spent' ], 'two runs spend a pack of two';
    my $second = hold( $tdb, $ten, holder_user_id => $user->id );
    is( ( can_run( $tdb, $packed, $t, $user->id, 'parent' ) )[0]->id, $second->id, 'a second pack of the same version has its own two' );
    is $run->($packed)->id, $second->id, 'and pays for the next run';
    is( Registry::DAO::MeteringEvent->remaining( $tdb, $second, 'run:pack-flow', {}, schema => $t->slug ), 1, 'with one left' );
    is( Registry::DAO::MeteringEvent->remaining( $tdb, $first,  'run:pack-flow', {}, schema => $t->slug ), 0, 'the first stays spent' );

    my $pooled = workflow( $tdb, 'pool-flow', $t->slug );
    my $two    = $pack->('pool-flow');
    hold( $tdb, $two, holder_user_id => $user->id );
    $run->($pooled) for 1 .. 2;
    hold( $tdb, $two, holder_user_id => $user->id );
    is_deeply [ can_run( $tdb, $pooled, $t, $user->id, 'parent' ) ], [ undef, 'allowance_spent' ],
        'per holder (the default) still counts every use the holder made, as the email allowance does';
};

subtest 'an allowance says per holder or per entitlement' => sub {
    my ( $t, $tdb ) = studio();
    lives_ok { version( $tdb, 'per-ok', undef, undef, allowances => [ { resource => 'run:per-ok', units => 1, per => 'holder' } ] ) }
        'per holder';
    throws_ok { version( $tdb, 'per-bad', undef, undef, allowances => [ { resource => 'run:per-bad', units => 1, per => 'pack' } ] ) }
        qr/allowance for run:per-bad has per 'pack': holder or entitlement/, 'nothing else';
    throws_ok { version( $tdb, 'per-null', undef, undef, allowances => [ { resource => 'run:per-null', units => 1, per => undef } ] ) }
        qr/has per 'null'/, 'a null per is refused, named, without a warning';
    throws_ok { version( $tdb, 'per-mail', undef, undef, allowances => [ { resource => 'email sending', units => 1, per => 'entitlement' } ] ) }
        qr/only a run: resource can be/, 'mail charges the first right, so it cannot count per entitlement';
    my $r     = Registry::DAO::Resource->find( $tdb, { name => 'run:per-ok' } );
    my $draft = Registry::DAO::Offer->create( $tdb, { name => 'Run per-db' } )->draft( $tdb, {
        resource_id => $r->id, price_cents => 0, units_per_acceptance => 1, per_booking_cap => 1, conditions => [],
        policies => { refund => { kind => 'none' }, allowances => [ { resource => 'run:per-ok', units => 1 } ] },
        meters => [], payment_plans => [ { id => 'one_time', kind => 'one_time' } ],
    } );
    for my $per ( '"pack"', '"entitlement"' ) {
        my $resource = $per eq '"pack"' ? 'run:per-ok' : 'email sending';
        throws_ok {
            $tdb->query( q{UPDATE offer_versions SET policies = jsonb_set(jsonb_set(policies, '{allowances,0,per}', ?::jsonb),
                            '{allowances,0,resource}', to_jsonb(?::text)) WHERE id = ?}, $per, $resource, $draft->id )
        } qr/offer_versions_allowances_shape/, "the database refuses per $per on $resource too, past the Perl check";
    }
};

subtest 'many are asked at once, each answered as alone' => sub {
    my ( $t, $tdb ) = studio();
    my %of;
    $of{$_} = workflow( $tdb, "many-$_", 'registry' ) for qw( free spent unspent staff parent hers off none nosite );
    $of{own} = workflow( $tdb, 'many-own', $t->slug );
    Registry::DAO::Workflow->grant_own_run_right( $tdb, $t, $of{own} );
    hold( $db, version( $db, 'many-free' ), holder_tenant_id => $t->id );
    hold( $db, version( $db, "many-$_", 1 ), holder_tenant_id => $t->id ) for qw( spent unspent );
    hold( $db, version( $db, "many-$_", undef, undef, run_audience => [$_] ), holder_tenant_id => $t->id ) for qw( staff parent );
    hold( $db, version( $db, 'many-hers' ), holder_user_id => $admin->id );
    hold( $db, version( $db, 'many-off' ),  holder_tenant_id => $t->id );
    $tdb->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'many-off'});
    $tdb->query(q{UPDATE workflows SET authored_by = 'nobody_here' WHERE slug = 'many-nosite'});
    Registry::DAO::MeteringEvent->record( $tdb, { meter_key => 'workflow_runs', resource => 'run:many-spent', source_kind => 'workflow_run', source_id => uuid(),
        labels => { workflow => 'many-spent', provenance => 'registry', started_by => 'staff' } } );
    $_ = Registry::DAO::Workflow->find( $tdb, { id => $_->id } ) for values %of;

    my %expected = ( free => 1, spent => 'allowance_spent', unspent => 1, staff => 1, parent => 'no_right', hers => 1, off => 'disabled', none => 'no_right', nosite => 'no_right', own => 1 );
    for my $user ( $admin->id, undef ) {
        my $runner = { tenant_id => $t->id, user_id => $user, started_by => 'staff' };
        my $many   = Registry::DAO::Workflow->can_run_each( $tdb, [ values %of ], $runner );
        for my $name ( sort keys %of ) {
            my @told  = map { ref $_ ? $_->id : $_ } $many->{"many-$name"}->@*;
            my @alone = map { ref $_ ? $_->id : $_ } Registry::DAO::Workflow->can_run( $tdb, $of{$name}, $runner );
            is_deeply \@told, \@alone, "$name: as alone";
            my $is = $name eq 'hers' && !$user ? 'no_right' : $expected{$name};
            is $told[0] ? 1 : $told[1], $is, "which is $is";
        }
    }
};

done_testing;
