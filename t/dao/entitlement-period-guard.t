#!/usr/bin/env perl
# ABOUTME: Only ending an entitlement, or an in-place change, shortens an active period.
# ABOUTME: A raw UPDATE would free its units without ending it, and an ending is never dated in the future.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Test::Registry::DB;
use Test::Registry::Offers qw( offer_terms );
use Registry::DAO::Resource;
use Registry::DAO::Offer;
use Registry::DAO::Entitlement;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;

my $n = 0;
sub active ( $ends = '2099-01-01T00:00:00Z' ) {
    my $sam      = $db->insert( 'users', { username => 'sam' . ++$n }, { returning => 'id' } )->hash->{id};
    my $resource = Registry::DAO::Resource->create( $db, { name => 'Seats ' . $n, kind => 'finite', capacity => 5 } );
    my $version  = Registry::DAO::Offer->create( $db, { name => 'Offer ' . $n } )
        ->draft( $db, offer_terms( $resource->id ) )->publish($db);
    return Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $sam, offer_version_id => $version->id, payment_plan_id => 'pay',
        resource_id => $resource->id, units => 1, starts_at => '2020-01-01T00:00:00Z', ends_at => $ends,
    } );
}

sub upper_of ($e) { $db->query( 'SELECT upper(in_effect)::text FROM entitlements WHERE id = ?', $e->id )->array->[0] }

subtest 'a raw UPDATE cannot shorten an active period' => sub {
    my $e = active();
    throws_ok { $db->query( q{UPDATE entitlements SET in_effect = tstzrange(lower(in_effect), now(), '[)') WHERE id = ?}, $e->id ) }
        qr/only ending it or an in-place change may shorten/, 'closing it at once is refused';
    throws_ok { $db->query( q{UPDATE entitlements SET in_effect = tstzrange(now(), upper(in_effect), '[)') WHERE id = ?}, $e->id ) }
        qr/may shorten/, 'so is moving its start later';
    ok $e->is_in_effect($db), 'it is still in effect';
    lives_ok { $db->query( q{UPDATE entitlements SET in_effect = tstzrange(lower(in_effect), NULL, '[)') WHERE id = ?}, $e->id ) }
        'lengthening it is not shortening';
};

subtest 'an in-place change still shortens it' => sub {
    my $e = active();
    lives_ok { $e->end_period_at( $db, '2030-01-01T00:00:00Z' ) } 'end_period_at';
    like upper_of($e), qr/^2030-01-01/, 'its period ends where the change put it';
    throws_ok { $db->query( q{UPDATE entitlements SET in_effect = tstzrange(lower(in_effect), now(), '[)') WHERE id = ?}, $e->id ) }
        qr/may shorten/, 'and the allowance does not outlast the change';
};

subtest 'the allowance ends with the change, inside a caller\'s transaction' => sub {
    my $e  = active();
    my $tx = $db->begin;
    $e->end_period_at( $db, '2030-01-01T00:00:00Z' );
    throws_ok { $db->query( q{UPDATE entitlements SET in_effect = tstzrange(lower(in_effect), now(), '[)') WHERE id = ?}, $e->id ) }
        qr/may shorten/, 'a raw shortening later in the same transaction is refused';
    undef $tx;    # rolls back
};

subtest 'end() closes the period, but never in the future' => sub {
    my $e = active();
    throws_ok { $db->query( q{UPDATE entitlements SET state = 'expired', ended_reason = 'x', ended_at = now() + interval '1 day',
                                   in_effect = tstzrange(lower(in_effect), now() + interval '1 day', '[)') WHERE id = ?}, $e->id ) }
        qr/in the future/, 'a raw future ended_at is refused';
    my $clamped = $e->end( $db, 'refunded', 'skewed', '2098-01-01T00:00:00Z' );
    ok $db->query( 'SELECT ? <= clock_timestamp()', $clamped->ended_at )->array->[0], 'end() clamps a future one to now';
    ok !$clamped->is_in_effect($db), 'so it is out of effect at once';
    ok $db->query( 'SELECT upper(in_effect) = ended_at FROM entitlements WHERE id = ?', $e->id )->array->[0],
        'with its period closed there';
    $e = active();
    my $ended = $e->end( $db, 'expired', 'term over', '2021-01-01T00:00:00Z' );
    is $ended->state, 'expired', 'a past one ends it';
    like upper_of($e), qr/^2021-01-01/, 'closing its period there';
    my $now = active()->end( $db, 'refunded', 'refund' );
    is $now->state, 'refunded', 'no time means now';
};

done_testing;
