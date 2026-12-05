#!/usr/bin/env perl
# ABOUTME: Alex (platform owner) journey: activating a tenant's Connect account
# ABOUTME: unlocks a paid session checkout and the platform fee is collected at charge time.
#
# Asserts at the DAO and job layer on purpose. Alex has no screens -- no
# platform-owner route, template or nav exists -- so unlike the other personas
# there is no control here to press. That is a decision (perigrin, #395) rather
# than the gap the other journey suites had: the screens Alex would need are
# enumerated in #426, and this suite should be reshaped only when they exist.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw( cmp_ok done_testing is is_deeply like ok subtest diag explain )];
defer { done_testing };

use Mojo::Promise;
use Mojo::Home;
use YAML::XS qw(Load);

use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Async qw( settle );
use Test::Registry::StripeWebhook;
use Test::Registry::SoloVersion qw( accept_solo_at );
use Test::Registry::Sessions qw( make_session session_offer held_cart );
use Test::Registry::SessionCheckout qw( post_succeeded drive );

use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::FamilyMember;
use Registry::DAO::Payment;
use Registry::DAO::Workflow;

# ---------------------------------------------------------------------------
# Stripe env: intercept at the service seam; never hit the network.
# STRIPE_WEBHOOK_SECRET is mandatory for the signature-verification path.
# ---------------------------------------------------------------------------
local $ENV{STRIPE_SECRET_KEY}       = 'sk_test_dummy';
local $ENV{STRIPE_PUBLISHABLE_KEY}  = 'pk_test_dummy';
local $ENV{STRIPE_WEBHOOK_SECRET}   = 'whsec_test_journey';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_test_journey_connect';

# ---------------------------------------------------------------------------
# Database setup
# ---------------------------------------------------------------------------
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;    # registry-schema DAO
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------

my $PLAN_AMOUNT_CENTS = 15_000;

# Import all non-draft workflows into the registry schema first.  Tenant
# provisioning copies registry workflows via copy_workflow, so the registry
# schema must have them before provision is called.
{
    my @files = Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
    for my $file (@files) {
        my $yaml = $file->slurp;
        next if Load($yaml)->{draft};
        Registry::DAO::Workflow->from_yaml($dao, $yaml);
    }
}

# Provision tenant -- NOT Stripe Connect ready yet.
my $slug = 'ac_tenant_' . $$;

my $admin = Registry::DAO::User->create($db, {
    username  => "ac_admin_$$",
    email     => "ac_admin_$$\@test.example",
    name      => 'AC Admin',
    user_type => 'admin',
});

my $tenant = Registry::DAO::Tenant->provision($db, {
    name  => "AC Tenant $$",
    slug  => $slug,
    users => [ $admin ],
});
ok $tenant, 'tenant provisioned (not yet Stripe Connect ready)';
ok !$tenant->stripe_connect_ready, 'precondition: tenant not Stripe Connect ready';

# State the platform terms the tenant charges under, so the charge-time
# resolver has a rate to apply: it accepts a Solo version at that rate, as
# signup accepts Solo, which also gives it the run rights its workflows need.
# A tenant provisioned directly like this holds neither.
my $STATED_RATE = '0.0137';
accept_solo_at( $db, $slug, $STATED_RATE );

# Tenant-schema DAO
my $tenant_dao = Registry::DAO->new(url => $test_db->uri, schema => $slug);
my $tenant_db  = $tenant_dao->db;

ok $tenant_dao->find(Workflow => { slug => 'session-checkout' }), 'session-checkout workflow present in tenant schema';

# A session on sale at the stated price, and a parent whose child's seat is
# held: the cart is at its payment step.
my $session = make_session($tenant_db, name => 'AC Week 1', capacity => 20);
my $version = session_offer($tenant_db, $session, price_cents => $PLAN_AMOUNT_CENTS);
my $parent  = Registry::DAO::User->create($tenant_db, {
    username => "ac_parent_$$", email => "ac_parent_$$\@example.com", name => 'AC Parent', user_type => 'parent' });
my $child = Registry::DAO::FamilyMember->create($tenant_db, {
    family_id => $parent->id, child_name => 'AC Child', birth_date => '2018-06-01', grade => '3',
    emergency_contact => { name => 'AC Emergency', phone => '512-555-0100' } });
my ($run, $step) = held_cart($tenant_dao, $parent->id, [ $child->id, $session->id, $version->id, 'pay' ]);
is $step->slug, 'payment', 'the cart is at its payment step';

# ---------------------------------------------------------------------------
# App setup: the tenant helper hands the app the tenant's schema, as the
# Connect webhook resolves it from the intent's metadata.
# ---------------------------------------------------------------------------
my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper(dao => sub ($c, $tenant = undef) {
    defined $tenant ? Registry::DAO->new(url => $test_db->uri, schema => $tenant) : $dao });

# ---------------------------------------------------------------------------
# Phase 1: Walk the cart to the payment step, confirm gate.
# ---------------------------------------------------------------------------
subtest 'gated: unready tenant blocks paid checkout' => sub {
    my @warnings;
    my $result = do {
        local $SIG{__WARN__} = sub { push @warnings, @_ };
        settle($step->process($tenant_db, {}, $run));
    };
    like "@warnings", qr/payment refused: tenant '[^']+' is not Stripe Connect ready/,
        'the refusal is logged';
    is_deeply $result->{errors}, ['This payment cannot be taken right now. Nothing has been charged.'],
        'the parent is told nothing was charged';

    # Zero payment rows in tenant schema
    my $tenant_pay_count = $tenant_db->select(
        'payments', ['id'], { user_id => $parent->id })->hashes->size;
    is $tenant_pay_count, 0, 'no payment row created in tenant schema when gate fires';

    # Zero payment rows in registry schema (qualified table)
    my $registry_pay_count = $db->select(
        'registry.payments', ['id'], { user_id => $parent->id })->hashes->size;
    is $registry_pay_count, 0, 'no payment row in registry schema when gate fires';
};

# ---------------------------------------------------------------------------
# Phase 2: Activate -- record the account then fire the signed webhook.
# ---------------------------------------------------------------------------
subtest 'activate: account row + signed account.updated webhook' => sub {
    # (a) Record the Stripe connected account id; booleans stay false.
    # The runbook step: platform owner pastes the account id into the tenant row.
    # Readiness is supplied by Stripe's account.updated webhook, not by us.
    $db->query(
        q{UPDATE registry.tenants
          SET stripe_connect_account_id = 'acct_journey'
          WHERE slug = ?},
        $slug,
    );

    # Reload and confirm not yet ready (booleans still false)
    my $row = $db->query('SELECT * FROM registry.tenants WHERE slug = ?', $slug)->hash;
    my $pre = Registry::DAO::Tenant->new(%$row);
    ok !$pre->stripe_connect_ready,
        'tenant not ready after account id recorded (booleans still false)';

    # (b) Deliver signed account.updated over HTTP, to the Connect endpoint:
    # it describes the connected account, so Stripe sends it there.
    my $acct_event_id = 'evt_journey_acct_' . $$;
    Test::Registry::StripeWebhook::post_connect($t, {
        id      => $acct_event_id,
        type    => 'account.updated',
        account => 'acct_journey',
        data => { object => {
            id                => 'acct_journey',
            charges_enabled   => \1,
            details_submitted => \1,
        } },
    })->status_is(200, 'account.updated webhook accepted');

    # Assert flags were set
    my $row_after = $db->query('SELECT * FROM registry.tenants WHERE slug = ?', $slug)->hash;
    my $after_tenant = Registry::DAO::Tenant->new(%$row_after);
    ok $after_tenant->stripe_connect_ready,
        'tenant is stripe_connect_ready after account.updated webhook';
};

# ---------------------------------------------------------------------------
# Phase 3: Collect -- intercept Stripe, retry payment step, verify params.
# ---------------------------------------------------------------------------
my ($captured_params, $captured_account);

subtest 'collect: payment step passes, correct fee and metadata captured' => sub {
    # Intercept the async intent seam; capture params and return a fixture
    # intent.
    my $result;
    {
        no warnings 'redefine';
        local *Registry::Service::Stripe::create_payment_intent_async = sub {
            my ($self_stripe, $params) = @_;
            $captured_params  = $params;
            $captured_account = $self_stripe->stripe_account;
            return Mojo::Promise->resolve(
                { id => 'pi_journey', client_secret => 'cs_journey' });
        };
        $result = settle($step->process($tenant_db, {}, $run));
    }
    ok !$result->{errors}, 'payment step passes the gate once the tenant is ready'
        or diag explain $result->{errors};

    ok $captured_params,
        'Stripe create_payment_intent_async was called and params captured';

    # The amount from the fixture, the rate as this test stated it. Neither is
    # read back through the resolver _connect_params calls, so a bug there
    # cannot move both sides together. The half-up rule is unit-tested against
    # literals in t/dao/payment-intent-destination-charge.t.
    my $expected_fee =
        Registry::DAO::Payment::application_fee_cents( $PLAN_AMOUNT_CENTS, $STATED_RATE );
    cmp_ok $expected_fee, '>', 0,
        'the tenant carries a chargeable rate, not the Free-plan zero';
    is $captured_params->{'amount'}, $PLAN_AMOUNT_CENTS, "the amount is the cart's one charge";
    is $captured_params->{'application_fee_amount'}, $expected_fee,
        "application_fee_amount is the tenant's stated rate on the charge";

    # Bracket-notation metadata keys for webhook routing
    ok exists $captured_params->{'metadata[payment_id]'},
        'metadata[payment_id] bracket key present';
    ok exists $captured_params->{'metadata[tenant_slug]'},
        'metadata[tenant_slug] bracket key present';
    is $captured_params->{'metadata[tenant_slug]'}, $slug,
        'metadata[tenant_slug] value matches tenant slug';

    # Payment row must exist in tenant schema only
    my $tenant_pays = $tenant_db->select(
        'payments', ['id'], { user_id => $parent->id })->hashes;
    is scalar @$tenant_pays, 1, 'exactly one payment row in the tenant schema';

    my $reg_pays = $db->select(
        'registry.payments', ['id'], { user_id => $parent->id })->hashes;
    is scalar @$reg_pays, 0, 'no payment row in registry schema';
};

subtest 'activate and collect pins a direct charge' => sub {
    is $captured_account, 'acct_journey',
        'the intent is created by a client bound to the connected account';
    ok !exists $captured_params->{'transfer_data[destination]'},
        'no transfer_data[destination]';
    ok !exists $captured_params->{'on_behalf_of'}, 'no on_behalf_of';
};

# ---------------------------------------------------------------------------
# Phase 4: Complete -- deliver signed payment_intent.succeeded, assert booking.
# ---------------------------------------------------------------------------
subtest 'complete: payment_intent.succeeded webhook finalizes payment and booking' => sub {
    ok $captured_params, 'captured Stripe params available for phase 4';

    my $payment_id = $captured_params->{'metadata[payment_id]'};
    ok $payment_id, 'payment_id extracted from captured Stripe bracket params';

    my $payment = Registry::DAO::Payment->find($tenant_db, { id => $payment_id });
    post_succeeded($t, $payment, 'acct_journey')->status_is(200, 'payment_intent.succeeded webhook accepted');
    drive($t->app->minion);

    # Payment must be completed in tenant schema
    $payment = Registry::DAO::Payment->find($tenant_db, { id => $payment_id });
    ok $payment, 'payment found in tenant schema';
    is $payment->status, 'completed', 'payment status is completed';

    # The child's booking must exist in tenant schema
    my $entitlements = $tenant_db->select(
        'entitlements', '*', { payment_id => $payment_id })->hashes;
    is scalar @$entitlements, 1, 'exactly one booking created in tenant schema';
    is $entitlements->[0]{state}, 'active', 'booking state is active';
    is $entitlements->[0]{holder_family_member_id}, $child->id, 'held by the child';

    # Neither completed payment nor booking in registry schema
    my $reg_enr = $db->select(
        'registry.entitlements', ['id'], { payment_id => $payment_id })->hash;
    ok !$reg_enr, 'booking NOT created in registry schema';

    my $reg_pay = $db->select(
        'registry.payments', ['id'], { id => $payment_id })->hash;
    ok !$reg_pay, 'payment NOT present in registry schema';
};

$test_db->cleanup_test_database;
