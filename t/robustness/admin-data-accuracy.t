#!/usr/bin/env perl
# ABOUTME: The dashboard's figures against bookings, waitlist entries and payments the test makes itself.
# ABOUTME: Counts follow the booking's state, available seats follow the seats held, and money follows payments less refunds.
use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking refund_of );
use Registry::DAO::AdminDashboard;
use Registry::DAO::WaitlistEntry;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my $FAR     = '2099-01-01T00:00:00Z';

my $session = make_session( $db, capacity => 10, waitlist => { kind => 'queue', offer_hold_hours => 24 } );
my $version = session_offer( $db, $session );

# Five bookings: three in effect, one ended early, one refunded in full.
my @book;
for my $i ( 0 .. 4 ) {
    my ( $p, $c ) = family_with_child($db);
    my ( $e, $pay ) = paid_booking( $db, $session, $version, $p, $c, 30000, ends_at => $FAR );
    push @book, { e => $e, payment => $pay, child => $c };
}
$book[3]{e}->end( $db, 'expired', 'family left' );
refund_of( $db, $book[4]{e}, $book[4]{payment}, 30000 );
$book[4]{e}->end( $db, 'refunded', 'refunded in full' );

my ( $wp, $wc ) = family_with_child($db);
Registry::DAO::WaitlistEntry->join( $db, { resource_id => $session->id, family_member_id => $wc->id, payer_user_id => $wp->id } );

sub the_session () { ( grep { $_->{id} eq $session->id } map { $_->{sessions}->@* } Registry::DAO::AdminDashboard->program_overview($db)->@* )[0] }

subtest 'seats held match the bookings in effect' => sub {
    is the_session()->{held}, 3, 'three of five bookings hold a seat';
    is Registry::DAO::AdminDashboard->get_overview_stats($db)->{active_enrollments}, 3, 'and the tile counts the same three';
};

subtest 'waitlist counts match the entries' => sub {
    is the_session()->{waiting}, 1, 'one child waiting';
    is Registry::DAO::AdminDashboard->get_overview_stats($db)->{waitlist_entries}, 1, 'and the tile counts one';
    is scalar Registry::DAO::AdminDashboard->waitlist($db)->@*, 1, 'and the register lists one';
};

subtest 'available seats = capacity - seats held' => sub {
    my $s = the_session();
    is $s->{capacity} - $s->{held}, 7, 'ten seats less three held';
};

subtest 'status changes are reflected at once' => sub {
    $book[0]{e}->end( $db, 'expired', 'moved away' );
    is the_session()->{held}, 2, 'an ended booking frees its seat (3 -> 2)';
};

subtest 'revenue is what was paid, less what was taken back' => sub {
    my %by = map { $_->{currency} => $_->{cents} } Registry::DAO::AdminDashboard->get_overview_stats($db)->{monthly_revenue}->@*;
    is $by{USD}, 5 * 30000 - 30000, 'five payments of 300.00 less the one refunded in full';
    is_deeply [ map { "$_->{currency} $_->{cents}" } the_session()->{revenue}->@* ], ['USD 120000'], 'and the session says the same';
};

done_testing;
