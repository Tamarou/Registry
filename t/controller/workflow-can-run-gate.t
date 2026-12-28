#!/usr/bin/env perl
# ABOUTME: The workflow gate, run start and storefront run on Workflow->can_run: one rule for every author.
# ABOUTME: Refusal copy, mid-run lapse, anonymous runs, server-derived started_by, one event per run and the last-unit race.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use experimental qw(signatures);
use lib qw(lib t/lib);

use POSIX ();
use Test::More;
use Test::Exception;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant start_run );
use Test::Registry::Metering qw( events_for );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::Offer;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;

my $COPY = 'This workflow is not included in your plan.';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $made = 0;

sub member ( $tenant, $role ) {
    my $n    = ++$made;
    my $user = Registry::DAO::User->create( $db, {
        username => "gate_$role$n", name => "Gate $role", user_type => 'staff', email => "gate_$role$n\@gate.test",
    } );
    $tenant->add_user( $db, $user, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $tenant->slug, $user->id );
    return $user;
}

sub app_as ($user = undef) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}

# A studio holding Solo, with one member of each role asked for.
sub studio (@roles) {
    my $slug   = 'gatestudio' . ++$made;
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => $slug, slug => $slug, users => [] } );
    my $solo   = accept_solo( $db, $tenant );
    return {
        tenant => $tenant, slug => $slug, solo => $solo->{entitlement}, host => { Host => "$slug.localhost" },
        tdao   => $dao->connect_schema($slug), users => { map { $_ => member( $tenant, $_ ) } @roles },
    };
}

# The studio's own public workflow of one step, with its default $0 run right unless $right is false.
sub own_workflow ( $s, $slug, %opt ) {
    my $tdb = $s->{tdao}->db;
    my $wf  = Registry::DAO::Workflow->create( $tdb, {
        slug => $slug, name => ucfirst $slug, description => 'x', first_step => 'go',
        ( $opt{roles} ? ( roles => $opt{roles} ) : ( public => 1 ) ),
    } );
    $wf->add_step( $tdb, { slug => 'go', description => 'go', class => 'Registry::DAO::WorkflowStep' } );
    $wf->add_step( $tdb, { slug => 'more', description => 'more', class => 'Registry::DAO::WorkflowStep' } );
    my $own = $opt{right} // 1 ? Registry::DAO::Workflow->grant_own_run_right( $tdb, $s->{tenant}, $wf ) : undef;
    return ( $wf, $own );
}

# A version buying run:$slug in the studio's own PriceOps schema, with a run_audience and allowance units if given.
sub version ( $s, $slug, %opt ) {
    my $tdb = $s->{tdao}->db;
    my $r   = Registry::DAO::Resource->find( $tdb, { name => "run:$slug" } )
      // Registry::DAO::Resource->create( $tdb, { name => "run:$slug", kind => 'unbounded' } );
    return Registry::DAO::Offer->create( $tdb, { name => "Run $slug " . ++$made } )->draft( $tdb, {
        resource_id => $r->id, price_cents => 0, units_per_acceptance => 1, per_booking_cap => 1, conditions => [],
        policies => {
            refund => { kind => 'none' },
            ( $opt{audience} ? ( run_audience => $opt{audience} ) : () ),
            ( $opt{units}    ? ( allowances => [ { resource => "run:$slug", units => $opt{units}, ( $opt{labels} ? ( labels => $opt{labels} ) : () ) } ] ) : () ),
        },
        meters        => [ { meter_key => 'workflow_runs', unit_price_cents => 0, currency => 'usd' } ],
        payment_plans => [ { id => 'one_time', kind => 'one_time' } ],
    } )->publish($tdb);
}

sub hold ( $s, $version, %holder ) {
    Registry::DAO::Entitlement->create( $s->{tdao}->db, { %holder, offer_version_id => $version->id,
        payment_plan_id => 'one_time', starts_at => '2020-01-01T00:00:00Z' } );
}

sub runs_of ( $s, $slug ) {
    $s->{tdao}->db->query( q{
        SELECT count(*) FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id WHERE w.slug = ?
    }, $slug )->array->[0];
}

# The events a studio's own-workflow runs wrote to its own ledger, newest last.
sub own_events ( $s, $slug ) {
    $s->{tdao}->db->query( q{SELECT * FROM metering_events WHERE labels->>'workflow' = ? ORDER BY occurred_at, id}, $slug )
      ->expand->hashes->to_array;
}

subtest 'the gate refuses a disabled workflow' => sub {
    my $s = studio('admin');
    my ($wf) = own_workflow( $s, 'disabled-flow' );
    app_as( $s->{users}{admin} )->post_ok( '/disabled-flow' => $s->{host} => form => {} )->status_is(302);
    $s->{tdao}->db->update( 'workflows', { disabled_at => \'now()' }, { id => $wf->id } );
    my $before = runs_of( $s, 'disabled-flow' );
    my $t      = app_as();
    $t->get_ok( '/disabled-flow' => $s->{host} )->status_is(403)->content_like( qr/\Q$COPY\E/ );
    $t->post_ok( '/disabled-flow' => $s->{host} => form => {} )->status_is(403)->content_like( qr/\Q$COPY\E/ );
    is runs_of( $s, 'disabled-flow' ), $before, 'no run was created';
};

subtest 'the gate refuses with no right: 403 and the refusal copy' => sub {
    my $s = studio('admin');
    own_workflow( $s, 'no-right-flow', right => 0 );
    my $t = app_as();
    $t->get_ok( '/no-right-flow' => $s->{host} )->status_is(403)->content_like( qr/\Q$COPY\E/ );
    $t->post_ok( '/no-right-flow' => $s->{host} => form => {} )->status_is(403)->content_like( qr/\Q$COPY\E/ );
    is runs_of( $s, 'no-right-flow' ), 0, 'no run was created';

    $t->post_ok( '/no-right-flow' => { %{ $s->{host} }, Accept => 'application/json' } => form => {} )
      ->status_is(403)->json_is( '/error' => $COPY );
};

subtest 'a role the workflow does not admit is still just Forbidden' => sub {
    my $s = studio( 'admin', 'parent' );
    own_workflow( $s, 'admins-only', roles => ['admin'] );
    app_as( $s->{users}{parent} )->get_ok( '/admins-only' => $s->{host} )->status_is(403)->content_unlike( qr/\Q$COPY\E/ );
    is runs_of( $s, 'admins-only' ), 0, 'no run';
    app_as( $s->{users}{admin} )->post_ok( '/admins-only' => $s->{host} => form => {} )->status_is(302);
};

subtest 'mid-run lapse is refused at the next step, not a 500' => sub {
    my $s       = studio('admin');
    my $starter = app_as( $s->{users}{admin} );
    my $run     = start_run( $starter, $s->{tdao}->db,
        $s->{tdao}->find( 'Registry::DAO::Workflow', { slug => 'program-creation' } ), $s->{host} );
    my $url = "/program-creation/@{[ $run->id ]}/@{[ $run->next_step( $s->{tdao}->db )->slug ]}";
    $starter->get_ok( $url => $s->{host} )->status_is( 200, 'reachable while the right holds' );

    $s->{solo}->end( $db, 'refunded', 're_gate_lapse_probe' );
    my $state = sub { $s->{tdao}->db->query( 'SELECT data::text, latest_step_id FROM workflow_runs WHERE id = ?', $run->id )->hash };
    my $before = $state->();
    my $t = app_as( $s->{users}{admin} );
    $t->get_ok( $url => $s->{host} )->status_is(403)->content_like( qr/\Q$COPY\E/ );
    $t->post_ok( $url => $s->{host} => form => { name => 'anyway' } )->status_is(403)->content_like( qr/\Q$COPY\E/ );
    is_deeply $state->(), $before, 'the run did not advance';
};

subtest 'a step of a run is not refused for the unit its own start spent' => sub {
    my $s = studio('admin');
    my ($wf) = own_workflow( $s, 'one-unit', right => 0 );
    hold( $s, version( $s, 'one-unit', units => 1 ), holder_tenant_id => $s->{tenant}->id );
    my $t   = app_as( $s->{users}{admin} );
    my $run = start_run( $t, $s->{tdao}->db, $wf, $s->{host} );
    is scalar @{ own_events( $s, 'one-unit' ) }, 1, 'the start spent the only unit';
    $t->get_ok( "/one-unit/@{[ $run->id ]}/@{[ $run->next_step( $s->{tdao}->db )->slug ]}" => $s->{host} )->status_isnt(403);
    app_as( $s->{users}{admin} )->post_ok( '/one-unit' => $s->{host} => form => {} )->status_is( 403, 'but a second start is refused' )
      ->content_like( qr/\Q$COPY\E/ );
};

subtest 'anonymous public workflows run and meter started_by anonymous' => sub {
    my $s = studio();
    my $t = app_as();
    my $before = scalar @{ events_for( $db, holder_tenant_id => $s->{tenant}->id, meter_key => 'workflow_runs' ) };
    $t->post_ok( '/session-checkout' => $s->{host} => form => {} )->status_is(302);
    my @new = @{ events_for( $db, holder_tenant_id => $s->{tenant}->id, meter_key => 'workflow_runs' ) }[ $before .. $before ];
    is $new[0]{labels}{started_by}, 'anonymous', 'started_by anonymous';
    is $new[0]{labels}{provenance}, 'registry', 'provenance is the author';
    is $new[0]{entitlement_id}, $s->{solo}->id, 'against the studio\'s own right';

    $s->{solo}->end( $db, 'refunded', 're_gate_anon_probe' );
    my $runs = runs_of( $s, 'session-checkout' );
    app_as()->post_ok( '/session-checkout' => $s->{host} => form => {} )->status_is(403)->content_like( qr/\Q$COPY\E/ );
    is runs_of( $s, 'session-checkout' ), $runs, 'a studio without the right: the visitor gets the refusal and no run';
};

subtest 'the platform runs its own public workflows on the same rule' => sub {
    app_as()->get_ok('/tenant-signup')->status_is(200);
    app_as()->get_ok('/')->status_is(200);
};

subtest 'started_by comes from the session, never the request' => sub {
    my $s = studio( 'admin', 'parent', 'staff' );
    my ($wf) = own_workflow( $s, 'staff-only-run', right => 0 );
    hold( $s, version( $s, 'staff-only-run', audience => ['staff'] ), holder_tenant_id => $s->{tenant}->id );
    my $try = sub ( $user, $form = {}, $path = '' ) {
        my $t = app_as($user);
        $t->post_ok( "/staff-only-run$path" => $s->{host} => form => $form );
        return $t->tx->res->code;
    };
    is $try->( $s->{users}{admin} ), 302, 'an admin runs it';
    is $try->( $s->{users}{staff} ), 302, 'a staff member runs it';
    is $try->( $s->{users}{parent} ), 403, 'a parent is refused';
    is $try->( $s->{users}{parent}, { started_by => 'staff' } ), 403, 'started_by=staff in the form';
    is $try->( $s->{users}{parent}, { 'started_by[x]' => 'staff' } ), 403, 'started_by[x]=staff';
    is $try->( $s->{users}{parent}, { 'user[role]' => 'admin', role => 'admin' } ), 403, 'a claimed role';
    is $try->( $s->{users}{parent}, {}, '?started_by=staff' ), 403, 'started_by=staff in the query';
    is $try->( undef ), 403, 'a visitor is refused';
    is $try->( undef, { started_by => 'staff' } ), 403, 'a visitor claiming staff';
    is_deeply [ map { $_->{labels}{started_by} } @{ own_events( $s, 'staff-only-run' ) } ], [ 'staff', 'staff' ], 'only the two staff runs were metered';
};

subtest 'a person\'s own right runs a workflow the instance\'s right does not cover' => sub {
    my $s = studio( 'parent', 'student' );
    my ($wf) = own_workflow( $s, 'class-pack', right => 0 );
    hold( $s, version( $s, 'class-pack', audience => ['staff'] ), holder_tenant_id => $s->{tenant}->id );
    my $mine = hold( $s, version( $s, 'class-pack' ), holder_user_id => $s->{users}{parent}->id );
    app_as( $s->{users}{parent} )->post_ok( '/class-pack' => $s->{host} => form => {} )->status_is(302);
    app_as( $s->{users}{student} )->post_ok( '/class-pack' => $s->{host} => form => {} )->status_is(403)->content_like( qr/\Q$COPY\E/ );
    my @events = @{ own_events( $s, 'class-pack' ) };
    is scalar @events, 1, 'one run was metered';
    is $events[0]{entitlement_id}, $mine->id, 'against the parent\'s own entitlement';
    is $events[0]{labels}{started_by}, 'parent', 'labelled parent';
};

subtest 'every run records exactly one event, with provenance in its labels' => sub {
    my $s = studio('admin');
    my ( $wf, $own ) = own_workflow( $s, 'metered-flow' );
    my $run = $wf->new_run( $s->{tdao}->db, { started_by => 'staff' } );
    my @own = @{ own_events( $s, 'metered-flow' ) };
    is scalar @own, 1, 'one event in the author\'s ledger';
    is $own[0]{entitlement_id}, $own->id, 'against the matched entitlement';
    is $own[0]{source_id}, $run->id, 'for this run';
    is_deeply [ @{ $own[0]{labels} }{qw( workflow provenance started_by )} ], [ 'metered-flow', $s->{slug}, 'staff' ], 'labelled';

    my $platform = $s->{tdao}->find( 'Registry::DAO::Workflow', { slug => 'session-checkout' } );
    my $prun     = $platform->new_run( $s->{tdao}->db, { started_by => 'parent' } );
    my @reg      = @{ events_for( $db, source_kind => 'workflow_run', source_id => $prun->id ) };
    is scalar @reg, 1, 'one event for a platform workflow';
    is $reg[0]{resource_name}, 'run:session-checkout', 'on the author\'s resource';
    is $reg[0]{entitlement_id}, $s->{solo}->id, 'against the right can_run matched';
    is $reg[0]{labels}{provenance}, 'registry', 'provenance in the labels';
};

subtest 'run start re-checks can_run and refuses with the copy' => sub {
    my $s = studio();
    my ( $wf, $own ) = own_workflow( $s, 'lapsing-flow' );
    $own->end( $s->{tdao}->db, 'refunded', 're_gate_start_probe' );
    my $tdb = $s->{tdao}->db;
    throws_ok { $wf->new_run( $tdb, { started_by => 'staff' } ) } 'Registry::DAO::Entitlement::Refused', 'refused';
    like $@->message, qr/\Q$COPY\E/, 'with the copy';
    is runs_of( $s, 'lapsing-flow' ), 0, 'no run';
    is scalar @{ own_events( $s, 'lapsing-flow' ) }, 0, 'and no event';
};

subtest 'a system run uses the studio\'s right when it has one' => sub {
    my $s = studio();
    my ($wf) = own_workflow( $s, 'sys-flow', right => 0 );
    my $spent = hold( $s, version( $s, 'sys-flow', units => 1, audience => ['staff'] ), holder_tenant_id => $s->{tenant}->id );
    my $tdb = $s->{tdao}->db;
    my $one = $wf->new_run( $tdb, { started_by => 'staff' } );    # spends the only unit
    throws_ok { $wf->new_run( $tdb, { started_by => 'parent' } ) } 'Registry::DAO::Entitlement::Refused', 'a parent is refused';
    my $run = $wf->new_run( $tdb, { system => 1 } );
    my ($ev) = grep { $_->{source_id} eq $run->id } @{ own_events( $s, 'sys-flow' ) };
    is $ev->{entitlement_id}, $spent->id, 'the spent right, outside its audience, is still the one metered against';
    is $ev->{labels}{started_by}, 'system', 'started_by system';
    is scalar( grep { $_->{source_id} eq $run->id } @{ own_events( $s, 'sys-flow' ) } ), 1, 'exactly one event';

    my $fresh = hold( $s, version( $s, 'sys-flow', audience => ['parent'] ), holder_tenant_id => $s->{tenant}->id );
    my $next = $wf->new_run( $tdb, { system => 1 } );
    ($ev) = grep { $_->{source_id} eq $next->id } @{ own_events( $s, 'sys-flow' ) };
    is $ev->{entitlement_id}, $fresh->id, 'an unspent right is preferred to a spent one';
};

subtest 'a system run with no live right proceeds, metered unattributed' => sub {
    my $s = studio();
    my ( $wf, $own ) = own_workflow( $s, 'sys-none' );
    $own->end( $s->{tdao}->db, 'refunded', 're_gate_sys_none' );
    my $tdb = $s->{tdao}->db;
    throws_ok { $wf->new_run( $tdb, { started_by => 'staff' } ) } 'Registry::DAO::Entitlement::Refused', 'a person is refused';
    my $run = $wf->new_run( $tdb, { system => 1 } );
    is runs_of( $s, 'sys-none' ), 1, 'the system run exists';
    my @ev = @{ own_events( $s, 'sys-none' ) };
    is scalar @ev, 1, 'one event';
    is $ev[0]{entitlement_id}, undef, 'against no entitlement';
    is $ev[0]{reason}, 'no_entitlement', 'with the reason';
    is $ev[0]{labels}{started_by}, 'system', 'started_by system';
    throws_ok { $wf->new_run( $tdb, { started_by => 'system' } ) } qr/started_by must be/, 'started_by system is not accepted as a label to claim';
};

subtest 'a request cannot make a run system-started' => sub {
    my $s = studio( 'parent', 'admin' );
    own_workflow( $s, 'sys-forge', right => 0 );
    my $try = sub ( $user, $form, $path = '' ) {
        my $t = app_as($user);
        $t->post_ok( "/sys-forge$path" => $s->{host} => form => $form );
        return $t->tx->res->code;
    };
    for my $form ( { system => 1 }, { started_by => 'system' }, { 'system[x]' => 1 }, { 'started_by[x]' => 'system' },
                   { 'system[]' => 1 }, { 'user[system]' => 1, system => 1, started_by => 'system' } ) {
        my $label = join ',', map { "$_=$form->{$_}" } sort keys %$form;
        is $try->( $s->{users}{parent}, $form ), 403, "a parent posting $label is refused";
        is $try->( undef, $form ), 403, "a visitor posting $label is refused";
    }
    is $try->( undef, {}, '?system=1&started_by=system' ), 403, 'in the query';
    is runs_of( $s, 'sys-forge' ), 0, 'no run was made';
    is scalar @{ own_events( $s, 'sys-forge' ) }, 0, 'and no event';
};

subtest 'the storefront follows installed, enabled and can_run' => sub {
    my $s   = studio();
    my $app = Test::Registry::Mojo->new('Registry')->app;
    my $tdb = $s->{tdao}->db;
    is $app->storefront_workflow( $db, $s->{slug} ), 'tenant-storefront', 'installed, enabled and held';
    my $row = $s->{tdao}->find( 'Registry::DAO::Workflow', { slug => 'tenant-storefront' } );
    $tdb->update( 'workflows', { disabled_at => \'now()' }, { id => $row->id } );
    is $app->storefront_workflow( $db, $s->{slug} ), undef, 'disabled: none';
    $tdb->update( 'workflows', { disabled_at => undef }, { id => $row->id } );
    is $app->storefront_workflow( $db, $s->{slug} ), 'tenant-storefront', 'enabled again';
    $tdb->delete( 'workflow_steps', { workflow_id => $row->id } );
    $tdb->delete( 'workflows', { id => $row->id } );
    is $app->storefront_workflow( $db, $s->{slug} ), undef, 'not installed: none';

    my $t = studio();
    $t->{solo}->end( $db, 'refunded', 're_gate_storefront_probe' );
    is $app->storefront_workflow( $db, $t->{slug} ), undef, 'installed but no right: none';
    is $app->storefront_workflow( $db, 'registry' ), 'registry-storefront', 'registry\'s own';
};

subtest 'the storefront judges a signed-in visitor as the person they are' => sub {
    my $s   = studio('parent');
    my $tdb = $s->{tdao}->db;
    # The studio's own storefront, run by an instance right for parents only.
    $tdb->update( 'workflows', { authored_by => $s->{slug} }, { slug => 'tenant-storefront' } );
    hold( $s, version( $s, 'tenant-storefront', audience => ['parent'] ), holder_tenant_id => $s->{tenant}->id );
    app_as()->get_ok( '/' => $s->{host} )->status_is( 403, 'a visitor is outside the audience' );
    app_as( $s->{users}{parent} )->get_ok( '/' => $s->{host} )->status_is( 200, 'a signed-in parent is admitted at /' );
};

subtest 'an HTMX request gets the refusal as a fragment, not a reload' => sub {
    # The shell's htmx config swaps a 403, so the refusal lands where the content would have. A reload
    # would request a refused load-triggered panel again, forever.
    my $s = studio('admin');
    own_workflow( $s, 'htmx-flow', right => 0 );
    my $t = app_as();
    $t->get_ok( '/htmx-flow' => { %{ $s->{host} }, 'HX-Request' => 'true' } )->status_is(403)
      ->header_is( 'HX-Refresh' => undef, 'no reload' )->content_like( qr/\Q$COPY\E/ )
      ->element_exists( '[data-refusal]', 'the refusal fragment' )
      ->element_exists_not( 'html', 'without the shell around it' );
    $t->post_ok( '/htmx-flow' => { %{ $s->{host} }, 'HX-Request' => 'true' } => form => {} )->status_is(403)
      ->header_is( 'HX-Refresh' => undef, 'no reload on a post' )->content_like( qr/\Q$COPY\E/ );
    app_as()->get_ok( '/htmx-flow' => $s->{host} )->status_is(403)->element_exists( 'html body .shell', 'a plain request gets the page in the shell' )
      ->content_like( qr/\Q$COPY\E/ );
};

subtest 'a start the run itself refuses is the same page, not a 500' => sub {
    my $t = app_as();
    $t->app->routes->get( '/test-only/not-included' => sub ($c) { Registry::DAO::WorkflowRun::NotIncluded->throw($COPY) } );
    $t->get_ok('/test-only/not-included')->status_is(403)->content_like( qr/\Q$COPY\E/ );
    $t->get_ok( '/test-only/not-included' => { Accept => 'application/json' } )->status_is(403)->json_is( '/error' => $COPY );
};

subtest 'an operator is judged as staff and metered as operator' => sub {
    my $s = studio();
    my ($wf) = own_workflow( $s, 'staff-op-run', right => 0 );
    hold( $s, version( $s, 'staff-op-run', audience => ['staff'] ), holder_tenant_id => $s->{tenant}->id );
    my $operator = Registry::DAO::User->create( $db, { username => 'gate_operator', name => 'Op', user_type => 'admin', email => 'op@gate.test' } );
    join_tenant( $dao, $operator, 'admin' );    # admin of registry, which holds operator
    app_as($operator)->post_ok( '/staff-op-run' => { 'X-As-Tenant' => $s->{slug} } => form => {} )->status_is(302);
    my @events = @{ own_events( $s, 'staff-op-run' ) };
    is scalar @events, 1, 'one event';
    is $events[0]{labels}{started_by}, 'operator', 'labelled operator';
};

subtest 'an operator spends no staff-labelled allowance' => sub {
    my $s = studio();
    my ($wf) = own_workflow( $s, 'staff-spent-op', right => 0 );
    hold( $s, version( $s, 'staff-spent-op', audience => ['staff'], units => 1, labels => { started_by => 'staff' } ), holder_tenant_id => $s->{tenant}->id );
    $wf->new_run( $s->{tdao}->db, { started_by => 'staff' } );    # spends the staff allowance
    throws_ok { $wf->new_run( $s->{tdao}->db, { started_by => 'staff' } ) } 'Registry::DAO::Entitlement::Refused', 'staff are now refused';
    my $operator = Registry::DAO::User->create( $db, { username => 'gate_operator2', name => 'Op', user_type => 'admin', email => 'op2@gate.test' } );
    join_tenant( $dao, $operator, 'admin' );
    app_as($operator)->post_ok( '/staff-spent-op' => { 'X-As-Tenant' => $s->{slug} } => form => {} )->status_is(302);
    is_deeply [ map { $_->{labels}{started_by} } @{ own_events( $s, 'staff-spent-op' ) } ], [ 'staff', 'operator' ], 'the operator run is labelled operator';
};

subtest 'a visit that resumes the visitor\'s own run is not refused for its spent unit; a new start is' => sub {
    my $s = studio();
    $s->{solo}->end( $db, 'refunded', 're_gate_resume_probe' );
    my $reg = $dao->connect_schema('registry')->db;
    my $v = Registry::DAO::Offer->create( $reg, { name => 'Storefront one unit ' . ++$made } )->draft( $reg, {
        resource_id => Registry::DAO::Resource->find( $reg, { name => 'run:tenant-storefront' } )->id,
        price_cents => 0, units_per_acceptance => 1, per_booking_cap => 1, conditions => [],
        policies => { refund => { kind => 'none' }, allowances => [ { resource => 'run:tenant-storefront', units => 1 } ] },
        meters => [ { meter_key => 'workflow_runs', unit_price_cents => 0, currency => 'usd' } ],
        payment_plans => [ { id => 'one_time', kind => 'one_time' } ],
    } )->publish($reg);
    Registry::DAO::Entitlement->create( $reg, { holder_tenant_id => $s->{tenant}->id, offer_version_id => $v->id,
        payment_plan_id => 'one_time', starts_at => '2020-01-01T00:00:00Z' } );
    my $visitor = app_as();
    $visitor->get_ok( '/tenant-storefront' => $s->{host} )->status_is(200);
    $visitor->get_ok( '/tenant-storefront' => $s->{host} )->status_is( 200, 'the same visitor resumes it' );
    is runs_of( $s, 'tenant-storefront' ), 1, 'with no second run';
    app_as()->get_ok( '/tenant-storefront' => $s->{host} )->status_is(403)->content_like( qr/\Q$COPY\E/ );
    is runs_of( $s, 'tenant-storefront' ), 1, 'a new visitor starts nothing';
};

subtest 'the storefront at / is the refusal page when no storefront passes can_run' => sub {
    my $s = studio();
    app_as()->get_ok( '/' => $s->{host} )->status_is(200);
    $s->{solo}->end( $db, 'refunded', 're_gate_root_probe' );
    app_as()->get_ok( '/' => $s->{host} )->status_is(403)->content_like( qr/\Q$COPY\E/ );
};

subtest 'two concurrent starts at the last allowance unit admit exactly one' => sub {
    my $s = studio();
    my ($wf) = own_workflow( $s, 'last-unit', right => 0 );
    hold( $s, version( $s, 'last-unit', units => 1 ), holder_tenant_id => $s->{tenant}->id );

    my $uri = $test_db->uri;
    my $connect = sub { Registry::DAO->new( url => $uri, schema => $s->{slug} )->db };
    pipe( my $reads, my $writes ) or die "pipe: $!";
    my $mine = $connect->();
    my $tx   = $mine->begin;    # the first start holds its unit, uncommitted, with the lock

    $wf->new_run( $mine, { started_by => 'staff' } );

    my $pid = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        close $reads;
        my $cdb = $connect->();
        my $ok  = eval { $wf->new_run( $cdb, { started_by => 'staff' } ); 1 };
        print $writes ( $ok ? 'admitted' : ref $@ && $@ isa Registry::DAO::Entitlement::Refused ? 'refused' : "other: $@" );
        close $writes;
        POSIX::_exit(0);
    }
    close $writes;
    # Give the other start time to reach the lock (or to finish, if nothing holds it back), then commit.
    my $watch = $dao->connect_schema('registry')->db;
    for ( 1 .. 50 ) {
        last if $watch->query('SELECT count(*) FROM pg_locks WHERE NOT granted AND locktype = ?', 'advisory')->array->[0];
        select undef, undef, undef, 0.1;
        my $rin = '';
        vec( $rin, fileno $reads, 1 ) = 1;
        last if select( my $rout = $rin, undef, undef, 0 ) > 0;
    }
    $tx->commit;
    reap($pid);
    my $theirs = do { local $/; readline $reads };
    is $theirs, 'refused', 'the second start is refused once the first has committed';
    is runs_of( $s, 'last-unit' ), 1, 'one run';
    is scalar @{ own_events( $s, 'last-unit' ) }, 1, 'one event';
};

done_testing;
