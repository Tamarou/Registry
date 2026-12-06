#!/usr/bin/env perl
# ABOUTME: A metered subscription deleted on the platform account is recorded as ended on its entitlement, as Stripe reports it.
# ABOUTME: Only a subscription whose metadata names the entitlement, and whose id is the one stored, is touched.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is ok subtest )];
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Fixtures;
use Test::Registry::StripeWebhook;
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::Entitlement;
use Registry::DAO::Tenant;

local $ENV{STRIPE_WEBHOOK_SECRET}         = 'whsec_local_platform_meter_sub';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_local_connect_meter_sub';

my $t_db = Test::Registry::DB->new;
my $dao  = $t_db->db;
my $db   = $dao->db;
my $t    = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );
$t->app->log->level('fatal');

my $admin  = Test::Registry::Fixtures::create_user( $dao,
    { username => 'wh_admin', name => 'Wh Admin', email => 'wh@wh.test', user_type => 'admin' } );
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Wh Studio', slug => 'whstudio', users => [$admin] } );
my $e      = accept_solo( $db, $tenant )->{entitlement};
Registry::DAO::Entitlement->set_meter_subscription( $db, $e->id, 'sub_wh' );

sub ended () { $db->query( 'SELECT extract(epoch FROM stripe_subscription_ended_at)::bigint FROM entitlements WHERE id = ?', $e->id )->array->[0] }
sub deleted ( $object ) {
    Test::Registry::StripeWebhook::post_connect( $t, { type => 'customer.subscription.deleted', data => { object => $object } },
        path => '/webhooks/stripe', secret => $ENV{STRIPE_WEBHOOK_SECRET} );
}

subtest 'a subscription with no entitlement in its metadata, or another id than the stored one, is left alone' => sub {
    deleted( { id => 'sub_wh', canceled_at => 1_800_000_000, metadata => {} } )->status_is(200);
    is ended(), undef, 'no metadata, no change';
    deleted( { id => 'sub_other', canceled_at => 1_800_000_000, metadata => { entitlement_id => $e->id } } )->status_is(200);
    is ended(), undef, 'not the stored subscription, no change';
    deleted( { id => 'sub_wh', canceled_at => 1_800_000_000, metadata => { entitlement_id => 'not a uuid' } } )->status_is(200);
    is ended(), undef, 'a bad id is no error and no change';
};

subtest 'the end Stripe reports is recorded' => sub {
    deleted( { id => 'sub_wh', canceled_at => 1_800_000_123, metadata => { entitlement_id => $e->id } } )->status_is(200);
    is ended(), 1_800_000_123, 'stamped at Stripe\'s time';
    deleted( { id => 'sub_wh', canceled_at => 1_900_000_000, metadata => { entitlement_id => $e->id } } )->status_is(200);
    is ended(), 1_800_000_123, 'a second delivery changes nothing';
};
