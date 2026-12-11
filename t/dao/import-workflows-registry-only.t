#!/usr/bin/env perl
# ABOUTME: workflow import writes registry's workflows only; a tenant schema is refused and left untouched.
# ABOUTME: Tenants get platform workflows by accepting the platform offer, never by importing YAML.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
Registry::DAO::Tenant->create( $db, { name => 'Studio One', slug => 'studio_one' } );
$db->query( 'SELECT clone_schema(dest_schema => ?)', 'studio_one' );
$db->query('SET search_path = registry, public');

my $tenant_dao = $dao->connect_schema('studio_one');
my $before     = $tenant_dao->db->query('SELECT count(*) FROM workflows')->array->[0];

eval { $tenant_dao->import_workflows( ['workflows/tenant-signup.yml'] ) };
like $@, qr/registry only.*platform offer/s, 'a tenant import is refused, pointing at the platform offer';
is $tenant_dao->db->query('SELECT count(*) FROM workflows')->array->[0], $before, 'and writes nothing';

is $dao->import_workflows( ['workflows/tenant-signup.yml'] ) =~ /Imported workflow/ ? 1 : 0, 1, 'registry still imports';

done_testing;
