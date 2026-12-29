#!/usr/bin/env perl
# ABOUTME: A payment that comes after its seats were let go is booked or refunded, once, whenever it comes and however the hold then is.
# ABOUTME: Real pages, runs and webhooks over HTTP; only Stripe is a fake one, on a port of this machine.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::PaymentPages;
use Test::Registry::SessionCheckout qw( drive post_succeeded );

# The seats lapse under an open card form and the payer presses Pay. This is when the money comes, and how the hold then is.
my %MOMENT = (
    'the cancel fails and the old form is paid' => sub ( $c, $intent ) {
        $stripe->set( down => 'cancel' );
        press($c);
        $stripe->set( down => '', intent => $intent, status => 'succeeded' );
    },
    'the form is paid while the cancel runs' => sub ( $c, $intent ) {
        $stripe->set( slow => 'cancel', slow_for => 1 );
        together( pressing($c), in_a_moment( sub { $stripe->set( intent => $intent, status => 'succeeded' ) } ) );
        $stripe->set( slow => '' );
    },
    'the hold was released before' => sub ( $c, $intent ) {
        $db->query( q{UPDATE holds SET state = 'released' WHERE workflow_run_id = ?}, $c->{run}->id );
        $stripe->set( intent => $intent, status => 'succeeded' );
    },
    'the hold is gone' => sub ( $c, $intent ) {
        $db->query( 'DELETE FROM holds WHERE workflow_run_id = ?', $c->{run}->id );
        $stripe->set( intent => $intent, status => 'succeeded' );
    },
);
for my $kind ( [ 'a cart', \&cart, 15000 ], [ 'a booking', \&booking, 3000 ] ) {
    my ( $what, $make, $cents ) = @$kind;
    for my $moment ( sort keys %MOMENT ) {
        subtest "$what: the seats lapsed, and $moment" => sub {
            for my $way ( [ 0, 'press' ], [ 0, 'webhook' ], [ 1, 'press' ], [ 1, 'webhook' ] ) {
                my ( $is_full, $first ) = @$way;
                my $c      = $make->();
                my $intent = started($c);
                lapse($c);
                fill($c) if $is_full;
                $MOMENT{$moment}->( $c, $intent );
                my $webhook = sub { post_succeeded( $t, ( payments_of($c) )[0], $account )->status_is(200); drive($minion) };
                $first eq 'press' ? press($c) : $webhook->();
                $is_full ? refunded_once( $c, $cents ) : booked_once($c);
                $webhook->();
                $is_full ? refunded_once( $c, $cents ) : booked_once($c);
                is $db->query( q{SELECT count(*) FROM holds WHERE workflow_run_id = ? AND state = 'held'}, $c->{run}->id )->array->[0], 0, 'and no seat stays held';
            }
        };
    }
}

done_testing;
