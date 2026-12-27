#!/usr/bin/env perl
# ABOUTME: Playwright test helper that gives the tenant SCHEMA the page editor, which no offer gives a tenant yet.
# ABOUTME: Prints the tenant's slug as JSON.
use 5.42.0;
use warnings;

use lib qw(lib t/lib);

use Mojo::JSON qw(encode_json);
use Registry::DAO;
use Registry::DAO::Tenant;
use Test::Registry::PageEditor qw(give_page_editor);

my $db_url = $ENV{DB_URL} or die "DB_URL environment variable must be set\n";
my $slug   = $ENV{SCHEMA} or die "SCHEMA (the tenant's slug) environment variable must be set\n";

my $dao    = Registry::DAO->new( url => $db_url, schema => 'registry' );
my $tenant = Registry::DAO::Tenant->find( $dao->db, { slug => $slug } ) or die "no tenant $slug\n";
give_page_editor( $dao, $tenant );

say encode_json( { slug => $slug } );
