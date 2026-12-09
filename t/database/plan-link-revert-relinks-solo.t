#!/usr/bin/env perl
# ABOUTME: Reverting platform-entitlement-replaces-plan-link relinks a holder of any Solo version to the launch plan.
# ABOUTME: A holder of Solo v2 once fell to no link, and so to 0%, under the old code.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Test::Registry::Postgres;
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE  = 'platform-entitlement-replaces-plan-link';
my $SOLO_V1 = '00000000-0000-0000-0003-000000000001';

my $pgsql = test_postgresql() or plan skip_all => $Test::PostgreSQL::errstr;
my $uri   = $pgsql->uri;

sub sqitch (@args) {
    my ( undef, $err, $ok ) = capture { eval { App::Sqitch->new->run( 'sqitch', @args, '-t', $uri ); 1 } };
    die $err unless $ok;
}

lives_ok { sqitch( 'deploy', '--to', $CHANGE ) } 'deploy to the change succeeds';
my $db = Mojo::Pg->new($uri)->db;

my $SOLO_V2 = $db->query(q{SELECT md5('plan-link-revert/solo-v2')::uuid})->array->[0];

# Solo v2: v1's terms and plan, published, with v1 stepping down.
my $tx = $db->begin;
$db->query( q{
    INSERT INTO registry.offer_versions
        (id, offer_id, version, resource_id, price_cents, currency, units_per_acceptance, per_booking_cap, policies, conditions)
    SELECT md5('plan-link-revert/solo-v2')::uuid, offer_id, version + 1, resource_id, price_cents, currency,
           units_per_acceptance, per_booking_cap, policies, conditions
      FROM registry.offer_versions WHERE id = ?}, $SOLO_V1 );
$db->query( q{INSERT INTO registry.offer_version_payment_plans (offer_version_id, id, kind, fraction)
              SELECT md5('plan-link-revert/solo-v2')::uuid, id, kind, fraction
                FROM registry.offer_version_payment_plans WHERE offer_version_id = ?}, $SOLO_V1 );
$db->query( q{UPDATE registry.offer_versions SET superseded_at = now() WHERE id = ?}, $SOLO_V1 );
$db->query( q{UPDATE registry.offer_versions SET published_at = now() WHERE id = md5('plan-link-revert/solo-v2')::uuid} );
$tx->commit;

sub holder ( $slug, $version ) {
    my $id = $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?) RETURNING id', $slug, $slug )->array->[0];
    $db->query( q{INSERT INTO registry.entitlements (holder_tenant_id, offer_version_id, payment_plan_id, in_effect)
                  VALUES (?, ?, 'revenue_share', tstzrange(now(), NULL, '[)'))}, $id, $version );
    return $id;
}
my %t = ( v1 => holder( 'holds_v1', $SOLO_V1 ), v2 => holder( 'holds_v2', $SOLO_V2 ) );
my $none = $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('no_solo', 'no_solo') RETURNING id} )->array->[0];

lives_ok { sqitch( 'revert', '--to', "$CHANGE^", '-y' ) } 'the revert runs';
$db = Mojo::Pg->new($uri)->db;

my $launch = $db->query( q{SELECT id FROM registry.pricing_plans WHERE metadata->>'launch_rate' = 'true' AND superseded_at IS NULL} )->array->[0];
ok $launch, 'there is a launch plan to relink to';
sub link_of ($id) { $db->query( 'SELECT platform_pricing_plan_id FROM registry.tenants WHERE id = ?', $id )->array->[0] }

is link_of( $t{v1} ), $launch, 'a Solo v1 holder is relinked';
is link_of( $t{v2} ), $launch, 'a Solo v2 holder is relinked too';
is link_of($none), undef, 'a tenant holding no Solo stays unlinked';

done_testing;
