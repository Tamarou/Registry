#!/usr/bin/env perl
# ABOUTME: A transaction claiming several resources locks them in id order, so opposite orders never deadlock.
# ABOUTME: Two real connections ask for the same two resources in opposite orders, many times over.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::DB;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use POSIX ();

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

Registry::DAO::Tenant->create( $db, { name => 'Lock House', slug => 'lock_house' } );
$db->query( 'SELECT clone_schema(dest_schema => ?)', 'lock_house' );
my $studio = Registry::DAO->new( url => $dao->url, schema => 'lock_house' )->db;

my @ids = map { Registry::DAO::Resource->create( $studio, { name => "Room $_", kind => 'finite', capacity => 2 } )->id } 1 .. 3;

subtest 'locked_in_order locks each resource once, in id order' => sub {
    my $tx   = $studio->begin;
    my $held = Registry::DAO::Resource->locked_in_order( $studio, reverse @ids, $ids[0] );
    is_deeply [ sort keys %$held ], [ sort @ids ], 'every resource asked for, once';
    is $held->{ $ids[1] }->name, 'Room 2', 'each a resource row';
    $tx->commit;
};

# Each side locks the same resources, one in each order, again and again.
sub hammer ( $handle, @order ) {
    for ( 1 .. 150 ) {
        my $tx = $handle->begin;
        Registry::DAO::Resource->locked_in_order( $handle, @order );
        $tx->commit;
    }
}

subtest 'opposite orders from two connections never deadlock' => sub {
    my $uri = $test_db->uri;
    pipe( my $child_reads, my $parent_writes ) or die "pipe: $!";
    my $pid = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        close $parent_writes;
        readline $child_reads;
        my $bdb = Registry::DAO->new( url => $uri, schema => 'lock_house' )->db;
        my $ok  = eval { hammer( $bdb, reverse @ids ); 1 };
        print STDERR "second connection failed: $@" unless $ok;
        POSIX::_exit( $ok ? 0 : 1 );
    }
    close $child_reads;
    my $adb = Registry::DAO->new( url => $uri, schema => 'lock_house' )->db;
    print $parent_writes "go\n";
    $parent_writes->flush;
    my $ok = eval { hammer( $adb, @ids ); 1 };
    diag $@ unless $ok;
    ok $ok, 'the first connection finished';
    reap($pid);
    is $? >> 8, 0, 'and so did the second, in the opposite order';
};

done_testing;
