#!/usr/bin/env perl
# ABOUTME: Tests that each email handed to the transport is one email_sends use, recorded with its sent_at.
# ABOUTME: Pins the ordering: a failed send records nothing, and a failed event write leaves the email unsent and unsent-twice.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Metering qw( events_for );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Notification;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Email::Sender::Simple;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
import_all_workflows($dao);
my $db = $dao->db;

my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'mail_admin', name => 'Mail Admin', email => 'admin@mail.test', user_type => 'admin' } );
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Mail Studio', slug => 'mailstudio', users => [$admin] } );
accept_solo( $dao, $tenant );
my $tdb = $dao->connect_schema('mailstudio')->db;

my $deliveries = sub { scalar Email::Sender::Simple->default_transport->deliveries };
my $n = 0;
my $note = sub ( $d, %o ) {
    $n++;
    my $user = Registry::DAO::User->create( $d,
        { username => "mail_$n", name => "Mail $n", email => "mail_$n\@mail.test", user_type => 'parent' } );
    Registry::DAO::Notification->create( $d, {
        user_id => $user->id, type => 'general', channel => 'email',
        subject => 'Subject', message => 'body', %o,
    } );
};
my $fresh = sub ( $d, $note ) { Registry::DAO::Notification->find( $d, { id => $note->id } ) };

subtest 'a sent email is one email_sends event with its type and bulk label' => sub {
    my $n1 = $note->( $tdb, type => 'message_announcement' );
    ok $n1->send_email($tdb), 'sent';
    my @e = events_for( $db, source_id => $n1->id )->@*;
    is scalar @e, 1, 'one event';
    is $e[0]{meter_key}, 'email_sends', 'on the email_sends meter';
    is $e[0]{source_kind}, 'notification', 'sourced to the notification';
    is_deeply [ @{ $e[0]{labels} }{qw( type bulk )} ], [ 'message_announcement', JSON::PP::true ], 'type and bulk labels';
    my $before = $deliveries->();
    ok !$fresh->( $tdb, $n1 )->send_email($tdb), 'sending again sends nothing';
    is $deliveries->(), $before, 'no second delivery';
    is scalar events_for( $db, source_id => $n1->id )->@*, 1, 'and records nothing';
};

subtest 'a sign-in link counts, but is not bulk' => sub {
    my $n1 = $note->( $tdb, type => 'magic_link_login' );
    ok $n1->send_email($tdb), 'sent';
    my ($e) = events_for( $db, source_id => $n1->id )->@*;
    is $e->{labels}{type}, 'magic_link_login', 'type label';
    is $e->{labels}{bulk}, JSON::PP::false, 'bulk is false';
};

subtest 'with no grant the email is still sent and recorded once' => sub {
    # Solo grants email sending, so the studio that holds no plan is the one with no grant.
    my $bare = Registry::DAO::Tenant->provision( $db, { name => 'Bare Studio', slug => 'barestudio', users => [$admin] } );
    my $bdb  = $dao->connect_schema('barestudio')->db;
    my $n1 = $note->($bdb);
    my $before = $deliveries->();
    ok $n1->send_email($bdb), 'sent';
    is $deliveries->(), $before + 1, 'delivered';
    ok defined $fresh->( $bdb, $n1 )->sent_at, 'sent_at is set';
    my @e = events_for( $db, source_id => $n1->id )->@*;
    is scalar @e, 1, 'one event';
    is $e[0]{reason}, 'no_entitlement', 'recorded with the reason';
    is $e[0]{entitlement_id}, undef, 'against nothing';
};

subtest 'registry mail is recorded against Platform email sending' => sub {
    my $n1 = $note->( $db );
    ok $n1->send_email($db), 'sent';
    my ($e) = events_for( $db, source_id => $n1->id )->@*;
    is $e->{entitlement_id}, '00000000-0000-0000-0004-000000000003', 'the platform entitlement';
    is $e->{reason}, undef, 'with no reason';
};

subtest 'a failed send records nothing' => sub {
    my $n1 = $note->( $tdb );
    $tdb->query( 'DELETE FROM user_profiles WHERE user_id = ?', $n1->user_id );
    my $before = $deliveries->();
    my $warn = '';
    { local $SIG{__WARN__} = sub { $warn .= shift };
      ok !$n1->send_email($tdb), 'returns false'; }
    like $warn, qr/No email found/, 'and says why';
    is $deliveries->(), $before, 'nothing delivered';
    is scalar events_for( $db, source_id => $n1->id )->@*, 0, 'no event';
    ok !defined $fresh->( $tdb, $n1 )->sent_at, 'sent_at unset';
};

subtest 'a failed event write leaves the email unsent and a retry records once' => sub {
    my $n1 = $note->( $tdb );
    my $before = $deliveries->();
    # no tenant has this slug, so record croaks
    $db->query( q{UPDATE registry.tenants SET slug = 'mailstudio_gone' WHERE slug = 'mailstudio'} );
    my $warn = '';
    { local $SIG{__WARN__} = sub { $warn .= shift };
      ok !$n1->send_email($tdb), 'returns false'; }
    $db->query( q{UPDATE registry.tenants SET slug = 'mailstudio' WHERE slug = 'mailstudio_gone'} );
    like $warn, qr/no tenant has the current schema/, 'and says why';
    is $deliveries->(), $before, 'the email was not handed to the transport';
    ok !defined $fresh->( $tdb, $n1 )->sent_at, 'sent_at unset';
    is scalar events_for( $db, source_id => $n1->id )->@*, 0, 'no event';

    # failed_at holds the row for an hour; clear it as the passing hour would
    $tdb->query( 'UPDATE notifications SET failed_at = NULL WHERE id = ?', $n1->id );
    ok $fresh->( $tdb, $n1 )->send_email($tdb), 'the retry sends';
    is $deliveries->(), $before + 1, 'once';
    is scalar events_for( $db, source_id => $n1->id )->@*, 1, 'and records one event';
    ok defined $fresh->( $tdb, $n1 )->sent_at, 'sent_at set';
};

subtest 'a transport refusal rolls back the stamp and the event' => sub {
    my $n1 = $note->( $tdb );
    my $warn = '';
    {
        local $ENV{EMAIL_SENDER_TRANSPORT}       = 'SMTP';
        local $ENV{EMAIL_SENDER_TRANSPORT_host}  = '127.0.0.1';
        local $ENV{EMAIL_SENDER_TRANSPORT_port}  = 1;
        Email::Sender::Simple->reset_default_transport;
        local $SIG{__WARN__} = sub { $warn .= shift };
        ok !$n1->send_email($tdb), 'returns false';
    }
    Email::Sender::Simple->reset_default_transport;
    like $warn, qr/Failed to send email notification/, 'and warns';
    is scalar events_for( $db, source_id => $n1->id )->@*, 0, 'no event';
    my $row = $fresh->( $tdb, $n1 );
    ok !defined $row->sent_at, 'sent_at unset';
    ok defined $row->failed_at, 'failed_at set';
    ok length( $row->failure_reason // '' ), 'failure_reason kept';
};

subtest 'a second sender finds the row already sent and sends nothing' => sub {
    my $n1    = $note->( $tdb );
    my $stale = $fresh->( $tdb, $n1 );    # the drainer selected it before the first send finished
    ok $n1->send_email($tdb), 'the first sender sends';
    my $before = $deliveries->();
    ok !$stale->send_email($tdb), 'the second returns false, as for any already-sent row';
    is $deliveries->(), $before, 'and sends nothing';
    is scalar events_for( $db, source_id => $n1->id )->@*, 1, 'one event';
    ok !defined $fresh->( $tdb, $n1 )->failed_at, 'and it is not marked failed';
};

subtest 'send_email refuses to run inside a caller\'s transaction' => sub {
    my $n1 = $note->( $tdb );
    my $tx = $tdb->begin;
    my $before = $deliveries->();
    eval { $n1->send_email($tdb) };
    like $@, qr/inside a transaction/, 'croaks';
    undef $tx;    # a Mojo::Pg transaction rolls back when it goes
    is $deliveries->(), $before, 'nothing sent';
};

done_testing;
