#!/usr/bin/env perl
# ABOUTME: Two senders of the same email notification row deliver it once: the loser finds it stamped and does nothing.
# ABOUTME: Covers the post-commit window where the drain and the inline send of a just-committed message both hold the row.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use POSIX ();
use Email::Sender::Simple;

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Registry::DAO;
use Registry::DAO::Notification;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $user    = Test::Registry::Fixtures::create_user( $dao, { username => 'so_user', name => 'SO User', email => 'so@test.local' } );

sub unsent () {
    Registry::DAO::Notification->create( $db, { user_id => $user->id, type => 'message_announcement', channel => 'email', subject => 'Once', message => 'm' } );
}
sub events ($n) { $db->query( q{SELECT count(*) FROM registry.metering_events WHERE source_kind = 'notification' AND source_id = ?}, $n->id )->array->[0] }

subtest 'a sender holding a stale copy of an already-sent row sends nothing' => sub {
    my $n     = unsent();
    my $stale = Registry::DAO::Notification->find( $db, { id => $n->id } );    # the drain's copy, read while it was unsent
    Email::Sender::Simple->default_transport->clear_deliveries;
    ok $n->send_email($db), 'the first sender delivers';
    ok !$stale->send_email($db), 'the second finds it stamped and does nothing';
    is scalar Email::Sender::Simple->default_transport->deliveries, 1, 'one delivery';
    is events($n), 1, 'one use recorded';
};

subtest 'two real connections sending the same row: one delivery' => sub {
    my $n = unsent();
    pipe( my $reads, my $writes ) or die "pipe: $!";
    my $pid = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        close $reads;
        my $cdb = Registry::DAO->new( url => $test_db->uri )->db;
        Email::Sender::Simple->default_transport->clear_deliveries;
        Registry::DAO::Notification->find( $cdb, { id => $n->id } )->send_email($cdb);
        print $writes scalar Email::Sender::Simple->default_transport->deliveries;
        close $writes;
        POSIX::_exit(0);
    }
    close $writes;
    my $pdb = Registry::DAO->new( url => $test_db->uri )->db;
    Email::Sender::Simple->default_transport->clear_deliveries;
    Registry::DAO::Notification->find( $pdb, { id => $n->id } )->send_email($pdb);
    my $mine = scalar Email::Sender::Simple->default_transport->deliveries;
    reap($pid);
    my $theirs = do { local $/; readline $reads };
    is $mine + $theirs, 1, 'delivered once between them';
    is events($n), 1, 'one use recorded';
};

done_testing;
