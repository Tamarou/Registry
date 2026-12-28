#!/usr/bin/env perl
# ABOUTME: admin-dashboard-home gives admin-dashboard's first step the admin and staff home metadata in registry and every tenant schema.
# ABOUTME: Copies whose metadata differs are kept with a NOTICE; verify fails on a cleared home; revert and re-runs leave edits alone.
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

my $CHANGE = 'admin-dashboard-home';
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

# The home the YAML declares now, and the one it declared when the change shipped, which the
# deploy must write: retire-template-editor has since taken the last entry from both, and
# solo-grants-page-editor put another there.
my $HOME_NOW = YAML::XS::LoadFile('workflows/admin-dashboard.yml')->{steps}[0]{metadata};
my $HOME     = { %$HOME_NOW, menu => [ ( grep { $_->{slug} ne 'page-editor' } $HOME_NOW->{menu}->@* ), { slug => 'template-editor', label => 'Templates', group => 'Site' } ] };

sub tenant ($slug) {
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES (?, ?)}, "Tenant $slug", $slug );
    $db->query( q{SELECT registry.clone_schema(?)}, $slug );
}

# admin-dashboard with today's NULL first-step metadata, and another workflow beside it.
sub workflows ($schema) {
    for my $wf (qw( admin-dashboard user-creation )) {
        my $id = $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description, first_step, roles, authored_by)
                                VALUES (?, ?, 'fixture', 'first', '{admin}', 'registry') RETURNING id}, $wf, $wf )->array->[0];
        $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, description, class)
                       VALUES (?, 'first', 'x', 'Registry::DAO::WorkflowStep')}, $id );
    }
}

sub metadata ( $schema, $wf = 'admin-dashboard' ) {
    my $json = $db->query( qq{SELECT st.metadata::text FROM "$schema".workflow_steps st JOIN "$schema".workflows w
                              ON w.id = st.workflow_id WHERE w.slug = ? AND st.slug = w.first_step}, $wf )->array->[0];
    return defined $json ? Mojo::JSON::decode_json($json) : undef;
}

sub set_metadata ( $schema, $value ) {
    $db->query( qq{UPDATE "$schema".workflow_steps st SET metadata = ?::jsonb FROM "$schema".workflows w
                   WHERE w.id = st.workflow_id AND w.slug = 'admin-dashboard' AND st.slug = w.first_step},
        defined $value ? encode_json($value) : undef );
}

sub deployed () {
    $db->query( q{SELECT count(*) FROM sqitch.changes WHERE change = ? AND project = 'registry'}, $CHANGE )->array->[0];
}

# Runs a sqitch command with its output captured: stderr is where psql prints
# NOTICEs and errors, and stdout carries sqitch's own "not ok" on a failed
# verify, which would otherwise read as TAP. Returns ( ok, output ).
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

my $EDITED = { home_for => ['admin'], home_rank => 5, menu => [ { slug => 'user-creation', label => 'Our people' } ] };

workflows('registry');
tenant($_) for qw( adh_null adh_empty adh_edited adh_none );
workflows($_) for qw( adh_null adh_empty adh_edited );
set_metadata( 'adh_empty',  {} );
set_metadata( 'adh_edited', $EDITED );

# A tenant row whose schema has no tables at all.
$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'adh_bare')} );
$db->query( q{CREATE SCHEMA adh_bare} );

my ( $ok, $out ) = deploy();

subtest 'default rows get the metadata in every schema' => sub {
    ok $ok, 'deploys' or diag $out;
    ok deployed(), 'and the change is recorded';
    is ref $HOME_NOW, 'HASH', 'the YAML declares a home';
    is_deeply $HOME->{home_for}, [qw( admin staff )], 'for admin and staff';
    is $HOME->{home_rank}, 10, 'at rank 10';
    is_deeply metadata($_), $HOME, "$_: the home its YAML declared" for qw( registry adh_null adh_empty );
    is metadata( 'adh_null', 'user-creation' ), undef, 'no other workflow is touched';
};

subtest 'a differing copy is skipped with a NOTICE' => sub {
    is_deeply metadata('adh_edited'), $EDITED, 'the edited copy is kept';
    like $out, qr/NOTICE:.*admin-dashboard-home:.*adh_edited\.admin-dashboard/, 'and named';
    unlike $out, qr/(?:registry|adh_null|adh_empty)\.admin-dashboard/, 'no defaulted schema is named';
};

subtest 'a schema without admin-dashboard deploys' => sub {
    ok $ok, 'with a schema lacking the workflow and one lacking the tables' or diag $out;
    unlike $out, qr/adh_(?:none|bare)/, 'neither is named';
};

subtest 'verify checks the unskipped schemas' => sub {
    my ( $vok, $vout ) = verify();
    ok $vok, 'verifies with every default reached and the edited copy kept' or diag $vout;
};

subtest 'verify fails on a cleared home' => sub {
    for my $cleared ( undef, {} ) {
        set_metadata( 'adh_null', $cleared );
        my ( $vok, $vout ) = verify();
        ok !$vok, 'verify fails on ' . ( defined $cleared ? 'an empty object' : 'NULL' );
        like $vout, qr/adh_null\.admin-dashboard first step has no home metadata/, 'naming the schema';
    }
    set_metadata( 'adh_null', $HOME );
    my ( $vok, $vout ) = verify();
    ok $vok, 'and passes once it is back' or diag $vout;
};

subtest 'revert leaves edited homes alone' => sub {
    my $operator = { %$HOME, menu => [ { slug => 'user-creation', label => 'Staff list', group => 'People' } ] };
    set_metadata( 'adh_empty', $operator );
    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    ok !deployed(), 'the change is no longer recorded';
    is metadata($_), undef, "$_: back to no metadata" for qw( registry adh_null );
    is_deeply metadata('adh_empty'),  $operator, "an operator's menu set after the deploy is kept";
    is_deeply metadata('adh_edited'), $EDITED,   'the copy the deploy skipped is kept';
};

subtest 'an operator-edited menu survives a re-run' => sub {
    my $operator = metadata('adh_empty');
    my ( $dok, $dout ) = deploy();
    ok $dok, 'deploys again' or diag $dout;
    is_deeply metadata('adh_empty'), $operator, "the operator's menu is kept";
    like $dout, qr/adh_empty\.admin-dashboard/, 'and named as kept';
    is_deeply metadata($_), $HOME, "$_: the default again" for qw( registry adh_null );
    my ( $vok, $vout ) = verify();
    ok $vok, 'verifies' or diag $vout;
};

subtest "after every later change a default row has today's YAML's home" => sub {
    my ( $dok, $dout ) = sqitch_captured( 'deploy', '-t', $pg->uri );
    ok $dok, 'deploys the rest' or diag $dout;
    is_deeply metadata($_), $HOME_NOW, "$_: what the YAML declares" for qw( registry adh_null );
};

done_testing;
