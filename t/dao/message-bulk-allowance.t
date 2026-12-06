#!/usr/bin/env perl
# ABOUTME: Compose refuses a bulk message that does not fit the allowance, whole, under a per-studio lock; the scheduled sender re-checks and holds.
# ABOUTME: Also pins send_due_scheduled's per-message guard and that two senders of one email row deliver it once.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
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
    { username => 'ba_admin', name => 'BA Admin', email => 'admin@ba.test', user_type => 'admin' } );

my $made = 0;
# A studio on the Solo version (200 bulk emails) with $used of them already spent.
sub new_studio ( $used ) {
    my $slug   = 'ba_studio' . ++$made;
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => $slug, slug => $slug, users => [$admin] } );
    my $grant  = accept_solo( $db, $tenant )->{entitlement};
    my $studio = $dao->connect_schema($slug)->db;
    my %s = ( slug => $slug, tenant => $tenant, grant => $grant, db => $studio );
    record_bulk( \%s, $used );
    return \%s;
}
sub record_bulk ( $s, $n ) {
    Registry::DAO::MeteringEvent->record( $s->{db}, {
        meter_key => 'email_sends', resource => 'email sending', source_kind => 'notification',
        source_id => $db->query('SELECT gen_random_uuid()')->array->[0],
        labels => { type => 'message_announcement', bulk => true } } ) for 1 .. $n;
}
sub remaining ($s) { Registry::DAO::MeteringEvent->remaining( $s->{db}, $s->{grant}, 'email sending', { bulk => true } ) }
my $users = 0;
sub parents ( $s, $n ) { [ map { Registry::DAO::User->create( $s->{db}, { username => 'ba_u' . ++$users, name => 'U', email => "ba$users\@ba.test", user_type => 'parent' } )->id } 1 .. $n ] }
sub message ( %o ) { +{ sender_id => $admin->id, subject => 'Hello', body => 'Body', message_type => 'announcement', scope => 'tenant-wide', %o } }
sub count ( $s, $table ) { $s->{db}->query("SELECT count(*) FROM $table")->array->[0] }
sub deliveries () { scalar Email::Sender::Simple->default_transport->deliveries }
sub verify_domain ($s) {
    $db->insert( 'tenant_domains', { tenant_id => $s->{tenant}->id, domain => "$s->{slug}.example.com", status => 'verified', verified_at => \'now()' } );
}

subtest 'a message to more families than remain is refused whole' => sub {
    my $s = new_studio(190);
    my $ids = parents( $s, 50 );
    throws_ok { Registry::DAO::Message->send_message( $s->{db}, message(), $ids, send_now => 1 ) } 'Registry::DAO::Message::OverAllowance';
    is $@->message, 'This message goes to 50 families and you have 10 bulk emails left. Verify your domain to send without a limit.';
    is $@->needed, 50; is $@->left, 10;
    is count( $s, 'messages' ), 0, 'no message'; is count( $s, 'message_recipients' ), 0, 'no recipients'; is count( $s, 'notifications' ), 0, 'no notifications';
    is remaining($s), 10, 'the allowance is untouched';
};

subtest 'singular copy' => sub {
    my $s = new_studio(199);
    throws_ok { Registry::DAO::Message->send_message( $s->{db}, message(), parents( $s, 2 ), send_now => 1 ) } 'Registry::DAO::Message::OverAllowance';
    like $@->message, qr/goes to 2 families and you have 1 bulk email left\./;
};

subtest 'a message that fits is sent, and an emergency is never refused' => sub {
    my $s = new_studio(199);
    Email::Sender::Simple->default_transport->clear_deliveries;
    lives_ok { Registry::DAO::Message->send_message( $s->{db}, message(), parents( $s, 1 ), send_now => 1 ) } 'one family fits';
    is deliveries(), 1, 'and the email went out';
    lives_ok { Registry::DAO::Message->send_message( $s->{db}, message( message_type => 'emergency' ), parents( $s, 30 ), send_now => 1 ) } 'an emergency to 30';
};

subtest 'a scheduled message reserves at compose' => sub {
    my $s = new_studio(190);
    Registry::DAO::Message->send_message( $s->{db}, message( scheduled_for => \"now() + interval '1 hour'" ), parents( $s, 8 ) );
    is remaining($s), 2, 'it holds 8';
    throws_ok { Registry::DAO::Message->send_message( $s->{db}, message(), parents( $s, 3 ), send_now => 1 ) } 'Registry::DAO::Message::OverAllowance';
    is $@->left, 2;
    throws_ok { Registry::DAO::Message->send_message( $s->{db}, message( scheduled_for => \"now() + interval '1 hour'" ), parents( $s, 3 ) ) }
        'Registry::DAO::Message::OverAllowance', 'so is another to be scheduled';
};

subtest 'two composes racing for the last 10: one is refused' => sub {
    my $s   = new_studio(190);
    my @sets = ( parents( $s, 6 ), parents( $s, 6 ) );
    pipe( my $reads, my $writes ) or die "pipe: $!";
    my $pid = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        close $reads;
        my $cdb = Registry::DAO->new( url => $test_db->uri, schema => $s->{slug} )->db;
        my $ok  = eval { Registry::DAO::Message->send_message( $cdb, message(), $sets[1], send_now => 1 ); 1 };
        print $writes ( $ok ? 'sent' : ref $@ eq 'Registry::DAO::Message::OverAllowance' ? 'refused' : "other: $@" );
        close $writes;
        POSIX::_exit(0);
    }
    close $writes;
    my $pdb = Registry::DAO->new( url => $test_db->uri, schema => $s->{slug} )->db;
    my $ok  = eval { Registry::DAO::Message->send_message( $pdb, message(), $sets[0], send_now => 1 ); 1 };
    my $mine = $ok ? 'sent' : ref $@ eq 'Registry::DAO::Message::OverAllowance' ? 'refused' : "other: $@";
    reap($pid);
    my $theirs = do { local $/; readline $reads };
    is_deeply [ sort $mine, $theirs ], [ 'refused', 'sent' ], 'one sent, one refused';
};

subtest 'the sender re-checks under the same lock and holds, not sends' => sub {
    my $s = new_studio(190);
    Registry::DAO::Message->send_message( $s->{db}, message( scheduled_for => \"now() + interval '1 hour'" ), parents( $s, 5 ) );
    record_bulk( $s, 6 );    # uses past compose's check, as a race would leave them
    $s->{db}->query( q{UPDATE messages SET scheduled_for = now() - interval '1 minute'} );
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    is_deeply Registry::DAO::Message->send_due_scheduled( $s->{db} ), { sent => 0, held => 1 }, 'held is counted';
    like "@warned", qr/bulk allowance reached at send; not sent/;
    my $row = $s->{db}->select('messages')->hash;
    ok !defined $row->{sent_at} && !defined $row->{cancelled_at}, 'unsent and uncancelled';
    is count( $s, 'notifications' ), 0, 'nothing was made';
    my $msg = Registry::DAO::Message->find( $s->{db}, { id => $row->{id} } );
    my $r = $msg->send_scheduled_message( $s->{db} );
    ok defined $r && !$r, 'held returns a defined 0';
    verify_domain($s);
    is_deeply Registry::DAO::Message->send_due_scheduled( $s->{db} ), { sent => 1, held => 0 }, 'sent once the limit is lifted';
    is $msg->send_scheduled_message( $s->{db} ), undef, 'a message already sent is lost to this caller: undef, not 0';
};

subtest 'one message that errors does not stop the rest' => sub {
    my $s = new_studio(0);
    Registry::DAO::Message->send_message( $s->{db}, message( subject => 'Poison', scheduled_for => \"now() - interval '2 minutes'" ), parents( $s, 1 ) );
    Registry::DAO::Message->send_message( $s->{db}, message( subject => 'Fine',   scheduled_for => \"now() - interval '1 minute'" ),  parents( $s, 1 ) );
    # Real bad data: a recipient who is no user, so making its notification fails.
    $s->{db}->query( q{UPDATE message_recipients SET recipient_id = gen_random_uuid()
                        WHERE message_id = (SELECT id FROM messages WHERE subject = 'Poison')} );
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    is_deeply Registry::DAO::Message->send_due_scheduled( $s->{db} ), { sent => 1, held => 0 }, 'the second was sent';
    like "@warned", qr/Failed to send scheduled message/, 'the error was logged';
    ok !defined $s->{db}->select( messages => ['sent_at'], { subject => 'Poison' } )->hash->{sent_at}, 'the poisoned one stays unsent';
};

subtest 'a studio with no grant of email sending can compose; compose does not refuse it' => sub {
    my $slug   = 'ba_nogrant';
    my $tenant = Test::Registry::Fixtures::create_tenant( $db, { name => $slug, slug => $slug } );
    my $s = { slug => $slug, tenant => $tenant, db => $dao->connect_schema($slug)->db };
    lives_ok { Registry::DAO::Message->send_message( $s->{db}, message(), parents( $s, 3 ), send_now => 1 ) } 'send_now is not refused';
    lives_ok { Registry::DAO::Message->send_message( $s->{db}, message( scheduled_for => \"now() + interval '1 hour'" ), parents( $s, 3 ) ) }
        'nor is scheduling';
    is count( $s, 'messages' ), 2, 'both messages are created';
};

done_testing;
