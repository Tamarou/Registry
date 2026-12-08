#!/usr/bin/env perl
# ABOUTME: End-to-end test for tenant onboarding through registration.
# ABOUTME: Tests the full pipeline: programs exist -> storefront shows them -> parent checks out -> the child's seat is held.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw(
    workflow_url
    workflow_process_step_url
    authenticate_as
    days_from_now
);
use Test::Registry::Sessions qw(make_session session_offer);
my ( $LISTED, $LISTED_OFFER );

use Registry::DAO qw(Workflow);
use Registry::DAO::User;
use Registry::DAO::Family;
use Registry::DAO::WorkflowRun;
use Registry::Terms;
use Mojo::Home;
use YAML::XS qw(Load);
use DateTime;

# No Stripe key: the $0 cart completes without it
delete $ENV{STRIPE_SECRET_KEY};

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

# Seeded DB templates (from registry-landing-page-template) override the
# default filesystem storefront with a marketing landing page that doesn't
# list programs. This test checks the program-listing view, so remove the
# override and let the default template render the created fixtures.
$dao->db->query(
    q{DELETE FROM templates WHERE name = 'tenant-storefront/program-listing'}
);

# Import all workflows
my @files = Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
for my $file (@files) {
    next if Load($file->slurp)->{draft};
    Workflow->from_yaml($dao, $file->slurp);
}

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper(dao => sub { $dao });

# ============================================================
# Phase 1: Set up a tenant with programs and sessions
# (Simulates what Jordan would have after onboarding)
# ============================================================

subtest 'tenant has programs and sessions' => sub {
    my $location = $dao->create(Location => { time_zone => 'America/New_York',
        name         => 'Super Awesome Cool Pottery Studio',
        slug         => 'sacp-studio',
        address_info => { street => '930 Hoffner Ave', city => 'Orlando', state => 'FL' },
        metadata     => {},
    });

    my $program = $dao->create(Project => { status => 'published',
        name              => "Potter's Wheel Art Camp - Summer 2026",
        notes             => 'FULL Day Camp | M-F | 9am-4pm | Grades K to 5',
        program_type_slug => 'summer-camp',
        metadata          => { age_range => { min => 5, max => 11 } },
    });

    my $teacher = $dao->create(User => {
        username => 'camp_instructor', user_type => 'staff',
    });

    # What the storefront lists: a session resource with days, and a version selling it.
    $LISTED = make_session($dao->db, name => 'Week 1 - Jun 1-5', project_id => $program->id,
        location_id => $location->id, teacher_id => $teacher->id, capacity => 16,
        days => [ map { days_from_now($_) } 30 .. 34 ]);
    $LISTED_OFFER = session_offer($dao->db, $LISTED, price_cents => 25000);
    ok $LISTED->on_sale($dao->db), 'Session created with days and a price';
};

# ============================================================
# Phase 2: Storefront shows the program
# ============================================================

subtest 'storefront shows available programs' => sub {
    $t->get_ok('/tenant-storefront')
      ->status_is(200);

    $t->content_like(qr/Potter.*Wheel Art Camp/i, 'Program visible on storefront');
    $t->content_like(qr/Super Awesome Cool Pottery Studio/i, 'Location visible on storefront');
    $t->content_like(qr/Register|Enroll/i, 'Registration button present');
};

# ============================================================
# Phase 3: Parent checks out through the workflow
# ============================================================

subtest 'parent checks out through session-checkout' => sub {
    # Find the checkout workflow
    my ($reg_wf) = $dao->find(Workflow => { slug => 'session-checkout' });
    ok $reg_wf, 'Checkout workflow exists';

    # Start the workflow
    $t->post_ok(workflow_url($reg_wf) => form => {})->status_is(302);
    my $run = $reg_wf->latest_run($dao->db);

    # Account - create account (redirects to magic-link-sent; does not advance)
    my $step = $run->next_step($dao->db);
    is $step->slug, 'account', 'At account';

    $t->post_ok(workflow_process_step_url($reg_wf, $run, $step) => form => {
        action   => 'create_account',
        username => 'nancy.martinez',
        email    => 'nancy@example.com',
        name     => 'Nancy Martinez',
    })->status_is(302);

    my $user = Registry::DAO::User->find($dao->db, { username => 'nancy.martinez' });
    ok $user, 'Parent account created';

    # Simulate magic-link login and advance via continue_logged_in
    authenticate_as($t, $user);
    ($run) = $dao->find(WorkflowRun => { id => $run->id });
    $step = $run->next_step($dao->db);  # still account
    $t->post_ok(workflow_process_step_url($reg_wf, $run, $step) => form => {
        action => 'continue_logged_in',
    })->status_is(302);

    ($run) = $dao->find(WorkflowRun => { id => $run->id });

    my $child = Registry::DAO::Family->add_child($dao->db, $user->id, {
        child_name        => 'Liam Martinez',
        birth_date        => '2017-09-01',
        grade             => '3',
        medical_info      => { allergies => ['peanuts'] },
        emergency_contact => { name => 'Sofia Martinez', phone => '407-555-0123' },
    });

    # Choose children
    ($run) = $dao->find(WorkflowRun => { id => $run->id });
    $step = $run->next_step($dao->db);
    is $step->slug, 'children', 'At children';
    $t->post_ok(workflow_process_step_url($reg_wf, $run, $step) => form => {
        action                   => 'continue',
        "child_${\$child->id}"   => 1,
    })->status_is(302);

    # Cart: the session at its price, then agree to the terms and check out
    ($run) = $dao->find(WorkflowRun => { id => $run->id });
    $step = $run->next_step($dao->db);
    is $step->slug, 'cart', 'At cart';
    my $cart = workflow_process_step_url($reg_wf, $run, $step);
    $t->post_ok($cart => form => {
        action => 'add_line', family_member_id => $child->id, resource_id => $LISTED->id,
        choice => $LISTED_OFFER->id . '/pay',
    })->status_is(200);
    $t->post_ok($cart => form => {
        action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION,
    })->status_is(302);

    # Hold: a seat is held for the child while the parent pays
    ($run) = $dao->find(WorkflowRun => { id => $run->id });
    $step = $run->next_step($dao->db);
    is $step->slug, 'hold', 'At hold';
    $t->post_ok(workflow_process_step_url($reg_wf, $run, $step) => form => {})->status_is(302);

    ($run) = $dao->find(WorkflowRun => { id => $run->id });
    is $run->next_step($dao->db)->slug, 'payment', 'On to payment, with the seat held';
};

# ============================================================
# Phase 4: The seat is held
# ============================================================

subtest "the child's seat is held" => sub {
    my $user = Registry::DAO::User->find($dao->db, { username => 'nancy.martinez' });
    my $children = Registry::DAO::Family->list_children($dao->db, $user->id);
    ok scalar @$children >= 1, 'Child exists for parent';

    my $held = $dao->db->query(q{SELECT count(*) FROM holds
                                  WHERE resource_id = ? AND state = 'held'}, $LISTED->id)->array->[0];
    is $held, 1, 'one seat of the session is held';
    is $LISTED->free_units($dao->db), $LISTED->capacity - 1, 'and the session has one seat fewer';
};

# ============================================================
# Phase 5: Storefront reflects updated availability
# ============================================================

subtest 'storefront renders after the hold' => sub {
    $t->get_ok('/tenant-storefront')
      ->status_is(200);

    # Catalog still shows the program after enrollment
    $t->content_like(qr/Potter.*Wheel Art Camp/i, 'Program still visible after the hold');
    $t->content_unlike(qr/Internal Server Error/, 'No server error');
};

done_testing;
