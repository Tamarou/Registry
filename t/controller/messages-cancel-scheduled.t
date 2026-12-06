#!/usr/bin/env perl
# ABOUTME: Staff cancel a scheduled message from the message list; parents may not, and a sent or cancelled message is a conflict.
# ABOUTME: Posts as the page does, over HTTP, on the registry tenant.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as join_tenant );
use Registry::DAO::Message;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

sub signed_in ( $type, $name ) {
    my $user = $dao->create( User => { username => $name, name => $name, email => "$name\@test.local", user_type => $type, password => 'x' } );
    join_tenant( $dao, $user );
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user );
    return ( $t, $user );
}
my ( $staff, $admin ) = signed_in( admin  => 'mc_admin' );
my ( $parent )        = signed_in( parent => 'mc_parent' );

sub scheduled_message () {
    return $db->insert( 'messages', { sender_id => $admin->id, subject => 'Picnic Friday', body => 'Bring food',
        message_type => 'announcement', scope => 'tenant-wide', scheduled_for => \"now() + interval '1 day'" },
        { returning => 'id' } )->hash->{id};
}
sub cancelled ($id) { defined $db->select( 'messages', 'cancelled_at', { id => $id } )->hash->{cancelled_at} }

subtest 'staff cancel a scheduled message from the message list' => sub {
    my $id = scheduled_message();
    $staff->get_ok('/messages')->status_is(200)
        ->text_like( '#scheduled-messages span:first-of-type' => qr/Picnic Friday/ )
        ->element_exists( qq{form[action="/messages/$id/cancel"] button.btn.btn-danger}, 'a Cancel button' );
    $staff->post_ok("/messages/$id/cancel")->status_is(302);
    ok cancelled($id), 'it is cancelled';
    $staff->get_ok('/messages')->element_exists_not( qq{form[action="/messages/$id/cancel"]}, 'and gone from the list' );
};

subtest 'a parent cannot cancel a message' => sub {
    my $id = scheduled_message();
    $parent->post_ok("/messages/$id/cancel")->status_is(403);
    ok !cancelled($id), 'it is still scheduled';
};

subtest 'cancelling a sent message is a conflict' => sub {
    my $sent = scheduled_message();
    $db->update( 'messages', { sent_at => \'now()' }, { id => $sent } );
    $staff->post_ok("/messages/$sent/cancel")->status_is(409)
        ->content_like(qr/This message has already been sent or cancelled\./);
    my $again = scheduled_message();
    $staff->post_ok("/messages/$again/cancel")->status_is(302);
    $staff->post_ok("/messages/$again/cancel")->status_is(409, 'cancelled twice');
};

done_testing;
