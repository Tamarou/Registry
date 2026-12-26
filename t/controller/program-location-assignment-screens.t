#!/usr/bin/env perl
# ABOUTME: The program-location-assignment screens over HTTP, from choosing a program to the session-setup link.
# ABOUTME: Configure-location asks for no price and no waitlist switch: session-setup prices a session and sets its queue.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use List::Util qw( uniq );
use Mojo::File qw( path );
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as days_from_now import_all_workflows join_tenant );
use Registry;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::WorkflowRun;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'pla_admin', name => 'PLA Admin', email => 'admin@pla.test', user_type => 'admin' } );
join_tenant( $dao, $admin, 'admin' );
my $hall    = Test::Registry::Fixtures::create_location( $db, { name => 'Hall', slug => 'hall',
    address_info => { street_address => '1 Quay', unit => '4B', city => 'Tampa', state => 'FL', postal_code => '33601' } } );
my $project = Registry::DAO::Project->create( $db, { name => 'Walk Club', status => 'published', metadata => {} } );

my $t = Test::Registry::Mojo->new('Registry');
authenticate_as( $t, $admin );

my $css = join '', map { path( 'public/css', $_ )->slurp } qw( theme.css app.css );

sub check_screen ($screen) {
    my @classes = uniq map { split ' ', $_->attr('class') } $t->tx->res->dom->find('#workflow-content [class]')->each;
    is_deeply [ grep { $css !~ /\.\Q$_\E(?![\w-])/ } @classes ], [], "$screen uses design-system classes only";
}

# Posts %fields through the page's form and follows the redirect.
sub submit_step ( $screen, %fields ) {
    my $form = $t->tx->res->dom->at('#workflow-content form');
    ok $form, "$screen has a form" or return;
    $t->post_ok( $form->attr('action') => form => \%fields );
    $t->get_ok( $t->tx->res->headers->location ) if $t->tx->res->code == 302;
    $t->status_is(200);
}

my $loc = $hall->id;
$t->get_ok('/program-location-assignment')->status_is(200);
submit_step( 'select-program',   project_id   => $project->id );
$t->text_is( '.choice-body .item-meta' => '1 Quay, Unit 4B, Tampa, FL 33601', 'choose-locations shows the address' );
submit_step( 'choose-locations', location_ids => $loc );
$t->text_is( 'fieldset > p.item-meta' => '1 Quay, Unit 4B, Tampa, FL 33601', 'and so does configure-location' );
my $run_id = ( $t->tx->req->url->path =~ m{/program-location-assignment/([^/]+)/} )[0];

subtest 'configure-location offers no price and no waitlist switch' => sub {
    like $t->tx->req->url->path, qr{/configure-location\z}, 'on configure-location';
    my $form = $t->tx->res->dom->at('#workflow-content form');
    ok $form->at(qq{[name="location_configs[$loc][capacity]"]}), 'it asks for the capacity';
    ok !$form->at(qq{[name="location_configs[$loc][pricing_override]"]}), 'but not for a price';
    ok !$form->at(qq{[name="location_configs[$loc][waitlist_enabled]"]}), 'nor whether to collect a waitlist';
};

subtest 'a price posted anyway is not kept' => sub {
    submit_step( 'configure-location',
        "location_configs[$loc][capacity]"         => 10,
        "location_configs[$loc][schedule][monday]" => '15:00',
        "location_configs[$loc][pricing_override]" => '25.00',
        "location_configs[$loc][waitlist_enabled]" => 1,
    );
    my ($configured) = Registry::DAO::WorkflowRun->find( $db, { id => $run_id } )->data->{configured_locations}->@*;
    is $configured->{capacity}, 10, 'the capacity is kept';
    ok !exists $configured->{pricing_override}, 'the price is not';
    ok !exists $configured->{waitlist_enabled}, 'nor the waitlist switch';
};

subtest 'generating shows the session and links to session-setup' => sub {
    like $t->tx->res->body, qr/Sessions for Walk Club/, 'on generate-events';
    check_screen('generate-events');
    submit_step( 'generate-events',
        'generation_params[start_date]'     => days_from_now(7),
        'generation_params[duration_weeks]' => 2,
        confirm_generation                  => 1,
    );
    like $t->tx->res->body, qr/Program Assignment Complete/, 'on complete';
    check_screen('complete');
    is scalar Registry::DAO::Resource->sessions_of( $db, $project->id )->@*, 1, 'one session resource was made';

    my $price = $t->tx->res->dom->at('#workflow-content form[action$="/session-setup"]');
    ok $price, 'the complete page links to session-setup' or return;
    $t->post_ok( $price->attr('action') => form => { map { $_->attr('name') => $_->attr('value') } $price->find('input')->each } )
        ->status_is(302)->header_like( Location => qr{/session-setup/[^/]+/sessions\z}, 'on to its sessions step' );
};

done_testing;
