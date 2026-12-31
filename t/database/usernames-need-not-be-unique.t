#!/usr/bin/env perl
# ABOUTME: usernames-need-not-be-unique lets several accounts have one username, in registry and every tenant schema, whatever the constraint is called.
# ABOUTME: Verify names a schema that was missed, neither way misses or stops a signup, and revert numbers those there twice and puts it back.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Test::Registry::Postgres;
use Time::HiRes qw( sleep time );

my $CHANGE = 'usernames-need-not-be-unique';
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

my sub db ( $schema = 'registry' ) { return Registry::DAO->new( url => $pg->uri, schema => $schema )->db }

my sub constraints_in ($schema) {
    return db()->query( q{SELECT conname || ' ' || pg_get_constraintdef(oid) FROM pg_constraint
        WHERE conrelid = to_regclass(quote_ident(?) || '.users') AND contype = 'u' ORDER BY 1}, $schema )->arrays->flatten->to_array;
}
my sub usernames_in ($schema) { return db()->query( qq{SELECT username FROM "$schema".users ORDER BY created_at, id} )->arrays->flatten->to_array }
# The first is the oldest.
my sub add_users ( $schema, @usernames ) {
    my $db = db();
    $db->query( qq{INSERT INTO "$schema".users (username, created_at) VALUES (?, now() - ? * interval '1 minute')}, $usernames[$_], @usernames - $_ ) for keys @usernames;
    return;
}
my sub signs_up ( $db, $slug ) { return Registry::DAO::Tenant->provision( $db, { name => $slug, slug => $slug, users => [] } ) }

my @UNIQUE = ('users_username_key UNIQUE (username)');

sqitch_ok( 'the changes before it deploy', 'deploy', '--to', "$CHANGE^" );
{
    my $db = db();
    # One has a word of SQL for a name.
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', $_, $_ ) for qw( was_there select no_schema no_users );
    $db->query( 'SELECT registry.clone_schema(?)', $_ ) for qw( was_there select );
    $db->query('CREATE SCHEMA no_users');
    $db->query('ALTER TABLE was_there.users RENAME CONSTRAINT users_username_key TO "an older Name"');
}

subtest 'no schema has the constraint' => sub {
    is_deeply constraints_in('registry'),  \@UNIQUE, 'before the change registry has it';
    is_deeply constraints_in('was_there'), ['an older Name UNIQUE (username)'], 'and a tenant, by another name';

    sqitch_ok( 'it deploys, with a tenant that has no schema and one that has no users', @DEPLOY );
    signs_up( db(), 'came_later' );
    for my $schema (qw( registry was_there select came_later )) {
        is_deeply constraints_in($schema), [], "$schema: it is gone";
        my @two = map { Registry::DAO::User->create( db($schema), { name => "Maria $_", email => "$_\@$schema.example" } )->username } 1, 2;
        is_deeply \@two, [qw( Maria Maria )], '... and two may be Maria';
    }
    ok db()->query( q{SELECT 1 FROM pg_constraint WHERE conrelid = 'was_there.user_profiles'::regclass AND contype = 'u'} )->rows, 'that of the address stays';
    sqitch_ok( 'verify passes', @VERIFY );
};

subtest 'verify finds a schema that was missed' => sub {
    for my $schema (qw( registry was_there select )) {
        db()->query( qq{DELETE FROM "$schema".$_ WHERE @{[ $_ eq 'users' ? 'id' : 'user_id' ]} IN (SELECT id FROM "$schema".users WHERE username = 'Maria')} ) for qw( user_profiles users );
        for my $break ( [ 'ALTER TABLE %s.users ADD CONSTRAINT other UNIQUE (username)', 'ALTER TABLE %s.users DROP CONSTRAINT other' ],
            [ 'CREATE UNIQUE INDEX other ON %s.users (username)', 'DROP INDEX %s.other' ] ) {
            db()->query( sprintf $break->[0], qq{"$schema"} );
            my ( $ok, $said ) = sqitch(@VERIFY);
            ok !$ok, "$schema: verify fails";
            like $said, qr/users in schema $schema still needs each username to be unique: \S*other/, 'and says where';
            db()->query( sprintf $break->[1], qq{"$schema"} );
        }
    }
    sqitch_ok( 'without it it passes', @VERIFY );
};

subtest 'revert gives a number to usernames that are there twice' => sub {
    my $long = 'x' x 255;
    add_users( was_there => qw( Nora Nora2 Nora Nora Nora2 Ali ), $long, $long );
    add_users( select => qw( Nora Ali ) );
    my $before = usernames_in('registry');

    sqitch_ok( 'it reverts', @REVERT );
    is_deeply constraints_in($_), \@UNIQUE, "$_: the constraint is back" for qw( registry was_there select came_later );
    my @now = usernames_in('was_there')->@*;
    is_deeply [ @now[ 0, 1, 5, 6 ] ], [ 'Nora', 'Nora2', 'Ali', $long ], 'the oldest keeps its username';
    like $now[$_], qr/\ANora\d+\z/, "$now[$_] has a number" for 2 .. 4;
    like $now[7], qr/\Ax{255}\d\z/, 'also the longest';
    my %seen;
    is_deeply [ grep { $seen{$_}++ } @now ], [], 'and none is there twice';
    is_deeply usernames_in('select'), [qw( Nora Ali )], 'each schema by itself';
    is_deeply usernames_in('registry'), $before, 'and one without any is as it was';

    # As when verify failed because of a schema that still had it.
    sqitch_ok( 'it deploys again', @DEPLOY );
    db()->query('ALTER TABLE was_there.users ADD UNIQUE (username)');
    sqitch_ok( 'it reverts, with a tenant that has the constraint', @REVERT );
    is_deeply constraints_in('was_there'), \@UNIQUE, 'which has it once';
    sqitch_ok( 'and deploys again', @DEPLOY );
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

my $n = 0;
for ( [ \@DEPLOY, [] ], [ \@REVERT, \@UNIQUE ] ) {
    my ( $command, $want ) = @$_;
    subtest "a signup and a sign-in that overlap the $command->[0]" => sub {
        # One that is still open has cloned the registry of before, and sqitch cannot see its tenant yet.
        my $slug = 'signing_up' . ++$n;
        runs_beside( $command, 'registry.tenants', sub ($db) { signs_up( $db, $slug ) }, sub ( $db, $watch ) { } );
        is_deeply constraints_in($slug), $want, 'the new tenant is like the others';

        # A signup has asked for registry's users before it asks for registry.tenants, and copies them after that.
        $slug = 'read_first' . $n;
        runs_beside( $command, 'registry.users', sub ($db) { $db->query('SELECT count(*) FROM registry.users') }, sub ( $db, $watch ) { signs_up( $db, $slug ) } );
        is_deeply constraints_in($slug), $want, 'the new tenant is like the others';

        runs_beside( $command, 'was_there.users', sub ($db) { $db->query('SELECT count(*) FROM was_there.users') }, sub ( $db, $watch ) {
            cmp_ok $watch->query('SELECT count(*) FROM registry.users')->array->[0], '>', 0, q{others read registry's users while it waits};
            $db->query('UPDATE registry.users SET email_verified_at = now()');
        } );
        is_deeply constraints_in($_), $want, "$_: done" for qw( registry was_there );
    };
}

done_testing;
