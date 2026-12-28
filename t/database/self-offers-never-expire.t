#!/usr/bin/env perl
# ABOUTME: Every published offer a schema makes to itself says its rights never expire, so the expiry sweep has nothing to report (#577).
# ABOUTME: Deploys over versions written before the change, in registry and a tenant, and covers the writers that come after it.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Mojo::Pg;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows own_run_right );
use Test::Registry::Postgres;
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;

my $CHANGE = 'self-offers-never-expire';
my $NEVER  = { kind => 'never' };

my $pgsql = test_postgresql() or plan skip_all => $Test::PostgreSQL::errstr;
my $uri   = $pgsql->uri;

sub sqitch (@args) {
    my ( undef, $err, $ok ) = capture { eval { App::Sqitch->new->run( 'sqitch', @args ); 1 } };
    die $err unless $ok;
}

lives_ok { sqitch( 'deploy', '-t', $uri, '--to', "$CHANGE^" ) } 'deploy to the parent succeeds';

my $db = Mojo::Pg->new($uri)->db;
$db->query(q{INSERT INTO registry.tenants (name, slug) VALUES ('House', 'house')});
$db->query(q{SELECT registry.clone_schema(dest_schema => 'house')});
$db->query(q{INSERT INTO registry.workflows (slug, name) VALUES ('before-flow', 'Before')});

# A version in $schema with $policies and $conditions, published unless $draft. Returns its id.
sub plant ( $schema, $policies, $conditions = '[{"kind": "holder_is_offerer"}]', $draft = 0 ) {
    my $id  = sub ( $sql, @bind ) { $db->query( "$sql RETURNING id", @bind )->array->[0] };
    my $r   = $id->("INSERT INTO $schema.resources (name, kind) VALUES (gen_random_uuid()::text, 'unbounded')");
    my $o   = $id->("INSERT INTO $schema.offers (name) VALUES ('Planted')");
    my $v   = $id->( "INSERT INTO $schema.offer_versions
        (offer_id, version, resource_id, price_cents, units_per_acceptance, per_booking_cap, policies, conditions)
        VALUES (?, 1, ?, 0, 1, 1, ?::jsonb, ?::jsonb)", $o, $r, $policies, $conditions );
    $db->query( "INSERT INTO $schema.offer_version_payment_plans (offer_version_id, id, kind) VALUES (?, 'one_time', 'one_time')", $v );
    $db->query( "UPDATE $schema.offer_versions SET published_at = now() WHERE id = ?", $v ) unless $draft;
    return $v;
}
sub policies ( $schema, $id ) {
    return $db->query( "SELECT policies FROM $schema.offer_versions WHERE id = ?", $id )->expand->hash->{policies};
}
sub self_offers_without_expiry ($schema) {
    return $db->query( qq{SELECT count(*) FROM $schema.offer_versions
        WHERE published_at IS NOT NULL AND conditions @> '[{"kind": "holder_is_offerer"}]' AND policies->'expiry' IS NULL} )->array->[0];
}

my $NONE  = '{"refund": {"kind": "none"}}';
my %bare  = map { $_ => plant( $_, $NONE ) } qw( registry house );
my $ends  = plant( 'house', '{"refund": {"kind": "none"}, "expiry": {"kind": "end_of_occurrence"}}' );
my $sold  = plant( 'house', $NONE, '[]' );
my $draft = plant( 'house', $NONE, '[{"kind": "holder_is_offerer"}]', 1 );
cmp_ok self_offers_without_expiry('registry'), '>', 8, 'the platform\'s seeded offers to itself have no expiry before the change';

lives_ok { sqitch( 'deploy', '-t', $uri, '--to', $CHANGE ) } 'the change deploys and verifies';

subtest 'what was written before the change' => sub {
    is self_offers_without_expiry($_), 0, "$_ has no published offer to itself without an expiry" for qw( registry house );
    is_deeply policies( $_, $bare{$_} ), { refund => { kind => 'none' }, expiry => $NEVER }, "$_: only the expiry is added"
        for qw( registry house );
    is_deeply policies( 'house', $ends )->{expiry}, { kind => 'end_of_occurrence' }, 'an expiry already stated is kept';
    ok !exists policies( 'house', $sold )->{expiry},  'an offer to others is not guessed at';
    ok !exists policies( 'house', $draft )->{expiry}, 'nor is a draft';
};

subtest 'published versions are immutable again' => sub {
    throws_ok { $db->query( "UPDATE $_.offer_versions SET price_cents = 1 WHERE id = ?", $bare{$_} ) } qr/immutable once published/, $_
        for qw( registry house );
};

subtest 'the change reverts and deploys again' => sub {
    lives_ok { sqitch( 'revert', '-t', $uri, '--to', "$CHANGE^", '-y' ) } 'reverts';
    is_deeply policies( 'registry', $bare{registry} )->{expiry}, $NEVER, 'a stamped version keeps its expiry';
    $db->query(q{INSERT INTO registry.workflows (slug, name) VALUES ('between-flow', 'Between')});
    is self_offers_without_expiry('registry'), 1, 'and the import trigger writes none again';
    lives_ok { sqitch( 'deploy', '-t', $uri, '--to', $CHANGE ) } 'deploys again';
    is self_offers_without_expiry('registry'), 0, 'stamping what was written in between';
};

subtest 'what is written after the change' => sub {
    my $test_db = Test::Registry::DB->new;    # its database lives as long as it does
    my $dao     = $test_db->db;
    import_all_workflows($dao);
    is_deeply( Registry::DAO::Entitlement->versions_without_expiry( $dao->db ), [],
        'importing every shipped workflow leaves the sweep nothing to report' );

    Registry::DAO::Tenant->provision( $dao->db, { name => 'Author', slug => 'author', users => [] } );
    my $tdb = $dao->connect_schema('author')->db;
    own_run_right( $tdb, Registry::DAO::Workflow->create( $tdb,
        { name => 'Own', slug => 'own-flow', description => '', roles => ['admin'], authored_by => 'author' } ) );
    is $tdb->query(q{SELECT count(*) FROM entitlements WHERE state = 'active'})->array->[0], 1, 'a tenant holds the right to what it wrote';
    is_deeply( Registry::DAO::Entitlement->versions_without_expiry($tdb), [], 'and that right has an expiry policy too' );
};

done_testing;
