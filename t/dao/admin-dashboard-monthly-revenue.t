#!/usr/bin/env perl
# ABOUTME: Monthly Revenue reports what the tenant kept: the settled payments of bookings, net of refunds and lost disputes.
# ABOUTME: A partial refund must reduce the tile by what went back, not remove the booking; money never captured is not revenue.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking refund_of );
use Registry::DAO::AdminDashboard;
use Registry::DAO::Payment;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my $session = make_session( $db, capacity => 20 );
my $version = session_offer( $db, $session );

sub booking ($cents) {
    my ( $p, $c ) = family_with_child($db);
    return paid_booking( $db, $session, $version, $p, $c, $cents, ends_at => '2099-01-01T00:00:00Z' );
}

sub tile () {
    my ($usd) = grep { $_->{currency} eq 'USD' } Registry::DAO::AdminDashboard->get_overview_stats($db)->{monthly_revenue}->@*;
    return $usd ? $usd->{cents} : 0;
}

subtest 'a settled booking counts in full' => sub {
    booking(5000);
    is tile(), 5000, 'the whole charge';
};

# Settled partial refunds are recorded against the booking; the booking still stands.
subtest 'a settled partial refund costs the tile what went back' => sub {
    my ( $e, $payment ) = booking(20000);
    refund_of( $db, $e, $payment, 5000 );
    is tile(), 5000 + 15000, '$50 + ($200 - $50 refunded)';
};

subtest 'a fully refunded booking contributes nothing, and does not go negative' => sub {
    my ( $e, $payment ) = booking(10000);
    refund_of( $db, $e, $payment, 10000 );
    is tile(), 20000, 'unchanged';
};

# Money that was never captured is not revenue.
subtest 'uncaptured payments are not counted' => sub {
    for my $status (qw( pending processing failed )) {
        my ( $e, $payment ) = booking(99999);
        $db->update( 'payments', { status => $status }, { id => $payment->id } );
    }
    is tile(), 20000, 'pending, processing and failed are all excluded';
};

# A payment with no booking behind it has no place or zone to count in.
subtest 'a payment with no booking is not counted' => sub {
    my ( $p ) = family_with_child($db);
    Registry::DAO::Payment->create( $db, { user_id => $p->id, amount_cents => 77777, status => 'completed', metadata => {} } );
    is tile(), 20000, 'unchanged';
};

done_testing;
