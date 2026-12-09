#!/usr/bin/env perl
# ABOUTME: The platform revenue page's wording about what its total covers, and what it says of a tenant whose terms it cannot read.
# ABOUTME: Real pages over HTTP, real tenants and entitlements; nothing is stubbed.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Helpers qw( authenticate_as );
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $alex    = Registry::DAO::Tenant->platform($db)->primary_user($db);

Test::Registry::Fixtures::create_tenant( $db, { name => 'Clean Studio', slug => 'clean_studio' } );
give_tenant_terms( $db, 'clean_studio', { rate => '0.025' } );

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );
authenticate_as( $t, $alex );

subtest 'a page with nothing missing says every settled charge is accounted for' => sub {
    $t->get_ok('/platform/revenue')->status_is(200)
      ->content_like( qr/Every settled charge is accounted for\./,
          'refunded and refund-pending charges count, so "completed" would understate it' )
      ->content_unlike( qr/Every completed charge/, 'and the old wording is gone' );
};

done_testing;
