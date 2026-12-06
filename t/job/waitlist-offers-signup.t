#!/usr/bin/env perl
# ABOUTME: The waitlist_offers sweep also lapses and offers studio signup places, in registry, oldest first.
# ABOUTME: Run on real Minion and Postgres; the child sweep's own results stay as they were.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Metering qw( signups_at );
use Registry::DAO::MeteringEvent;
use Registry::DAO::Resource;
use Registry::DAO::WaitlistEntry;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my $t       = Test::Registry::Mojo->new('Registry');
my $minion  = $t->app->minion;
$t->app->log->level('fatal');
my $WAIT      = 'Registry::DAO::WaitlistEntry';
my $signup_id = Registry::DAO::Resource->find( $db, { name => 'new studio signup' } )->id;

sub sweep () {
    my $id = $minion->enqueue('waitlist_offers');
    $minion->perform_jobs_in_foreground( { id => $id } );
    return $minion->job($id)->info->{result};
}
sub person ($n) { { resource_id => $signup_id, name => "Person $n", email => "j$n\@wait.test", studio_name => "Studio $n" } }
sub state_of ($e) { $db->query( 'SELECT state FROM waitlist_entries WHERE id = ?', $e->id )->array->[0] }

subtest 'the sweep covers registry: offers, then lapses and passes on' => sub {
    signups_at( $db, 'now', 10 );
    my @w = map { $WAIT->join_signup( $db, person($_) ) } 1 .. 3;
    my $r = sweep();
    is_deeply $r->{signup_offered}, {}, 'nothing is offered while today is full';
    Registry::DAO::Resource->set_limit_units( $db, $signup_id, 'tenant_signups', 11 );
    $r = sweep();
    is_deeply $r->{signup_offered}{registry}, [ $w[0]->id ], 'the oldest is offered the one free place';
    is state_of( $w[0] ), 'offered', 'offered';

    $db->query( q{UPDATE waitlist_entries SET offer_expires_at = now() - interval '1 minute' WHERE id = ?}, $w[0]->id );
    $r = sweep();
    is_deeply $r->{signup_lapsed}{registry}, [ $w[0]->id ], 'the expired offer lapses';
    is state_of( $w[0] ), 'lapsed', 'lapsed';
    is state_of( $w[1] ), 'offered', 'the next in line holds the place';
    is_deeply $r->{signup_offered}, {}, 'and the place is not offered twice';
    is_deeply [ $r->{tenants_skipped}->@* ], [], 'no tenant was skipped';
};

subtest 'an expired offer with nobody waiting behind it still lapses' => sub {
    $db->query( q{UPDATE waitlist_entries SET state = 'left' WHERE state = 'waiting'} );
    $db->query( q{UPDATE waitlist_entries SET offer_expires_at = now() - interval '1 minute' WHERE state = 'offered'} );
    my $r = sweep();
    is scalar( $r->{signup_lapsed}{registry}->@* ), 1, 'lapsed';
    ok $WAIT->join_signup( $db, person(1) ), 'and its person may wait again';
};

done_testing;
