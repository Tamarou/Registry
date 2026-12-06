#!/usr/bin/env perl
# ABOUTME: Tests the new studio signup daily limit: ten a day by the New York date, with offered places counted as taken.
# ABOUTME: Also pins the operator's edit of the ten, the limit choice by counts, signup waitlist rows and mail to an address with no account.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Metering qw( signups_at );
use Email::Sender::Simple;
use Registry::DAO;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Notification;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $resource  = Registry::DAO::Resource->find( $db, { name => 'new studio signup' } );
my $signup_id = $resource->id;
sub remaining_at ($t) { Registry::DAO::MeteringEvent->remaining( $db, undef, 'new studio signup', {}, at => $t ) }
sub count_events () { $db->query( q{SELECT count(*) FROM registry.metering_events WHERE meter_key = 'tenant_signups'} )->array->[0] }
sub entry (%o) {
    $db->insert( 'registry.waitlist_entries', {
        resource_id => $signup_id, name => 'Waiting Person', email => 'w' . int( rand 1e9 ) . '@wait.test', studio_name => 'Wait Studio',
        %o }, { returning => '*' } )->hash;
}
sub offered (%o) {
    entry( state => 'offered', offered_at => \'now()', offer_expires_at => \q{now() + interval '48 hours'},
        offer_token_hash => $db->query('SELECT md5(gen_random_uuid()::text)')->array->[0], %o );
}

subtest 'the limit is ten a day in New York' => sub {
    is_deeply $resource->limit_for('tenant_signups'), {
        meter => 'tenant_signups', counts => 'everyone', period => { kind => 'day', zone => 'America/New_York' },
        units => 10, when_full => 'waitlist', offer_hold_hours => 48 }, 'as data on the resource';
    is $resource->limit_for('email_sends'), undef, 'no limit for another meter';
    is remaining_at('2026-12-06 12:00:00-05'), 10, 'nothing used';
};

subtest 'ten a day, counted in New York' => sub {
    signups_at( $db, '2026-12-05 23:59:00-05', 4 );
    signups_at( $db, '2026-12-06 00:01:00-05', 3 );
    is remaining_at('2026-12-06 12:00:00-05'), 7, 'the 6th has 3 used';
    is remaining_at('2026-12-06 04:30:00Z'),   6, 'still the 5th in New York (23:30 ET): 4 used';
    is remaining_at('2026-12-06 05:00:00Z'),   7, 'the 6th from 00:00 ET';
    my $a = Registry::DAO::MeteringEvent->allowance( $db, undef, 'new studio signup', {}, at => '2026-12-06 12:00:00-05' );
    is_deeply $a, { units => 10, used => 3 }, 'allowance is units and used';
    is Registry::DAO::MeteringEvent->place_day( $db, 'new studio signup' ),
        $db->query( q{SELECT (clock_timestamp() AT TIME ZONE 'America/New_York')::date::text} )->array->[0], 'place_day is today in New York';
};

subtest 'a day that is 25 hours long still ends at New York midnight' => sub {
    signups_at( $db, '2026-11-01 23:30:00-05', 2 );    # the day clocks went back; 04:30Z on the 2nd
    signups_at( $db, '2026-11-02 00:30:00-05', 5 );
    is remaining_at('2026-11-01 12:00:00-04'), 8, 'the 1st holds the 23:30 signups only';
    is remaining_at('2026-11-02 12:00:00-05'), 5, 'the 2nd holds the 00:30 ones';
    signups_at( $db, '2026-03-08 03:30:00-04', 1 );    # spring forward: the 8th is 23 hours
    signups_at( $db, '2026-03-09 00:30:00-04', 4 );
    is remaining_at('2026-03-08 12:00:00-04'), 9, 'the 8th';
    is remaining_at('2026-03-09 12:00:00-04'), 6, 'the 9th';
};

subtest 'a place offered today counts as taken; its signup does not count twice' => sub {
    my $t = '2026-12-20 12:00:00-05';
    is remaining_at($t), 10, 'a quiet day';
    entry( state => 'waiting' );
    entry( state => 'lapsed' );
    entry( state => 'left' );
    offered( place_day => '2026-12-19' );
    is remaining_at($t), 10, 'waiting, lapsed, left and another day\'s offers take nothing';
    offered( place_day => '2026-12-20' );
    is remaining_at($t), 9, 'an offered place on the day is taken';
    signups_at( $db, $t, 1 );
    is remaining_at($t), 8, 'a signup that came without a place counts';
    my $admin  = Test::Registry::Fixtures::create_user( $dao,
        { username => 'placed_admin', name => 'Placed Admin', email => 'admin@placed.test', user_type => 'admin' } );
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Placed Studio', slug => 'placedstudio', users => [$admin] } )->id;
    Registry::DAO::MeteringEvent->record( $db, { meter_key => 'tenant_signups', resource => 'new studio signup',
        source_kind => 'tenant', source_id => $tenant, occurred_at => $t } );
    is remaining_at($t), 7, 'the studio\'s own signup event counts too';
    entry( state => 'accepted', place_day => '2026-12-20', tenant_id => $tenant, offered_at => \'now()',
        offer_expires_at => \q{now() + interval '48 hours'}, offer_token_hash => "accepted-$tenant" );
    is remaining_at($t), 7, 'accepted: the entry counts and its own event does not, so one place, not two';
    is remaining_at('2026-12-21 12:00:00-05'), 10, 'the next day is untouched';
};

subtest 'the operator can change the ten' => sub {
    Registry::DAO::Resource->set_limit_units( $db, $signup_id, 'tenant_signups', 2 );
    is remaining_at('2026-12-06 12:00:00-05'), 0, 'three used of two leaves nothing';
    is Registry::DAO::Resource->find( $db, { id => $signup_id } )->limit_for('tenant_signups')->{units}, 2, 'read back';
    is Registry::DAO::Resource->find( $db, { id => $signup_id } )->limit_for('tenant_signups')->{offer_hold_hours}, 48, 'the rest of the limit is kept';
    throws_ok { Registry::DAO::Resource->set_limit_units( $db, $signup_id, 'tenant_signups', -1 ) } qr/whole number/, 'not negative';
    throws_ok { Registry::DAO::Resource->set_limit_units( $db, $signup_id, 'tenant_signups', 1.5 ) } qr/whole number/, 'not fractional';
    throws_ok { Registry::DAO::Resource->set_limit_units( $db, $signup_id, 'tenant_signups', 'ten' ) } qr/whole number/, 'not a word';
    throws_ok { Registry::DAO::Resource->set_limit_units( $db, $signup_id, 'tenant_signups', undef ) } qr/whole number/, 'not nothing';
    throws_ok { Registry::DAO::Resource->set_limit_units( $db, $signup_id, 'email_sends', 5 ) } qr/no limit/, 'only a limit that exists';
    Registry::DAO::Resource->set_limit_units( $db, $signup_id, 'tenant_signups', 10 );
};

subtest 'the limit is the one that counts everyone' => sub {
    my $mine = { meter => 'tenant_signups', counts => 'holder', units => 1, when_full => 'refuse' };
    my ($everyone) = $resource->limits->@*;
    $db->query('ALTER TABLE registry.resources DROP CONSTRAINT resources_limits_shape');    # the shape check forbids a holder limit
    $db->query( q{UPDATE registry.resources SET limits = ?::jsonb WHERE id = ?}, Mojo::JSON::to_json( [ $mine, $everyone ] ), $signup_id );
    is remaining_at('2026-12-06 12:00:00-05'), 7, 'a holder limit listed first is not the daily limit';
    $db->query( q{UPDATE registry.resources SET limits = ?::jsonb WHERE id = ?}, Mojo::JSON::to_json( [$mine] ), $signup_id );
    is remaining_at('2026-12-06 12:00:00-05'), undef, 'with only a holder limit there is none';
    $db->query( q{UPDATE registry.resources SET limits = ?::jsonb WHERE id = ?}, Mojo::JSON::to_json( [$everyone] ), $signup_id );
    $db->query(q{ALTER TABLE registry.resources ADD CONSTRAINT resources_limits_shape CHECK (registry.metering_limits_ok(limits, 'everyone'))});
};

subtest 'a signup entry is one kind of holder or the other' => sub {
    throws_ok { entry( studio_name => undef ) } qr/one_holder_kind/, 'a name and email need a studio name';
    throws_ok { entry( name => undef, email => undef, studio_name => undef ) } qr/one_holder_kind/, 'nobody holds it';
    throws_ok { offered( place_day => undef ) } qr/offer_is_held/, 'an offer holds a day';
    throws_ok { offered( offer_token_hash => undef ) } qr/offer_is_held/, 'and a token';
    throws_ok { offered( offer_expires_at => undef ) } qr/offer_is_held/, 'and an expiry';
    my $e = entry( email => 'Dup@wait.test' );
    throws_ok { entry( email => 'dup@WAIT.test' ) } qr/duplicate key/, 'one live place in line per address';
    $db->update( 'registry.waitlist_entries', { state => 'left' }, { id => $e->{id} } );
    lives_ok { entry( email => 'dup@wait.test' ) } 'free again once the first left';
};

subtest 'a notification may go to an address with no account' => sub {
    my $n;
    lives_ok { $n = Registry::DAO::Notification->create( $db, { to_email => 'a@b.test', to_name => 'A', type => 'signup_waitlist_joined',
        channel => 'email', subject => 'You are on the list', message => 'We will write when a place opens.' } ) } 'created';
    is $n->to_email, 'a@b.test', 'the address is kept';
    for my $type (qw( signup_place_offered signup_place_lapsed )) {
        lives_ok { Registry::DAO::Notification->create( $db, { to_email => 'a@b.test', type => $type, channel => 'email', subject => 's', message => 'm' } ) } $type;
    }
    throws_ok { Registry::DAO::Notification->create( $db, { type => 'general', channel => 'email', subject => 's', message => 'm' } ) } qr/user_id or to_email/, 'it needs someone to go to';
    throws_ok { $db->insert( 'registry.notifications', { type => 'general', channel => 'email', subject => 's', message => 'm' } ) } qr/notifications_one_recipient/, 'and the table says so';
    Email::Sender::Simple->default_transport->clear_deliveries;
    ok $n->send_email($db), 'it sends';
    my @sent = Email::Sender::Simple->default_transport->deliveries;
    is scalar @sent, 1, 'one email';
    is_deeply $sent[0]{successes}, ['a@b.test'], 'to that address';
};

done_testing;
