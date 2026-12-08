#!/usr/bin/env perl
# ABOUTME: Resource->committed_units_for and WaitlistEntry->queued_counts answer for many resources in one query and equal the per-resource methods.
# ABOUTME: Real bookings, a live hold, a waiting and an offered child, a resource with nothing; the grouped and single answers are compared on the same rows.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::AdminData qw( family_with_child );
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Registry::DAO::Resource;
use Registry::DAO::WaitlistEntry;
use Registry::PriceOps::Hold;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my $n = 0;
sub run_id () {
    my $w = $db->insert( 'workflows', { slug => 'gs-' . ++$n, name => "GS $n" }, { returning => 'id' } )->hash->{id};
    return $db->insert( 'workflow_runs', { workflow_id => $w }, { returning => 'id' } )->hash->{id};
}
my $queue = { kind => 'queue', offer_hold_hours => 24 };
my $busy  = make_session( $db, capacity => 6, waitlist => $queue );
my $idle  = make_session( $db, capacity => 3, waitlist => $queue );
my $v     = session_offer( $db, $busy );
my ( $p1, $c1 ) = family_with_child($db);
book_child( $db, $busy, $v, $p1->id, $c1->id );
Registry::PriceOps::Hold->place( $db, { resource_id => $busy->id, units => 2, workflow_run_id => run_id(), expires_at => \"now() + interval '15 minutes'" } );
my $held_run = run_id();
my $hold = Registry::PriceOps::Hold->place( $db, { resource_id => $busy->id, units => 1, workflow_run_id => $held_run, expires_at => \"now() + interval '15 minutes'" } );
my ( $p2, $c2 ) = family_with_child($db);
my ( $p3, $c3 ) = family_with_child($db);
my $offered = Registry::DAO::WaitlistEntry->join( $db, { resource_id => $busy->id, family_member_id => $c2->id, payer_user_id => $p2->id } );
$offered->offer( $db, $hold->id, $held_run );
Registry::DAO::WaitlistEntry->join( $db, { resource_id => $busy->id, family_member_id => $c3->id, payer_user_id => $p3->id } );

my @ids = map { $_->id } $busy, $idle;
subtest 'committed_units_for equals committed_units for each resource' => sub {
    my $grouped = Registry::DAO::Resource->committed_units_for( $db, \@ids );
    is_deeply [ map { $grouped->{$_} } @ids ], [ map { Registry::DAO::Resource->find( $db, { id => $_ } )->committed_units($db) } @ids ], 'the same counts';
    is $grouped->{ $busy->id }, 4, 'a booked seat, two held and one offered, counted';
    is $grouped->{ $idle->id }, 0, 'a resource with nothing is 0, not missing';
    is_deeply Registry::DAO::Resource->committed_units_for( $db, [] ), {}, 'no ids, no answer';
};
subtest 'queued_counts equals queued_count for each resource' => sub {
    my $grouped = Registry::DAO::WaitlistEntry->queued_counts( $db, \@ids );
    is_deeply [ map { $grouped->{$_} } @ids ], [ map { Registry::DAO::WaitlistEntry->queued_count( $db, $_ ) } @ids ], 'the same counts';
    is_deeply [ map { $grouped->{$_} } @ids ], [ 2, 0 ], 'a waiting and an offered child; an idle resource is 0';
};
done_testing;
