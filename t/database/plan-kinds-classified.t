#!/usr/bin/env perl
# ABOUTME: Every payment plan kind is classified as schedule or discrete, and the one-phase exclusion follows the list.
# ABOUTME: A new kind fails here until it is classified, instead of silently becoming schedule-type.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

# Add a new plan kind here, as schedule (one phase per holder and offer) or discrete (seats that may repeat).
my %CLASS = ( percentage_of_sales => 'schedule', one_time => 'discrete', instalments => 'discrete' );

Registry::DAO::Tenant->create( $db, { name => 'Kinds House', slug => 'kinds_house' } );
$db->query( 'SELECT clone_schema(dest_schema => ?)', 'kinds_house' );

my $kinds = $db->query( q{
    SELECT pg_get_constraintdef(oid) FROM pg_constraint
     WHERE conrelid = 'registry.offer_version_payment_plans'::regclass AND contype = 'c'
       AND pg_get_constraintdef(oid) LIKE '%one_time%' AND pg_get_constraintdef(oid) LIKE '%kind%'
} )->array->[0];
my @in_check = sort $kinds =~ /'([a-z_]+)'::text/g;

is_deeply \@in_check, [ sort keys %CLASS ], 'every plan kind the CHECK allows is classified here, and no other'
    or diag $kinds;

for my $schema (qw( registry kinds_house )) {
    my $pred = $db->query( q{
        SELECT pg_get_expr(i.indpred, i.indrelid) FROM pg_constraint c JOIN pg_index i ON i.indexrelid = c.conindid
         WHERE c.conrelid = ?::regclass AND c.contype = 'x'
    }, "$schema.entitlements" )->array->[0];
    ok $pred, "$schema: the phase exclusion has a predicate";
    for my $kind ( sort keys %CLASS ) {
        ( my $sql = $pred ) =~ s/\bplan_kind\b/'$kind'::text/g;
        my $excluded = $db->query("SELECT $sql")->array->[0];
        is !!$excluded, $CLASS{$kind} eq 'schedule' ? !!1 : !!0, "$schema: $kind is $CLASS{$kind}";
    }
    ok $db->query( q{SELECT EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname = ? AND tablename = 'holds'
                                      AND indexdef LIKE '%(resource_id)')}, $schema )->array->[0],
        "$schema: holds are indexed by resource";
}

done_testing;
