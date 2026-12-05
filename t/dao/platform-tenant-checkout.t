#!/usr/bin/env perl
# ABOUTME: The session cart's payment step treats the platform tenant (slug registry) as a seller like any other.
# ABOUTME: Ready, it is not refused; not ready, it is; a seller slug naming no tenant is refused and records nothing.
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
my $db      = $dao->db;    # the registry schema: the platform tenant's own

Test::Registry::Fixtures::platform_seller($db);
state_platform_terms( $db, 'registry', { rate => 0 } );
local $ENV{STRIPE_SECRET_KEY} = 'sk_test_placeholder_not_real';

my $parent = Test::Registry::Fixtures::create_user( $db, { username => 'plat_parent', name => 'Platform Parent',
    email => 'plat_parent@test.example' } );
my $kid = Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => 'Kid', birth_date => '2016-01-01' } );

my $refusal = 'This payment cannot be taken right now. Nothing has been charged.';

sub set_platform_ready ($ready) {
    $db->query(
        'UPDATE registry.tenants SET stripe_connect_account_id = ?, stripe_charges_enabled = ?, stripe_details_submitted = ? WHERE slug = ?',
        $ready ? 'acct_platform_checkout' : undef, $ready ? 1 : 0, $ready ? 1 : 0, 'registry' );
}

sub payment_count { $db->select( 'payments', ['id'], { user_id => $parent->id } )->hashes->size }

# A held cart on the platform tenant, charged with Stripe's intent call replaced:
# these tests are about the gate, and the container cannot reach Stripe.
sub checkout ( $seller = 'registry' ) {
    my $s = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ] );
    my ( $run, $pay ) = held_cart( $dao, $parent->id,
        [ $kid->id, $s->id, session_offer( $db, $s, price_cents => 15000 )->id, 'pay' ] );
    $run->update_data( $db, { __tenant_slug => $seller } );
    $run = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } );

    my $intent_called = 0;
    no warnings 'redefine';
    local *Registry::Service::Stripe::create_payment_intent_async = sub {
        $intent_called++;
        return Mojo::Promise->resolve( { id => "pi_plat_$intent_called", client_secret => 'cs_plat' } );
    };
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    my $result = settle( $run->process( $db, $pay, {} ) );
    return ( $result, $intent_called, \@warnings );
}

subtest 'a ready platform tenant is not refused at payment' => sub {
    set_platform_ready(1);
    my ( $result, $intent_called ) = checkout();

    ok !grep( { $_ eq $refusal } @{ $result->{errors} // [] } ), 'not refused as unready'
        or diag explain $result->{errors};
    ok $intent_called, 'the step went on to create a payment intent';
};

subtest 'a platform tenant that is not ready is refused at payment' => sub {
    set_platform_ready(0);
    my $before = payment_count();
    my ( $result, $intent_called, $warnings ) = checkout();

    is_deeply $result->{errors}, [$refusal], 'refused with the step\'s own message';
    like "@$warnings", qr/refused: tenant 'registry'/, 'the refusal is logged';
    ok !$intent_called, 'no payment intent was asked for';
    is payment_count(), $before, 'no payment row was created';
};

subtest 'a seller slug that resolves to no tenant is refused at payment' => sub {
    set_platform_ready(1);
    my $before = payment_count();
    my ( $result, $intent_called, $warnings ) = checkout('no_such_seller');

    is_deeply $result->{errors}, [$refusal], 'refused, rather than charged on some default account';
    like "@$warnings", qr/refused: tenant 'no_such_seller'/, 'the refusal is logged';
    ok !$intent_called, 'no payment intent was asked for';
    is payment_count(), $before, 'no payment row was created';
};

subtest 'a run with no seller slug is refused at payment' => sub {
    set_platform_ready(1);
    my $before = payment_count();
    my ( $result, $intent_called ) = checkout(undef);

    is_deeply $result->{errors}, [$refusal], 'refused';
    ok !$intent_called, 'no payment intent was asked for';
    is payment_count(), $before, 'no payment row was created';
};

done_testing;
