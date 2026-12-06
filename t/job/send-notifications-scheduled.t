#!/usr/bin/env perl
# ABOUTME: The send_notifications run sends due scheduled messages in every tenant before it drains the queue.
# ABOUTME: Real Minion on real Postgres: two studios each have a due message, one a cancelled one; the run's result counts what was sent.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Fixtures;
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $t       = Test::Registry::Mojo->new('Registry');
my $app     = $t->app;
$app->log->level('fatal');

my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'sn_admin', name => 'SN Admin', email => 'admin@sn.test', user_type => 'admin' } );

my $n = 0;
# A scheduled announcement to one parent in $studio, due a minute ago.
sub due_message ( $studio, %o ) {
    my $parent = Registry::DAO::User->create( $studio, { username => 'sn_p' . ++$n, name => 'P', email => "snp$n\@sn.test", user_type => 'parent' } );
    my $id = $studio->insert( 'messages', { sender_id => $admin->id, subject => 'Due', body => 'b', message_type => 'announcement',
        scope => 'tenant-wide', scheduled_for => \"now() - interval '1 minute'" }, { returning => 'id' } )->hash->{id};
    $studio->insert( 'message_recipients', { message_id => $id, recipient_id => $parent->id } );
    $studio->update( 'messages', { cancelled_at => \'now()' }, { id => $id } ) if $o{cancelled};
    return $id;
}

my %studio;
for my $slug (qw( sn_one sn_two )) {
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => $slug, slug => $slug, users => [$admin] } );
    accept_solo( $db, $tenant );
    $studio{$slug} = $dao->connect_schema($slug)->db;
}
my %made = ( one => due_message( $studio{sn_one} ), two => due_message( $studio{sn_two} ) );
my $skipped = due_message( $studio{sn_two}, cancelled => 1 );

subtest 'the send_notifications run sends due scheduled messages in every tenant' => sub {
    my $id = $app->minion->enqueue('send_notifications');
    $app->minion->perform_jobs_in_foreground( { id => $id } );
    my $r = $app->minion->job($id)->info->{result};
    is $r->{scheduled_sent}, 2, 'two messages were sent across the studios';
    is $r->{scheduled_held}, 0, 'none held';
    for my $slug ( keys %studio ) {
        my $db = $studio{$slug};
        is $db->query( q{SELECT count(*) FROM notifications WHERE channel = 'email' AND subject = 'Due'} )->array->[0],
            1, "$slug has the notification for its due message, not its cancelled one";
    }
    ok !defined $studio{sn_two}->select( 'messages', 'sent_at', { id => $skipped } )->hash->{sent_at}, 'the cancelled message was not sent';
};

done_testing;
