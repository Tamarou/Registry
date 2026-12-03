#!/usr/bin/env perl
# ABOUTME: An offered seat is paid for in the normal session checkout, as a run made for the payer, and nothing is given away unpaid.
# ABOUTME: The entry stays offered until the booking is written, then is accepted; no second payment path exists.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::SessionCheckout qw( started_charge post_succeeded drive );
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::WaitlistEntry;
use Registry::DAO::WorkflowRun;
use Registry::Terms;

local $ENV{STRIPE_SECRET_KEY}             = 'sk_test_offer_to_checkout';
local $ENV{STRIPE_WEBHOOK_SECRET}         = 'whsec_offer_to_checkout';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_offer_to_checkout_connect';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$dao->import_workflows( ['workflows/session-checkout.yml'] );

my $seller = Test::Registry::Fixtures::platform_seller($db);
$db->query( q{UPDATE registry.tenants SET stripe_charges_enabled = TRUE, stripe_details_submitted = TRUE WHERE slug = ?}, $seller );
state_platform_terms( $db, $seller, { rate => '0.025' } );

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub ( $c, $tenant = undef ) { $dao } );
$t->app->log->level('fatal');
my $minion = $t->app->minion;

my $WAIT   = 'Registry::DAO::WaitlistEntry';
my $parent = Test::Registry::Fixtures::create_user( $db, { username => 'co_parent', name => 'CO Parent', email => 'co@test.local' } );
my $filler = Test::Registry::Fixtures::create_user( $db, { username => 'co_filler' } );
my $child  = Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => 'CO Kid', birth_date => '2018-01-01' } );

# A one-seat queue session at $cents with the child waiting, its seat freed and offered.
sub an_offer ($cents) {
    my $s = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 37 ], capacity => 1,
        waitlist => { kind => 'queue', offer_hold_hours => 48 } );
    my $price = session_offer( $db, $s, price_cents => $cents );
    my $booking = Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } );
    $WAIT->join_and_tell( $db, { resource_id => $s->id, family_member_id => $child->id, payer_user_id => $parent->id } );
    $booking->end( $db, 'refunded', 're_co_' . $s->id );
    return ( $s, $price, $WAIT->offer_next( $db, $s->id ) );
}
sub bookings_of_child ($s) {
    $db->query( q{SELECT count(*) FROM entitlements e JOIN entitlement_units u ON u.entitlement_id = e.id
                   WHERE u.resource_id = ? AND e.holder_family_member_id = ?}, $s->id, $child->id )->array->[0];
}

# The offer's cart, chosen, checked out and held: ( $run, $step ).
sub held ( $s, $price, $entry ) {
    my $run  = Registry::DAO::WorkflowRun->find( $db, { id => $entry->workflow_run_id } );
    my $step = sub ($slug) { $run->workflow($db)->get_step( $db, { slug => $slug } ) };
    $run->process( $db, $step->('cart'), { action => 'add_line', family_member_id => $child->id, resource_id => $s->id,
        choice => $price->id . '/pay' } );
    $run->process( $db, $step->('cart'), { action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } );
    $run->process( $db, $step->('hold'), {} );
    return ( $run, $step );
}

subtest 'a priced seat goes to the session checkout' => sub {
    my ( $s, $price, $entry ) = an_offer(5000);
    my $run = Registry::DAO::WorkflowRun->find( $db, { id => $entry->workflow_run_id } );
    is $run->workflow($db)->slug, 'session-checkout', 'the session checkout, not a second payment path';
    is $run->data->{user_id}, $parent->id, 'the run belongs to the payer';
    is_deeply $run->data->{selected_child_ids}, [ $child->id ], 'for the offered child';
    is $run->data->{waitlist_entry_id}, $entry->id, 'and names the offer, so the checkout can close it';
    is $run->latest_step($db)->slug, 'children', 'it waits at the cart';

    my ( $r, $step ) = held( $s, $price, $entry );
    is $r->data->{owed_payment}{amount_cents}, 5000, 'the cart owes the price current now';
    is $db->query( q{SELECT count(*) FROM payments WHERE user_id = ?}, $parent->id )->array->[0], 0, 'nothing is charged by the offer';
    is bookings_of_child($s), 0, 'and no booking exists before anybody has paid';
    is $WAIT->find( $db, { id => $entry->id }, 'id' )->state, 'offered', 'the offer is still open, not accepted';
};

subtest 'the offer closes when the checkout writes the seat' => sub {
    my ( $s, $price, $entry ) = an_offer(5000);
    my ( $run, $step ) = held( $s, $price, $entry );
    my $payment = started_charge( $db, $run, $step->('payment') );
    is $WAIT->find( $db, { id => $entry->id }, 'id' )->state, 'offered', 'a charge started does not close it';
    post_succeeded( $t, $payment, 'acct_platform_test' )->status_is(200);
    drive($minion);

    is bookings_of_child($s), 1, 'the seat is written';
    is $WAIT->find( $db, { id => $entry->id }, 'id' )->state, 'accepted', 'and the offer is closed';
};

done_testing;
