#!/usr/bin/env perl
# ABOUTME: Controller test for reopening the attendance register after marks exist.
# ABOUTME: Asserts the page renders and carries each child's previously-marked day, and only that day's.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( join_tenant days_from_now );
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer book_child );

use Registry::DAO::Family;
use Registry::DAO::MagicLinkToken;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );

my $teacher = Test::Registry::Fixtures::create_user( $db, {
    username => 'ms_okoye', name => 'Ms Okoye', user_type => 'staff', email => 'okoye@test.com' } );
my $parent = Test::Registry::Fixtures::create_user( $db, {
    username => 'reg_parent', name => 'Reg Parent', user_type => 'parent', email => 'reg_parent@test.com' } );
join_tenant( $dao, $teacher );

my $session = make_session( $db, teacher_id => $teacher->id, days => [ map { days_from_now($_) } -2 .. -1 ] );
my ( $monday, $tuesday ) = map { $_->{id} } $session->session_days($db)->@*;
my $version = session_offer( $db, $session, policies => { refund => { kind => 'none' }, use => { kind => 'optional_attendance' } } );

my %booking;
for my $name (qw( Ada Bo )) {
    my $child = Registry::DAO::Family->add_child( $db, $parent->id, {
        child_name => $name, birth_date => '2018-01-01', grade => '3',
        medical_info => {}, emergency_contact => { name => 'Reg Parent', phone => '555' },
    } );
    $booking{$name} = book_child( $db, $session, $version, $parent->id, $child->id );
}

my ( undef, $token ) = Registry::DAO::MagicLinkToken->generate( $db, { user_id => $teacher->id, purpose => 'login', expires_in => 24 } );
$t->get_ok("/auth/magic/$token")->status_is(200);
$t->post_ok("/auth/magic/$token/complete")->status_is(302);

# The register Amara already took: mixed marks, so a page that renders one
# blanket mark for everyone fails here too. Tuesday's mark must not show on Monday's.
my %marked = ( Ada => 'present', Bo => 'absent' );
$booking{$_}->mark_day( $db, $monday, $marked{$_}, $teacher->id ) for sort keys %marked;
$booking{Ada}->mark_day( $db, $tuesday, 'absent', $teacher->id );

subtest 'a reload shows the marks' => sub {
    $t->get_ok("/teacher/attendance/$monday")->status_is(200);

    my $dom = $t->tx->res->dom;
    for my $name ( sort keys %marked ) {
        my $row = $dom->at( '[data-entitlement-id="' . $booking{$name}->id . '"]' );
        ok $row, "$name has a row on the reopened register"
            or next;
        my $checked = $row->find('input[checked]');
        is $checked->size, 1, "$name has one mark showing";
        is $checked->first->attr('value'), $marked{$name}, "$name still shows as $marked{$name}";
    }

    $t->get_ok("/teacher/attendance/$tuesday")->status_is(200);
    my $row = $t->tx->res->dom->at( '[data-entitlement-id="' . $booking{Bo}->id . '"]' );
    is $row->find('input[checked]')->size, 0, "Bo has no mark on a day he was not marked";
};

done_testing;
