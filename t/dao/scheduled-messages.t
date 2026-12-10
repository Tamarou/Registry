#!/usr/bin/env perl
# ABOUTME: Scheduled messages are sent once by send_due_scheduled, claim-first in one transaction, and can be cancelled until then.
# ABOUTME: Pins that cancel releases allowance, that a sent message cannot be cancelled, that cancel and send race to one winner, and no double count.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental 'defer';
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Mojo::JSON qw( true );
use POSIX ();
use Email::Sender::Simple;

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Message;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'sm_admin', name => 'SM Admin', email => 'admin@sm.test', user_type => 'admin' } );
my $SLUG   = 'sched_studio';
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Sched Studio', slug => $SLUG, users => [$admin] } );
my $grant  = accept_solo( $db, $tenant )->{entitlement};
my $studio = $dao->connect_schema($SLUG)->db;
Registry::DAO::MeteringEvent->record( $studio, {
    meter_key => 'email_sends', resource => 'email sending', source_kind => 'notification',
    source_id => $db->query('SELECT gen_random_uuid()')->array->[0],
    labels => { type => 'message_announcement', bulk => true } } ) for 1 .. 150;

my $users = 0;
sub remaining () { Registry::DAO::MeteringEvent->remaining( $studio, $grant, 'email sending', { bulk => true } ) }

# A scheduled announcement to $o{recipients} new parents, due at $o{at} (a SQL interval from now).
sub schedule_message (%o) {
    my $m = $studio->insert( 'messages', { sender_id => $admin->id, subject => 'Hello', body => 'Body',
        message_type => 'announcement', scope => 'tenant-wide', scheduled_for => \"now() + interval '$o{at}'" },
        { returning => 'id' } )->hash->{id};
    for ( 1 .. $o{recipients} ) {
        my $u = Registry::DAO::User->create( $studio, { username => 'sm_u' . ++$users, name => 'U', email => "sm$users\@sm.test", user_type => 'parent' } );
        $studio->insert( 'message_recipients', { message_id => $m, recipient_id => $u->id } );
    }
    return Registry::DAO::Message->find( $studio, { id => $m } );
}
sub reload ($m) { Registry::DAO::Message->find( $studio, { id => $m->id } ) }
sub email_notifications_for ($m) {
    $studio->query( q{SELECT count(*) FROM notifications WHERE channel = 'email' AND metadata->>'message_id' = ?}, $m->id )->array->[0];
}
sub age_schedule ( $m, $interval ) { $studio->query( "UPDATE messages SET scheduled_for = now() - interval '$interval' WHERE id = ?", $m->id ) }
sub deliveries () { scalar Email::Sender::Simple->default_transport->deliveries }

is remaining(), 50, 'setup: 150 of 200 bulk emails used';

subtest 'a due scheduled message is sent once' => sub {
    my $m = schedule_message( recipients => 3, at => '1 hour' );
    age_schedule( $m, '1 minute' );
    Email::Sender::Simple->default_transport->clear_deliveries;
    is_deeply Registry::DAO::Message->send_due_scheduled($studio), { sent => 1, held => 0 };
    ok defined reload($m)->sent_at, 'it is marked sent';
    is email_notifications_for($m), 3, 'with an email notification each';
    is deliveries(), 3, 'and the email went out';
    is_deeply Registry::DAO::Message->send_due_scheduled($studio), { sent => 0, held => 0 }, 'not sent twice';
    is email_notifications_for($m), 3, 'and nothing more was made';
};

subtest 'a message not yet due is left' => sub {
    my $m = schedule_message( recipients => 2, at => '1 hour' );
    is_deeply Registry::DAO::Message->send_due_scheduled($studio), { sent => 0, held => 0 };
    ok !defined reload($m)->sent_at, 'still unsent';
    is email_notifications_for($m), 0, 'with no notifications';
    $m->cancel($studio);
};

subtest 'cancelling releases its allowance and it is never sent' => sub {
    my $before = remaining();
    my $m = schedule_message( recipients => 7, at => '1 hour' );
    is remaining(), $before - 7, 'its recipients hold allowance';
    ok $m->cancel($studio), 'cancelled';
    is remaining(), $before, 'and release it';
    ok !$m->cancel($studio), 'a second cancel changes nothing';
    age_schedule( $m, '2 hours' );
    is_deeply Registry::DAO::Message->send_due_scheduled($studio), { sent => 0, held => 0 };
    is email_notifications_for($m), 0, 'nothing was made for it';
};

subtest 'sending claims first: pending never counts a message twice' => sub {
    my $m = schedule_message( recipients => 4, at => '1 hour' );
    age_schedule( $m, '1 minute' );
    my $before = remaining();
    # send_notifications writes the rows inside the claim's transaction; a trigger on the real
    # notifications table looks from inside that transaction at each row it writes: is the claim
    # made by this same transaction, and does the message no longer count as scheduled-unsent?
    $studio->query( <<~'SQL' );
        CREATE TABLE sm_seen ( same_tx boolean, claimed boolean, scheduled_unsent bigint );
        CREATE FUNCTION sm_look() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
            INSERT INTO sm_seen
            SELECT m.xmin::text = txid_current()::text, m.sent_at IS NOT NULL,
                   (SELECT count(*) FROM message_recipients mr JOIN messages s ON s.id = mr.message_id
                     WHERE s.id = m.id AND s.sent_at IS NULL)
              FROM messages m WHERE m.id::text = NEW.metadata->>'message_id' AND NEW.channel = 'email';
            RETURN NEW;
        END $$;
        CREATE TRIGGER sm_look AFTER INSERT ON notifications FOR EACH ROW EXECUTE FUNCTION sm_look();
        SQL
    defer { $studio->query('DROP TRIGGER IF EXISTS sm_look ON notifications; DROP FUNCTION IF EXISTS sm_look(); DROP TABLE IF EXISTS sm_seen') }
    ok $m->send_scheduled_message($studio), 'sent';
    my $seen = $studio->query('SELECT same_tx, claimed, scheduled_unsent FROM sm_seen')->hashes->to_array;
    is scalar @$seen, 4, 'each of the 4 email rows was looked at as it was written';
    is_deeply [ grep { !$_->{same_tx} || !$_->{claimed} || $_->{scheduled_unsent} } @$seen ], [],
        'inside the transaction the claim is already made, so the message holds its 4 once, not 8';
    is remaining(), $before, 'and after it, as 4 queued rows now sent';
};

subtest 'a failure before commit leaves the message unsent and unmarked' => sub {
    my $m = schedule_message( recipients => 2, at => '1 hour' );
    age_schedule( $m, '1 minute' );
    # The notification rows are written for real; the table refuses the first one.
    $studio->query( <<~'SQL' );
        CREATE FUNCTION sm_refuse() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN RAISE EXCEPTION 'boom'; END $$;
        CREATE TRIGGER sm_refuse BEFORE INSERT ON notifications FOR EACH ROW EXECUTE FUNCTION sm_refuse();
        SQL
    defer { $studio->query('DROP TRIGGER IF EXISTS sm_refuse ON notifications; DROP FUNCTION IF EXISTS sm_refuse()') }
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    ok !$m->send_scheduled_message($studio), 'returns 0';
    like "@warned", qr/boom/, 'and says why';
    ok !defined reload($m)->sent_at, 'sent_at is still unset, so the next run tries again';
};

subtest 'a sent message cannot be cancelled' => sub {
    my $sent = schedule_message( recipients => 1, at => '1 hour' );
    age_schedule( $sent, '1 minute' );
    ok $sent->send_scheduled_message($studio), 'sent';
    ok !reload($sent)->cancel($studio), 'cancel returns 0';
    throws_ok { $studio->update( 'messages', { cancelled_at => \'now()' }, { id => $sent->id } ) }
        qr/messages_cancel_only_scheduled/, 'and the table refuses cancelled_at on it';
    my $unscheduled = $studio->insert( 'messages', { sender_id => $admin->id, subject => 's', body => 'b',
        message_type => 'announcement', scope => 'tenant-wide' }, { returning => 'id' } )->hash->{id};
    throws_ok { $studio->update( 'messages', { cancelled_at => \'now()' }, { id => $unscheduled } ) }
        qr/messages_cancel_only_scheduled/, 'nor on an unscheduled one';
};

# Two real connections: the child cancels while the parent sends, or the other way, and one wins.
subtest 'cancel and send racing: exactly one wins' => sub {
    my $uri = $test_db->uri;
    my $m   = schedule_message( recipients => 2, at => '1 hour' );
    age_schedule( $m, '1 minute' );
    my $id = $m->id;
    pipe( my $reads, my $writes ) or die "pipe: $!";
    my $pid = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        close $reads;
        my $cdb  = Registry::DAO->new( url => $uri, schema => $SLUG )->db;
        my $msg  = Registry::DAO::Message->find( $cdb, { id => $id } );
        print $writes ( $msg->cancel($cdb) ? 'cancelled' : 'not cancelled' );
        close $writes;
        POSIX::_exit(0);
    }
    close $writes;
    my $sdb  = Registry::DAO->new( url => $uri, schema => $SLUG )->db;
    my $sent = Registry::DAO::Message->find( $sdb, { id => $id } )->send_scheduled_message($sdb);
    reap($pid);
    my $theirs = do { local $/; readline $reads };
    is_deeply [ sort $sent ? 'sent' : 'not sent', $theirs ],
        $sent ? [ 'not cancelled', 'sent' ] : [ 'cancelled', 'not sent' ], 'one of them won';
    my $row = reload($m);
    is( ( defined $row->sent_at ? 1 : 0 ) + ( defined $row->cancelled_at ? 1 : 0 ), 1, 'the message is sent or cancelled, never both' );
    is email_notifications_for($m), ( $sent ? 2 : 0 ), 'and notifications exist only if it was sent';
};

done_testing;
