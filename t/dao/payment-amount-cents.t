#!/usr/bin/env perl
# ABOUTME: payments store money as integer cents, so the
# ABOUTME: amount charged is the amount stored with no conversion in between.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Registry::DAO::Payment;
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

$db->query("SET search_path TO registry, public");

my $user = Registry::DAO::User->create($db, {
    username => 'centsuser',
    email    => 'cents@example.com',
    password => 'password123',
    name     => 'Cents User',
});

subtest 'the money columns are integer cents, and the dollars columns are gone' => sub {
    my $cols = $db->query(q{
        SELECT table_name, column_name, data_type
          FROM information_schema.columns
         WHERE table_schema = 'registry'
           AND table_name = 'payments'
           AND column_name IN ('amount', 'amount_cents')
    })->hashes->reduce(sub { $a->{ "$b->{table_name}.$b->{column_name}" } = $b->{data_type}; $a }, {});

    is $cols->{'payments.amount_cents'}, 'integer',
        'payments.amount_cents is a true integer';
    ok !exists $cols->{'payments.amount'},
        'payments lost the dollars column';
};

subtest 'a tenant schema gets the new shape too' => sub {
    # clone_schema copies registry's structure, so new tenants follow for free.
    # Tenants that already exist do not, and a tenant still on the dollars
    # column would charge in the wrong units for every family it serves.
    Test::Registry::Fixtures::create_tenant($db, {
        name => 'Payment Cents Tenant',
        slug => 'payment_cents',
    });
    $db->query('SELECT clone_schema(?)', 'payment_cents');

    my $cols = $db->query(q{
        SELECT table_name, column_name
          FROM information_schema.columns
         WHERE table_schema = 'payment_cents'
           AND table_name = 'payments'
           AND column_name IN ('amount', 'amount_cents')
    })->hashes->reduce(sub { $a->{ "$b->{table_name}.$b->{column_name}" } = 1; $a }, {});

    ok $cols->{'payments.amount_cents'},       'tenant payments has amount_cents';
    ok !$cols->{'payments.amount'},            'tenant payments lost the dollars column';
};

subtest 'a payment round-trips as an integer, not a decimal string' => sub {
    my $payment = Registry::DAO::Payment->create($db, {
        user_id      => $user->id,
        amount_cents => 1999,
    });

    is $payment->amount_cents, 1999, '$19.99 is stored as 1999 cents';

    my $reloaded = Registry::DAO::Payment->find($db, { id => $payment->id });
    is $reloaded->amount_cents, 1999, 'and reads back as 1999';
    is $reloaded->amount_cents, int($reloaded->amount_cents),
        'with no fractional part the driver could stringify';
};

subtest 'nothing converts dollars to cents anymore' => sub {
    # _to_cents existed to undo DBD::Pg handing back a DECIMAL as a string.
    # With the column an integer there is nothing to undo, and leaving the
    # helper as an identity function would invite a caller to feed it dollars.
    ok !Registry::DAO::Payment->can('_to_cents'),
        'the dollars-to-cents helper is gone';
};

subtest 'the charged amount is the stored amount' => sub {
    # $19.99 is the canonical case: "19.99" numified and truncated billed 1998.
    # With cents stored directly the intent carries 1999 because that is the
    # number in the row, not because a rounding rule got it right.
    my $payment = Registry::DAO::Payment->create($db, {
        user_id      => $user->id,
        amount_cents => 1999,
    });

    my $params = $payment->_intent_params($db, {});
    is $params->{amount}, 1999, 'the intent charges exactly the stored cents';
};

done_testing;
