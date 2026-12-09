#!/usr/bin/env perl
# ABOUTME: A stored Connect event keeps only the fields the code that applies it reads, so no customer detail is kept.
# ABOUTME: Refund, dispute and customer payloads are cut to those fields as stored, and a stored refund still applies.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::WorkflowSteps::ApplyStripeRefund;
use Registry::DAO::WorkflowSteps::ApplyStripeDispute;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::StripeWebhook;

local $ENV{STRIPE_SECRET_KEY}             = 'sk_test_connect_strip';
local $ENV{STRIPE_WEBHOOK_SECRET}         = 'whsec_local_platform_strip';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_local_connect_strip';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $slug    = "conn_strip_$$";
my $account = "acct_conn_strip_$$";
my $admin   = Registry::DAO::User->create( $db, { username => "conn_strip_admin_$$",
    email => "conn_strip_admin_$$\@test.example", name => 'Strip Admin', user_type => 'admin' } );
Registry::DAO::Tenant->provision( $db, { name => "Strip $$", slug => $slug, users => [$admin],
    stripe_connect_account_id => $account } );

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );
$t->app->log->unsubscribe('message');

sub stored ($event_id) {
    return $db->query( q{SELECT payload, payload::text AS text FROM registry.webhook_events
                          WHERE stripe_event_id = ?}, $event_id )->expand->hash;
}

# What Stripe puts on a customer, a charge or a dispute besides what is read.
my %PII = (
    email => 'jane.pii@example.com', name => 'Jane Pii', phone => '+15555550123',
    address => { line1 => '1 Pii Street', city => 'Piiville' },
    billing_details => { name => 'Jane Pii', email => 'jane.pii@example.com' },
);

subtest 'a customer event keeps its object id and nothing of the customer' => sub {
    for my $type (qw( customer.created customer.updated )) {
        my $id = "evt_strip_$type\_$$";
        Test::Registry::StripeWebhook::post_connect( $t, { id => $id, type => $type, account => $account,
            data => { object => { id => "cus_strip_$$", object => 'customer', %PII,
                                  metadata => { note => 'Jane Pii likes pottery' } },
                      previous_attributes => { name => 'Old Jane Pii' } } } )->status_is(200);
        my $row = stored($id);
        is_deeply $row->{payload}, { id => $id, type => $type, account => $account,
            data => { object => { id => "cus_strip_$$" } } }, "$type: only the ids and type";
        unlike $row->{text}, qr/Pii|pii\@|555|Piiville/, "$type: no customer detail is stored anywhere";
    }
};

subtest 'a refund event keeps what applying a refund reads' => sub {
    my $id = "evt_strip_refund_$$";
    Test::Registry::StripeWebhook::post_connect( $t, { id => $id, type => 'refund.updated', account => $account,
        data => { object => { id => "re_strip_$$", object => 'refund', status => 'succeeded', amount => 4000,
            payment_intent => "pi_strip_$$", charge => 'ch_strip', reason => 'requested_by_customer',
            receipt_number => '1234-5678', balance_transaction => 'txn_x',
            metadata => { entitlement_id => 'ent-1', note => 'Jane Pii' }, %PII } } } )->status_is(200);
    my $row = stored($id);
    is_deeply $row->{payload}{data}{object}, { id => "re_strip_$$", status => 'succeeded', amount => 4000,
        payment_intent => "pi_strip_$$", metadata => { entitlement_id => 'ent-1' } },
        'id, status, amount, intent and the entitlement it was for';
    unlike $row->{text}, qr/Pii|555|receipt|1234-5678/, 'nothing else';

    my @refunds = Registry::DAO::WorkflowSteps::ApplyStripeRefund->refunds( $row->{payload} );
    is scalar @refunds, 1, 'the apply step still reads a refund from it';
    is $refunds[0]{payment_intent}, "pi_strip_$$", 'naming its payment intent';
};

subtest 'a charge.refunded event keeps its refunds and the intent' => sub {
    my $id = "evt_strip_charge_$$";
    Test::Registry::StripeWebhook::post_connect( $t, { id => $id, type => 'charge.refunded', account => $account,
        data => { object => { id => 'ch_strip', object => 'charge', amount => 15000, payment_intent => "pi_strip_$$",
            billing_details => { name => 'Jane Pii', email => 'jane.pii@example.com' },
            receipt_email => 'jane.pii@example.com',
            refunds => { data => [ { id => 're_strip_a', status => 'succeeded', amount => 1000,
                                     metadata => { entitlement_id => 'ent-2' }, receipt_number => 'r-1' } ] } } } } )
        ->status_is(200);
    my $row = stored($id);
    unlike $row->{text}, qr/Pii|receipt/, 'no customer detail is stored';
    my @refunds = Registry::DAO::WorkflowSteps::ApplyStripeRefund->refunds( $row->{payload} );
    is_deeply [ map { [ @$_{qw( id status amount payment_intent )}, $_->{metadata}{entitlement_id} ] } @refunds ],
        [ [ 're_strip_a', 'succeeded', 1000, "pi_strip_$$", 'ent-2' ] ], 'the apply step reads the same refund';
};

subtest 'a dispute event keeps what applying a dispute reads' => sub {
    my $id = "evt_strip_dispute_$$";
    Test::Registry::StripeWebhook::post_connect( $t, { id => $id, type => 'charge.dispute.closed', account => $account,
        data => { object => { id => "dp_strip_$$", object => 'dispute', status => 'lost', amount => 15000,
            charge => 'ch_strip', payment_intent => "pi_strip_$$",
            evidence => { customer_name => 'Jane Pii', customer_email_address => 'jane.pii@example.com',
                          billing_address => '1 Pii Street' } } } } )->status_is(200);
    my $row = stored($id);
    is_deeply $row->{payload}{data}{object}, { id => "dp_strip_$$", status => 'lost', amount => 15000,
        payment_intent => "pi_strip_$$" }, 'id, status, amount and intent';
    unlike $row->{text}, qr/Pii|evidence/, 'no evidence is stored';
    ok( Registry::DAO::WorkflowSteps::ApplyStripeDispute->disputes( $row->{payload} ), 'and it still reads as a dispute' );
};

subtest 'an event for no tenant is cut the same way' => sub {
    my $id = "evt_strip_nobody_$$";
    Test::Registry::StripeWebhook::post_connect( $t, { id => $id, type => 'customer.created',
        account => "acct_nobody_$$", data => { object => { id => 'cus_nobody', %PII } } } )->status_is(200);
    my $row = stored($id);
    ok $row->{payload}, 'it is stored';
    unlike $row->{text}, qr/Pii|pii\@/, 'with no customer detail';
};

done_testing;
