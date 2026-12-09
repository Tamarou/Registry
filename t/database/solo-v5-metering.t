#!/usr/bin/env perl
# ABOUTME: solo-v5-metering publishes Solo v5 with email sending, two meters at $0 and a 200 bulk-email allowance a verified domain lifts.
# ABOUTME: It moves each v4 holder onto v5, drops the daily mail cap setting, refuses a changed price or a linked payment; revert is one-way.

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Capture::Tiny qw( capture_stderr );
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::Pg;
use Mojo::JSON qw( decode_json );
use experimental 'signatures';

my $CHANGE = 'solo-v5-metering';
my $SOLO   = '00000000-0000-0000-0002-000000000001';
my $EMAIL  = '00000000-0000-0000-0001-000000000002';
my $CAP    = 'unverified_tenant_daily_mail_cap';

sub md5_uuid ($s) { require Digest::MD5; my $h = Digest::MD5::md5_hex($s); $h =~ s/^(.{8})(.{4})(.{4})(.{4})(.{12})$/$1-$2-$3-$4-$5/r }

my $sqitch = App::Sqitch->new();

# A database deployed to the change's parent, where Solo v4 is current.
sub at_parent () {
    my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
    return ( $pg, Mojo::Pg->new( $pg->uri )->db );
}

sub deploy ($pg) { $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE ) }

sub solo_current ($db) {
    return $db->query( q{SELECT v.*, p.fraction FROM registry.offer_versions v
                           JOIN registry.offer_version_payment_plans p
                             ON p.offer_version_id = v.id AND p.id = 'revenue_share'
                          WHERE v.offer_id = ? AND v.published_at IS NOT NULL AND v.superseded_at IS NULL}, $SOLO )
        ->expand->hash;
}

sub tenant_holding ( $db, $version_id, $slug, $terms = '2026-11-01' ) {
    my $tenant = $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?) RETURNING id', "T $slug", $slug )
        ->array->[0];
    my $e = $db->query( q{INSERT INTO registry.entitlements
                              (holder_tenant_id, offer_version_id, payment_plan_id, in_effect, terms_version)
                          VALUES (?, ?, 'revenue_share', tstzrange(now() - interval '1 day', NULL, '[)'), ?)
                          RETURNING id}, $tenant, $version_id, $terms )->array->[0];
    return ( $tenant, $e );
}

subtest 'solo v5 meters email and runs at zero and allows 200 bulk emails' => sub {
    my ( $pg, $db ) = at_parent();
    my $v4 = solo_current($db);
    is $v4->{version}, 4, 'Solo v4 is current at the parent';
    lives_ok { deploy($pg) } 'the deploy runs';

    my $v5 = solo_current($db);
    is $v5->{version}, 5, 'Solo v5 is current';
    is $v5->{id}, md5_uuid('solo-v5-metering/version'), 'at its fixed id';
    ok $db->query( 'SELECT superseded_at IS NOT NULL FROM registry.offer_versions WHERE id = ?', $v4->{id} )->array->[0],
        'Solo v4 is superseded';
    ok $db->query( 'SELECT count(*) = 1 FROM registry.offer_version_resources WHERE offer_version_id = ? AND resource_id = ?',
        $v5->{id}, $EMAIL )->array->[0], 'its set lists email sending';
    my $set = sub ($id) { $db->query( 'SELECT resource_id FROM registry.offer_version_resources WHERE offer_version_id = ? ORDER BY 1', $id )
        ->arrays->flatten->to_array };
    is_deeply [ grep { $_ ne $EMAIL } $set->( $v5->{id} )->@* ], [ grep { $_ ne $EMAIL } $set->( $v4->{id} )->@* ],
        'and is otherwise v4\'s set';
    is_deeply [ $v5->@{qw( price_cents currency fraction units_per_acceptance per_booking_cap )} ],
        [ $v4->@{qw( price_cents currency fraction units_per_acceptance per_booking_cap )} ], 'v4\'s price, fee, units and cap';
    is_deeply $db->query( 'SELECT meter_key, unit_price_cents, currency, labels FROM registry.offer_version_meters
                            WHERE offer_version_id = ? ORDER BY meter_key', $v5->{id} )->expand->arrays->to_array,
        [ [ 'email_sends', 0, 'usd', {} ], [ 'workflow_runs', 0, 'usd', {} ] ], 'meters email_sends and workflow_runs at 0 usd';
    # The label is compared in SQL: how Perl decodes JSON true differs between Perl builds.
    ok $db->query( q{SELECT policies->'allowances'->0->'labels' = '{"bulk": true}'::jsonb FROM registry.offer_versions WHERE id = ?}, $v5->{id} )
        ->array->[0], 'the allowance is for bulk mail';
    is_deeply [ map { +{ %$_, labels => {} } } $v5->{policies}{allowances}->@* ],
        [ { resource => 'email sending', labels => {}, units => 200,
            lifted_by => [ { kind => 'holder_has_verified_domain' } ] } ],
        'with the 200 allowance a verified domain lifts';
    delete $v5->{policies}{allowances};
    is_deeply $v5->{policies}, $v4->{policies}, 'and v4\'s policies otherwise';
    undef $db;
};

subtest 'a v4 holder moves to v5 under the new terms version' => sub {
    my ( $pg, $db ) = at_parent();
    my $v4 = solo_current($db);
    my ( $tenant_id, $old_id ) = tenant_holding( $db, $v4->{id}, 'holds_v4' );
    lives_ok { deploy($pg) } 'the deploy runs';
    my $v5  = solo_current($db);
    my $old = $db->query( 'SELECT * FROM registry.entitlements WHERE id = ?', $old_id )->hash;
    is $old->{state},        'expired',               'the v4 entitlement ended expired';
    is $old->{ended_reason}, 'superseded by Solo v5', 'superseded by Solo v5';
    my $moved = $db->query( q{SELECT *, lower(in_effect) = ? AS from_end FROM registry.entitlements
                               WHERE holder_tenant_id = ? AND state = 'active'}, $old->{ended_at}, $tenant_id )->hash;
    is $moved->{offer_version_id}, $v5->{id},       'the tenant holds v5';
    is $moved->{payment_plan_id},  'revenue_share', 'on the same plan';
    is $moved->{terms_version},    '2026-12-05',    'under the terms version that states the meters';
    ok $moved->{from_end}, 'from the instant v4 ended';
    undef $db;
};

subtest 'refuses holders whose entitlement links a payment' => sub {
    my ( $pg, $db ) = at_parent();
    my $v4     = solo_current($db);
    my $tenant = $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('T paid_v4', 'paid_v4') RETURNING id} )->array->[0];
    my $user   = $db->query( q{INSERT INTO registry.users (username) VALUES ('paid_v4_payer') RETURNING id} )->array->[0];
    my $payment = $db->query( 'INSERT INTO registry.payments (user_id) VALUES (?) RETURNING id', $user )->array->[0];
    $db->query( q{INSERT INTO registry.entitlements
                      (holder_tenant_id, offer_version_id, payment_plan_id, in_effect, payment_id, payment_share_cents)
                  VALUES (?, ?, 'revenue_share', tstzrange(now() - interval '1 day', NULL, '[)'), ?, 0)},
        $tenant, $v4->{id}, $payment );
    my $err = capture_stderr { dies_ok { deploy($pg) } 'the deploy fails' };
    like $err, qr/cannot move Solo v4 holders \[paid_v4\] to v5: their entitlements link a payment/, 'naming why';
    is solo_current($db)->{id}, $v4->{id}, 'Solo v4 is still current';
    undef $db;
};

subtest 'refuses when v5 differs from v4 in more than its allowances' => sub {
    my ( $pg, $db ) = at_parent();
    my $v4 = solo_current($db);
    tenant_holding( $db, $v4->{id}, 'still_v4' );
    # Stands in for a migration that copied v4's terms wrongly: v5's draft is priced.
    $db->query( q{CREATE FUNCTION reprice() RETURNS trigger LANGUAGE plpgsql AS $$
                  BEGIN NEW.price_cents := 100; RETURN NEW; END $$} );
    $db->query( q{CREATE TRIGGER reprice BEFORE INSERT ON registry.offer_versions FOR EACH ROW
                  WHEN (NEW.id = md5('solo-v5-metering/version')::uuid)
                  EXECUTE FUNCTION reprice()} );
    my $err = capture_stderr { dies_ok { deploy($pg) } 'the deploy fails' };
    like $err, qr/Solo v5 must keep v4/, 'naming why';
    is solo_current($db)->{id}, $v4->{id}, 'Solo v4 is still current';
    is $db->query( q{SELECT count(*) FROM registry.entitlements e JOIN registry.tenants t ON t.id = e.holder_tenant_id
                      WHERE t.slug = 'still_v4' AND e.state = 'active' AND e.offer_version_id = ?}, $v4->{id} )
        ->array->[0], 1, 'its holder still holds v4';
    undef $db;
};

subtest 'refuses when a v5 meter has a price' => sub {
    my ( $pg, $db ) = at_parent();
    my $v4 = solo_current($db);
    tenant_holding( $db, $v4->{id}, 'priced_v4' );
    # Stands in for a migration that priced a meter: holders move without agreeing again.
    $db->query( q{CREATE FUNCTION price_meter() RETURNS trigger LANGUAGE plpgsql AS $$
                  BEGIN NEW.unit_price_cents := 5; RETURN NEW; END $$} );
    $db->query( q{CREATE TRIGGER price_meter BEFORE INSERT ON registry.offer_version_meters FOR EACH ROW
                  WHEN (NEW.offer_version_id = md5('solo-v5-metering/version')::uuid)
                  EXECUTE FUNCTION price_meter()} );
    my $err = capture_stderr { dies_ok { deploy($pg) } 'the deploy fails' };
    like $err, qr/Solo v5 meters must be free/, 'naming why';
    is solo_current($db)->{id}, $v4->{id}, 'Solo v4 is still current';
    undef $db;
};

subtest 'the daily cap setting is gone' => sub {
    my ( $pg, $db ) = at_parent();
    ok $db->query( 'SELECT 1 FROM registry.platform_settings WHERE key = ?', $CAP )->rows, 'it exists at the parent';
    deploy($pg);
    ok !$db->query( 'SELECT 1 FROM registry.platform_settings WHERE key = ?', $CAP )->rows, 'and is gone after';
    undef $db;
};

subtest 'revert restores v4 as current, once nobody holds v5' => sub {
    my ( $pg, $db ) = at_parent();
    my $v4 = solo_current($db);
    deploy($pg);
    lives_ok { $sqitch->run( 'sqitch', 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" ) } 'the revert runs';
    is solo_current($db)->{id}, $v4->{id}, 'Solo v4 is current again';
    is $db->query( q{SELECT count(*) FROM registry.offer_versions WHERE id = ?}, md5_uuid('solo-v5-metering/version') )
        ->array->[0], 0, 'Solo v5 is gone';
    is $db->query( q{SELECT count(*) FROM registry.offer_version_meters WHERE offer_version_id = ?},
        md5_uuid('solo-v5-metering/version') )->array->[0], 0, 'with its meters';
    ok !$db->query( 'SELECT 1 FROM registry.platform_settings WHERE key = ?', $CAP )->rows, 'the cap setting is not restored';

    deploy($pg);
    tenant_holding( $db, solo_current($db)->{id}, 'holds_v5', '2026-12-05' );
    my $err = capture_stderr { dies_ok { $sqitch->run( 'sqitch', 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" ) } 'refuses' };
    like $err, qr/tenants \[holds_v5\] hold Solo v5/, 'naming the holder';
    undef $db;
};

done_testing;
