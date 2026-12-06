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
    my $n1 = $note->( $tdb );
    my $before = $deliveries->();
    ok $n1->send_email($tdb), 'sent';
    is $deliveries->(), $before + 1, 'delivered';
    ok defined $fresh->( $tdb, $n1 )->sent_at, 'sent_at is set';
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

done_testing;
