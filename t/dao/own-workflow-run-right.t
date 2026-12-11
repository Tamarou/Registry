#!/usr/bin/env perl
# ABOUTME: A workflow a tenant authors gets a $0 run right in that tenant's schema, held by the tenant.
# ABOUTME: Also the backfill of tenant-authored workflows that predate it, and the refusal of a slug that already has one.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Mojo::File;

use Test::Registry::DB;
use Test::Registry::Helpers qw( as_platform_copy );
use Test::Registry::Fixtures;
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowSteps::CreateWorkflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $admin   = Test::Registry::Fixtures::create_user( $dao,
    { username => 'owr_admin', name => 'Admin', email => 'owr@x.test', user_type => 'admin' } );

my $made = 0;
sub new_studio () {
    my $slug   = 'owr_studio' . ++$made;
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => $slug, slug => $slug, users => [$admin] } );
    return ( $tenant, $dao->connect_schema($slug)->db );
}

# Runs CreateWorkflow in $studio for a one-step workflow called $slug.
sub author ( $studio, $slug ) {
    my $authoring = Registry::DAO::Workflow->find_or_create( $studio, { slug => 'workflow-creation' },
        { slug => 'workflow-creation', name => 'Workflow Creation', description => '', roles => ['admin'] } );
    # registry's workflow, as a studio holds it: authored by registry, run on the studio's right to it.
    my $in = Registry::DAO->new( url => $test_db->uri, schema => $studio->query('SELECT current_schema()')->array->[0] );
    $authoring = as_platform_copy( $in, $authoring );
    $authoring->add_step( $studio, { slug => 'complete', class => 'Registry::DAO::WorkflowSteps::CreateWorkflow' } )
        unless $authoring->get_step( $studio, { slug => 'complete' } );
    my $step = $authoring->get_step( $studio, { slug => 'complete' } );    # find builds the class the row names
    my $run  = $authoring->new_run( $studio );
    $run->update_data( $studio, { name => 'Mine ' . $slug, slug => $slug, steps => [ { slug => 'only' } ] } );
    return $run->process( $studio, $step, {} );
}
sub count ( $d, $sql, @bind ) { $d->query( $sql, @bind )->array->[0] }

subtest 'authoring grants its own run right' => sub {
    my ( $tenant, $studio ) = new_studio();
    my $s = $tenant->slug;
    author( $studio, 'my-flow' );

    my $w = Registry::DAO::Workflow->find( $studio, { slug => 'my-flow' } );
    is $w->authored_by, $s, 'the new row is authored by the tenant';

    my $r = $studio->select( 'resources', '*', { name => 'run:my-flow' } )->hash;
    is $r->{kind}, 'unbounded', 'a run resource, as registry makes them';
    my $o = $studio->select( 'offers', '*', { name => 'Mine my-flow, internal use' } )->hash;
    ok $o, 'the internal-use offer';
    my $v = $studio->select( 'offer_versions', '*', { offer_id => $o->{id} } )->hash;
    is $v->{resource_id}, $r->{id}, 'its version buys the run resource';
    is $v->{price_cents}, 0, 'for nothing';
    ok $v->{published_at}, 'and is published';
    my $m = $studio->select( 'offer_version_meters', '*', { offer_version_id => $v->{id} } )->hash;
    is_deeply [ $m->@{qw( meter_key unit_price_cents currency )} ], [ 'workflow_runs', 0, 'usd' ], 'one $0 workflow_runs meter';
    my $e = $studio->select( 'entitlements', '*', { offer_version_id => $v->{id} } )->hash;
    is $e->{holder_tenant_id}, $tenant->id, 'held by the tenant';
    ok $studio->query( q{SELECT upper_inf(in_effect) FROM entitlements WHERE id = ?}, $e->{id} )->array->[0], 'open-ended';

    is count( $db, q{SELECT count(*) FROM registry.resources WHERE name = 'run:my-flow'} ), 0, 'nothing in registry';
    is count( $db, q{SELECT count(*) FROM registry.offers WHERE name LIKE '%internal use'} ), 0, 'no offer in registry';
};

subtest 'authoring a slug that already has a run right refuses' => sub {
    my ( $tenant, $studio ) = new_studio();
    $studio->insert( 'resources', { name => 'run:taken', kind => 'unbounded' } );
    author( $studio, 'warm-up' );    # the authoring workflow's own row exists before the counts
    my ( $r0, $o0, $w0 ) = map { count( $studio, "SELECT count(*) FROM $_" ) } qw( resources offers workflows );
    throws_ok { author( $studio, 'taken' ) } qr/A workflow named taken already has a run right here/, 'refused';
    is_deeply [ map { count( $studio, "SELECT count(*) FROM $_" ) } qw( resources offers workflows ) ], [ $r0, $o0, $w0 ],
        'nothing was created, the workflow included';
};

subtest 'backfill gives existing tenant-authored workflows the same' => sub {
    my ( $tenant, $studio ) = new_studio();
    my $s = $tenant->slug;
    Registry::DAO::Workflow->create( $studio, { name => 'Old', slug => 'old-flow', description => '' } );
    $studio->insert( 'workflows', { name => 'Copied', slug => 'copied-flow', description => '', authored_by => 'registry' } );
    is count( $studio, q{SELECT count(*) FROM resources WHERE name = 'run:old-flow'} ), 0, 'none before';

    my $sql = Mojo::File->new('sql/deploy/own-workflow-run-rights.sql')->slurp;
    $sql =~ s/^(BEGIN|COMMIT);//mg;
    $db->query($sql) for 1 .. 2;    # twice: it keeps what it made

    is count( $studio, q{SELECT count(*) FROM resources WHERE name = 'run:old-flow'} ), 1, 'the resource';
    is count( $studio, q{SELECT count(*) FROM offers WHERE name = 'Old, internal use'} ), 1, 'the offer';
    is count( $studio, q{SELECT count(*) FROM offer_version_meters WHERE meter_key = 'workflow_runs' AND unit_price_cents = 0} ), 1, 'its meter';
    is count( $studio, q{SELECT count(*) FROM entitlements WHERE holder_tenant_id = ?}, $tenant->id ), 1, 'and the tenant holds it';
    is count( $studio, q{SELECT count(*) FROM resources WHERE name = 'run:copied-flow'} ), 0, 'a copy of registry\'s gets none';
    throws_ok { Registry::DAO::Workflow->grant_own_run_right( $studio, $tenant,
            Registry::DAO::Workflow->find( $studio, { slug => 'old-flow' } ) ) }
        qr/already has a run right here/, 'and the DAO sees it as one';
};

# The change's verify script, as sqitch runs it after deploying the change (sqitch.conf: deploy.verify).
sub verify () {
    my $sql = Mojo::File->new('sql/verify/own-workflow-run-rights.sql')->slurp;
    $sql =~ s/^(BEGIN|ROLLBACK);//mg;
    $db->query($sql);
}

subtest 'the deploy refuses a tenant-authored workflow its tenant cannot run' => sub {
    my ( $tenant, $studio ) = new_studio();
    my $s = $tenant->slug;
    ok !author( $studio, 'verified-flow' )->{errors}, 'authored';
    lives_ok { verify() } 'verify passes while the tenant holds its run right';

    # The backfill skips a workflow whose run:<slug> resource already exists, so nothing else proves it is held.
    $studio->query( q{INSERT INTO resources (name, kind) VALUES ('run:skipped-flow', 'unbounded')} );
    $studio->query( q{INSERT INTO workflows (name, slug, description) VALUES ('Skipped', 'skipped-flow', '')} );
    throws_ok { verify() } qr/\Q$s\E authored workflows it holds no run right to: skipped-flow/,
        'verify fails, naming the tenant and the workflow, when its run:<slug> resource has no holder';
    $studio->query( q{DELETE FROM workflows WHERE slug = 'skipped-flow'} );
    $studio->query( q{DELETE FROM resources WHERE name = 'run:skipped-flow'} );

    $studio->query( q{INSERT INTO workflows (name, slug, description) VALUES ('Bare', 'bare-flow', '')} );
    throws_ok { verify() } qr/: bare-flow/, 'and for a tenant-authored row that never had one';
    $studio->query( q{DELETE FROM workflows WHERE slug = 'bare-flow'} );
    lives_ok { verify() } 'and passes again once the tenant can run all it authored';
};

done_testing;
