#!/usr/bin/env perl
# ABOUTME: Only a tenant admin sets a session's price; staff may run a session but never price it.
# ABOUTME: Covers both back doors: the session edit screen (which prices nothing) and program-location-assignment's override.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as join_tenant import_all_workflows );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::Location;
use Registry::DAO::Project;
use Registry::Utility::WorkflowProcessor;    # defines Registry::WorkflowProcessor
use Mojo::File qw(path);
use DateTime;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

sub person ( $username, $role ) {
    my $user = Registry::DAO::User->create( $db, {
        username => $username, name => "\u$username", user_type => $role,
        email => "$username\@staff-prices.test", password => 'x' } );
    join_tenant( $dao, $user, $role );
    return $user;
}
my $admin = person( 'price_admin', 'admin' );
my $staff = person( 'price_staff', 'staff' );

my $n = 0;

# A session resource with one published offer at $cents. Its price is the
# offer version's: the edit screen never writes it.
sub priced_session ( $cents = 5000, $on = $db ) {
    my $s = make_session( $on, capacity => 10 );
    session_offer( $on, $s, price_cents => $cents );
    return $s;
}

sub versions ( $s, $on = $db ) {
    $on->query( q{
        SELECT v.id, v.price_cents FROM offer_versions v
         WHERE v.resource_id = ? ORDER BY v.created_at, v.id
    }, $s->id )->hashes->to_array;
}
sub reload ( $s, $on = $db ) { Registry::DAO::Resource->find( $on, { id => $s->id } ) }

sub as ($user) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user );
    return $t;
}
sub settings ($s) { "/admin/sessions/@{[ $s->id ]}/settings" }

subtest 'nobody is offered a price on the session screen' => sub {
    my $s = priced_session(5000);
    for my $user ( $admin, $staff ) {
        as($user)->get_ok("/admin/sessions/@{[ $s->id ]}/edit")->status_is(200)
          ->element_exists_not( 'input[name="price_cents"]', $user->username . ': no price field' );
    }
};

subtest 'a posted price changes nothing, for admin or staff' => sub {
    for my $user ( $admin, $staff ) {
        my $s = priced_session(5000);
        as($user)->post_ok( settings($s) => form => { capacity => 15, price_cents => 100 } )->status_is(302);
        is reload($s)->capacity, 15, 'capacity applied';
        is_deeply [ map { $_->{price_cents} } versions($s)->@* ], [5000], 'the offer is unchanged, with no new version';
    }
};

subtest 'a price only post changes nothing' => sub {
    my $s = priced_session(5000);
    as($staff)->post_ok( settings($s) => form => { price_cents => 0 } )->status_is(302);
    is_deeply [ map { $_->{price_cents} } versions($s)->@* ], [5000], 'a zero price never frees a session';
    is reload($s)->capacity, 10, 'capacity is untouched';

    # perigrin's ruling: a post that omits the waitlist field leaves it as it was.
    my $w = make_session( $db, capacity => 10, waitlist => { kind => 'queue', offer_hold_hours => 24 } );
    as($staff)->post_ok( settings($w) => form => { price_cents => 0 } )->status_is(302);
    is_deeply reload($w)->waitlist, { kind => 'queue', offer_hold_hours => 24 }, 'and so is the waitlist';
};

sub setup_runs () {
    $db->query( q{SELECT count(*) FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id
                   WHERE w.slug = 'session-setup'} )->array->[0];
}

# session-setup is where a price is published, and it is admin-only: the run
# a staff member cannot start is the run that would carry a price.
subtest 'staff cannot start session-setup, where prices are published' => sub {
    my $before = plan_count();
    my $runs   = setup_runs();
    as($staff)->get_ok('/session-setup')->status_is( 403, 'staff are refused' );
    as($staff)->post_ok( '/session-setup' => form => { price_cents => 1 } )->status_is( 403, 'and a post is refused too' );
    is setup_runs(), $runs, 'no session-setup run was created';
    is plan_count(), $before, 'no offer version was made';
    as($admin)->get_ok('/session-setup')->status_is( 200, 'an admin may start it' );
};

# program-setup is open to staff, and calls session-setup (where prices are
# published) from its checklist; the call is gated like a direct start.
subtest 'staff cannot reach an admin-only workflow by a posted callcc from program-setup' => sub {
    my $t = as($staff);
    $t->get_ok('/program-setup')->status_is( 200, 'staff may run program setup' );
    my ($run_id) = $t->tx->res->body =~ m{/program-setup/([0-9a-f-]{36})/callcc/};
    ok $run_id, 'the overview has a live run';

    my $before = setup_runs();
    $t->post_ok( "/program-setup/$run_id/callcc/session-setup" => form => {} )->status_is(403);
    is setup_runs(), $before, 'no session-setup run was created';
};

subtest 'an admin of another tenant who is staff here is refused' => sub {
    my %tenant;
    for my $slug (qw( price_here price_there )) {
        $tenant{$slug} = Registry::DAO::Tenant->provision( $db, { name => "Price \u$slug", slug => $slug, users => [] } );
        accept_solo( $db, $tenant{$slug} );    # the run rights the gate asks for
    }
    my $split = Registry::DAO::User->create( $db, {
        username => 'price_split', name => 'Price split', user_type => 'staff', email => 'price-split@staff-prices.test' } );
    $tenant{price_here}->add_user( $db, $split, 0, 'staff' );
    $tenant{price_there}->add_user( $db, $split, 0, 'admin' );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $_, $split->id ) for qw( price_here price_there );

    my $here_db = $dao->connect_schema('price_here')->db;
    my $runs    = sub { $here_db->query( q{SELECT count(*) FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id
                                            WHERE w.slug = 'session-setup'} )->array->[0] };
    my $before = $runs->();
    my $t      = as($split);
    $t->get_ok( '/session-setup' => { Host => 'price_here.localhost' } )->status_is(403);
    $t->post_ok( '/session-setup' => { Host => 'price_here.localhost' } => form => {} )->status_is(403);
    is $runs->(), $before, 'no session-setup run was created where they are staff';
    $t->get_ok( '/session-setup' => { Host => 'price_there.localhost' } )
      ->status_is( 200, 'while the tenant they administer still serves it' );
};

subtest 'admin cannot edit another tenants session' => sub {
    for my $slug (qw( price_alpha price_beta )) {
        Registry::DAO::Tenant->provision( $db, {
            name => "Price \u$slug", slug => $slug, users => [] } );
    }
    my $alpha = Registry::DAO::Tenant->find( $db, { slug => 'price_alpha' } );
    my $alpha_admin = Registry::DAO::User->create( $db, {
        username => 'alpha_price_admin', name => 'Alpha Admin', user_type => 'admin',
        email => 'alpha-admin@staff-prices.test' } );
    $alpha->add_user( $db, $alpha_admin, 1, 'admin' );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'price_alpha', $alpha_admin->id );

    my $beta_db = $dao->connect_schema('price_beta')->db;
    my $theirs  = priced_session( 5000, $beta_db );

    my $t = as($alpha_admin);
    $t->post_ok( settings($theirs) => { Host => 'price_alpha.localhost' } => form => {
        capacity => 99, price_cents => 1 } )->status_is(404);
    is_deeply [ map { $_->{price_cents} } versions( $theirs, $beta_db )->@* ], [5000], "tenant B's price is unchanged";
    is reload( $theirs, $beta_db )->capacity, 10, "and tenant B's capacity is unchanged";
};

# program-location-assignment, driven through the real processor and steps.
# The run's `user` is what the controller seeds from the session -- the
# acting user with their role in this tenant -- so a run here starts with it.
my $pla = Registry::DAO::Workflow->from_yaml( $dao,
    path('workflows/program-location-assignment.yml')->slurp );

sub assign_with_override ( $user, $role, $forged = {}, $finisher = undef ) {
    $n++;
    my $loc = Registry::DAO::Location->create( $db, { time_zone => 'America/New_York',
        name => "PLA Loc $n", slug => "pla_loc_$n", address_info => {}, metadata => {} } );
    my $proj = Registry::DAO::Project->create( $db, {
        name => "PLA Proj $n", status => 'published', metadata => {} } );

    my $run = Registry::WorkflowProcessor->new( dao => $dao )->new_run( $pla, {
        user_id    => $user->id,
        user       => { id => $user->id, user_type => $user->user_type, role => $role },
        project_id => $proj->id,
    } );
    my $step = sub ($slug) { $pla->get_step( $db, { slug => $slug } ) };
    $run->process( $db, $step->('choose-locations'), { location_ids => $loc->id } );
    $run->process( $db, $step->('configure-location'), {
        "location_configs[@{[ $loc->id ]}][capacity]"         => 12,
        "location_configs[@{[ $loc->id ]}][schedule][monday]" => '15:00',
        "location_configs[@{[ $loc->id ]}][pricing_override]" => '25.00',
    } );
    if ($finisher) {
        # Another user finishes the run: the controller re-seeds `user` per request.
        $run->data->{user} = { id => $finisher->id, user_type => $finisher->user_type, role => 'admin' };
        $run->save($db);
    }
    $run->process( $db, $step->('generate-events'), {
        confirm_generation                => 1,
        'generation_params[start_date]'     => DateTime->new( year => 2027, month => 1, day => 4 )->add( weeks => $n )->ymd,
        'generation_params[duration_weeks]' => 1,
        %$forged,
    } );

    my $created = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )
        ->data->{created_sessions} // [];
    return $created->[0] ? $created->[0]{resource_id} : undef;
}
# The step makes an unpriced session resource; prices come from session-setup.
sub plan_count () { $db->query('SELECT count(*) FROM offer_versions')->array->[0] }

subtest 'a location override creates no price, from staff or an admin' => sub {
    my $before = plan_count();
    ok assign_with_override( $staff, 'staff' ), 'the staff run generated its session';
    ok assign_with_override( $admin, 'admin' ), 'the admin run generated its session';
    is plan_count(), $before, 'and neither override created an offer version';
};

subtest 'forged admin user creates no override price' => sub {
    my $before = plan_count();
    ok assign_with_override( $staff, 'staff', {
        'user[role]'      => 'admin',
        'user[user_type]' => 'admin',
    } ), 'the session was generated';
    is plan_count(), $before, 'a user claiming admin in the submitted form prices nothing';
};

subtest 'staff override is not priced when an admin finishes the run' => sub {
    my $before = plan_count();
    ok assign_with_override( $staff, 'staff', {}, $admin ), 'the admin finished the run and generated the session';
    is plan_count(), $before, 'the override staff entered at configure-location prices nothing';
};

done_testing;
