# ABOUTME: Tests that the signup review page lists the published plan and hardcodes no price.
# ABOUTME: The old plan-choice step is retired; its template file is only checked for stale branding.
use 5.42.0;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw( done_testing is ok like unlike is_deeply subtest cmp_ok )];
defer { done_testing };

use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Mojo::File qw(curfile);

use Registry;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Test::Registry::Helpers;
use Registry::DAO::Offer;
use Test::Registry::Offers qw(offer_terms);

# Setup test database
my $t_db = Test::Registry::DB->new;
my $db = $t_db->db;

# Import workflows
$db->import_workflows(['workflows/tenant-signup.yml']);

# Create test app with test DB
my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper(dao => sub { $db });
$db->current_tenant('registry');

# This file renders what the shipped seed publishes, which on day one is Solo
# alone. The one fixture is an unpublished draft that would otherwise qualify
# as a platform offer to tenants: payment processing, percentage of sales.
my $solo_version_id = platform_solo_offer_version_id($db);
my $draft_version_id = Registry::DAO::Offer->create( $db->db, { name => 'Studio' } )->draft(
    $db->db,
    offer_terms(
        $db->db->query(q{SELECT id FROM registry.resources WHERE name = 'payment processing'})
            ->array->[0],
        price_cents   => 0,
        payment_plans => [ { id => 'revenue_share', kind => 'percentage_of_sales', fraction => 0.02 } ],
    ) )->id;

subtest 'the review page lists the published plan, preselected' => sub {
    $t->post_ok('/tenant-signup')->status_is(302);
    my $url = $t->tx->res->headers->location;
    $t->get_ok($url)->status_is(200);
    $t->post_ok($url => form => {
        name => 'Pricing Test Org', billing_email => 'price@test.com',
    })->status_is(302);

    $url = $t->tx->res->headers->location;
    $t->get_ok($url)->status_is(200);
    $t->post_ok($url => form => {
        admin_name => 'Price Admin', admin_email => 'price@test.com',
        admin_username => 'priceadmin',
    })->status_is(302);

    my $review_url = $t->tx->res->headers->location;
    like $review_url, qr{/review$}, 'users step leads straight to review';

    $t->get_ok($review_url)
      ->status_is(200)
      ->element_exists(qq{input[name="offer_version"][value="$solo_version_id"][checked]},
            'review page preselects the published Solo version')
      ->content_like(qr{<strong>Solo</strong>}, 'and names it')
      ->content_unlike(qr/\$200\/month/, 'review page does not hardcode $200/month');
};

subtest 'review template does not hardcode pricing' => sub {
    my $root = curfile->dirname->dirname->dirname;
    my $content = $root->child('templates/tenant-signup/review.html.ep')->slurp;

    unlike $content, qr/\$200\/month/,
        'review template does not contain hardcoded $200/month';
    unlike $content, qr/\$200 per month/,
        'review template does not contain hardcoded $200 per month';
    unlike $content, qr/Monthly billing at \$200/,
        'review template does not contain hardcoded billing terms';
};

subtest 'pricing template uses TinyArtEmpire branding' => sub {
    my $root = curfile->dirname->dirname->dirname;
    my $content = $root->child('templates/tenant-signup/pricing.html.ep')->slurp;

    unlike $content, qr/Registry plan/i,
        'pricing template does not reference "Registry plan"';
};
