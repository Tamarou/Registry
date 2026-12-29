#!/usr/bin/env perl
# ABOUTME: A tenant must be able to REACH stripe_connect_ready through the product, not just be given it.
# ABOUTME: Six fixtures wrote stripe_connect_account_id by hand and nothing under lib/ ever did (#439).

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is isnt ok like unlike subtest diag note is_deeply )];
defer { done_testing };

use Mojo::File qw( path );
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw(authenticate_as);
use Test::Registry::Helpers qw(join_tenant);
use Test::Registry::Sessions;
use Registry::Service::Stripe;
use Test::Registry::StripeWebhook;
use Mojo::JSON;
use Mojo::Promise;
use Registry::DAO::Tenant;
use Test::Registry::FakeStripe;

local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_local_connect_onboarding';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );

my $admin = $dao->create( User => { username => 'connect_admin', user_type => 'admin' } );

# ---------------------------------------------------------------------------
# The assertion whose absence is #439.
#
# Every test that needed a Connect-ready tenant wrote the column itself:
#
#   t/controller/session-publish-connect-gate.t
#   t/dao/payment-intent-direct-charge.t
#   t/dao/payment-step-readiness-gate.t
#   t/integration/tenant-paid-enrollment.t
#   t/stripe-live/paid-enrollment.t
#
# Every one of them passed. All of them were grading the layer underneath the
# screen: the gate they exercised could never fire in production because
# nothing in the product could put a tenant on the good side of it. A fixture
# cannot satisfy this subtest -- it asks whether shipped code can.
# ---------------------------------------------------------------------------
subtest 'the product can create a connected account at all' => sub {
    ok Registry::Service::Stripe->can('create_account_async'),
        'the Stripe service can create a connected account';
    ok Registry::Service::Stripe->can('create_account_link_async'),
        'and mint the hosted onboarding link that completes it';
    ok Registry::Service::Stripe->can('retrieve_account_async'),
        'and read the account back to learn whether it worked';

    # The column is the charge-time authority: Payment::_connect_params reads it
    # to route the money, and Webhooks::_process_account_updated matches tenants
    # by it. If only tests write it, no tenant ever has one.
    my @writers;
    for my $file ( path('lib')->list_tree->grep(qr/\.pm$/)->each ) {
        my $src = $file->slurp;
        push @writers, $file->to_rel('lib')->to_string
            if $src =~ /stripe_connect_account_id\s*=>/;
    }
    ok scalar(@writers),
        'something under lib/ writes tenants.stripe_connect_account_id'
        or diag 'nothing does -- the readiness gate can never pass';
    note "writers: @writers" if @writers;
};

subtest 'a fresh tenant is offered the way to switch payments on' => sub {
    join_tenant( $dao, $admin );
    authenticate_as( $t, $admin );

    $t->get_ok('/offer-publishing')
      ->status_is(200)
      ->content_like(qr/Set up payments/i,
          'the screen offers the action, rather than describing a step with no door')
      ->content_like(qr{action="[^"]*/admin/billing/connect"},
          'and the action posts somewhere');

    # Not "you are all set". A tenant with no account cannot take a payment, and
    # the page that says otherwise is worse than no page.
    $t->get_ok('/offer-publishing')
      ->content_unlike(qr/You can take payments/i,
          'and does not claim payments already work');
};

subtest 'the state the screen reports follows the tenant row' => sub {
    join_tenant( $dao, $admin );
    authenticate_as( $t, $admin );

    # Half-onboarded: Stripe has an account but has not approved it. This is the
    # state a tenant lands in by abandoning the hosted flow, and it is the one
    # that used to be indistinguishable from ready.
    $dao->db->query(
        'UPDATE registry.tenants SET stripe_connect_account_id = ?,
            stripe_charges_enabled = FALSE, stripe_details_submitted = FALSE
         WHERE slug = ?', 'acct_probe_incomplete', 'registry' );

    $t->get_ok('/offer-publishing')
      ->status_is(200)
      ->content_like(qr/Stripe still needs something from you/i,
          'a started-but-unapproved account reads as unfinished')
      ->content_unlike(qr/You can take payments/i, 'and not as ready');

    $dao->db->query(
        'UPDATE registry.tenants SET stripe_charges_enabled = TRUE,
            stripe_details_submitted = TRUE WHERE slug = ?', 'registry' );

    $t->get_ok('/offer-publishing')
      ->status_is(200)
      ->content_like(qr/You can take payments/i, 'an approved account reads as ready');

    $dao->db->query(
        'UPDATE registry.tenants SET stripe_connect_account_id = NULL,
            stripe_charges_enabled = FALSE, stripe_details_submitted = FALSE
         WHERE slug = ?', 'registry' );
};

# Readiness is Stripe's to give. It describes the connected account, so it
# arrives at the Connect endpoint, and the screen follows it.
subtest 'onboarding readiness arrives through connect endpoint' => sub {
    join_tenant( $dao, $admin );
    authenticate_as( $t, $admin );

    $dao->db->query(
        'UPDATE registry.tenants SET stripe_connect_account_id = ?,
            stripe_charges_enabled = FALSE, stripe_details_submitted = FALSE
         WHERE slug = ?', 'acct_probe_onboarded', 'registry' );

    Test::Registry::StripeWebhook::post_connect( $t, {
        type    => 'account.updated',
        account => 'acct_probe_onboarded',
        data    => { object => { id => 'acct_probe_onboarded',
            charges_enabled => Mojo::JSON::true, details_submitted => Mojo::JSON::true } },
    } )->status_is(200);

    $t->get_ok('/offer-publishing')
      ->status_is(200)
      ->content_like(qr/You can take payments/i, "Stripe's account event made the tenant ready");

    $dao->db->query(
        'UPDATE registry.tenants SET stripe_connect_account_id = NULL,
            stripe_charges_enabled = FALSE, stripe_details_submitted = FALSE
         WHERE slug = ?', 'registry' );
};

subtest 'two presses at once make one connected account' => sub {
    join_tenant( $dao, $admin );
    authenticate_as( $t, $admin );
    local $ENV{STRIPE_SECRET_KEY} = 'sk_test_placeholder_not_real';
    my $stripe = Test::Registry::FakeStripe->new( seconds => 0.3 );
    my $token  = $t->get_ok('/offer-publishing')->tx->res->dom->at('input[name="csrf_token"]')->attr('value');

    # Both read the tenant before Stripe has answered either.
    my @to;
    Mojo::Promise->all( map { $t->ua->post_p( '/admin/billing/connect' => form => { csrf_token => $token } ) } 1 .. 2 )
        ->then( sub (@done) { @to = map { $_->[0]->res->headers->location } @done } )->wait;
    is_deeply \@to, [ ('https://connect.stripe.com/setup/fake') x 2 ], 'both go on to Stripe';
    my @made = $stripe->seen->{made}->@*;
    my @accounts = grep { $_->{path} eq 'accounts' } @made;
    is scalar @accounts, 1, 'one account is made';
    is_deeply [ map { $_->{account} } grep { $_->{path} eq 'account_links' } @made ], [ ( $accounts[0]{id} ) x 2 ], 'and both links are for it';
    is Registry::DAO::Tenant->find( $dao->db, { slug => 'registry' } )->stripe_connect_account_id, $accounts[0]{id}, 'which the tenant names';

    # A press after the tenant was renamed, before the first one's account was written down, gets the same account.
    $dao->db->query( 'UPDATE registry.tenants SET stripe_connect_account_id = NULL, name = ? WHERE slug = ?', 'Renamed', 'registry' );
    is $t->ua->post( '/admin/billing/connect' => form => { csrf_token => $token } )->res->headers->location,
        'https://connect.stripe.com/setup/fake', 'a tenant that was renamed within the hour goes on to Stripe';
    is scalar( grep { $_->{path} eq 'accounts' } $stripe->seen->{made}->@* ), 1, 'with no second account';
    is Registry::DAO::Tenant->find( $dao->db, { slug => 'registry' } )->stripe_connect_account_id, $accounts[0]{id}, 'but the first one';

    # One that was named meanwhile stays: a late answer does not take its place.
    my $tenant = Registry::DAO::Tenant->find( $dao->db, { slug => 'registry' } );
    is $tenant->claim_connect_account( $dao->db, 'acct_late' )->stripe_connect_account_id, $accounts[0]{id}, 'the first account is kept';
    $dao->db->query( 'UPDATE registry.tenants SET stripe_connect_account_id = NULL WHERE slug = ?', 'registry' );
};

subtest 'starting onboarding is admin-only' => sub {
    # A SECOND Test::Mojo, deliberately. authenticate_as installs a
    # before_dispatch hook that fills the session only when it is empty, and
    # each call adds another hook -- so calling it again on $t leaves the first
    # user logged in and the assertion below would pass no matter what the
    # route did. Nothing currently asserts staff exclusion from the admin_only
    # group at all; the domains routes share the gap.
    my $staff = $dao->create( User => { username => 'connect_staff', user_type => 'staff' } );

    my $t_staff = Test::Registry::Mojo->new('Registry');
    $t_staff->app->helper( dao => sub { $dao } );
    join_tenant( $dao, $staff );
    authenticate_as( $t_staff, $staff );

    # Staff reach other /admin/* routes; this one decides where the money lands
    # and is the tenant's own Stripe identity.
    $t_staff->get_ok('/admin-dashboard');
    is $t_staff->tx->res->code, 200,
        'the staff session is real -- staff do reach other /admin routes';

    $t_staff->get_ok('/offer-publishing');
    isnt $t_staff->tx->res->code, 200, 'but not the payments screen';

    $t_staff->post_ok('/admin/billing/connect');
    isnt $t_staff->tx->res->code, 302, 'and cannot start onboarding';
};

# ---------------------------------------------------------------------------
# The refusal that had nowhere to send anyone.
# ---------------------------------------------------------------------------
subtest 'the publish refusal names the screen that fixes it' => sub {
    join_tenant( $dao, $admin );
    authenticate_as( $t, $admin );

    my $program = $dao->create( Project => {
        status => 'published', name => 'Connect Door Camp',
        program_type_slug => 'summer-camp', metadata => {},
    } );
    my $session = Test::Registry::Sessions::make_session( $dao->db, project_id => $program->id );
    $session->set_session_published( $dao->db, 0 );
    Test::Registry::Sessions::session_offer( $dao->db, $session, price_cents => 5000 );

    $t->post_ok( '/admin/sessions/' . $session->id . '/status' => form => { status => 'published' } )
      ->status_is(409)
      ->json_has('/action_url', 'the refusal carries somewhere to go')
      ->json_is('/action_url', '/offer-publishing',
          'and it is the onboarding screen');
};

$test_db->cleanup_test_database;
