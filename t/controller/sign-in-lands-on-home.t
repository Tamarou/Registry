#!/usr/bin/env perl
# ABOUTME: A sign-in with nowhere to return to lands on the person's home in this tenant, as home_url resolves it.
# ABOUTME: Each persona, no home, a per-tenant override, a refused home, failed and cross-tenant sign-ins, and no open redirect.
use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant );
use Test::Registry::Helpers qw( import_all_workflows own_run_right );
use Test::Registry::SoloVersion qw( accept_solo );
use Mojo::Util qw( url_escape );
use Registry::DAO::MagicLinkToken;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
# The workflows first, so the tenant is provisioned with its homes, and Solo for the right to run them.
import_all_workflows($dao);
my $member = connector_tenant( $dao, 'landing' );
accept_solo( $db, $member->{tenant} );
my $tdb = $dao->connect_schema('landing')->db;
my $h   = { Host => 'landing.localhost' };

# $user (a new one by default) made a member of $tenant with $role and copied into its schema.
my $made = 0;
sub join_as ( $tenant, $role, $user = undef ) {
    my $n = ++$made;
    $user //= Registry::DAO::User->create( $db, {
        username => "landing_$role$n", name => "Landing \u$role", user_type => 'parent', email => "$role$n\@landing.test",
    } );
    $tenant->add_user( $db, $user, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $tenant->slug, $user->id );
    return $user;
}
$member->{student} = join_as( $member->{tenant}, 'student' );

# Signs $user in by a magic link on host (default this tenant's; the token in on, that tenant's
# schema), after opening the sign-in page with return_to. Answers with the completion unfollowed.
sub sign_in ( $user, %opt ) {
    my $host = $opt{host} // $h;
    my $t    = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    my $query = defined $opt{return_to} ? '?return_to=' . url_escape( $opt{return_to} ) : '';
    $t->get_ok( "/auth/login$query" => $host )->status_is(200);
    my ( undef, $plaintext ) = Registry::DAO::MagicLinkToken->generate( $opt{on} // $tdb, { user_id => $user->id, purpose => 'login' } );
    $t->get_ok( "/auth/magic/$plaintext" => $host )->status_is(200);
    $t->post_ok( "/auth/magic/$plaintext/complete" => $host );
    return $t;
}
sub signed_in_as ( $who, %opt ) { sign_in( $member->{$who}, %opt )->status_is(302) }

subtest 'each persona lands on their configured home' => sub {
    signed_in_as('admin')->header_is( Location => '/admin-dashboard', 'an admin on admin-dashboard' );
    signed_in_as('staff')->header_is( Location => '/admin-dashboard', 'staff on admin-dashboard' );
    signed_in_as('parent')->header_is( Location => '/', 'a parent on the storefront the tenant serves at /' );
    signed_in_as('student')->header_is( Location => '/', 'a student on the same family home' );

    my $alex = Registry::DAO::Tenant->platform($db)->primary_user($db);
    sign_in( $alex, host => { Host => 'localhost' }, on => $db )->status_is(302)
      ->header_is( Location => '/platform-dashboard', 'the platform admin on platform-dashboard' );
};

subtest 'the landing is the page the home serves' => sub {
    signed_in_as('admin')->get_ok( '/admin-dashboard' => $h )->status_is( 200, 'the admin is served the page they landed on' );
};

subtest 'a person with no home lands on /' => sub {
    # A tenant whose admin-dashboard no longer claims staff: no home claims them there.
    my $bare = connector_tenant( $dao, 'landing_nohome' );
    accept_solo( $db, $bare->{tenant} );
    my $bdb  = $dao->connect_schema('landing_nohome')->db;
    my $home = Registry::DAO::Workflow->home_of( $bdb, 'admin-dashboard' );
    Registry::DAO::Workflow->set_home( $bdb, 'admin-dashboard', { %$home, home_for => ['admin'] } );
    sign_in( $bare->{staff}, host => { Host => 'landing_nohome.localhost' }, on => $bdb )->status_is(302)
      ->header_is( Location => '/', 'staff with no home land on /' );
};

subtest 'a per-tenant override decides, with no code change' => sub {
    Registry::DAO::Workflow->set_home( $tdb, 'in-studio-day-view', { home_for => ['staff'], home_rank => 5 } );
    signed_in_as('staff')->header_is( Location => '/in-studio-day-view', "this tenant's staff land on the day view" );
    signed_in_as('admin')->header_is( Location => '/admin-dashboard', 'while its admins still land on admin-dashboard' );
};

subtest 'a stored return_to still wins' => sub {
    signed_in_as( 'admin', return_to => '/admin/people' )->header_is( Location => '/admin/people', 'the page that sent them to sign in' );
};

subtest 'sign-in redirect is not open' => sub {
    for my $elsewhere ( '//evil.example', 'https://evil.example', 'http://evil.example/admin-dashboard',
        '/\\evil.example', '\\\\evil.example', '///evil.example' )
    {
        my $t = signed_in_as( 'admin', return_to => $elsewhere );
        $t->header_is( Location => '/admin-dashboard', "return_to $elsewhere is ignored for the home" );
        unlike $t->tx->res->headers->location // '', qr/evil/, "and names no other host ($elsewhere)";
    }
};

subtest 'failed sign-in lands nowhere' => sub {
    # Sign-in is passwordless: the wrong credential is a token that is no link, or a spent one.
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    $t->post_ok( '/auth/magic/not-a-real-token/complete' => $h )->status_is( 200, 'a wrong token is answered, not redirected' )
      ->header_is( Location => undef, 'to no home' )->content_like( qr/invalid/i, 'and told the link is invalid' );

    my ( undef, $expired ) = Registry::DAO::MagicLinkToken->generate( $tdb,
        { user_id => $member->{admin}->id, purpose => 'login', expires_in => -1 } );
    $t->post_ok( "/auth/magic/$expired/complete" => $h )->status_is(200)
      ->header_is( Location => undef, 'an expired link neither' )->content_like( qr/expired/i );

    $t->get_ok( '/admin-dashboard' => $h )->status_is( 302, 'no signed-in session was made' )
      ->header_like( Location => qr{/auth/login}, 'the home asks them to sign in' );
};

subtest 'sign-in does not cross tenants' => sub {
    my $other = connector_tenant( $dao, 'landing_b' );
    accept_solo( $db, $other->{tenant} );
    my $odb = $dao->connect_schema('landing_b')->db;
    my $oh  = { Host => 'landing_b.localhost' };

    # An admin only in tenant A, signing in on B's host: no role there, so no sign-in and no home.
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'landing_b', $member->{admin}->id );
    sign_in( $member->{admin}, host => $oh, on => $odb )->status_isnt( 302, 'refused, not redirected' )
      ->header_is( Location => undef, "never to A's home" )->content_like( qr/does not have access/ );

    # An admin in A who is a parent in B lands on B's family home on B's host, A's home on A's.
    my $both = join_as( $other->{tenant}, 'parent', join_as( $member->{tenant}, 'admin' ) );
    sign_in( $both, host => $oh, on => $odb )->status_is(302)
      ->header_is( Location => '/', "on B's host, B's family home" );
    sign_in( $both, on => $tdb )->status_is(302)->header_is( Location => '/admin-dashboard', "on A's host, A's" );

    # A return_to left by A's sign-in page is not followed on B's host.
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    $t->get_ok( '/auth/login?return_to=/admin/people' => $h )->status_is(200);
    my ( undef, $link ) = Registry::DAO::MagicLinkToken->generate( $odb, { user_id => $both->id, purpose => 'login' } );
    $t->get_ok( "/auth/magic/$link" => $oh )->status_is(200);
    $t->post_ok( "/auth/magic/$link/complete" => $oh )->status_is(302)
      ->header_is( Location => '/', "A's return_to is not followed on B" );
};

subtest 'refused home falls through' => sub {
    my $lapsed = connector_tenant( $dao, 'landing_lapsed' );
    my $solo   = accept_solo( $db, $lapsed->{tenant} );
    my $ldb    = $dao->connect_schema('landing_lapsed')->db;
    my $lh     = { Host => 'landing_lapsed.localhost' };
    sign_in( $lapsed->{admin}, host => $lh, on => $ldb )->status_is(302)
      ->header_is( Location => '/admin-dashboard', 'admin-dashboard while the run right holds' );

    $solo->{entitlement}->end( $db, 'refunded', 'sign_in_lapse_probe' );
    sign_in( $lapsed->{admin}, host => $lh, on => $ldb )->status_is(302)
      ->header_is( Location => '/', 'with the right lapsed and no other home, /' )
      ->get_ok( '/admin-dashboard' => $lh )->status_is( 403, 'the home it skipped is one the gate refuses' );

    my $next = Registry::DAO::Workflow->create( $ldb, {
        slug => 'tenant-own-home', name => 'Own home', description => 'x', roles => ['admin'] } );
    $next->add_step( $ldb, { slug => 'index', description => 'x', class => 'Registry::DAO::WorkflowSteps::Home',
        metadata => { home_for => ['admin'], home_rank => 20 } } );
    own_run_right( $ldb, $next );
    sign_in( $lapsed->{admin}, host => $lh, on => $ldb )->status_is(302)
      ->header_is( Location => '/tenant-own-home', 'the next home the gate admits, after the refused one' );
};

subtest 'the teacher paths send staff on to their home' => sub {
    my $t = signed_in_as('staff');
    for my $url (qw( /teacher/dashboard /teacher/ )) {
        $t->get_ok( $url => $h )->status_is( 302, "$url redirects staff" )
          ->header_is( Location => '/in-studio-day-view', 'to the home this tenant configured for staff' );
    }
};

subtest q{a person with no role here cannot sign in} => sub {
    my $stranger = Registry::DAO::User->create( $db, { username => q{landing_stranger}, email => q{stranger@landing.test}, name => q{Stranger}, user_type => q{parent} } );
    $db->query( q{SELECT copy_user(dest_schema => ?, user_id => ?)}, q{landing}, $stranger->id );
    my $t = Test::Registry::Mojo->new(q{Registry});
    $t->ua->max_redirects(0);
    my ( undef, $plaintext ) = Registry::DAO::MagicLinkToken->generate( $tdb, { user_id => $stranger->id, purpose => q{login} } );
    $t->get_ok( "/auth/magic/$plaintext" => $h )->content_like( qr/does not have access/, q{told at the link} );
    $t->post_ok( "/auth/magic/$plaintext/complete" => $h )->status_isnt( 302, q{not signed in} )
      ->content_like( qr/does not have access/, q{and told again at the button} );
    $t->get_ok( q{/admin-dashboard} => $h )->status_isnt( 200, q{no session was made} );
};

subtest q{"Go to your dashboard" goes to the person's home} => sub {
    # Opening a link that was already used, which is what the page answers.
    my $t = Test::Registry::Mojo->new(q{Registry});
    $t->ua->max_redirects(0);
    my ( undef, $link ) = Registry::DAO::MagicLinkToken->generate( $tdb, { user_id => $member->{admin}->id, purpose => q{login} } );
    $t->get_ok( "/auth/magic/$link" => $h )->status_is(200);
    $t->post_ok( "/auth/magic/$link/complete" => $h )->status_is(302);
    $t->get_ok( "/auth/magic/$link" => $h )->status_is(200)
      ->content_like( qr/already signed in/i, q{the used link is recognised} )
      ->element_exists( q{a[href="/admin-dashboard"]}, q{and the link goes to the admin's home} )
      ->element_exists_not( q{a[href="/"]}, q{not the front page} );
};

subtest q{a used link opened without a session does not claim one} => sub {
    my $t = Test::Registry::Mojo->new(q{Registry});
    $t->ua->max_redirects(0);
    my ( undef, $link ) = Registry::DAO::MagicLinkToken->generate( $tdb, { user_id => $member->{admin}->id, purpose => q{login} } );
    $t->get_ok( "/auth/magic/$link" => $h )->status_is(200);
    $t->post_ok( "/auth/magic/$link/complete" => $h )->status_is(302);

    my $elsewhere = Test::Registry::Mojo->new(q{Registry});    # another browser, no session
    $elsewhere->get_ok( "/auth/magic/$link" => $h )
      ->content_unlike( qr/already signed in/i, q{not told it is signed in} )
      ->content_like( qr/already been used/i, q{told the link was used} )
      ->element_exists( q{a[href="/auth/login"]}, q{and offered a way to sign in} );
    $elsewhere->post_ok( "/auth/magic/$link/complete" => $h )
      ->content_unlike( qr/already signed in/i, q{nor at the button} );
};

done_testing;
