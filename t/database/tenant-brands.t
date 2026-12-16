#!/usr/bin/env perl
# ABOUTME: The tenant-brands migration adds registry.tenant_brands, one brand row per tenant, and seeds the platform's.
# ABOUTME: Its CHECKs refuse partial logo triples, malformed accents and unsafe logo types or digests; verify needs the platform row.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Test::Registry::Postgres;
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE   = 'tenant-brands';
my $PLATFORM = '00000000-0000-0000-0000-000000000000';
my $SHA      = 'a' x 64;
my $sqitch   = App::Sqitch->new();

my $pg = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE );
my $db = Mojo::Pg->new( $pg->uri )->db;

my $tenant = $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Brand Test', 'brand_test') RETURNING id} )->array->[0];

# Each attempt runs in its own savepointed transaction, so a refused row leaves nothing behind.
sub refused ( $sql, @bind ) {
    my $tx = $db->begin;
    my $ok = eval { $db->query( $sql, @bind ); 1 };
    undef $tx;
    return !$ok;
}

sub brand_row (%cols) {
    my @names = ( 'tenant_id', sort keys %cols );
    my $list  = join ', ', @names;
    my $marks = join ', ', map {'?'} @names;
    return ( "INSERT INTO registry.tenant_brands ($list) VALUES ($marks)", $tenant, map { $cols{$_} } sort keys %cols );
}

subtest 'the table, its CHECKs and the platform row exist' => sub {
    ok $db->query(q{SELECT to_regclass('registry.tenant_brands') IS NOT NULL})->array->[0], 'registry.tenant_brands exists';
    my $checks = $db->query(
        q{SELECT count(*) FROM pg_constraint WHERE conrelid = 'registry.tenant_brands'::regclass AND contype = 'c'} )->array->[0];
    is $checks, 6, 'six CHECKs: display name, accent, logo size, logo type, digest and the logo triple';
    is $db->query( q{SELECT display_name FROM registry.tenant_brands WHERE tenant_id = ?}, $PLATFORM )->array->[0],
        'Tiny Art Empire', q{the platform's display name is data};
};

subtest 'refuses a second row for one tenant' => sub {
    ok !refused( brand_row( display_name => 'First' ) ), 'the first row is accepted';
    $db->query( brand_row( display_name => 'First' ) );
    ok refused( brand_row( display_name => 'Second' ) ), 'a second row for the tenant is refused';
    is_deeply $db->query( q{SELECT display_name FROM registry.tenant_brands WHERE tenant_id = ?}, $tenant )->arrays->to_array,
        [ ['First'] ], 'the first row is unchanged';
    $db->query( q{DELETE FROM registry.tenant_brands WHERE tenant_id = ?}, $tenant );
};

subtest 'refuses every partial logo triple' => sub {
    ok refused( brand_row( logo => 'x' ) ), 'logo without logo_type or logo_sha256';
    ok refused( brand_row( logo => 'x', logo_type => 'image/png' ) ), 'logo without logo_sha256';
    ok refused( brand_row( logo => 'x', logo_sha256 => $SHA ) ), 'logo without logo_type';
    ok refused( brand_row( logo_sha256 => $SHA ) ), 'logo_sha256 without logo';
    ok refused( brand_row( logo_type => 'image/png' ) ), 'logo_type without logo';
    ok refused( brand_row( logo_type => 'image/png', logo_sha256 => $SHA ) ), 'logo_type and logo_sha256 without logo';
    ok !refused( brand_row( logo => undef, logo_type => undef, logo_sha256 => undef ) ), 'an all-NULL triple is accepted';
    ok !refused( brand_row( logo => 'x', logo_type => 'image/png', logo_sha256 => $SHA ) ), 'a whole triple is accepted';
};

subtest 'refuses malformed accents' => sub {
    for my $accent ( '#BF349A', '#fff', 'bf349a', '#bf349a00', '#gggggg', '', '#fff;}body{x:y' ) {
        ok refused( brand_row( accent_color => $accent ) ), "accent '$accent' is refused";
    }
    ok !refused( brand_row( accent_color => '#bf349a' ) ), 'a lowercase six-digit hex accent is accepted';
};

subtest 'refuses unsafe logo_type and sha' => sub {
    for my $type ( 'text/html', 'image/gif', 'image/svg+xml; charset=x' ) {
        ok refused( brand_row( logo => 'x', logo_type => $type, logo_sha256 => $SHA ) ), "logo_type '$type' is refused";
    }
    for my $type ( 'image/svg+xml', 'image/png', 'image/webp' ) {
        ok !refused( brand_row( logo => 'x', logo_type => $type, logo_sha256 => $SHA ) ), "logo_type '$type' is accepted";
    }
    for my $sha ( '../x', 'A' x 64, 'a' x 63 ) {
        ok refused( brand_row( logo => 'x', logo_type => 'image/png', logo_sha256 => $sha ) ), "logo_sha256 '$sha' is refused";
    }
    ok refused( brand_row( logo => 'x' x 262145, logo_type => 'image/png', logo_sha256 => $SHA ) ), 'a logo over 256KB is refused';
};

subtest 'ON DELETE CASCADE removes the row with its tenant' => sub {
    my $gone = $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Gone', 'brand_gone') RETURNING id} )->array->[0];
    $db->query( q{INSERT INTO registry.tenant_brands (tenant_id, display_name) VALUES (?, 'Gone')}, $gone );
    $db->query( q{DELETE FROM registry.tenants WHERE id = ?}, $gone );
    is $db->query( q{SELECT count(*) FROM registry.tenant_brands WHERE tenant_id = ?}, $gone )->array->[0], 0, 'the brand row went with its tenant';
};

subtest 'verify fails without the platform row' => sub {
    $db->query( q{DELETE FROM registry.tenant_brands WHERE tenant_id = ?}, $PLATFORM );
    my ( $out, $err, $ok ) = capture { eval { $sqitch->run( 'sqitch', 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ); 1 } };
    ok !$ok, 'sqitch verify fails';
    like "$out$err$@", qr/platform/i, 'and names the missing platform row';
    $db->query( q{INSERT INTO registry.tenant_brands (tenant_id, display_name) VALUES (?, 'Tiny Art Empire')}, $PLATFORM );
    ok eval { $sqitch->run( 'sqitch', 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ); 1 }, 'verify passes with it back' or diag $@;
};

subtest 'revert and redeploy keep one platform row' => sub {
    my $tenants = $db->query(q{SELECT id, name, slug FROM registry.tenants ORDER BY id})->arrays->to_array;
    $sqitch->run( 'sqitch', 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" );
    ok !$db->query(q{SELECT to_regclass('registry.tenant_brands') IS NOT NULL})->array->[0], 'revert drops the table';
    is_deeply $db->query(q{SELECT id, name, slug FROM registry.tenants ORDER BY id})->arrays->to_array, $tenants,
        'revert leaves registry.tenants rows untouched';
    ok eval { $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE ); 1 }, 'deploy again succeeds' or diag $@;
    is $db->query( q{SELECT count(*) FROM registry.tenant_brands WHERE tenant_id = ?}, $PLATFORM )->array->[0], 1,
        'exactly one platform row';
};

undef $db;
done_testing;
