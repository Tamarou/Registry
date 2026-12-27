#!/usr/bin/env perl
# ABOUTME: Controller test for the invitation landing page -- consuming an invite
# ABOUTME: magic link must land on a passkey registration page that actually renders.
use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Mojo::File;
use Test::Registry::Mojo;
use Test::Registry::DB;

use Registry::DAO::User;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::Tenant;

my $tdb = Test::Registry::DB->new;
my $db  = $tdb->db;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $db } );

subtest 'unauthenticated GET /auth/register-passkey does not render the page' => sub {
    $t->get_ok('/auth/register-passkey')
      ->status_is( 302, 'Anonymous visitor is redirected, not shown the page' )
      ->header_is( Location => '/auth/login?return_to=/auth/register-passkey', 'Redirected to login, which leads back here' )
      ->content_unlike( qr/register-passkey-btn/,
        'Passkey registration control is not served to anonymous visitors' );
};

subtest 'invite magic link lands on a passkey page that renders' => sub {
    my $user = Registry::DAO::User->create( $db->db, {
        username  => 'invited_team_member',
        email     => 'invited@example.com',
        name      => 'Invited Team Member',
        user_type => 'staff',
    } );
    # An invitee is a member before the link is sent: People#invite only reaches listed members.
    Registry::DAO::Tenant->platform( $db->db )->add_user( $db->db, $user, 0, q{staff} );

    my ( $token, $plaintext ) = Registry::DAO::MagicLinkToken->generate( $db->db, {
        user_id    => $user->id,
        purpose    => 'invite',
        expires_in => 168,
    } );

    # The link in the invitation email
    $t->get_ok("/auth/magic/$plaintext")
      ->status_is( 200, 'Invite link renders the confirmation page' );

    # Confirming the sign-in consumes the token and sends the invitee onward
    $t->post_ok("/auth/magic/$plaintext/complete")
      ->status_is( 302, 'Consuming an invite token redirects' )
      ->header_is( Location => '/auth/register-passkey',
        'Invitee is sent to passkey registration' );

    # Following that redirect must reach a real page, not a 404
    $t->get_ok('/auth/register-passkey')
      ->status_is( 200, 'Passkey registration page renders for the invitee' )
      ->content_like( qr/id="register-passkey-btn"/,
        'Page contains the passkey registration control' )
      ->content_like( qr/A passkey lets you sign in with Face ID, a fingerprint or the code of your device, without an email\./, 'and says what it is for' )
      ->content_like( qr/Add a Passkey/,
        'Page shows the passkey registration heading' );
};

subtest 'the sign-in page says how to get one' => sub {
    my $visitor = Test::Registry::Mojo->new('Registry');
    $visitor->app->helper( dao => sub { $db } );
    $visitor->get_ok('/auth/login')->status_is(200);
    my $said = $visitor->tx->res->dom->at('#passkey-section')->all_text =~ s/\s+/ /gr;
    like $said, qr/Or use Face ID, a fingerprint or a passkey you have added\. You do not need your email address\. Sign in with Face ID, fingerprint or passkey /;
    like $said, qr/No passkey yet\? Sign in by email first, then choose Add a passkey in the menu\./;
    $visitor->element_exists('#passkey-section a[href="/auth/register-passkey"]');
};

subtest q{the signup page links to passkey registration where it is served} => sub {
    my $page = Mojo::File->new(q{templates/tenant-signup/complete.html.ep})->slurp;
    like   $page, qr{href="<%= \$url %>/auth/register-passkey"}, q{the link goes to /auth/register-passkey};
    unlike $page, qr{/auth/passkey/register}, q{not to a route that does not exist};
};

done_testing();
