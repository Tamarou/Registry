#!/usr/bin/env perl
# ABOUTME: The Stripe move a webhook starts runs even when the studio holds no live run right, metered started_by system.
# ABOUTME: Money Stripe has already moved is always applied: the run is never refused for lack of a right.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Payment;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Metering qw( events_for );
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw( accept_solo );
use Test::Registry::StripeWebhook;

local $ENV{STRIPE_SECRET_KEY}             = 'sk_test_system_run';
local $ENV{STRIPE_WEBHOOK_SECRET}         = 'whsec_local_platform_sysrun';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_local_connect_sysrun';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
import_all_workflows($dao);

my $slug    = 'sysrun_' . $$;
my $account = 'acct_sysrun_' . $$;
my $admin   = Registry::DAO::User->create( $db, { username => "sysrun_admin_$$", email => "sysrun_admin_$$\@test.example",
    name => 'Sys Admin', user_type => 'admin' } );
my $tenant = Registry::DAO::Tenant->provision( $db, { name => "Sys Run $$", slug => $slug, users => [$admin],
    stripe_connect_account_id => $account } );
my $solo = accept_solo( $db, $tenant );
my $tdb    = Registry::DAO->new( url => $test_db->uri, schema => $slug )->db;
my $parent = Registry::DAO::User->create( $tdb, { username => "sysrun_parent_$$", email => "sysrun_parent_$$\@test.example",
    name => 'Sys Parent', user_type => 'parent' } );
Registry::DAO::Payment->create( $tdb, { user_id => $parent->id, amount_cents => 15000, status => 'completed',
    stripe_payment_intent_id => "pi_sysrun_$$", metadata => { tenant_slug => $slug } } );

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );
$t->app->log->unsubscribe('message');


sub moves () {
    $tdb->query( q{SELECT r.id FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id WHERE w.slug = 'entitlement-stripe-move'} )->hashes->to_array;
}

subtest 'the Stripe move runs with no live right, metered started_by system' => sub {
    $solo->{entitlement}->end( $db, 'refunded', 're_sysrun_probe' );
    is scalar( moves()->@* ), 0, 'no move yet';
    my $event = { id => "evt_sysrun_$$", type => 'charge.dispute.closed', account => $account, data => { object => {
        id => "dp_sysrun_$$", object => 'dispute', status => 'lost', amount => 15000, charge => "ch_sysrun_$$",
        payment_intent => "pi_sysrun_$$" } } };
    Test::Registry::StripeWebhook::post_connect( $t, $event )->status_is(200)->content_is('OK');
    my @runs = moves()->@*;
    is scalar @runs, 1, 'the move was started although the studio holds no right';
    my @ev = @{ events_for( $db, source_kind => 'workflow_run', source_id => $runs[0]{id} ) };
    is scalar @ev, 1, 'one event';
    is $ev[0]{labels}{started_by}, 'system', 'started_by system';
    is $ev[0]{entitlement_id}, undef, 'against no entitlement';
    is $ev[0]{reason}, 'no_entitlement', 'with the reason';
};

done_testing;
