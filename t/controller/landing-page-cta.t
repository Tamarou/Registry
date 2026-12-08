#!/usr/bin/env perl
# ABOUTME: Tests for CTA functionality on the tenant storefront landing page.
# ABOUTME: Verifies the link into session-checkout, program display, and accessibility.

use 5.42.0;
use warnings;
use utf8;

use Test::More;
use Test::Mojo;

use lib qw(lib t/lib);
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw(days_from_now);
use Test::Registry::Sessions qw(make_session session_offer);

use Registry;
use Registry::DAO qw(Workflow);
use Mojo::Home;
use YAML::XS qw(Load);

# Setup test database for app initialization
my $t_db = Test::Registry::DB->new;
my $db = $t_db->db;

# The seeded DB template for tenant-storefront/program-listing is a
# marketing landing page that doesn't render program names in the body.
# This test asserts program names appear, so fall back to the default
# filesystem template.
$db->db->query(
    q{DELETE FROM templates WHERE name = 'tenant-storefront/program-listing'}
);

# Import workflows
my @files = Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
for my $file (@files) {
    next if Load($file->slurp)->{draft};
    Workflow->from_yaml($db, $file->slurp);
}

# Create test app with database helper
my $t = Test::Mojo->new('Registry');
$t->app->helper(dao => sub { $db });

# Create test data so the storefront has programs to display
my $location = $db->create(Location => { time_zone => 'America/New_York',
    name         => 'Test Studio',
    slug         => 'test-studio-cta',
    address_info => { street => '123 Main St' },
    metadata     => {},
});

my $program = $db->create(Project => { status => 'published',
    name              => 'Art Camp CTA Test',
    notes             => 'Test program for CTA tests',
    program_type_slug => undef,
    metadata          => {},
});

my $teacher = $db->create(User => { username => 'cta_teacher', user_type => 'staff' });

# Compute future dates relative to today so this test remains valid over time
my $today        = DateTime->now;
my $future_start = $today->clone->add(days => 30)->ymd;
my $future_end   = $today->clone->add(days => 37)->ymd;

my $session = make_session($db->db, name => 'CTA Test Session', project_id => $program->id,
    location_id => $location->id, teacher_id => $teacher->id, capacity => 16,
    days => [ map { days_from_now($_) } 30 .. 34 ]);
session_offer($db->db, $session, price_cents => 30000);

# Test the registration CTA on the landing page
subtest 'Registration CTA on landing page' => sub {
    $t->get_ok('/tenant-storefront')
      ->status_is(200);

    $t->content_like(qr/Art Camp CTA Test/, 'Program name visible on storefront');

    my $dom = $t->tx->res->dom;
    my $link = $dom->at('a[href="/session-checkout"]');
    ok $link, 'the session links into session-checkout';
    is $dom->find('form[action*="callcc"]')->size, 0, 'with no callcc registration form';
};

# Test CTA accessibility
subtest 'CTA accessibility' => sub {
    $t->get_ok('/tenant-storefront')
      ->status_is(200);

    # A link, because it goes to another page; it names what it does.
    like $t->tx->res->dom->at('a[href="/session-checkout"]')->text, qr/Register/,
        'the CTA is a link that says Register';
};

# A program's old registration_workflow metadata no longer picks the checkout
subtest 'CTA ignores a program registration_workflow metadata' => sub {
    use Mojo::JSON qw(encode_json);
    $db->db->update('projects',
        { metadata => encode_json({ registration_workflow => 'tenant-signup' }) },
        { id => $program->id },
    );

    $t->get_ok('/tenant-storefront')
      ->status_is(200);

    my $dom = $t->tx->res->dom;
    ok $dom->at('a[href="/session-checkout"]'), 'the CTA still links into session-checkout';
    ok !$dom->at('a[href*="tenant-signup"]'), 'and does not link to the metadata workflow';
};

done_testing();
