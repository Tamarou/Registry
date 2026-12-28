#!/usr/bin/env perl
# ABOUTME: background-workflows sets background: true on attendance-check's and entitlement-stripe-move's first step in every schema.
# ABOUTME: The flag merges into the metadata already there; verify fails on a row that lost it; revert takes only the flag away.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::File qw( tempfile );
use Mojo::JSON qw( encode_json );
use Mojo::Pg;
use YAML::XS ();
use experimental 'signatures';

my $CHANGE     = 'background-workflows';
my @BACKGROUND = qw( attendance-check entitlement-stripe-move );
my $sqitch     = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

sub tenant ($slug) {
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES (?, ?)}, "Tenant $slug", $slug );
    $db->query( q{SELECT registry.clone_schema(?)}, $slug );
}

# Both background workflows, each with two steps, and a normal workflow beside them.
sub workflows ($schema) {
    for my $wf ( @BACKGROUND, 'user-creation' ) {
        my $id = $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description, first_step, roles, authored_by)
                                VALUES (?, ?, 'fixture', 'first', '{admin}', 'registry') RETURNING id}, $wf, $wf )->array->[0];
        $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, description, class)
                       VALUES (?, ?, 'x', 'Registry::DAO::WorkflowStep')}, $id, $_ ) for qw( first second );
    }
}

sub metadata ( $schema, $wf, $step = 'first' ) {
    my $json = $db->query( qq{SELECT st.metadata::text FROM "$schema".workflow_steps st JOIN "$schema".workflows w
                              ON w.id = st.workflow_id WHERE w.slug = ? AND st.slug = ?}, $wf, $step )->array->[0];
    return defined $json ? Mojo::JSON::decode_json($json) : undef;
}

sub set_metadata ( $schema, $wf, $value ) {
    $db->query( qq{UPDATE "$schema".workflow_steps st SET metadata = ?::jsonb FROM "$schema".workflows w
                   WHERE w.id = st.workflow_id AND w.slug = ? AND st.slug = w.first_step},
        defined $value ? encode_json($value) : undef, $wf );
}

sub deployed () {
    $db->query( q{SELECT count(*) FROM sqitch.changes WHERE change = ? AND project = 'registry'}, $CHANGE )->array->[0];
}

# Runs a sqitch command with its output captured: stderr is where psql prints
# errors, and stdout carries sqitch's own "not ok" on a failed verify, which
# would otherwise read as TAP. Returns ( ok, output ).
sub sqitch_captured (@args) {
    my $file = tempfile;
    open my $out, '>&', \*STDOUT or die $!;
    open my $err, '>&', \*STDERR or die $!;
    open STDOUT, '>', "$file" or die $!;
    open STDERR, '>&', \*STDOUT or die $!;
    my $ok    = eval { $sqitch->run( 'sqitch', @args ); 1 };
    my $error = $@;
    open STDOUT, '>&', $out or die $!;
    open STDERR, '>&', $err or die $!;
    return ( $ok, $file->slurp . ( $ok ? '' : "$error" ) );
}

sub deploy () { sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE ) }
sub revert () { sqitch_captured( 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" ) }
sub verify () { sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ) }

my $HOME = { home_for => ['admin'], home_rank => 5 };

workflows('registry');
tenant($_) for qw( bgw_null bgw_keys bgw_scalar bgw_none );
workflows($_) for qw( bgw_null bgw_keys bgw_scalar );
set_metadata( 'bgw_keys', 'attendance-check',        $HOME );
set_metadata( 'bgw_keys', 'entitlement-stripe-move', { background => Mojo::JSON::false, note => 'kept' } );
$db->query( q{UPDATE bgw_scalar.workflow_steps st SET metadata = '"not a mapping"'::jsonb FROM bgw_scalar.workflows w
              WHERE w.id = st.workflow_id AND w.slug = 'attendance-check' AND st.slug = w.first_step} );

# A tenant row whose schema has no tables at all.
$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'bgw_bare')} );
$db->query( q{CREATE SCHEMA bgw_bare} );

my ( $ok, $out ) = deploy();

subtest 'the YAML declares the flag the migration writes' => sub {
    for my $wf (@BACKGROUND) {
        my $first = YAML::XS::LoadFile("workflows/$wf.yml")->{steps}[0];
        ok $first->{metadata}{background}, "$wf: the first step's metadata has background: true";
    }
};

subtest 'every schema marks them background' => sub {
    ok $ok, 'deploys' or diag $out;
    ok deployed(), 'and the change is recorded';
    for my $schema (qw( registry bgw_null bgw_keys bgw_scalar )) {
        for my $wf (@BACKGROUND) {
            ok metadata( $schema, $wf )->{background} eq Mojo::JSON::true, "$schema.$wf: background is true";
            is metadata( $schema, $wf, 'second' ), undef, "$schema.$wf: a later step is not touched";
        }
        is metadata( $schema, 'user-creation' ), undef, "$schema: no other workflow is touched";
    }
};

subtest 'flag merges into metadata' => sub {
    is_deeply metadata( 'bgw_keys', 'attendance-check' ), { %$HOME, background => Mojo::JSON::true },
        'the home keys already there are kept';
    is_deeply metadata( 'bgw_keys', 'entitlement-stripe-move' ), { background => Mojo::JSON::true, note => 'kept' },
        'a false flag becomes true and other keys stay';
    is_deeply metadata( 'bgw_null', 'attendance-check' ), { background => Mojo::JSON::true }, 'NULL becomes the flag alone';
    is_deeply metadata( 'bgw_scalar', 'attendance-check' ), { background => Mojo::JSON::true },
        'metadata that is not a mapping becomes one holding the flag';
};

subtest 'a schema without these workflows deploys' => sub {
    ok $ok, 'with a schema lacking the workflows and one lacking the tables' or diag $out;
    unlike $out, qr/bgw_(?:none|bare)/, 'neither is named';
    my ( $vok, $vout ) = verify();
    ok $vok, 'and verifies' or diag $vout;
};

subtest 'verify fails on a missing flag' => sub {
    for my $lost ( undef, {}, { background => Mojo::JSON::false }, { background => 'true' } ) {
        set_metadata( 'bgw_null', 'entitlement-stripe-move', $lost );
        my ( $vok, $vout ) = verify();
        ok !$vok, 'verify fails on ' . ( defined $lost ? encode_json($lost) : 'NULL' );
        like $vout, qr/bgw_null\.entitlement-stripe-move first step is not marked background/, 'naming the schema';
    }
    set_metadata( 'bgw_null', 'entitlement-stripe-move', { background => Mojo::JSON::true } );
    my ( $vok, $vout ) = verify();
    ok $vok, 'and passes once it is back' or diag $vout;
};

subtest 'revert takes only the flag away' => sub {
    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    ok !deployed(), 'the change is no longer recorded';
    is metadata( $_, 'attendance-check' ), undef, "$_: a flag alone goes back to no metadata" for qw( registry bgw_null );
    is_deeply metadata( 'bgw_keys', 'attendance-check' ), $HOME, 'other keys stay';
    my ( $dok, $dout ) = deploy();
    ok $dok, 'and deploys again' or diag $dout;
    my ( $vok, $vout ) = verify();
    ok $vok, 'verifies' or diag $vout;
};

done_testing;
