#!/usr/bin/env perl
# ABOUTME: A tenant's triggers match registry's pg_get_triggerdef, whether cloned after the change or provisioned before it.
# ABOUTME: registry.sync_tenant_code carries a changed trigger function into a tenant cloned earlier.

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Test::Registry::Postgres;
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE = 'clone-schema-keeps-triggers';

my $pgsql = test_postgresql() or plan skip_all => $Test::PostgreSQL::errstr;
my $uri   = $pgsql->uri;

sub sqitch (@args) {
    my ( undef, $err, $ok ) = capture { eval { App::Sqitch->new->run( 'sqitch', @args ); 1 } };
    die $err unless $ok;
}

lives_ok { sqitch( 'deploy', '-t', $uri, '--to', "$CHANGE^" ) } 'deploy to the parent succeeds';
my $db = Mojo::Pg->new($uri)->db;

sub provision ($slug) {
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', $slug, $slug );
    $db->query( 'SELECT registry.clone_schema(dest_schema => ?)', $slug );
}

# A probe trigger function and table, so a later function change is visible
# without touching a production rule.
$db->query($_) for (
    'CREATE TABLE registry.sync_probe (n int)',
    q{CREATE FUNCTION registry.sync_probe_check() RETURNS trigger LANGUAGE plpgsql AS
      $f$ BEGIN IF NEW.n < 0 THEN RAISE EXCEPTION 'probe: negative'; END IF; RETURN NEW; END $f$},
    'CREATE TRIGGER sync_probe_check BEFORE INSERT ON registry.sync_probe FOR EACH ROW EXECUTE FUNCTION registry.sync_probe_check()',
);
provision('early');
lives_ok { sqitch( 'deploy', '-t', $uri, '--to', $CHANGE ) } 'deploy to the change succeeds';
provision('late');

# Triggers keyed by table and name, with the schema qualifier removed.
sub triggers ($schema) {
    my %t;
    my $rows = $db->query( q{
        SELECT c.relname, g.tgname, pg_get_triggerdef(g.oid) AS def, g.tgdeferrable
          FROM pg_trigger g JOIN pg_class c ON c.oid = g.tgrelid
         WHERE c.relnamespace = ?::regnamespace AND NOT g.tgisinternal
    }, $schema )->hashes;
    for my $r (@$rows) {
        ( my $def = $r->{def} ) =~ s/\b\Q$schema\E\.//g;
        $t{"$r->{relname}.$r->{tgname}"} = $def;
    }
    return \%t;
}

my $registry = triggers('registry');
ok scalar( keys %$registry ) > 5, 'registry has triggers to compare';

for my $tenant (qw( late early )) {
    subtest "$tenant has registry's triggers, definition for definition" => sub {
        my $got = triggers($tenant);
        is_deeply [ sort keys %$got ], [ sort keys %$registry ], 'the same triggers';
        for my $k ( sort keys %$registry ) {
            is $got->{$k}, $registry->{$k}, $k;
        }
    };
}

subtest 'the deferred constraint trigger stays deferred in a tenant' => sub {
    for my $tenant (qw( late early )) {
        ok $db->query( q{SELECT tgdeferrable AND tginitdeferred FROM pg_trigger
                          WHERE tgname = 'offer_versions_require_payment_plan'
                            AND tgrelid = format('%I.offer_versions', ?::text)::regclass}, $tenant )->array->[0],
            "$tenant: offer_versions_require_payment_plan is DEFERRABLE INITIALLY DEFERRED";
    }
};

subtest 'a tenant cloned before a function change enforces the new rule once synced' => sub {
    $db->query('INSERT INTO early.sync_probe VALUES (3)');    # allowed under the old rule
    $db->query( q{CREATE OR REPLACE FUNCTION registry.sync_probe_check() RETURNS trigger LANGUAGE plpgsql AS
      $f$ BEGIN IF NEW.n < 5 THEN RAISE EXCEPTION 'probe: below five'; END IF; RETURN NEW; END $f$} );
    lives_ok { $db->query('INSERT INTO early.sync_probe VALUES (3)') } 'before the sync the tenant still has the old rule';
    lives_ok { $db->query('SELECT registry.sync_tenant_code()') } 'sync_tenant_code runs';
    throws_ok { $db->query('INSERT INTO early.sync_probe VALUES (3)') } qr/below five/, 'a tenant cloned earlier enforces the new rule';
    throws_ok { $db->query('INSERT INTO late.sync_probe VALUES (3)') } qr/below five/, 'so does one cloned after the change';
    lives_ok { $db->query('INSERT INTO early.sync_probe VALUES (6)') } 'and still takes a good row';
};

subtest 'a tenant missing a table, or holding an odd function, does not block the others' => sub {
    provision($_) for qw( gappy odd );
    $db->query('DROP TABLE gappy.sync_probe');
    $db->query('DROP FUNCTION odd.sync_probe_check() CASCADE');
    $db->query('CREATE FUNCTION odd.sync_probe_check() RETURNS int LANGUAGE sql AS $f$ SELECT 1 $f$');
    $db->query( q{CREATE OR REPLACE FUNCTION registry.sync_probe_check() RETURNS trigger LANGUAGE plpgsql AS
      $f$ BEGIN IF NEW.n < 9 THEN RAISE EXCEPTION 'probe: below nine'; END IF; RETURN NEW; END $f$} );

    my $failed;
    local $SIG{__WARN__} = sub { };
    lives_ok { $failed = $db->query('SELECT registry.sync_tenant_code()')->array->[0] } 'the sync runs to the end';
    is_deeply $failed, ['odd'], 'and names the one tenant it could not sync';
    throws_ok { $db->query('INSERT INTO early.sync_probe VALUES (6)') } qr/below nine/, 'a normal tenant was synced';
    throws_ok { $db->query('INSERT INTO late.sync_probe VALUES (6)') } qr/below nine/, 'so was another';
    lives_ok { $db->query('SELECT 1 FROM gappy.offer_versions') } 'the tenant lacking a table is intact';

    throws_ok { sqitch( 'verify', '-t', $uri, '--from', $CHANGE, '--to', $CHANGE ) } qr/odd/,
        'verify fails, naming the tenant that could not be synced';
    $db->query('DROP FUNCTION odd.sync_probe_check()');
    $db->query('DROP TABLE odd.sync_probe');
    lives_ok { sqitch( 'verify', '-t', $uri, '--from', $CHANGE, '--to', $CHANGE ) } 'verify passes once it is repaired';
};

done_testing;
