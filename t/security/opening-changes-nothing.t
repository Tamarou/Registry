#!/usr/bin/env perl
# ABOUTME: Opening an address changes nothing: a workflow that a GET starts is given nothing of what the address holds.
# ABOUTME: And a form that another site sends, which a browser sends without our cookie, does not sign anyone out.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Test::More;
use Test::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::Location;
use Registry::DAO::Tenant;
use Registry::DAO::User;

delete $ENV{STRIPE_SECRET_KEY};
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Clayhouse', slug => 'clayhouse', users => [] } );
accept_solo( $db, $tenant );
my $admin = Registry::DAO::User->create( $db, { username => 'clay_admin', name => 'Clay Admin', user_type => 'staff', email => 'admin@clay.test' } );
$tenant->add_user( $db, $admin, 0, 'admin' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'clayhouse', $admin->id );
my $tdb  = $dao->connect_schema('clayhouse')->db;
my $host = { Host => 'clayhouse.localhost' };

my sub visitor () {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    return $t;
}
my sub admin () { my $t = visitor(); authenticate_as( $t, $admin ); return $t }
my sub count_of ($table) { return $tdb->query("SELECT count(*) FROM clayhouse.$table")->array->[0] }

# Whoever is sent a link follows it in a session of their own that has no run yet: the first visit is the one that starts it.
subtest 'a link makes no account and sends no mail' => sub {
    my @before = map { count_of($_) } qw( users notifications magic_link_tokens );
    visitor()->get_ok( '/session-checkout?action=create_account&username=linked&email=someone@elsewhere.test&name=Some+One' => $host );
    is_deeply [ map { count_of($_) } qw( users notifications magic_link_tokens ) ], \@before, 'no account, no notification, no token';
};

subtest 'a link that an admin follows makes nothing' => sub {
    my $before = count_of('projects');
    my $place  = Registry::DAO::Location->create( $tdb, { name => 'Kiln Hall', time_zone => 'America/New_York' } )->id;
    admin()->get_ok( "/in-studio-class-setup?class_mode=create&class_name=Linked+class&seats_per_occurrence=5&location_id=$place" => $host );
    admin()->get_ok( "/session-setup?program_mode=create&program_name=Linked+program&location_id=$place" => $host );
    is count_of('projects'), $before, 'no class and no program';
};

# Every workflow there is, so that one added later is held to it.
subtest 'no run holds what an address held' => sub {
    my @slugs = $tdb->query(q{SELECT slug FROM clayhouse.workflows WHERE disabled_at IS NULL ORDER BY slug})->arrays->flatten->each;
    cmp_ok scalar @slugs, '>', 10, 'there are workflows';
    my $runs = count_of('workflow_runs');
    for my $slug (@slugs) {
        admin()->get_ok( "/$slug?planted_by_a_link=xyzzy&name=xyzzy" => $host );
    }
    cmp_ok count_of('workflow_runs'), '>', $runs, 'visits started runs';
    is_deeply $tdb->query(q{
        SELECT w.slug FROM clayhouse.workflow_runs r JOIN clayhouse.workflows w ON w.id = r.workflow_id
         WHERE r.data::text LIKE '%xyzzy%' ORDER BY 1})->arrays->flatten->to_array, [], 'none of them holds it';
};

# A browser sends our cookie along only with a form of our own (SameSite=Lax). The answer to one that came
# without it once began a new session, whose cookie took the place of the signed-in one.
subtest 'a form from another site signs nobody out' => sub {
    my $t = admin();
    $t->get_ok( '/location-management' => $host )->status_is( 200, 'signed in' );

    # The last ones skip the check of the token, and answer with a page that holds one, or keep something in the session.
    for my $path (qw( /location-management / /auth/logout /no/such/page /webhooks/nowhere /auth/webauthn/nowhere /auth/webauthn/auth/begin )) {
        for my $origin ( 'https://elsewhere.test', 'null' ) {
            my $other = Test::Mojo->new( $t->app );
            $other->post_ok( $path => { %$host, Origin => $origin, 'Content-Type' => 'text/plain' } => '{"email":"admin@clay.test"}' );
            is_deeply $other->tx->res->cookies, [], "$path, from $origin: no cookie";
        }
    }
    $t->get_ok( '/location-management' => $host )->status_is( 200, 'still signed in' );
};

subtest 'a first visit that posts from our own site still gets a session' => sub {
    my $t   = Test::Mojo->new('Registry');
    my $own = 'http://127.0.0.1:' . $t->ua->server->url->port;
    $t->post_ok( '/auth/webauthn/auth/begin' => { Origin => $own } => json => { email => 'admin@clay.test' } )->status_is(200);
    ok scalar $t->tx->res->cookies->@*, 'its sign-in can go on';
};

done_testing;
