#!/usr/bin/env perl
# ABOUTME: Pins that MeteringEvent allowance reads sent events and queued mail in one snapshot.
# ABOUTME: An email whose send commits mid-read, held up on the notifications table by a second connection, must be counted once.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::JSON qw( true );
use POSIX ();

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Notification;
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'snap_admin', name => 'Snap Admin', email => 'admin@snap.test', user_type => 'admin' } );
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'snapstudio', slug => 'snapstudio', users => [$admin] } );
my $grant  = accept_solo( $db, $tenant )->{entitlement};
my $schema = sub { Registry::DAO->new( url => $test_db->uri, schema => 'snapstudio' )->db };
my $studio = $schema->();

my $user = Registry::DAO::User->create( $studio, { username => 'snap_u', name => 'U', email => 'u@snap.test', user_type => 'parent' } );
my $note = Registry::DAO::Notification->create( $studio, {
    user_id => $user->id, type => 'message_announcement', channel => 'email', subject => 's', message => 'm' } );
my $labels = { bulk => true };
sub used_now () { Registry::DAO::MeteringEvent->allowance( $studio, $grant, 'email sending', $labels )->{used} }

is used_now(), 1, 'a queued bulk email holds one';

# Hold the notifications table in a second connection, start a read in a child, and while
# it waits let the email "send" in that connection: stamp sent_at and record its event in
# one commit. The email must then count once, as sent or as queued, never as neither.
my $other = $schema->();
my $tx    = $other->begin;
$other->query('LOCK TABLE snapstudio.notifications IN ACCESS EXCLUSIVE MODE');

pipe( my $reads, my $writes ) or die "pipe: $!";
my $pid = fork() // die "fork: $!";
unless ($pid) {
    forget_inherited_handles();
    close $reads;
    my $cdb = $schema->();
    my $a   = Registry::DAO::MeteringEvent->allowance( $cdb, $grant, 'email sending', $labels );
    print $writes $a->{used};
    close $writes;
    POSIX::_exit(0);
}
close $writes;
my $waiting = 0;
for ( 1 .. 100 ) {
    $waiting = $db->query( q{SELECT count(*) FROM pg_stat_activity WHERE wait_event_type = 'Lock' AND datname = current_database()} )->array->[0] and last;
    select undef, undef, undef, 0.1;
}
ok $waiting, 'the read is waiting on the held table';
$other->query( 'UPDATE snapstudio.notifications SET sent_at = now() WHERE id = ?', $note->id );
Registry::DAO::MeteringEvent->record( $other, { meter_key => 'email_sends', resource => 'email sending',
    source_kind => 'notification', source_id => $note->id, labels => { type => 'message_announcement', bulk => true } } );
$tx->commit;
reap($pid);
my $seen = do { local $/; readline $reads };
is $seen, 1, 'the email that sent mid-read counts once';
is used_now(), 1, 'and once it is sent, still once';

done_testing;
