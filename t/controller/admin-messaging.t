#!/usr/bin/env perl
# ABOUTME: /admin/messaging: a tenant admin sets whom program and session messages reach; anyone else changes nothing.
# ABOUTME: Compose offers the tenant's reach first and lets the sender narrow it for one message, never widen it.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as join_tenant );
use Test::Registry::Connector qw( connector_tenant );
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::Family;
use Registry::DAO::Tenant;
use Registry::DAO::User;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

my $A   = connector_tenant( $dao, 'reacha' );
my $B   = connector_tenant( $dao, 'reachb' );
my %HA  = ( Host => 'reacha.localhost' );
my $adb = Registry::DAO->new( url => $test_db->uri, schema => 'reacha' )->db;

my $student = Registry::DAO::User->create( $db, {
    username => 'reacha_student', name => 'Ana Attendee', user_type => 'student', email => 'reacha_student@connector.test',
} );
join_tenant( $db, $student, 'student', 'reacha' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'reacha', $student->id );

# The student's booking, paid for by the tenant's parent.
my $session = make_session( $adb, name => 'Paid For Week' );
Registry::DAO::Entitlement->grant( $adb, {
    holder_user_id => $student->id, payer_user_id => $A->{parent}->id,
    offer_version_id => session_offer( $adb, $session )->id, payment_plan_id => 'pay',
    starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($adb) )[1],
    resource_id => $session->id, units => 1,
} );

sub as ($user) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}
sub stored ($who = $A) { Registry::DAO::Tenant->find( $db, { id => $who->{tenant}->id } )->message_reach }
sub set_stored ($reach) { $A->{tenant}->set_message_reach( $db, $reach ) }
sub got ($message_id) {
    [ sort map { $_->{recipient_id} } $adb->select( 'message_recipients', 'recipient_id', { message_id => $message_id } )->hashes->each ];
}
sub messages () { $adb->query('SELECT count(*) FROM messages')->array->[0] }

my %json = ( %HA, Accept => 'application/json' );
my %send = ( subject => 'Reach', body => 'Hello', message_type => 'update', scope => 'session', session_id => $session->id, send_now => 1 );

subtest 'admin sees the setting; others are refused' => sub {
    set_stored(undef);
    as( $A->{admin} )->get_ok( '/admin/messaging' => \%HA )->status_is(200)
      ->element_exists('form[action="/admin/messaging"][method="post"]')
      ->element_exists( 'input[type="radio"][name="reach"][value="payers_and_attendees"][checked]', 'the default is chosen' )
      ->element_exists('input[type="radio"][name="reach"][value="payers"]')
      ->element_exists('input[type="radio"][name="reach"][value="attendees"]');
    as( $A->{$_} )->get_ok( '/admin/messaging' => \%HA )->status_is( 403, "$_ is refused" ) for qw( staff parent );
    as($student)->get_ok( '/admin/messaging' => \%HA )->status_is( 403, 'a student is refused' );
};

subtest 'admin changes the setting' => sub {
    my $t = as( $A->{admin} );
    $t->post_ok( '/admin/messaging' => \%HA => form => { reach => 'payers' } )
      ->status_is(302)->header_is( Location => '/admin/messaging' );
    is stored(), 'payers', 'payers is stored';
    is stored($B), undef, "the other tenant's setting is untouched";
    $t->get_ok( '/admin/messaging' => \%HA )->status_is(200)->content_like( qr/saved/i )
      ->element_exists('input[name="reach"][value="payers"][checked]');
    $t->post_ok( '/admin/messaging' => \%HA => form => { reach => 'payers_and_attendees' } )->status_is(302);
    is stored(), 'payers_and_attendees', 'and back to both';
};

subtest 'an unknown setting is refused' => sub {
    set_stored('attendees');
    as( $A->{admin} )->post_ok( '/admin/messaging' => \%HA => form => { reach => 'everyone' } )->status_is(400)
      ->text_like( '.alert-error p' => qr/message reach must be one of/ );
    as( $A->{admin} )->post_ok( '/admin/messaging' => \%HA => form => {} )->status_is( 400, 'and so is none' );
    is stored(), 'attendees', 'the stored setting is unchanged';
};

subtest 'non-admin posts change nothing' => sub {
    set_stored('attendees');
    as( $A->{$_} )->post_ok( '/admin/messaging' => \%HA => form => { reach => 'payers' } )->status_is( 403, "$_: 403" ) for qw( staff parent );
    as($student)->post_ok( '/admin/messaging' => \%HA => form => { reach => 'payers' } )->status_is( 403, 'student: 403' );
    as(undef)->post_ok( '/admin/messaging' => \%HA => form => { reach => 'payers' } )->status_is( 302, 'anonymous: redirected' );
    Test::Mojo::post_ok( as( $A->{admin} ), '/admin/messaging' => \%HA => form => { reach => 'payers' } )
      ->status_is( 403, 'a post without its CSRF token' );
    is stored(), 'attendees', 'the stored setting is unchanged';
};

subtest "the help states each choice's real reach" => sub {
    set_stored(undef);
    my $t = as( $A->{admin} );
    my $help = sub ($choice) {
        $t->tx->res->dom->at(qq{input[name="reach"][value="$choice"]})->parent->at('.item-meta')->all_text;
    };
    $t->get_ok( '/admin/messaging' => \%HA )->status_is(200);
    like $help->('payers_and_attendees'), qr/A child with no account of their own is reached through whoever pays/,
        'both: a child without an account is reached through the payer';
    like $help->('payers'), qr/An attendee someone else pays for receives nothing/, 'payers: such an attendee is not reached';
    like $help->('attendees'), qr/A booking held by someone with no account, such as a young child, reaches nobody: their family is not messaged/,
        'attendees: a holder without an account reaches nobody';
    $t->content_unlike( qr/reached through the family paying/, 'the old claim about every choice is gone' );
    like $help->('attendees'), qr/No current booking would go unreached/, 'no booking here is held without an account';

    my $kid = Registry::DAO::Family->add_child( $adb, $A->{parent}->id, {
        child_name => 'Kit', birth_date => '2018-01-01', grade => '3', medical_info => {}, emergency_contact => { name => 'P', phone => '555' } } );
    my $child_session = make_session( $adb, name => 'Child Week' );
    book_child( $adb, $child_session, session_offer( $adb, $child_session ), $A->{parent}->id, $kid->id );
    $t->get_ok( '/admin/messaging' => \%HA )->status_is(200);
    like $help->('attendees'), qr/1 current booking would reach nobody/, "the child's booking is counted";
    unlike $help->($_), qr/would reach nobody/, "$_ shows no count" for qw( payers_and_attendees payers );
};

subtest 'compose offers the setting and lets the sender narrow it' => sub {
    set_stored(undef);
    my $t = as( $A->{admin} );
    $t->get_ok( '/messages' => \%HA )->status_is(200);
    is_deeply $t->tx->res->dom->find('#compose-form select[name="reach"] option')->map( attr => 'value' )->to_array,
        [qw( payers_and_attendees payers attendees )], "the tenant's reach first, then each narrower one";
    $t->element_exists( 'select[name="reach"] option[value="payers_and_attendees"][selected]', 'chosen by default' );

    $t->post_ok( '/messages' => \%json => form => {%send} )->status_is(200);
    is_deeply got( $t->tx->res->json->{message_id} ), [ sort $A->{parent}->id, $student->id ], 'the default reaches the payer and the attendee';
    $t->post_ok( '/messages' => \%json => form => { %send, reach => 'attendees' } )->status_is(200);
    is_deeply got( $t->tx->res->json->{message_id} ), [ $student->id ], 'narrowed to the attendee';
    $t->post_ok( '/messages' => \%json => form => { %send, reach => 'payers' } )->status_is(200);
    is_deeply got( $t->tx->res->json->{message_id} ), [ $A->{parent}->id ], 'narrowed to the payer';
    $t->get_ok( "/messages/preview_recipients?scope=session&session_id=@{[ $session->id ]}&reach=attendees" => \%HA )
      ->status_is(200)->json_is( '/count' => 1 )->json_is( '/recipients/0/id' => $student->id, 'the preview narrows too' );
};

subtest 'a sender cannot widen the setting' => sub {
    set_stored('payers');
    my $t = as( $A->{admin} );
    $t->get_ok( '/messages' => \%HA )->status_is(200);
    is_deeply $t->tx->res->dom->find('select[name="reach"] option')->map( attr => 'value' )->to_array, ['payers'],
        'a payers tenant offers payers alone';
    my $before = messages();
    for my $reach (qw( attendees payers_and_attendees everyone )) {
        $t->post_ok( '/messages' => \%json => form => { %send, reach => $reach } )->status_is( 400, "$reach is refused" )
          ->json_like( '/error' => qr/not one this tenant allows/ );
        $t->get_ok( "/messages/preview_recipients?scope=session&session_id=@{[ $session->id ]}&reach=$reach" => \%HA )
          ->status_is( 400, "and its preview" );
    }
    is messages(), $before, 'no message was written';
    set_stored(undef);
};

done_testing;
