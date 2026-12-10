#!/usr/bin/env perl
# ABOUTME: The waitlist_offers sweep also lapses and offers studio signup places, in registry, oldest first.
# ABOUTME: Run on real Minion and Postgres; the child sweep's own results stay as they were.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental 'defer';
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Metering qw( signups_at );
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Sessions qw( make_session session_offer );
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Resource;
use Registry::DAO::WaitlistEntry;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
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

subtest 'a failing signup part does not hide the child offers already made in registry' => sub {
    $dao->import_workflows( ['workflows/session-checkout.yml'] );
    my $payer  = Test::Registry::Fixtures::create_user( $db, { username => 'jo_payer', name => 'Jo Payer', email => 'jo_payer@test.local' } );
    my $filler = Test::Registry::Fixtures::create_user( $db, { username => 'jo_filler', name => 'Jo Filler', email => 'jo_filler@test.local' } );
    my $kid    = Registry::DAO::FamilyMember->create( $db, { family_id => $payer->id, child_name => 'Jo Kid', birth_date => '2015-01-01' } );
    my $s      = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 1,
        waitlist => { kind => 'queue', offer_hold_hours => 48 } );
    my $price   = session_offer( $db, $s, price_cents => 5000 );
    my $booking = Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } );
    $WAIT->join_and_tell( $db, { resource_id => $s->id, family_member_id => $kid->id, payer_user_id => $payer->id } );
    $booking->end( $db, 'refunded', 're_jo' );
    # So the signup part has work to die on: a place is free for a person waiting, and the
    # table refuses to change a signup entry, as a failing database would.
    Registry::DAO::Resource->set_limit_units( $db, $signup_id, 'tenant_signups', 1000 );
    $WAIT->join_signup( $db, person(7) );
    $db->query( <<~'SQL' );
        CREATE FUNCTION signup_refuse() RETURNS trigger LANGUAGE plpgsql AS $fn$
        BEGIN RAISE EXCEPTION 'signup boom'; END $fn$;
        CREATE TRIGGER signup_refuse BEFORE UPDATE ON waitlist_entries
            FOR EACH ROW WHEN (OLD.family_member_id IS NULL) EXECUTE FUNCTION signup_refuse();
        SQL
    defer { $db->query('DROP TRIGGER IF EXISTS signup_refuse ON waitlist_entries; DROP FUNCTION IF EXISTS signup_refuse()') }
    my $r = sweep();
    is scalar( $r->{offered}{registry}->@* ), 1, 'the child offer is reported';
    is_deeply $r->{tenants_skipped}, [], 'registry is not reported as skipped';
    ok( ( grep { $_ eq 'registry' } $r->{tenants_covered}->@* ), 'it is covered' );
    like $r->{signup_failed}{registry}, qr/signup boom/, 'the signup failure is reported on its own';
};

done_testing;
