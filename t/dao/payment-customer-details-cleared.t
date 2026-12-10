#!/usr/bin/env perl
# ABOUTME: The parent's email and name copied onto a payment for a retried customer create are cleared once the customer exists.
# ABOUTME: Until then they stay, so a retry sends the same body; afterwards no copy of them is kept on the payment.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';
use Mojo::Promise;
use Test::Registry::DB;
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Fixtures;
use Test::Registry::Async qw( settle );
use Registry::DAO::Payment;
use Registry::Service::Stripe;

local $ENV{STRIPE_SECRET_KEY} = 'sk_test_customer_details';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $slug    = 'cust_details';
Test::Registry::Fixtures::create_tenant( $db, { name => 'Details Studio', slug => $slug } );
$db->query( 'UPDATE registry.tenants SET stripe_connect_account_id = ? WHERE slug = ?', 'acct_cust_details', $slug );
state_platform_terms( $db, $slug, { rate => 0 } );
my $parent = $dao->create( User => { username => 'cd_parent', user_type => 'parent',
    email => 'cd@test.example', name => 'Cora Details' } );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $parent->id );
my $tdb = $dao->connect_schema($slug)->db;

my $payment = Registry::DAO::Payment->create( $tdb, { user_id => $parent->id, amount_cents => 30000,
    status => 'pending', instalment_seq => 1, instalment_count => 3,
    metadata => { tenant_slug => $slug, enrollment_items => [] } } );
sub meta { $tdb->select( 'payments', ['metadata'], { id => $payment->id } )->expand->hash->{metadata} }

my ( $calls, $fail ) = ( [], 1 );
no warnings 'redefine';
local *Registry::Service::Stripe::create_customer_async = sub ( $s, $params ) {
    push @$calls, $params;
    return $fail ? Mojo::Promise->reject('Premature connection close') : Mojo::Promise->resolve( { id => 'cus_cd_1' } );
};
local *Registry::Service::Stripe::create_payment_intent_async = sub ( $s, $params ) {
    Mojo::Promise->resolve( { id => 'pi_cd_1', client_secret => 'secret', status => 'requires_payment_method' } );
};

subtest 'the details are kept while the customer create may be retried' => sub {
    eval { settle( Registry::DAO::Payment->find( $tdb, { id => $payment->id } )->create_payment_intent_async($tdb) ) };
    like $@, qr/Premature connection close/, 'the create failed';
    is_deeply meta()->{stripe_customer_details}, { email => 'cd@test.example', name => 'Cora Details' },
        'the snapshot is there for the retry';
    $fail = 0;
    settle( Registry::DAO::Payment->find( $tdb, { id => $payment->id } )->create_payment_intent_async($tdb) );
    is_deeply [ map { @$_{qw( email name )} } @$calls ], [ ('cd@test.example', 'Cora Details') x 2 ],
        'and the retry sent the same body';
};

subtest 'once the customer is recorded no copy of the details is kept' => sub {
    my $m = meta();
    is $m->{stripe_customer_id}, 'cus_cd_1', 'the customer is recorded';
    ok !exists $m->{stripe_customer_details}, 'the email and name are gone from the payment';
    unlike encode_json_text($m), qr/cd\@test|Cora/, 'nowhere in its metadata';
};

sub encode_json_text ($v) { require Mojo::JSON; Mojo::JSON::encode_json($v) }

done_testing;
