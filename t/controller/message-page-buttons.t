#!/usr/bin/env perl
# ABOUTME: The message pages offer staff no button that does nothing: a draft, a scheduled message and compose.
# ABOUTME: Registry has no route to send, edit or delete a draft, and none to save one.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as join_tenant );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

my $admin = $dao->create( User => { username => 'mpb_admin', name => 'Buttons Admin',
    email => 'mpb_admin@test.local', user_type => 'admin' } );
join_tenant( $dao, $admin );
my $t = Test::Registry::Mojo->new('Registry');
authenticate_as( $t, $admin );

sub message_page (%when) {
    my $id = $db->insert( 'messages', { sender_id => $admin->id, subject => 'Picnic Friday', body => 'Bring food',
        message_type => 'announcement', scope => 'tenant-wide', %when }, { returning => 'id' } )->hash->{id};
    $t->get_ok("/messages/$id")->status_is(200)->text_like( 'article h1' => qr/Picnic Friday/ );
    return $id;
}

sub offers_no_dead_button ($id) {
    $t->element_exists_not('#send-now-btn')->element_exists_not('#delete-btn')
        ->element_exists_not(qq{a[href="/messages/$id/edit"]})
        ->content_unlike(qr/Send Now|Edit Schedule|Delete Draft/);
}

subtest 'a draft offers no send, edit or delete' => sub {
    my $id = message_page();
    $t->content_like( qr/Draft/, 'it is shown as a draft' );
    offers_no_dead_button($id);
};

subtest 'a scheduled message offers no send, edit or delete' => sub {
    my $id = message_page( scheduled_for => \"now() + interval '1 day'" );
    $t->content_like( qr/Scheduled for/, 'it is shown as scheduled' );
    offers_no_dead_button($id);
};

subtest 'compose offers Send Now and no Save Draft' => sub {
    $t->get_ok('/messages')->status_is(200)
        ->element_exists( '#send-now', 'Send Now stays' )
        ->element_exists_not('#save-draft')
        ->content_unlike(qr/Save Draft/);
};

done_testing;
