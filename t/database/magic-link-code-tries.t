#!/usr/bin/env perl
# ABOUTME: magic-link-code-tries gives magic_link_tokens a count of the tries of its code, in registry and every tenant schema.
# ABOUTME: Verify names a schema that was missed, revert takes the column away, and an insert of the old release goes on working.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Registry::DAO;
use Registry::DAO::Tenant;
use Test::Registry::Postgres;

my $CHANGE = 'magic-link-code-tries';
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
my @DEPLOY = ( 'deploy', '--to', $CHANGE );
my @REVERT = ( 'revert', '--to', "$CHANGE^", '-y' );

# Held only until the schema changes: a cached statement does not outlive that.
my sub db () { return Registry::DAO->new( url => $pg->uri )->db }

# A sign-in link as the release before this change stores one. Gives its count of tries, when there is one.
my sub old_link_in ($schema) {
    my $db   = db();
    my $user = $db->query( "INSERT INTO $schema.users (username) VALUES (gen_random_uuid()::text) RETURNING id" )->hash->{id};
    return $db->query( qq{INSERT INTO $schema.magic_link_tokens (user_id, token_hash, purpose, expires_at)
        VALUES (?, gen_random_uuid()::text, 'login', now() + interval '1 hour') RETURNING *}, $user )->hash->{code_tries};
}
my sub column_in ($schema) {
    return db()->query( q{SELECT format_type(atttypid, atttypmod) AS type, attnotnull::int AS required, pg_get_expr(d.adbin, d.adrelid) AS default
          FROM pg_attribute a LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
         WHERE a.attrelid = to_regclass(?) AND attname = 'code_tries' AND NOT attisdropped}, "$schema.magic_link_tokens" )->hash;
}

sqitch_ok( 'the changes before it deploy', 'deploy', '--to', "$CHANGE^" );
{
    my $db = db();
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', $_, $_ ) for qw( was_there no_schema );
    $db->query( 'SELECT registry.clone_schema(?)', 'was_there' );
}

subtest 'every schema counts the tries of a code' => sub {
    old_link_in('was_there');
    sqitch_ok( 'it deploys, with a tenant that has no schema', @DEPLOY );
    is db()->query('SELECT code_tries FROM was_there.magic_link_tokens')->array->[0], 0, 'a link that was there has none yet';
    Registry::DAO::Tenant->provision( db(), { name => 'Came Later', slug => 'came_later', users => [] } );
    for my $schema (qw( registry was_there came_later )) {
        is_deeply column_in($schema), { type => 'integer', required => 1, default => '0' }, "$schema: the column";
        is old_link_in($schema), 0, "$schema: a link that names no count starts at none";
    }
    sqitch_ok( 'verify passes', 'verify' );
};

subtest 'verify finds a schema that was missed' => sub {
    for my $schema (qw( registry was_there )) {
        for my $break ( [ 'RENAME COLUMN code_tries TO gone', 'RENAME COLUMN gone TO code_tries' ],
            [ 'ALTER COLUMN code_tries DROP DEFAULT', 'ALTER COLUMN code_tries SET DEFAULT 0' ],
            [ 'ALTER COLUMN code_tries DROP NOT NULL', 'ALTER COLUMN code_tries SET NOT NULL' ] ) {
            db()->query("ALTER TABLE $schema.magic_link_tokens $break->[0]");
            my ( $ok, $said ) = sqitch('verify');
            ok !$ok, "$schema, $break->[0]: verify fails";
            like $said, qr/magic_link_tokens in schema $schema/, 'and says where';
            db()->query("ALTER TABLE $schema.magic_link_tokens $break->[1]");
        }
    }
    sqitch_ok( 'with all of it back it passes', 'verify' );
};

subtest 'it reverts and deploys again' => sub {
    sqitch_ok( 'it reverts', @REVERT );
    is column_in($_), undef, "$_: no column" for qw( registry was_there came_later );
    sqitch_ok( 'it deploys again', @DEPLOY );
    ok column_in($_), "$_: the column is back" for qw( registry was_there came_later );
    sqitch_ok( 'verify passes', 'verify' );
};

done_testing;
