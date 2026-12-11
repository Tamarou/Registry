#!/usr/bin/env perl
# ABOUTME: A seat is offered only if the parent could then run session-checkout; otherwise the entry keeps waiting.
# ABOUTME: A lapsed right to the checkout workflow means no offer and no email, and the offer returns once it is back.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::OperatorRight ();
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::Tenant;
use Registry::DAO::WaitlistEntry;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$dao->import_workflows( ['workflows/session-checkout.yml'] );

my $WAIT   = 'Registry::DAO::WaitlistEntry';
my $payer  = Test::Registry::Fixtures::create_user( $db, { username => 'nr_payer', name => 'Nora Right', email => 'nr_payer@test.local' } );
my $filler = Test::Registry::Fixtures::create_user( $db, { username => 'nr_filler', name => 'NR Filler', email => 'nr_filler@test.local' } );
my $kid    = Registry::DAO::FamilyMember->create( $db, { family_id => $payer->id, child_name => 'NR Kid', birth_date => '2015-01-01' } );

my $s     = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 1,
    waitlist => { kind => 'queue', offer_hold_hours => 48 } );
my $price = session_offer( $db, $s, price_cents => 5000 );
my $booking = Registry::DAO::Entitlement->grant( $db, {
    holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
    starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } );
$WAIT->join_and_tell( $db, { resource_id => $s->id, family_member_id => $kid->id, payer_user_id => $payer->id } );
$booking->end( $db, 'refunded', 're_nr' );

# registry's run right to session-checkout, which import gave it.
my ($right) = map { Registry::DAO::Entitlement->find( $db, { offer_version_id => $_ } ) }
    $db->query( q{SELECT v.id FROM registry.offer_versions v JOIN registry.resources r ON r.id = v.resource_id
                   WHERE r.name = 'run:session-checkout'} )->arrays->flatten->each;
ok $right, 'registry holds the right to run session-checkout';
$right->end( $db, 'expired', 'run right lapsed' );

sub offered_mail () {
    $db->query( q{SELECT count(*) FROM notifications WHERE user_id = ? AND type = 'waitlist_offered'}, $payer->id )->array->[0];
}

subtest 'no offer while the studio cannot run the checkout' => sub {
    is $WAIT->offer_next( $db, $s->id ), undef, 'no offer is made';
    is $WAIT->find( $db, { resource_id => $s->id, family_member_id => $kid->id }, 'id' )->state, 'waiting', 'the entry keeps waiting';
    is offered_mail(), 0, 'and no email is queued';
};

subtest 'the offer is made once the right is back' => sub {
    my $registry = Registry::DAO::Tenant->find( $db, { slug => 'registry' } );
    Test::Registry::OperatorRight::grant_in_schema( $dao, 'registry', $registry->id, 'run:session-checkout' );
    my $entry = $WAIT->offer_next( $db, $s->id );
    ok $entry, 'the seat is offered';
    is offered_mail(), 1, 'and the email is queued';
};

done_testing;
