#!/usr/bin/env perl
# ABOUTME: home_for resolves the requester's home: the first of the tenant's homes for their role the run gate admits.
# ABOUTME: home_url is / for the workflow the tenant serves at /, else /<slug>; an explicit requester resolves its own home.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows own_run_right );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $platform = Registry::DAO::Tenant->platform($db);
my $alex     = $platform->primary_user($db);

my $made = 0;

sub member ( $tenant, $role ) {
    my $n    = ++$made;
    my $user = Registry::DAO::User->create( $db, {
        username => "home_$role$n", name => "Home $role", user_type => 'staff', email => "home_$role$n\@home.test",
    } );
    $tenant->add_user( $db, $user, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $tenant->slug, $user->id )
        unless $tenant->slug eq 'registry';
    return $user;
}

# A tenant holding Solo, with one member of each role asked for.
sub tenant (@roles) {
    my $slug   = 'homestudio' . ++$made;
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => $slug, slug => $slug, users => [] } );
    accept_solo( $db, $tenant );
    return {
        slug => $slug, host => "$slug.localhost", tdb => $dao->connect_schema($slug)->db,
        users => { map { $_ => member( $tenant, $_ ) } @roles },
    };
}

# A one-step workflow in the schema $on is on, claiming home_for with home_rank, and the run right
# its author holds unless right => 0.
sub home ( $on, $slug, %opt ) {
    my $wf = Registry::DAO::Workflow->create( $on, {
        slug => $slug, name => $slug, description => 'x', roles => $opt{roles} // ['admin'],
        ( $opt{holding} ? ( requires_holding => $opt{holding} ) : () ),
    } );
    $wf->add_step( $on, { slug => 'index', description => 'x', class => 'Registry::DAO::WorkflowSteps::Home',
        metadata => { home_for => $opt{home_for} // ['admin'], home_rank => $opt{rank} // 0 } } );
    own_run_right( $on, $wf ) if $opt{right} // 1;
    return $wf;
}

# A controller for one request to $host, signed in as $user (or nobody), with no route run.
sub controller_for ( $host, $user = undef ) {
    my $c = Test::Registry::Mojo->new('Registry')->app->build_controller;
    $c->req->headers->host($host);
    $c->req->url->parse('/');
    if ($user) {
        my $stashed = { id => $user->id, username => $user->username, name => $user->name };
        $c->stash( current_user => $stashed );
        $stashed->{role} = $c->tenant_role // '';
    }
    return $c;
}

sub home_slug ( $c, @requester ) {
    my $home = $c->home_for(@requester);
    return $home ? $home->slug : undef;
}

# Two homes claim admin in registry's schema and in a tenant's: the rank-0 one needs the operator holding.
my $s = tenant(qw( admin staff parent ));
for my $on ( $db, $s->{tdb} ) {
    home( $on, 'aa-operator-home', holding => 'operator', rank => 0 );
    home( $on, 'ab-admin-home', rank => 1 );
}

subtest 'the first home the run gate admits wins' => sub {
    is home_slug( controller_for( $s->{host}, $s->{users}{admin} ) ), 'ab-admin-home',
        'on a tenant without the holding the other home wins';
    is home_slug( controller_for( 'localhost', $alex ) ), 'aa-operator-home', 'on the platform the rank-0 home wins';
    isa_ok controller_for( 'localhost', $alex )->home_for, 'Registry::DAO::Workflow';
};

subtest 'equal ranks break by slug' => sub {
    home( $s->{tdb}, 'staff-home-b', roles => ['staff'], home_for => ['staff'], rank => 3 );
    home( $s->{tdb}, 'staff-home-a', roles => ['staff'], home_for => ['staff'], rank => 3 );
    is home_slug( controller_for( $s->{host}, $s->{users}{staff} ) ), 'staff-home-a', 'the lower slug';
    is controller_for( $s->{host}, $s->{users}{staff} )->home_url, '/staff-home-a', 'at /<slug>';
};

subtest 'home_url comes from the data' => sub {
    my $tdb = $s->{tdb};
    $tdb->query( q{UPDATE workflow_steps SET metadata = '{"home_for": ["parent"], "home_rank": 0}'
                    WHERE workflow_id = (SELECT id FROM workflows WHERE slug = 'tenant-storefront')} );
    my $parent = controller_for( $s->{host}, $s->{users}{parent} );
    is $parent->app->storefront_workflow( $db, $s->{slug} ), 'tenant-storefront', 'the tenant serves tenant-storefront at /';
    is home_slug($parent), 'tenant-storefront', "the parent's home is the tenant's storefront";
    is $parent->home_url, '/', 'whose URL is /';

    # On the platform, / serves registry-storefront: tenant-storefront is an ordinary home there.
    $db->query( q{UPDATE workflow_steps SET metadata = '{"home_for": ["parent"], "home_rank": 0}'
                   WHERE workflow_id = (SELECT id FROM workflows WHERE slug = 'tenant-storefront')} );
    my $platform_parent = member( $platform, 'parent' );
    my $c = controller_for( 'localhost', $platform_parent );
    is home_slug($c), 'tenant-storefront', 'the platform parent resolves the same slug';
    is $c->app->storefront_workflow( $db, 'registry' ), 'registry-storefront', 'which is not what the platform serves at /';
    is $c->home_url, '/tenant-storefront', 'so its URL is /<slug>';

    # Tenants provisioned later copy registry's rows: they start with no family home.
    $db->query( q{UPDATE workflow_steps SET metadata = '{}'
                   WHERE workflow_id = (SELECT id FROM workflows WHERE slug = 'tenant-storefront')} );
};

subtest 'home_for cannot grant a role' => sub {
    my $t = tenant(qw( parent ));
    home( $t->{tdb}, 'admins-only', roles => ['admin'], home_for => ['parent'], rank => 0 );
    my $c = controller_for( $t->{host}, $t->{users}{parent} );
    is $c->may_start_workflow('admins-only'), 0, 'the gate refuses a parent the workflow does not admit';
    is home_slug($c), undef, 'so claiming parents in metadata does not make it their home';
};

subtest 'refused homes fall through to slash' => sub {
    my $t       = tenant(qw( admin ));
    my $tdb     = $t->{tdb};
    my $off     = home( $tdb, 'disabled-home', rank => 0 );
    home( $tdb, 'no-right-home', rank => 1, right => 0 );
    home( $tdb, 'operator-only-home', rank => 2, holding => 'operator' );
    # The default admin home, admin-dashboard at rank 10, disabled as well.
    $tdb->update( 'workflows', { disabled_at => \'now()' }, { id => $_ } )
        for $off->id, $tdb->select( 'workflows', 'id', { slug => 'admin-dashboard' } )->array->[0];
    my $c = controller_for( $t->{host}, $t->{users}{admin} );
    is home_slug($c), undef, 'a disabled home, one with no run right and one without its holding are all skipped';
    is $c->home_url, '/', 'with none left the URL is /';

    home( $tdb, 'last-home', rank => 9 );
    is home_slug( controller_for( $t->{host}, $t->{users}{admin} ) ), 'last-home', 'an admitted home behind them is found';
};

subtest 'anonymous has no home' => sub {
    home( $s->{tdb}, 'public-home', roles => [], home_for => ['anonymous'], rank => -1 );
    $s->{tdb}->update( 'workflows', { public => 1 }, { slug => 'public-home' } );
    my $c = controller_for( $s->{host} );
    is $c->home_for, undef, 'nobody signed in resolves no home, even to a public workflow';
    is $c->home_url, '/', 'and goes to /';
    is $c->home_for( { user => undef, role => undef, tenant => $s->{slug} } ), undef, 'an explicit anonymous requester neither';
};

subtest 'explicit requester resolves its own home' => sub {
    my $parent_user = $s->{users}{parent};
    my $as_parent   = { user => { id => $parent_user->id }, role => 'parent', tenant => $s->{slug} };
    my $c           = controller_for( $s->{host}, $s->{users}{admin} );
    is home_slug($c), 'ab-admin-home', 'the stashed admin resolves the admin home';
    is home_slug( $c, $as_parent ), 'tenant-storefront', "while an explicit parent resolves the parent's";
    is $c->home_url($as_parent), '/', "and the parent's URL";

    my $before = controller_for( $s->{host} );
    is home_slug( $before, $as_parent ), 'tenant-storefront', 'before anyone is stashed (sign-in)';

    my $elsewhere = { %$as_parent, tenant => 'registry' };
    is home_slug( $c, $elsewhere ), undef, "a requester for another tenant has no home on this tenant's host";
};

done_testing;
