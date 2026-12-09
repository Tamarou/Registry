#!/usr/bin/env perl
# ABOUTME: The one comparison a refund cutoff and a change window share (ADR 005 8b): inclusive, clock when no time is given.
# ABOUTME: Both refusals read it, so a change here moves both; their own boundary subtests pin the callers.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Registry::DAO::Entitlement;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my $E  = 'Registry::DAO::Entitlement';

my $boundary = '2030-06-01T12:00:00Z';
ok $E->within_boundary( $db, $boundary, $boundary ), 'at exactly the boundary the action is allowed';
ok $E->within_boundary( $db, '2030-06-01T11:59:59Z', $boundary ), 'a second before is allowed';
ok !$E->within_boundary( $db, '2030-06-01T12:00:01Z', $boundary ), 'a second after is refused';
ok !$E->within_boundary( $db, '2030-06-01T08:00:00-04:00', '2030-06-01T11:00:00Z' ), 'offsets are read, not the wall clock';

ok $E->within_boundary( $db, undef, '2999-01-01T00:00:00Z' ), 'with no time given the clock is used: a far boundary is ahead of it';
ok !$E->within_boundary( $db, undef, '2000-01-01T00:00:00Z' ), 'and a passed one is behind it';

done_testing;
