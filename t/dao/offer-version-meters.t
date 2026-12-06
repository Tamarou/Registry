#!/usr/bin/env perl
# ABOUTME: An offer version carries meters and holder allowances, frozen at publish; a resource carries everyone-limits.
# ABOUTME: Also the holder_has_verified_domain condition, and which entitlement a use is recorded against.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Mojo::JSON qw( true to_json );

use Test::Registry::DB;
use Test::Registry::Offers qw( offer_terms );
use Registry::DAO::Tenant;
use Registry::DAO::Offer;
use Registry::DAO::OfferVersion;
use Registry::DAO::Entitlement;
use Registry::DAO::MeteringEvent;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $EMAIL = '00000000-0000-0000-0001-000000000002';    # the seeded `email sending` resource

my $made = 0;
sub new_tenant ($slug) {
    my $tenant = Registry::DAO::Tenant->create( $db, { name => "Studio $slug", slug => $slug } );
    $db->query( 'SELECT clone_schema(dest_schema => ?)', $slug );
    return $tenant;
}

sub draft_with (%more) {
    my $policies = { refund => { kind => 'none' }, ( $more{allowances} ? ( allowances => delete $more{allowances} ) : () ) };
    return Registry::DAO::Offer->create( $db, { name => 'Metered ' . ++$made } )
        ->draft( $db, offer_terms( $EMAIL, policies => $policies, %more ) );
}

sub set_stripe_ids ( $v, $meter, $price ) {
    $db->query( 'UPDATE offer_version_meters SET stripe_meter_id = ?, stripe_price_id = ? WHERE offer_version_id = ?',
        $meter, $price, $v->id );
}

my %allowance = ( resource => 'email sending', labels => { bulk => true }, units => 200,
                  lifted_by => [ { kind => 'holder_has_verified_domain' } ] );

subtest 'a version carries meters and allowances, frozen at publish' => sub {
    my $v = draft_with( meters => [ { meter_key => 'email_sends', unit_price_cents => 0 } ], allowances => [ \%allowance ] );
    $v->publish($db);
    my $meters = $v->meters($db);
    is_deeply [ map { $_->{meter_key} } @$meters ], ['email_sends'], 'its meter';
    is $meters->[0]{currency}, $v->currency, 'a meter takes the version\'s currency by default';
    is_deeply $meters->[0]{labels}, {}, 'and no label filter';
    is to_json( $v->allowances ), to_json( [ \%allowance ] ), 'its allowances, read from policies';
    is_deeply draft_with()->allowances, [], 'none when absent';
    throws_ok { $db->insert( 'offer_version_meters', { offer_version_id => $v->id, meter_key => 'workflow_runs',
        unit_price_cents => 0, currency => 'usd' } ) } qr/published/, 'a published version takes no meter';
    lives_ok { set_stripe_ids( $v, 'mtr_1', 'price_1' ) } 'stripe ids are filled once';
    throws_ok { set_stripe_ids( $v, 'mtr_2', 'price_2' ) } qr/published/, 'and not changed';
    throws_ok { $db->query( 'UPDATE offer_version_meters SET unit_price_cents = 5 WHERE offer_version_id = ?', $v->id ) }
        qr/published/, 'nor is its price';
    throws_ok { $db->query('TRUNCATE offer_version_meters') } qr/published/, 'no truncate';
};

subtest 'a draft meter may change' => sub {
    my $v = draft_with( meters => [ { meter_key => 'workflow_runs', unit_price_cents => 1, currency => 'eur' } ] );
    lives_ok { $db->query( 'UPDATE offer_version_meters SET unit_price_cents = 2 WHERE offer_version_id = ?', $v->id ) } 'edited';
    is $v->meters($db)->[0]{currency}, 'eur', 'with its own currency';
};

subtest 'a draft names only a meter\'s own fields' => sub {
    my $other = draft_with();
    my $meter = { meter_key => 'email_sends', unit_price_cents => 0 };
    throws_ok { draft_with( meters => [ { %$meter, offer_version_id => $other->id } ] ) } qr/offer_version_id/, 'not another version';
    throws_ok { draft_with( meters => [ { %$meter, stripe_meter_id => 'mtr_x' } ] ) } qr/stripe_meter_id/, 'not a stripe id';
    throws_ok { draft_with( meters => [ { %$meter, stripe_price_id => 'price_x' } ] ) } qr/stripe_price_id/, 'nor a price id';
    is scalar $other->meters($db)->@*, 0, 'nothing was written onto the other version';
};

subtest 'a published version\'s meters cannot be removed, renamed, moved or unset' => sub {
    my $v     = draft_with( meters => [ { meter_key => 'email_sends', unit_price_cents => 0 } ] );
    my $other = draft_with();    # a draft: the move is refused for the published source alone
    $v->publish($db);
    set_stripe_ids( $v, 'mtr_1', 'price_1' );
    my $where = 'WHERE offer_version_id = ?';
    throws_ok { $db->query( "DELETE FROM offer_version_meters $where", $v->id ) } qr/published/, 'delete';
    throws_ok { $db->query( "UPDATE offer_version_meters SET meter_key = 'workflow_runs' $where", $v->id ) } qr/published/, 'rename';
    throws_ok { $db->query( "UPDATE offer_version_meters SET offer_version_id = ? $where", $other->id, $v->id ) }
        qr/published/, 'move to another version';
    throws_ok { $db->query( "UPDATE offer_version_meters SET stripe_meter_id = NULL $where", $v->id ) } qr/published/, 'unset the stripe meter id';
    throws_ok { $db->query( "UPDATE offer_version_meters SET stripe_price_id = NULL $where", $v->id ) } qr/published/, 'unset the stripe price id';
    is_deeply [ map { $_->{stripe_meter_id} } $v->meters($db)->@* ], ['mtr_1'], 'the meter is as it was';
};

subtest 'meters are ordered by key' => sub {
    my $v = draft_with( meters => [ map { { meter_key => $_, unit_price_cents => 0 } } qw( workflow_runs email_sends ) ] );
    is_deeply [ map { $_->{meter_key} } $v->meters($db)->@* ], [qw( email_sends workflow_runs )];
};

subtest 'shapes are refused' => sub {
    throws_ok { draft_with( meters => [ { meter_key => 'tokens', unit_price_cents => 0 } ] ) } qr/meter_key/, 'unknown meter';
    throws_ok { draft_with( meters => [ { meter_key => 'email_sends', unit_price_cents => -1 } ] ) } qr/unit_price_cents/, 'negative price';
    throws_ok { draft_with( allowances => [ { %allowance, units => -1 } ] ) } qr/allowance/, 'negative units';
    throws_ok { draft_with( allowances => [ { %allowance, units => 1.5 } ] ) } qr/allowance/, 'fractional units';
    throws_ok { draft_with( allowances => [ { %allowance, lifted_by => [ { kind => 'moon_is_full' } ] } ] ) } qr/condition/, 'unknown lifting condition';
    throws_ok { draft_with( allowances => [ { %allowance, extra => 1 } ] ) } qr/allowance/, 'unknown key';
    throws_ok { draft_with( allowances => { %allowance } ) } qr/allowance/, 'a list, not an object';
    lives_ok  { draft_with( allowances => [ { resource => 'email sending', units => 0 } ] ) } 'labels and lifted_by are optional';
    my %judged = ( before => { at => '2030-01-01T00:00:00Z' }, family_holds_entitlement => {}, holder_is_offerer => {} );
    throws_ok { draft_with( allowances => [ { %allowance, lifted_by => [ { kind => $_, %{ $judged{$_} } } ] } ] ) } qr/cannot lift an allowance/,
        "'$_' needs context a holder check has" for sort keys %judged;
};

subtest 'the database refuses a bad allowance too' => sub {
    my $v = draft_with();
    throws_ok { $db->query( q{UPDATE offer_versions SET policies = policies || '{"allowances":[{"resource":"x","units":-1}]}' WHERE id = ?}, $v->id ) }
        qr/offer_versions_allowances_shape/, 'raw SQL cannot slip one in';
};

subtest 'an allowance on a resource the version does not buy is not published' => sub {
        throws_ok { draft_with( allowances => [ { %allowance, resource => 'operator' } ] )->publish($db) }
        qr/limits operator, which it does not buy/, 'refused';
    lives_ok { draft_with( allowances => [ \%allowance ] )->publish($db) } 'one it buys is fine';
};

subtest 'resource limits' => sub {
    my %limit = ( meter => 'tenant_signups', counts => 'everyone', period => { kind => 'day', zone => 'America/New_York' },
                  units => 10, when_full => 'waitlist', offer_hold_hours => 48 );
    my $set = sub ($limits) { $db->update( 'resources', { limits => { -json => $limits } }, { id => $EMAIL } ) };
    lives_ok { $set->( [ \%limit ] ) } 'a full limit';
    is_deeply Registry::DAO::Resource->find( $db, { id => $EMAIL } )->limits, [ \%limit ] , 'read back as a list';
    lives_ok { $set->( [ { meter => 'tenant_signups', counts => 'everyone', units => 10, when_full => 'refuse' } ] ) } 'refuse, with no period (all time)';
    throws_ok { $db->query(q{UPDATE resources SET limits = '[{"meter":"tenant_signups","units":10}]'}) } qr/limits/, 'units alone';
    throws_ok { $set->( [ { %limit, offer_hold_hours => undef } ] ) } qr/limits/, 'a waitlist needs its hold hours';
    throws_ok { $set->( [ { %limit, units => -1 } ] ) } qr/limits/, 'negative units';
    throws_ok { $set->( [ { %limit, counts => 'holder' } ] ) } qr/limits/, 'counts everyone';
    throws_ok { $set->( [ { %limit, when_full => 'shrug' } ] ) } qr/limits/, 'when_full';
    throws_ok { $set->( [ { %limit, period => { kind => 'week', zone => 'UTC' } } ] ) } qr/limits/, 'period kind';
    throws_ok { $set->( [ { %limit, period => { kind => 'day', zone => 'Mars/Olympus' } } ] ) } qr/limits/, 'period zone';
    throws_ok { $set->( [ { %limit, offer_hold_hours => 0 } ] ) } qr/limits/, 'hold hours from 1';
    throws_ok { $set->( [ { %limit, offer_hold_hours => 10000 } ] ) } qr/limits/, 'to 9999';
    throws_ok { $set->( [ { %limit, meter => 'tokens' } ] ) } qr/limits/, 'meter key';
    throws_ok { $set->( [ { %limit, extra => 1 } ] ) } qr/limits/, 'unknown key';
    throws_ok { $set->( {} ) } qr/limits/, 'a list';
    $set->( [] );
};

subtest 'holder_has_verified_domain' => sub {
    my ( $verified, $pending, $none ) = map { new_tenant($_) } qw( verifiedstudio pendingstudio nodomainstudio );
    $db->query( q{INSERT INTO registry.tenant_domains (tenant_id, domain, status, verified_at) VALUES (?, 'v.example.com', 'verified', now())}, $verified->id );
    $db->query( q{INSERT INTO registry.tenant_domains (tenant_id, domain, status) VALUES (?, 'p.example.com', 'pending')}, $pending->id );
    my $c = { kind => 'holder_has_verified_domain' };
    ok  Registry::DAO::OfferVersion->condition_met( $db, $c, { holder_tenant_id => $verified->id } ), 'verified';
    ok !Registry::DAO::OfferVersion->condition_met( $db, $c, { holder_tenant_id => $pending->id } ), 'pending';
    ok !Registry::DAO::OfferVersion->condition_met( $db, $c, { holder_tenant_id => $none->id } ), 'no domain';
    lives_ok { draft_with( conditions => [$c] ) } 'a version may carry it';
    throws_ok { draft_with( conditions => [ { %$c, domain => 'x' } ] ) } qr/malformed/, 'it takes no fields';
    my $v = draft_with( conditions => [$c] );
    is_deeply $v->unmet_conditions( $db, { at => '2026-01-01T00:00:00Z', holder_tenant_id => $pending->id } ),
        ['This is for a studio with a verified domain.'], 'its sentence';
    is_deeply $v->unmet_conditions( $db, { at => '2026-01-01T00:00:00Z', holder_tenant_id => $verified->id } ), [], 'met';
};

subtest 'a use is recorded against a version carrying its meter first' => sub {
    my $tenant = new_tenant('twograntstudio');
    my $plain  = draft_with()->publish($db);
    my $meter  = draft_with( meters => [ { meter_key => 'email_sends', unit_price_cents => 0 } ] )->publish($db);
    my $grant  = sub ( $v, $at ) { Registry::DAO::Entitlement->create( $db, {
        holder_tenant_id => $tenant->id, offer_version_id => $v->id, payment_plan_id => 'pay', starts_at => $at } ) };
    my $first  = $grant->( $plain, '2020-01-01T00:00:00Z' );
    my $second = $grant->( $meter, '2021-01-01T00:00:00Z' );
    my $for    = sub (@meter) { Registry::DAO::MeteringEvent->entitlement_for( $db, $tenant->id, 'email sending', @meter )->id };
    is $for->('email_sends'), $second->id, 'the later one that carries the meter beats the earlier one that does not';
    is $for->('workflow_runs'), $first->id, 'none carrying the meter: the earliest';
    is $for->(), $first->id, 'no meter asked: the earliest';
    my $third = $grant->( draft_with( meters => [ { meter_key => 'email_sends', unit_price_cents => 0 } ] )->publish($db), '2022-01-01T00:00:00Z' );
    is $for->('email_sends'), $second->id, 'of several carrying it, the earliest';
};

done_testing;
