#!/usr/bin/env perl
# ABOUTME: The held-refund lookup is backed by a GIN index on payments.metadata->'pending_refunds', in registry and every tenant.
# ABOUTME: The lookup is the jsonb ? operator, the one a GIN index serves; ->'key' IS NOT NULL on a variable key never could use one.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Registry::DAO::Payment;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

Test::Registry::Fixtures::create_tenant( $db, { name => 'Index Studio', slug => 'index_studio' } );

sub plan_for ( $schema, $refund_id ) {
    my $tx = $db->begin;
    $db->query('SET LOCAL enable_seqscan = off');
    my $plan = join "\n", map { $_->[0] } $db->query(
        sprintf( q{EXPLAIN SELECT 1 FROM %s.payments WHERE (metadata->'pending_refunds') \? ?::text}, $schema ),
        $refund_id )->arrays->each;
    return $plan;
}

for my $schema (qw( registry index_studio )) {
    like plan_for( $schema, 're_x' ), qr/Index Scan on (?:idx_payments_pending_refunds|payments_expr_idx)\b/,
        "$schema: the lookup of a held refund uses the index";
}

subtest 'the DAO lookups find the payment holding the refund' => sub {
    my $parent = $dao->create( User => { username => 'idx_parent', name => 'I', user_type => 'parent',
        email => 'idx@test.local' } );
    my $p = Registry::DAO::Payment->create( $db, { user_id => $parent->id, amount_cents => 5000,
        status => 'completed', metadata => { pending_refunds => { re_idx => { key => 'k', cents => 100 } } } } );
    is Registry::DAO::Payment->holding_pending_refund( $db, 're_idx' )->{id}, $p->id, 'holding_pending_refund';
    ok !Registry::DAO::Payment->holding_pending_refund( $db, 're_other' ), 'and not another refund';
    is Registry::DAO::Payment->count_holding_pending_refund_in( $db, 'registry', 're_idx' ), 1,
        'count_holding_pending_refund_in';
};

done_testing;
