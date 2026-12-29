#!/usr/bin/env perl
# ABOUTME: A DAO that was made read only stores nothing, and neither does any handle that is got from it.
# ABOUTME: One that was not made so, of the same schema, still writes.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Registry::DAO;

my $test_db = Test::Registry::DB->new;
my $url     = $test_db->uri;
Test::Registry::Fixtures::create_tenant( $test_db->db->db, { name => 'Read Only', slug => 'read_only_t' } );

my $WRITE = q{INSERT INTO locations (name, slug, time_zone) VALUES ('Made', 'made', 'UTC')};
sub refused_ok ( $db, $what ) {
    is eval { $db->query($WRITE); 1 }, undef, "$what does not write";
    like $@, qr/read-only transaction/, 'because it only reads';
    is $db->query('SELECT 1')->array->[0], 1, 'which it still does';
}

my $dao = Registry::DAO->new( url => $url );
is $dao->connect_schema('read_only_t')->db->query($WRITE)->rows, 1, 'a DAO writes, in another schema too';

$dao->read_only;
refused_ok( $dao->db, 'its handle' );
refused_ok( $dao->db->pg->db, 'another connection of the same pool' );
my $other = $dao->connect_schema('read_only_t');
is $other->current_tenant, 'read_only_t', 'another schema';
refused_ok( $other->db,                                   'its handle' );
refused_ok( $dao->schema('read_only_t')->db,              'the one that schema gives' );
refused_ok( $other->connect_schema('registry')->db,       'and one step further' );
is( Registry::DAO->new( url => $url )->query( $WRITE . ' RETURNING slug' )->{slug}, 'made', 'a new DAO writes as before' );

done_testing;
