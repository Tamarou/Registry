#!/usr/bin/env perl
# ABOUTME: workflow-run-steps gives registry and every tenant schema a table of the steps that were processed, one row each time.
# ABOUTME: The rows go with their run, verify names a schema that was missed, and revert takes the table away everywhere.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Time::HiRes qw( sleep time );
use Registry::DAO;
use Registry::DAO::Tenant;
use Test::Registry::Postgres;

my $CHANGE = 'workflow-run-steps';
my $TABLE  = 'workflow_run_steps';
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
# This change alone: a schema without runs lacks what verify of older changes asks for.
my @VERIFY = ( 'verify', '--from', $CHANGE, '--to', $CHANGE );

# Held only until the schema changes: a cached statement does not outlive that.
my sub db () { return Registry::DAO->new( url => $pg->uri )->db }

# The columns, checks and indexes of the schema's table, as PostgreSQL writes them, without the schema's name; or undef.
my sub table_in ($schema) {
    my $db    = db();
    my $table = $db->query( 'SELECT to_regclass(?)::oid', "$schema.$TABLE" )->array->[0] // return undef;
    my $rows  = $db->query( <<~'SQL', ($table) x 3 )->arrays->flatten->to_array;
        SELECT concat_ws(' ', a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull, pg_get_expr(d.adbin, d.adrelid)) COLLATE "C" AS line
          FROM pg_attribute a LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
         WHERE a.attrelid = ? AND a.attnum > 0 AND NOT a.attisdropped
        UNION ALL SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conrelid = ? AND contype = 'c'
        UNION ALL SELECT pg_get_indexdef(indexrelid) FROM pg_index WHERE indrelid = ?
         ORDER BY line
        SQL
    return [ map {s/ ON \Q$schema\E\./ ON /r} @$rows ];
}

# The foreign keys of the schema's table, each [ the table it names, its definition ].
my sub keys_of ($schema) {
    return db()->query( q{SELECT n.nspname || '.' || c.relname, pg_get_constraintdef(k.oid)
          FROM pg_constraint k JOIN pg_class c ON c.oid = k.confrelid JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE k.conrelid = to_regclass(?) AND k.contype = 'f'}, "$schema.$TABLE" )->arrays->to_array;
}

# A run in this schema. Gives its id.
my sub run_without_steps ($schema) {
    my $db       = db();
    my $workflow = $db->query( "INSERT INTO $schema.workflows (name, slug, description) VALUES (gen_random_uuid()::text, gen_random_uuid()::text, '') RETURNING id" )->hash->{id};
    return $db->query( "INSERT INTO $schema.workflow_runs (workflow_id) VALUES (?) RETURNING id", $workflow )->hash->{id};
}

# One with two processed steps.
my sub run_in ($schema) {
    my $run = run_without_steps($schema);
    db()->query( "INSERT INTO $schema.$TABLE (run_id, step, outcome) VALUES (?, 'made', ?)", $run, $_ ) for qw( refused moved );
    return $run;
}
my sub steps_of ( $schema, $run ) { return db()->query( "SELECT count(*) FROM $schema.$TABLE WHERE run_id = ?", $run )->array->[0] }

sqitch_ok( 'the changes before it deploy', 'deploy', '--to', "$CHANGE^" );
{
    my $db = db();
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', $_, $_ ) for qw( was_there no_schema no_runs );
    $db->query( 'SELECT registry.clone_schema(?)', 'was_there' );
    $db->query('CREATE SCHEMA no_runs');
}

subtest 'the table is in every schema' => sub {
    is table_in('registry'), undef, 'before the change there is none';
    sqitch_ok( 'it deploys, with a tenant that has no schema and one that has no runs', @DEPLOY );
    Registry::DAO::Tenant->provision( db(), { name => 'Came Later', slug => 'came_later', users => [] } );

    is_deeply table_in('registry'), [
        q{CHECK ((outcome = ANY (ARRAY['moved'::text, 'stayed'::text, 'refused'::text, 'failed'::text])))},
        'CREATE INDEX workflow_run_steps_client_id_person_id_processed_at_idx ON workflow_run_steps USING btree (client_id, person_id, processed_at DESC) WHERE (client_id IS NOT NULL)',
        'CREATE INDEX workflow_run_steps_run_id_processed_at_idx ON workflow_run_steps USING btree (run_id, processed_at)',
        'CREATE UNIQUE INDEX workflow_run_steps_pkey ON workflow_run_steps USING btree (id)',
        'client_id uuid f',
        'id uuid t gen_random_uuid()',
        'job text f',
        'outcome text t',
        'person_id uuid f',
        'processed_at timestamp with time zone t clock_timestamp()',
        'run_id uuid t',
        'step text t',
    ], q{registry's};
    is_deeply table_in($_), table_in('registry'), "$_: the same" for qw( was_there came_later );
    is table_in('no_runs'), undef, 'a schema without runs got none';
    sqitch_ok( 'verify passes', @VERIFY );
};

subtest 'deleting a run deletes its steps' => sub {
    for my $schema (qw( registry was_there came_later )) {
        my ( $run, $other ) = map { run_in($schema) } 1 .. 2;
        is steps_of( $schema, $run ), 2, "$schema: the run has steps";
        db()->query( "DELETE FROM $schema.workflow_runs WHERE id = ?", $run );
        is steps_of( $schema, $run ),   0, 'they go with it';
        is steps_of( $schema, $other ), 2, 'and those of another run stay';
    }
};

subtest 'a new tenant points at its own runs' => sub {
    for my $schema (qw( came_later was_there registry )) {
        my $keys = keys_of($schema);
        is scalar @$keys, 1, "$schema: one key";
        is $keys->[0][0], "$schema.workflow_runs", 'to the runs of that schema';
        like $keys->[0][1], qr/\AFOREIGN KEY \(run_id\) .* ON DELETE CASCADE\z/, 'which takes the steps with it';
    }
};

subtest 'verify names a schema that lacks the table or an index' => sub {
    my $KEY   = "${TABLE}_run_id_fkey";
    my %broken = (
        table => {
            map { ( "DROP TABLE $_.$TABLE" => qr/schema $_ lacks the table $TABLE/ ) } qw( was_there registry )
        },
        index => {
            map { ( "DROP INDEX was_there.${TABLE}_${_}_idx" => qr/$TABLE in schema was_there lacks its index ${TABLE}_${_}_idx/ ) }
                qw( run_id_processed_at client_id_person_id_processed_at )
        },
        column => {
            map { ( "ALTER TABLE was_there.$TABLE RENAME $_ TO gone" => qr/$TABLE in schema was_there lacks the column\(s\) $_\b/ ) }
                qw( id run_id step processed_at person_id client_id job outcome )
        },
        key => {
            "ALTER TABLE was_there.$TABLE DROP CONSTRAINT $KEY" => qr/$TABLE in schema was_there has no key to the runs of that schema/,
            "ALTER TABLE was_there.$TABLE DROP CONSTRAINT $KEY, ADD FOREIGN KEY (run_id) REFERENCES registry.workflow_runs (id) ON DELETE CASCADE" =>
                qr/$TABLE in schema was_there has no key to the runs of that schema/,
            "ALTER TABLE was_there.$TABLE DROP CONSTRAINT $KEY, ADD FOREIGN KEY (run_id) REFERENCES was_there.workflow_runs (id)" =>
                qr/$TABLE in schema was_there has no key to the runs of that schema/,
        },
    );
    for my $what ( sort keys %broken ) {
        for my $break ( sort keys $broken{$what}->%* ) {
            # Afterwards the scripts make the table again, for the next break.
            db()->query($break);
            my ( $ok, $said ) = sqitch(@VERIFY);
            ok !$ok, "$break: verify fails";
            like $said, $broken{$what}{$break}, 'and says where';
            sqitch_ok( 'it reverts', @REVERT );
            sqitch_ok( 'and deploys again', @DEPLOY );
        }
    }
    sqitch_ok( 'with all of it back it passes', @VERIFY );
};

subtest 'it reverts and deploys again' => sub {
    sqitch_ok( 'it reverts', @REVERT );
    is table_in($_), undef, "$_: no table" for qw( registry was_there came_later );
    sqitch_ok( 'it deploys again', @DEPLOY );
    is scalar table_in('registry')->@*, 12, 'the table is back in registry';
    is_deeply table_in($_), table_in('registry'), "and in $_" for qw( was_there came_later );
};

# One that is still open has cloned a registry without the table, and the deploy cannot see its tenant yet.
subtest 'the deploy waits for a signup that is still open' => sub {
    sqitch_ok( 'the change is not there yet', @REVERT );
    my $signup = db();
    my $tx     = $signup->begin;
    $signup->query(q{INSERT INTO registry.tenants (name, slug) VALUES ('signing_up', 'signing_up')});
    $signup->query(q{SELECT registry.clone_schema('signing_up')});
    {
        local $ENV{PGOPTIONS} = '-c lock_timeout=1s';
        my ( $ok, $said ) = sqitch(@DEPLOY);
        ok !$ok, 'it does not go past the signup';
        like $said, qr/lock timeout/, 'but waits for it';
    }
    $tx->commit;
    sqitch_ok( 'after the signup it deploys', @DEPLOY );
    is_deeply table_in('signing_up'), table_in('registry'), 'and the new tenant has the table';

    # As signup does it: its transaction writes its run first, and only then asks for registry.tenants. A deploy that
    # held the tenants while it waits for the runs would leave each waiting for the other.
    sqitch_ok( 'the change is gone again', @REVERT );
    my $run = run_without_steps('registry');
    $tx = $signup->begin;
    $signup->query( q{UPDATE registry.workflow_runs SET data = '{}' WHERE id = ?}, $run );

    # A process of its own, which gives up when it waits too long for a lock.
    my $uri = $pg->uri;
    open my $deploy, '-|', qq{PGOPTIONS='-c lock_timeout=60s' exec "$^X" -MApp::Sqitch -e 'App::Sqitch->new->run(\@ARGV)' sqitch deploy -t '$uri' --to $CHANGE 2>&1} or die "Cannot start sqitch: $!";
    my $watch = db();
    my $end   = time + 60;
    my $waits;
    until ( $waits = $watch->query('SELECT count(*) FROM pg_locks WHERE NOT granted')->array->[0] or time > $end ) { sleep 0.05 }
    ok $waits, 'the deploy waits for a signup that has written its run';
    ok( eval { Registry::DAO::Tenant->provision( $signup, { name => 'Has A Run', slug => 'has_a_run', users => [] } ); $tx->commit; 1 },
        'which goes on to make its tenant' ) or diag $@;
    undef $tx;
    my $said = join '', <$deploy>;
    ok( close($deploy), 'and then the deploy ends well' ) or diag $said;
    is_deeply table_in('has_a_run'), table_in('registry'), 'that tenant has the table too';
    is scalar( ( table_in('has_a_run') // [] )->@* ), 12, 'which is there';
};

done_testing;
