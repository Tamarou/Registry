#!/usr/bin/env perl
# ABOUTME: Morgan can see what families still owe, and that a failed instalment did not unenroll anyone.
# ABOUTME: keep_and_flag is only a policy if the flag is somewhere she looks.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is ok like unlike subtest )];
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Helpers qw(authenticate_as);
use Test::Registry::Helpers qw(join_tenant);
use Registry::DAO::Payment;
use Registry::DAO::AdminDashboard;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking instalment_row );

my $t_db = Test::Registry::DB->new;
my $dao  = $t_db->db;
my $db   = $dao->db;
$ENV{DB_URL} = $t_db->uri;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );

my $admin = $dao->create( User => { username => 'instal_admin_' . $$, user_type => 'admin' } );
join_tenant( $dao, $admin );
authenticate_as( $t, $admin );

# A booking on instalments: what is owed is owed against a booking, so an instalment with none is not listed.
my ( $parent, $child ) = family_with_child( $db, parent_name => 'Dana Owing', child_name => 'Owing Child' );
my $session = make_session( $db );
my $version = session_offer( $db, $session );
my ($booking) = paid_booking( $db, $session, $version, $parent, $child, 10000, plan => 'pay' );

sub add_instalment ( $seq, $status, %opt ) {
    instalment_row( $db, $booking, $parent, $seq, $status, cents => $opt{amount}, due => $opt{due} // '2026-07-01', error => $opt{error} );
}

subtest 'nothing outstanding reads as nothing outstanding' => sub {
    $t->get_ok('/admin/dashboard/outstanding_instalments')
      ->status_is(200)
      ->content_like( qr/Nothing outstanding/i,
          'rather than an empty table an operator has to interpret' );
};

subtest 'what is owed is listed, with the family and the instalment number' => sub {
    add_instalment( 1, 'completed' );
    add_instalment( 2, 'pending', due => '2026-08-01' );
    add_instalment( 3, 'pending', due => '2026-09-01' );

    $t->get_ok('/admin/dashboard/outstanding_instalments')
      ->status_is(200)
      ->content_like( qr/Dana Owing/,        'the family' )
      ->content_like( qr/Owing Child/,       'the child' )
      ->content_like( qr/\Q@{[ $session->name ]}\E/, 'the session' )
      ->content_like( qr/\Q@{[ $parent->email ]}\E/, 'and how to reach them' )
      ->content_like( qr/2 of 3/,            'which payment this is' )
      ->content_like( qr/200\.00 outstanding/, 'and what the total owed is' );

    # The paid one is not listed. An outstanding view that shows settled rows is
    # a ledger, and Morgan is not looking for a ledger.
    $t->content_unlike( qr/1 of 3/, 'the instalment already paid is not listed' );
};

subtest 'a failure says the child is still enrolled' => sub {
    $db->delete( 'payments', { entitlement_id => $booking->id, instalment_seq => { '>', 0 } } );
    add_instalment( 1, 'completed' );
    add_instalment( 2, 'failed', due => '2026-08-01',
        error => 'Your card was declined.' );

    $t->get_ok('/admin/dashboard/outstanding_instalments')
      ->status_is(200)
      ->content_like( qr/Payment failed/i, 'the failure is visible' )
      ->content_like( qr/declined/,        'with the reason' )
      ->content_like( qr/1 need attention/, 'and counted separately from what is merely due' )
      # The sentence that stops a panicked phone call or a double-booked seat.
      ->content_like( qr/Still enrolled/i,
          'and it says the child kept their place' );
};

subtest 'the total is every instalment owed, not only the rows listed' => sub {
    $db->delete( 'payments', { entitlement_id => $booking->id, instalment_seq => { '>', 0 } } );
    my $big = make_session( $db, capacity => 30 );
    my $bigv = session_offer( $db, $big );
    for my $n ( 1 .. 18 ) {    # 54 instalments of 1.00, past the 50 the table lists
        my ( $p, $c ) = family_with_child($db);
        my ($e) = paid_booking( $db, $big, $bigv, $p, $c, 10000, plan => 'pay' );
        instalment_row( $db, $e, $p, $_, 'pending', cents => 100, due => '2098-05-01' ) for 1 .. 3;
    }
    my $uncapped = Registry::DAO::AdminDashboard->outstanding_instalments( $db, limit => 1e6 );
    is scalar @$uncapped, 54, 'fifty-four are owed';
    $t->get_ok('/admin/dashboard/outstanding_instalments')->status_is(200)
      ->content_like( qr/USD 54\.00 outstanding/, 'and the panel totals them all' );
};

subtest 'the count needing attention is every failed instalment, not only the rows listed; overdue ones are not failed' => sub {
    $db->update( 'payments', { status => 'failed' }, { instalment_seq => { '>', 0 } } );
    my ( $lp, $lc ) = family_with_child($db);
    my ($late) = paid_booking( $db, $session, $version, $lp, $lc, 10000, plan => 'pay' );
    instalment_row( $db, $late, $lp, $_, 'pending', cents => 100, due => '2020-01-01' ) for 1 .. 3;    # overdue, not failed
    $t->get_ok('/admin/dashboard/outstanding_instalments')->status_is(200)
      ->content_like( qr/<strong>54 need attention<\/strong>/, 'all fifty-four, not the fifty listed' );
};

$t_db->cleanup_test_database;
