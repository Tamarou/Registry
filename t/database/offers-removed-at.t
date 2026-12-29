#!/usr/bin/env perl
# ABOUTME: offers-removed-at gives offers the time at which one was removed, in registry and every tenant schema, empty for each there was.
# ABOUTME: Verify names a schema that was missed, the deploy neither misses nor stops a signup or a booking, and revert takes the column away.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Registry::DAO;
use Registry::DAO::Offer;
use Registry::DAO::Tenant;
use Test::Registry::Postgres;
use Time::HiRes qw( sleep time );

my $CHANGE = 'offers-removed-at';
my $pg     = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;

# Whether sqitch did it, and all that it said.
my sub sqitch ( $command, @args ) {
    my ( $out, $err, $ok ) = capture { eval { App::Sqitch->new->run( 'sqitch', $command, '-t', $pg->uri, @args ); 1 } };
    return ( $ok, "$out$err" );
}
my sub sqitch_ok ( $what, @args ) {
    my ( $ok, $said ) = sqitch(@args);
    ok $ok, $what or diag $said;
}
my @DEPLOY = ( 'deploy', '--verify', '--to', $CHANGE );
my @REVERT = ( 'revert', '--to', "$CHANGE^", '-y' );
# This change alone: a schema without tables lacks what verify of older changes asks for.
my @VERIFY = ( 'verify', '--from', $CHANGE, '--to', $CHANGE );

# Held only until the schema changes: a cached statement does not outlive that.
my sub db () { return Registry::DAO->new( url => $pg->uri )->db }

my sub column_in ($schema) {
    return db()->query( q{SELECT format_type(atttypid, atttypmod) AS type, attnotnull::int AS required, atthasdef::int AS has_default
          FROM pg_attribute WHERE attrelid = to_regclass(?) AND attname = 'removed_at' AND NOT attisdropped}, "$schema.offers" )->hash;
}
my sub offers_in ($schema) { return db()->query("SELECT id, name, created_at FROM $schema.offers ORDER BY id")->arrays->to_array }
my sub add_offer ( $schema, $name ) { db()->query( "INSERT INTO $schema.offers (name) VALUES (?)", $name ); return }

sqitch_ok( 'the changes before it deploy', 'deploy', '--to', "$CHANGE^" );
{
    my $db = db();
    # One has a word of SQL for a name.
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', $_, $_ ) for qw( was_there select no_schema no_offers );
    $db->query( 'SELECT registry.clone_schema(?)', $_ ) for qw( was_there select );
    $db->query('CREATE SCHEMA no_offers');
}

subtest 'every tenant has the column' => sub {
    add_offer( was_there => $_ ) for qw( One Two );
    my %was = map { $_ => offers_in($_) } qw( registry was_there );
    is_deeply [ map { scalar @$_ > 1 } @was{qw( registry was_there )} ], [ 1, 1 ], 'registry and the tenant have offers';
    is column_in('registry'), undef, 'before the change there is no column';

    sqitch_ok( 'it deploys, with a tenant that has no schema and one that has no offers', @DEPLOY );
    Registry::DAO::Tenant->provision( db(), { name => 'Came Later', slug => 'came_later', users => [] } );
    is_deeply column_in($_), { type => 'timestamp with time zone', required => 0, has_default => 0 }, "$_: the column, which may be empty"
        for qw( registry was_there "select" came_later );
    for my $schema (qw( registry was_there )) {
        is_deeply offers_in($schema), $was{$schema}, "$schema: the offers are those there were";
        is db()->query("SELECT count(removed_at) FROM $schema.offers")->array->[0], 0, '... and none is removed';
    }

    # As the release that still serves adds one.
    for my $schema (qw( registry was_there came_later )) {
        my $offer = Registry::DAO::Offer->create( Registry::DAO->new( url => $pg->uri, schema => $schema )->db, { name => 'New' } );
        is db()->query( "SELECT count(*) FROM $schema.offers WHERE id = ? AND removed_at IS NULL", $offer->id )->array->[0], 1, "$schema: a new offer is not removed";
    }
    sqitch_ok( 'verify passes', @VERIFY );
};

subtest 'verify finds a schema that was missed' => sub {
    my @broken = (
        [ 'the column is gone',      ['ALTER TABLE %s RENAME COLUMN removed_at TO gone'],                 ['ALTER TABLE %s RENAME COLUMN gone TO removed_at'] ],
        [ 'a new offer is removed',  ['ALTER TABLE %s ALTER COLUMN removed_at SET DEFAULT now()'],        ['ALTER TABLE %s ALTER COLUMN removed_at DROP DEFAULT'] ],
        [ 'it holds a day',          ['ALTER TABLE %s ALTER COLUMN removed_at TYPE date'],                ['ALTER TABLE %s ALTER COLUMN removed_at TYPE timestamptz'] ],
        [ 'each offer must be removed', [ 'UPDATE %s SET removed_at = now()', 'ALTER TABLE %s ALTER COLUMN removed_at SET NOT NULL' ],
            [ 'ALTER TABLE %s ALTER COLUMN removed_at DROP NOT NULL', 'UPDATE %s SET removed_at = NULL' ] ],
    );
    for my $schema (qw( registry was_there select )) {
        for my $break (@broken) {
            my ( $what, $do, $undo ) = @$break;
            db()->query( sprintf $_, qq{"$schema".offers} ) for @$do;
            my ( $ok, $said ) = sqitch(@VERIFY);
            ok !$ok, "$schema, $what: verify fails";
            like $said, qr/offers in schema $schema lacks removed_at/, 'and says where';
            db()->query( sprintf $_, qq{"$schema".offers} ) for @$undo;
        }
    }
    sqitch_ok( 'with all of it back it passes', @VERIFY );

    # As the site will leave it.
    db()->query('UPDATE was_there.offers SET removed_at = now()');
    sqitch_ok( 'it passes when an offer was removed', @VERIFY );
};

subtest 'it reverts and deploys again' => sub {
    my %was = map { $_ => offers_in($_) } qw( registry was_there );
    for my $time (qw( once twice )) {
        sqitch_ok( "it reverts $time", @REVERT );
        is column_in($_), undef, "$_: no column" for qw( registry was_there "select" came_later );
        sqitch_ok( 'it deploys again', @DEPLOY );
        ok column_in($_), "$_: the column is back" for qw( registry was_there "select" came_later );
        sqitch_ok( 'and is verified', @VERIFY );
    }
    is_deeply offers_in($_), $was{$_}, "$_: the offers are those there were" for qw( registry was_there );
};

# Sqitch in a process of its own, while $before has been done in a transaction and $after follows in it.
# It must have come to wait for the table $table in between.
my sub runs_beside ( $command, $table, $before, $after ) {
    sqitch_ok( 'the state before it', $command->[0] eq 'deploy' ? @REVERT : @DEPLOY );
    my $uri  = $pg->uri;
    my $open = db();
    my $tx   = $open->begin;
    $before->($open);
    open my $sqitch, '-|', qq{PGOPTIONS='-c lock_timeout=60s' exec "$^X" -MApp::Sqitch -e 'App::Sqitch->new->run(\@ARGV)' sqitch @$command -t '$uri' 2>&1}
        or die "Cannot start sqitch: $!";
    my $watch = db();
    my $end   = time + 60;
    my $waits;
    until ( $waits = $watch->query( 'SELECT count(*) FROM pg_locks WHERE NOT granted AND relation = to_regclass(?)', $table )->array->[0] or time > $end ) { sleep 0.005 }
    ok $waits, "the $command->[0] waits for $table";
    ok( eval { $after->( $open, $watch ); $tx->commit; 1 }, 'which stops nothing' ) or diag $@;
    undef $tx;
    my $said = join '', <$sqitch>;
    ok( close($sqitch), "and then the $command->[0] ends well" ) or diag $said;
    return;
}

# One that is still open has cloned a registry without the column, and the deploy cannot see its tenant yet.
subtest 'a signup that overlaps the deploy' => sub {
    my sub signs_up ( $db, $slug ) { return Registry::DAO::Tenant->provision( $db, { name => $slug, slug => $slug, users => [] } ) }
    runs_beside( \@DEPLOY, 'registry.tenants', sub ($db) { signs_up( $db, 'signing_up' ) }, sub ( $db, $watch ) { } );
    ok column_in('signing_up'), 'the new tenant has the column';

    # A signup reads the offers before it asks for registry.tenants, and copies registry's offers after that. So the
    # deploy can hold neither while it waits for the other.
    runs_beside( \@DEPLOY, 'registry.offers', sub ($db) { $db->query('SELECT count(*) FROM registry.offers') }, sub ( $db, $watch ) { signs_up( $db, 'read_first' ) } );
    ok column_in('read_first'), 'the new tenant has the column';
};

subtest 'a booking that overlaps the deploy or the revert' => sub {
    my @booking = ( 'was_there.offers', sub ($db) { $db->query('SELECT count(*) FROM was_there.offers') }, sub ( $db, $watch ) {
        cmp_ok $watch->query('SELECT count(*) FROM registry.offers')->array->[0], '>', 0, q{others read the platform's offers while it waits};
        $db->query('SELECT count(*) FROM registry.offers');
    } );
    runs_beside( \@DEPLOY, @booking );
    ok column_in($_), "$_: the column is there" for qw( registry was_there );
    runs_beside( \@REVERT, @booking );
    is column_in($_), undef, "$_: the column is gone" for qw( registry was_there );
};

done_testing;
