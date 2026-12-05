#!/usr/bin/env perl
# ABOUTME: The session cart's charge is made in every mode, production and staging included: camp checkout is open.
# ABOUTME: It was closed in production until the camp and after-school milestone landed; the held cart is charged like any other.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Sessions qw( make_session session_offer held_cart );
use Test::Registry::Async qw( settle );
use Mojo::Promise;
use Registry::DAO::FamilyMember;
use Registry::DAO::Tenant;
use Registry::DAO::WorkflowRun;
use Registry::Service::Stripe;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $seller = Test::Registry::Fixtures::platform_seller($db);
Registry::DAO::Tenant->find( $db, { slug => $seller } )
    ->update( $db, { stripe_charges_enabled => 1, stripe_details_submitted => 1 } );
state_platform_terms( $db, $seller, { rate => '0.025' } );
local $ENV{STRIPE_SECRET_KEY} = 'sk_test_placeholder_not_real';

my $parent = Test::Registry::Fixtures::create_user( $db, { username => 'open_parent', name => 'Open Parent',
    email => 'open_parent@test.example' } );
my $kid = Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => 'Kid', birth_date => '2016-01-01' } );

# A cart of one child, held and owing, and its payment step.
sub held () {
    my $s = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ] );
    return held_cart( $dao, $parent->id, [ $kid->id, $s->id, session_offer( $db, $s, price_cents => 30000 )->id, 'pay' ] );
}

# The cart's charge in $mode: the card form is offered, Stripe is asked for an intent, and
# one payment row is written that the run names.
for my $mode (qw( production staging development test )) {
    subtest "the cart charge is made in $mode" => sub {
        my ( $run, $pay ) = held();
        my $intents = 0;
        no warnings 'redefine';
        local *Registry::Service::Stripe::create_payment_intent_async =
            sub { $intents++; Mojo::Promise->resolve( { id => "pi_open_$mode", client_secret => 's' } ) };
        my $out = do { local $ENV{MOJO_MODE} = $mode; settle( $run->process( $db, $pay, {} ) ) };
        ok !$out->{errors}, 'the card form is offered' or diag explain $out;
        is $intents, 1, 'Stripe is asked for one payment intent';
        is $db->query( q{SELECT count(*) FROM payments WHERE metadata->>'workflow_run_id' = ?}, $run->id )->array->[0], 1,
            'one payment row is written';
        ok Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data->{owed_payment_id}, 'and the run names it';
    };
}

done_testing;
