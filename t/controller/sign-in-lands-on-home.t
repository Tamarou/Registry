#!/usr/bin/env perl
# ABOUTME: A sign-in with nowhere to return to lands on the home for the person's role in this tenant.
# ABOUTME: Admins, staff and parents each land on their dashboard, return_to still wins, and no role means no sign-in.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant );
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::MagicLinkToken;
use Registry::DAO::User;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
# The workflows first, so the tenant is provisioned with its homes, and Solo for the right to run them.
import_all_workflows($dao);
my $member = connector_tenant( $dao, 'landing' );
accept_solo( $dao->db, $member->{tenant} );
my $tdb    = $dao->connect_schema('landing')->db;
my $h      = { Host => 'landing.localhost' };

sub signed_in_as ( $who, $return_to = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    $t->get_ok( '/auth/login' . ( defined $return_to ? "?return_to=$return_to" : '' ) => $h )->status_is(200);
    my ( undef, $plaintext ) = Registry::DAO::MagicLinkToken->generate( $tdb, { user_id => $member->{$who}->id, purpose => 'login' } );
    $t->get_ok( "/auth/magic/$plaintext" => $h )->status_is(200);
    $t->post_ok( "/auth/magic/$plaintext/complete" => $h )->status_is(302);
    return $t;
}

subtest 'each role lands on its own home' => sub {
    signed_in_as('admin')->header_is( Location => '/admin/dashboard', 'an admin on the admin dashboard' );
    signed_in_as('staff')->header_is( Location => '/teacher/dashboard', 'staff on the teacher dashboard' );
    signed_in_as('parent')->header_is( Location => '/parent/dashboard', 'a parent on the parent dashboard' );
};

subtest 'a stored return_to still wins' => sub {
    signed_in_as( 'admin', '/admin/people' )->header_is( Location => '/admin/people', 'the page that sent them to sign in' );
};

subtest 'the teacher paths send staff on to their home' => sub {
    my $t = signed_in_as('staff');
    for my $url (qw( /teacher/dashboard /teacher/ )) {
        $t->get_ok( $url => $h )->status_is( 302, "$url redirects staff" )
          ->header_is( Location => '/admin-dashboard', 'to the admin and staff home' );
    }
    $t->get_ok( '/admin-dashboard' => $h )->status_is( 200, 'which is served to staff' );
};

subtest q{a person with no role here cannot sign in} => sub {
    my $stranger = Registry::DAO::User->create( $dao->db, { username => q{landing_stranger}, email => q{stranger@landing.test}, name => q{Stranger}, user_type => q{parent} } );
    $dao->db->query( q{SELECT copy_user(dest_schema => ?, user_id => ?)}, q{landing}, $stranger->id );
    my $t = Test::Registry::Mojo->new(q{Registry});
    $t->ua->max_redirects(0);
    my ( undef, $plaintext ) = Registry::DAO::MagicLinkToken->generate( $tdb, { user_id => $stranger->id, purpose => q{login} } );
    $t->get_ok( "/auth/magic/$plaintext" => $h )->content_like( qr/does not have access/, q{told at the link} );
    $t->post_ok( "/auth/magic/$plaintext/complete" => $h )->status_isnt( 302, q{not signed in} )
      ->content_like( qr/does not have access/, q{and told again at the button} );
    $t->get_ok( q{/admin/dashboard} => $h )->status_isnt( 200, q{no session was made} );
};

subtest q{"Go to your dashboard" goes to the dashboard for the person's role} => sub {
    # Opening a link that was already used, which is what the page answers.
    my $t = Test::Registry::Mojo->new(q{Registry});
    $t->ua->max_redirects(0);
    my ( undef, $link ) = Registry::DAO::MagicLinkToken->generate( $tdb, { user_id => $member->{admin}->id, purpose => q{login} } );
    $t->get_ok( "/auth/magic/$link" => $h )->status_is(200);
    $t->post_ok( "/auth/magic/$link/complete" => $h )->status_is(302);
    $t->get_ok( "/auth/magic/$link" => $h )->status_is(200)
      ->content_like( qr/already signed in/i, q{the used link is recognised} )
      ->element_exists( q{a[href="/admin/dashboard"]}, q{and the link goes to the admin dashboard} )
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
