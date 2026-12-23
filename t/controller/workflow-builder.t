#!/usr/bin/env perl
# ABOUTME: A tenant admin builds a workflow through the screens: the review page creates it, and says so when it cannot.
# ABOUTME: The last page used to report success with nothing created, because it had no form to submit.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $schema = 'buildertenant';
my $HOST   = { Host => "$schema.localhost" };
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Builder Tenant', slug => $schema, users => [] } );
accept_solo( $db, $tenant );
my $admin = Registry::DAO::User->create( $db,
    { username => 'builder_admin', name => 'Builder Admin', user_type => 'staff', email => 'builder@builder.test' } );
$tenant->add_user( $db, $admin, 0, 'admin' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $schema, $admin->id );
my $tdb = $dao->connect_schema($schema)->db;

my $t = Test::Registry::Mojo->new('Registry');
$t->ua->max_redirects(0);
authenticate_as( $t, $admin );

sub stored ($slug) {
    return $tdb->query( 'SELECT count(*) FROM workflows WHERE slug = ? AND authored_by = ?', $slug, $schema )->array->[0];
}

# Fills in the first screens for a workflow under $slug and opens the review page. Returns its URL.
sub review ( $slug, $name = "Flow $slug" ) {
    $t->post_ok( '/workflow-creation' => $HOST => form => {} )->status_is(302);
    $t->post_ok( $t->tx->res->headers->location => $HOST => form => {
        name => $name, slug => $slug, description => 'What it is for',
        'steps[0][slug]' => 'landing', 'steps[0][description]' => 'Where it starts', 'steps[0][class]' => 'Registry::DAO::WorkflowStep',
    } )->status_is(302);
    my $url = $t->tx->res->headers->location;
    $t->get_ok( $url => $HOST )->status_is(200);
    return $url;
}

subtest 'the review page creates the workflow' => sub {
    my $url = review( 'our-flow', 'Our Flow' );
    $t->text_is( 'main h2', 'Our Flow' )->content_like( qr/landing: Where it starts/, 'shows what will be created' )
      ->content_unlike( qr/created successfully/i, 'and claims nothing yet' );
    is stored('our-flow'), 0, 'nothing is stored before the button';

    my $form = $t->tx->res->dom->at('main form[method=POST]');
    ok $form && $form->at('button[type=submit]'), 'the page has a form to submit' or return;
    $t->post_ok( $form->{action} => $HOST => form => { map { $_ => $form->at("input[name=$_]")->{value} } qw( name slug ) } )->status_is(302);
    is stored('our-flow'), 1, 'submitting it creates the workflow';
    is $t->tx->res->headers->location, '/admin-dashboard', 'and returns the admin home';
};

subtest 'a slug Registry ships is refused on the page, and can be changed there' => sub {
    my $url = review('tenant-signup');
    $t->post_ok( $url => $HOST => form => { slug => 'tenant-signup' } )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location => $HOST )->status_is(200)
      ->text_like( 'main .alert-error[role=alert] li', qr/tenant-signup is a slug Registry already uses/, 'says why' );
    is stored('tenant-signup'), 0, 'nothing is stored';

    $t->post_ok( $url => $HOST => form => { slug => 'our-signup' } )->status_is(302);
    is stored('our-signup'), 1, 'another slug, given on the same page, is accepted';
    is stored('tenant-signup'), 0, 'and the refused one still is not';
};

subtest 'a name or slug the tenant already uses' => sub {
    my $url = review( 'our-flow', 'Our Flow' );
    $t->post_ok( $url => $HOST => form => {} )->status_is( 302, 'is a refusal, not an error page' );
    $t->get_ok( $url => $HOST )->status_is(200);
    is_deeply $t->tx->res->dom->find('main .alert-error li')->map('text')->to_array,
      [ 'A workflow with the name Our Flow already exists. Choose another name.',
        'A workflow with the slug our-flow already exists. Choose another slug.' ], 'naming each';
    $t->post_ok( $url => $HOST => form => { name => 'Our Second Flow', slug => 'our-second-flow' } )->status_is(302);
    is $tdb->query(q{SELECT name FROM workflows WHERE slug = 'our-second-flow'})->array->[0], 'Our Second Flow', 'both can be changed there';
};

done_testing;
