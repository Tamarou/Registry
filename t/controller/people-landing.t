#!/usr/bin/env perl
# ABOUTME: /user-creation is the people page: a tenant's admins and staff see its people and "Add a user", which starts the run.
# ABOUTME: /admin/people redirects there; People actions' flashes reach it; families, other tenants and a lapsed tenant see no one.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $NOT_INCLUDED = 'This workflow is not included in your plan.';

# A provisioned tenant holding Solo, with one member per role named, each copied into its schema.
sub tenant_with ( $slug, @roles ) {
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => "Tenant $slug", slug => $slug, users => [] } );
    my $solo   = accept_solo( $db, $tenant );
    my %member;
    for my $role (@roles) {
        my $user = Registry::DAO::User->create( $db, {
            username => "${slug}_$role", name => "\u$role of \u$slug", user_type => $role,
            email => "${slug}_$role\@people.test",
        } );
        $tenant->add_user( $db, $user, 0, $role );
        $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $user->id );
        $member{$role} = $user;
    }
    return { tenant => $tenant, slug => $slug, solo => $solo->{entitlement}, host => { Host => "$slug.localhost" },
             tdb => $dao->connect_schema($slug)->db, %member };
}

sub app_as ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}

sub runs ($s) {
    $s->{tdb}->query( q{SELECT count(*) FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id
                        WHERE w.slug = 'user-creation'} )->array->[0];
}

my $acme  = tenant_with( 'pl_acme',  qw( admin staff parent student ) );
my $other = tenant_with( 'pl_other', qw( admin staff ) );

# The names a page listing $s's people shows.
sub names_of ($s) { map { $s->{$_}->name } grep { $s->{$_} } qw( admin staff ) }

subtest 'admin sees the people page and Add a user starts the run' => sub {
    my $t = app_as( $acme->{admin} );
    $t->get_ok( '/user-creation' => $acme->{host} )->status_is(200)
      ->element_exists( 'table[data-people]', 'the people table' );
    $t->content_like( qr/\Q$_\E/, "lists $_" ) for names_of($acme);
    $t->content_unlike( qr/\Q@{[ $acme->{parent}->name ]}\E/, 'families are not listed' );

    my $form = $t->tx->res->dom->at('form[action]');
    like $form->at('button')->text, qr/Add a user/, 'the first form offers "Add a user"';
    my $before = runs($acme);
    $t->post_ok( $form->{action} => $acme->{host} => form => {} )->status_is(302)
      ->header_like( Location => qr{\A/user-creation/[0-9a-f-]{36}/info\z}, 'onto the run' );
    is runs($acme), $before + 1, 'which starts one run';
};

subtest '/admin/people redirects to /user-creation' => sub {
    app_as( $acme->{admin} )->get_ok( '/admin/people' => $acme->{host} )->status_is(302)
      ->header_is( Location => '/user-creation' );
};

subtest 'people redirect is not open' => sub {
    my $t = app_as( $acme->{admin} );
    $t->get_ok( '/admin/people?return=//evil.example&to=https://evil.example/x' => $acme->{host} )->status_is(302)
      ->header_is( Location => '/user-creation', 'a query does not move it' );
    $t->get_ok( '/admin/people' => { %{ $acme->{host} }, 'X-Forwarded-Host' => 'evil.example', 'X-Forwarded-Proto' => 'https' } )
      ->status_is(302)->header_is( Location => '/user-creation', 'nor does a spoofed host' );
};

subtest "staff get what the row's roles admit" => sub {
    my $t = app_as( $acme->{staff} );
    $t->get_ok( '/user-creation' => $acme->{host} )->status_is( 200, 'the row admits staff' );
    $t->content_like( qr/\Q$_\E/, "lists $_" ) for names_of($acme);

    $acme->{tdb}->query( q{UPDATE workflows SET roles = '{admin}' WHERE slug = 'user-creation'} );
    app_as( $acme->{staff} )->get_ok( '/user-creation' => $acme->{host} )->status_is( 403, 'a row admitting admins alone refuses them' )
      ->content_unlike( qr/\Q@{[ $acme->{admin}->name ]}\E/, 'with no one listed' );
    app_as( $acme->{admin} )->get_ok( '/user-creation' => $acme->{host} )->status_is( 200, 'and still serves admins' );
    $acme->{tdb}->query( q{UPDATE workflows SET roles = '{admin,staff}' WHERE slug = 'user-creation'} );
};

subtest 'family and anonymous see no people' => sub {
    for my $role (qw( parent student )) {
        app_as( $acme->{$role} )->get_ok( '/user-creation' => $acme->{host} )->status_is( 403, "$role is refused" )
          ->content_unlike( qr/\Q$_\E/, "$role sees no $_" ) for names_of($acme);
    }
    my $t = app_as();
    $t->get_ok( '/user-creation' => $acme->{host} )->status_is( 302, 'anonymous is sent to sign in' )
      ->header_like( Location => qr{/auth/login\z} );
    $t->content_unlike( qr/\Q$_\E/, "anonymous sees no $_" ) for names_of($acme);
};

subtest 'people stay within the tenant' => sub {
    my $t = app_as( $acme->{admin} );
    $t->get_ok( '/user-creation' => $acme->{host} )->status_is(200);
    $t->content_unlike( qr/\Q$_\E/, "acme's page does not list $_" ) for names_of($other);

    $t = app_as( $other->{admin} );
    $t->get_ok( '/user-creation' => $other->{host} )->status_is(200);
    $t->content_like( qr/\Q$_\E/, "other's page lists $_" ) for names_of($other);
    $t->content_unlike( qr/\Q$_\E/, "and not acme's $_" ) for names_of($acme);

    $t->get_ok( '/user-creation' => $acme->{host} )->status_is( 403, "other's admin is refused acme's page" );
    $t->content_unlike( qr/\Q$_\E/, "and sees no $_" ) for names_of($acme);
};

subtest 'landing creates no run' => sub {
    my $before = runs($acme);
    app_as( $acme->{admin} )->get_ok( '/user-creation' => $acme->{host} )->status_is(200);
    app_as( $acme->{staff} )->get_ok( '/user-creation' => $acme->{host} )->status_is(200);
    is runs($acme), $before, 'no workflow_runs row written';
};

subtest "a People action's flash reaches /user-creation" => sub {
    my $t  = app_as( $acme->{admin} );
    my $id = $acme->{staff}->id;
    $t->post_ok( "/admin/people/$id/deactivate" => $acme->{host} => form => {} )->status_is(302)
      ->header_is( Location => '/user-creation', 'the action returns straight to the people page' );
    $t->get_ok( '/user-creation' => $acme->{host} )->status_is(200)
      ->content_like( qr/can no longer sign in/, 'and its flash shows there' )
      ->element_exists( qq{form[action\$="/admin/people/$id/reactivate"]}, 'with the person under Deactivated' );

    $t->post_ok( "/admin/people/$id/reactivate" => $acme->{host} => form => {} )->status_is(302)
      ->header_is( Location => '/user-creation' );
    $t->get_ok( '/user-creation' => $acme->{host} )->content_like( qr/can sign in again/, 'reactivation flashes too' );

    $t->post_ok( "/admin/people/$id/finances" => $acme->{host} => form => { finances => 1 } )->status_is(302)
      ->header_is( Location => '/user-creation' );
    $t->get_ok( '/user-creation' => $acme->{host} )->content_like( qr/can now see finances/, 'so does finances' )
      ->element_exists( qq{input#finances-$id\[checked\]}, 'and the box shows it' );
};

subtest 'lapsed tenant gets the refusal' => sub {
    my $lapsed = tenant_with( 'pl_lapsed', qw( admin staff ) );
    app_as( $lapsed->{admin} )->get_ok( '/user-creation' => $lapsed->{host} )->status_is( 200, 'served while Solo holds' );

    $lapsed->{solo}->end( $db, 'refunded', 're_people_lapse_probe' );
    my $t = app_as( $lapsed->{admin} );
    $t->get_ok( '/user-creation' => $lapsed->{host} )->status_is( 403, "the gate's refusal, not a 500" )
      ->content_like( qr/\Q$NOT_INCLUDED\E/, 'with the plan copy' );
    $t->content_unlike( qr/\Q$_\E/, "and no $_" ) for map { $lapsed->{$_}->name } qw( admin staff );
    $t->get_ok( '/admin/people' => $lapsed->{host} )->status_is( 302, '/admin/people still redirects' )
      ->header_is( Location => '/user-creation' );
};

done_testing;
