#!/usr/bin/env perl
# ABOUTME: Tests that a tenant's Stripe Customer id and an entitlement's subscription id and its end are set once, as Stripe gave them.
# ABOUTME: Pins both the DAO methods and the database trigger behind them.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::Entitlement;
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $admin   = Test::Registry::Fixtures::create_user( $dao,
    { username => 'once_admin', name => 'Once Admin', email => 'once@once.test', user_type => 'admin' } );
my $tenant  = Registry::DAO::Tenant->provision( $db, { name => 'Once Studio', slug => 'oncestudio', users => [$admin] } );
my $e = accept_solo( $db, $tenant )->{entitlement};

subtest 'a customer id is stored once and never replaced' => sub {
    $tenant->set_stripe_customer_id( $db, 'cus_a' );
    is Registry::DAO::Tenant->find( $db, { id => $tenant->id } )->stripe_customer_id, 'cus_a', 'stored';
    ok eval { $tenant->set_stripe_customer_id( $db, 'cus_a' ); 1 }, 'the same id again is harmless';
    ok !eval { $tenant->set_stripe_customer_id( $db, 'cus_b' ); 1 }, 'a different one dies';
    ok !eval { Registry::DAO::Tenant->find( $db, { slug => 'registry' } )->set_stripe_customer_id( $db, 'cus_a' ); 1 }, 'one customer, one tenant';
    ok !eval { Registry::DAO::Tenant->find( $db, { slug => 'registry' } )->set_stripe_customer_id( $db, '' ); 1 }, 'no id, no store';
};

subtest 'a subscription id is stored once, and its end is stamped once' => sub {
    ok !eval { Registry::DAO::Entitlement->set_meter_subscription( $db, $e->id, '' ); 1 }, 'no id, no store';
    is Registry::DAO::Entitlement->mark_meter_subscription_ended( $db, $e->id ), 0, 'nothing to end before there is a subscription';
    Registry::DAO::Entitlement->set_meter_subscription( $db, $e->id, 'sub_a' );
    ok eval { Registry::DAO::Entitlement->set_meter_subscription( $db, $e->id, 'sub_a' ); 1 }, 'the same id again is harmless';
    ok !eval { Registry::DAO::Entitlement->set_meter_subscription( $db, $e->id, 'sub_b' ); 1 }, 'a different one dies';
    ok !eval { $db->update( 'entitlements', { stripe_subscription_id => 'sub_c' }, { id => $e->id } ); 1 },
        'and the database refuses it too';
    is Registry::DAO::Entitlement->mark_meter_subscription_ended( $db, $e->id, 1_800_000_000 ), 1, 'ended once, at Stripe\'s time';
    is $db->query( 'SELECT extract(epoch FROM stripe_subscription_ended_at)::bigint FROM entitlements WHERE id = ?', $e->id )->array->[0],
        1_800_000_000, 'stored as Stripe reported it';
    is Registry::DAO::Entitlement->mark_meter_subscription_ended( $db, $e->id ), 0, 'not ended again';
    ok !eval { $db->update( 'entitlements', { stripe_subscription_ended_at => undef }, { id => $e->id } ); 1 },
        'the database keeps the end';
};

# $e's sub_a was ended above, and $e is still in effect: Stripe's end was not ours (a cancel in its dashboard).
subtest 'an ended subscription of an entitlement still in effect is replaceable by a different one' => sub {
    ok !eval { Registry::DAO::Entitlement->set_meter_subscription( $db, $e->id, 'sub_a' ); 1 }, 'the ended id again is a replay, not a new subscription';
    is Registry::DAO::Entitlement->set_meter_subscription( $db, $e->id, 'sub_new' ), 'sub_new', 'once ended, a new one replaces it';
    is_deeply $db->query( 'SELECT stripe_subscription_id, stripe_subscription_ended_at FROM entitlements WHERE id = ?', $e->id )->array,
        [ 'sub_new', undef ], 'live again, with no end';
    ok !eval { Registry::DAO::Entitlement->set_meter_subscription( $db, $e->id, 'sub_newer' ); 1 }, 'a live id is not overwritten';
    ok !eval { $db->update( 'entitlements', { stripe_subscription_id => 'sub_sneaky' }, { id => $e->id } ); 1 }, 'nor by the database';
};

done_testing;
