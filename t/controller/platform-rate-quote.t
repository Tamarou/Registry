#!/usr/bin/env perl
# ABOUTME: The rate the signup and storefront copy quote: exact, and quiet on the page but logged when it is hidden.
# ABOUTME: A real app, real offers; the helper's warning is read from the app's own log.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Offers qw( offer_terms );
use Registry::DAO::Offer;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );
my @logged;
$t->app->log->unsubscribe('message');
$t->app->log->level('info');
$t->app->log->on( message => sub ( $log, $level, @lines ) { push @logged, "$level: @lines" } );

sub quote () { $t->app->build_controller->platform_rate_percent }

subtest 'one published offer is quoted as the exact percent, with nothing logged' => sub {
    @logged = ();
    is quote(), '2.5', 'Solo\'s 0.025 is quoted as 2.5';
    is_deeply \@logged, [], 'and nothing is logged';
};

subtest 'a rate hidden because there is no single offer is logged, and the page stays quiet' => sub {
    my $processing = $db->query(q{SELECT id FROM registry.resources WHERE name = 'payment processing'})->hash->{id};
    Registry::DAO::Offer->create( $db, { name => 'Rival' } )->draft( $db, offer_terms( $processing,
        price_cents   => 0,
        payment_plans => [ { id => 'revenue_share', kind => 'percentage_of_sales', fraction => 0.03 } ],
    ) )->publish($db);

    @logged = ();
    ok !defined quote(), 'no rate is quoted: not 2.5, not 3, not a default';
    ok scalar( grep { /^warn: .*platform rate.*hidden.*2 current published offers/si } @logged ),
        'a warning says the rate is hidden and why' or diag explain \@logged;

    $t->get_ok('/')->status_is(200)->content_unlike( qr/% (?:of processed revenue|revenue share)/,
        'and the landing page quotes no rate' );
};

done_testing;
