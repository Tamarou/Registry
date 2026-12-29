#!/usr/bin/env perl
# ABOUTME: A run reuses its payment row only while it is pending or processing, so a second submit sends one intent.
# ABOUTME: A refunded, failed, cancelled or part-refunded row is never reused: the next charge is a new row.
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
use Registry::DAO::WorkflowRun;
use Registry::Service::Stripe;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $seller = Test::Registry::Fixtures::platform_seller($db);
$db->query( q{UPDATE registry.tenants SET stripe_charges_enabled = TRUE, stripe_details_submitted = TRUE
               WHERE slug = ?}, $seller );
state_platform_terms( $db, $seller, { rate => '0.025' } );
local $ENV{STRIPE_SECRET_KEY} = 'sk_test_placeholder_not_real';

my $parent = Test::Registry::Fixtures::create_user( $db, { username => 'reuse_parent', name => 'Reuse Parent',
    email => 'reuse_parent@test.example' } );
my $kid = Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => 'Kid', birth_date => '2016-01-01' } );

my $n = 0;
sub charge ( $run, $pay, $is_paid = 0 ) {
    no warnings 'redefine';
    local *Registry::Service::Stripe::create_payment_intent_async =
        sub { $n++; Mojo::Promise->resolve( { id => "pi_reuse_$n", client_secret => 'cs' } ) };
    local *Registry::Service::Stripe::cancel_payment_intent_async = sub ( $s, $id, @ ) { Mojo::Promise->resolve( { id => $id, status => 'canceled' } ) };
    local *Registry::Service::Stripe::retrieve_payment_intent_async = sub ( $s, $id ) {
        Mojo::Promise->resolve( { id => $id, client_secret => 'cs', status => $is_paid ? 'succeeded' : 'requires_payment_method' } ) };
    my $fresh = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } );
    return settle( $fresh->process( $db, $pay, {} ) );
}

sub rows ($run) {
    $db->query( q{SELECT id, status FROM payments WHERE metadata->>'workflow_run_id' = ? ORDER BY created_at}, $run->id )->hashes->to_array;
}

sub started () {
    my $s = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ] );
    my ( $run, $pay ) = held_cart( $dao, $parent->id,
        [ $kid->id, $s->id, session_offer( $db, $s, price_cents => 30000 )->id, 'pay' ] );
    my $out = charge( $run, $pay );
    ok !$out->{errors}, 'the first charge starts a payment' or diag explain $out;
    is scalar rows($run)->@*, 1, 'one payment row';
    return ( $run, $pay );
}

subtest 'a pending or processing row is reused' => sub {
    for my $status (qw( pending processing )) {
        my ( $run, $pay ) = started();
        my $first = rows($run)->[0]{id};
        $db->query( 'UPDATE payments SET status = ? WHERE id = ?', $status, $first );
        my $out = charge( $run, $pay );
        ok !$out->{errors}, "$status: a second submit goes through" or diag explain $out;
        is_deeply [ map { $_->{id} } rows($run)->@* ], [$first], "$status: still the one row";
    }
};

subtest 'a failed or cancelled row is never reused' => sub {
    for my $status (qw( failed cancelled )) {
        my ( $run, $pay ) = started();
        my $first = rows($run)->[0]{id};
        $db->query( 'UPDATE payments SET status = ? WHERE id = ?', $status, $first );
        my $out = charge( $run, $pay );
        my @rows = rows($run)->@*;
        is scalar @rows, 2, "$status: a second row was made";
        isnt $rows[1]{id}, $first, "$status: it is not the old row";
        is +( grep { $_->{id} eq $first } @rows )[0]{status}, $status, "$status: the old row is left as it was";
    }
};

subtest 'a run whose payment was paid and refunded is not charged again' => sub {
    for my $status (qw( refunded partially_refunded refund_pending )) {
        my ( $run, $pay ) = started();
        $db->query( 'UPDATE payments SET status = ? WHERE id = ?', $status, rows($run)->[0]{id} );
        my @warned;
        local $SIG{__WARN__} = sub { push @warned, @_ };
        like charge( $run, $pay, 1 )->{errors}[0], qr/\AYour earlier payment went through, but it does not pay for what is owed now/, "$status: refused";
        like "@warned", qr/is not for what run/, "$status: and logged";
        is_deeply [ map { $_->{status} } rows($run)->@* ], [$status], "$status: with no second row, and the old one as it was";
    }
};

done_testing;
