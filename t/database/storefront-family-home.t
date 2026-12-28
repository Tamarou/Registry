#!/usr/bin/env perl
# ABOUTME: storefront-family-home gives tenant-storefront's first step the parent and student home metadata in registry and every tenant schema whose storefront it is.
# ABOUTME: Copies whose metadata differs are kept with a NOTICE; tenants serving another storefront are left alone; verify fails on a cleared home.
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

my $CHANGE = 'storefront-family-home';
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

# The home the YAML declares, which the deploy must write.
my $HOME = YAML::XS::LoadFile('workflows/tenant-storefront.yaml')->{steps}[0]{metadata};

sub tenant ($slug) {
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES (?, ?)}, "Tenant $slug", $slug );
    $db->query( q{SELECT registry.clone_schema(?)}, $slug );
}

# A workflow with one first step of no metadata.
sub workflow ( $schema, $wf, %opt ) {
    my $id = $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description, first_step, public, authored_by, disabled_at)
                            VALUES (?, ?, 'fixture', 'first', true, 'registry', ?) RETURNING id},
        $wf, $wf, $opt{disabled} ? 'now' : undef )->array->[0];
    $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, description, class)
                   VALUES (?, 'first', 'x', 'Registry::DAO::WorkflowStep')}, $id );
}

# tenant-storefront with today's NULL first-step metadata, and another workflow beside it.
sub workflows ($schema) { workflow( $schema, $_ ) for qw( tenant-storefront session-checkout ) }

sub metadata ( $schema, $wf = 'tenant-storefront' ) {
    my $json = $db->query( qq{SELECT st.metadata::text FROM "$schema".workflow_steps st JOIN "$schema".workflows w
                              ON w.id = st.workflow_id WHERE w.slug = ? AND st.slug = w.first_step}, $wf )->array->[0];
    return defined $json ? Mojo::JSON::decode_json($json) : undef;
}

sub set_metadata ( $schema, $value ) {
    $db->query( qq{UPDATE "$schema".workflow_steps st SET metadata = ?::jsonb FROM "$schema".workflows w
                   WHERE w.id = st.workflow_id AND w.slug = 'tenant-storefront' AND st.slug = w.first_step},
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

my $EDITED = { home_for => ['parent'], home_rank => 5, menu => [ { slug => 'session-checkout', label => 'Sign up' } ] };

# registry serves registry-storefront at / and still carries tenant-storefront, which new tenants copy.
workflows('registry');
workflow( 'registry', 'registry-storefront' );

tenant($_) for qw( sfh_null sfh_empty sfh_edited sfh_none sfh_other sfh_other_off );
workflows($_) for qw( sfh_null sfh_empty sfh_edited sfh_other sfh_other_off );
set_metadata( 'sfh_empty',  {} );
set_metadata( 'sfh_edited', $EDITED );

# sfh_other's storefront is registry-storefront, installed by an operator; sfh_other_off's is
# disabled, so tenant-storefront is still the one it serves.
workflow( 'sfh_other',     'registry-storefront' );
workflow( 'sfh_other_off', 'registry-storefront', disabled => 1 );

# A tenant row whose schema has no tables at all.
$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'sfh_bare')} );
$db->query( q{CREATE SCHEMA sfh_bare} );

my ( $ok, $out ) = deploy();

subtest 'default rows get the metadata in every schema' => sub {
    ok $ok, 'deploys' or diag $out;
    ok deployed(), 'and the change is recorded';
    is ref $HOME, 'HASH', 'the YAML declares a home';
    is_deeply $HOME->{home_for}, [qw( parent student )], 'for parent and student';
    is $HOME->{home_rank}, 10, 'at rank 10';
    is_deeply metadata($_), $HOME, "$_: the YAML's home" for qw( registry sfh_null sfh_empty sfh_other_off );
    is metadata( 'sfh_null', 'session-checkout' ), undef, 'no other workflow is touched';
    is metadata( 'registry', 'registry-storefront' ), undef, "nor registry's own storefront";
};

subtest 'a differing copy is skipped with a NOTICE' => sub {
    is_deeply metadata('sfh_edited'), $EDITED, 'the edited copy is kept';
    like $out, qr/NOTICE:.*storefront-family-home:.*sfh_edited\.tenant-storefront/, 'and named';
    unlike $out, qr/(?:registry|sfh_null|sfh_empty)\.tenant-storefront/, 'no defaulted schema is named';
};

subtest 'a schema without tenant-storefront deploys' => sub {
    ok $ok, 'with a schema lacking the workflow and one lacking the tables' or diag $out;
    unlike $out, qr/sfh_(?:none|bare)/, 'neither is named';
};

subtest 'verify checks the unskipped schemas' => sub {
    my ( $vok, $vout ) = verify();
    ok $vok, 'verifies with every default reached and the skipped copies kept' or diag $vout;
};

subtest 'verify fails on a cleared family home' => sub {
    for my $cleared ( undef, {} ) {
        set_metadata( 'sfh_null', $cleared );
        my ( $vok, $vout ) = verify();
        ok !$vok, 'verify fails on ' . ( defined $cleared ? 'an empty object' : 'NULL' );
        like $vout, qr/sfh_null\.tenant-storefront first step has no home metadata/, 'naming the schema';
    }
    set_metadata( 'registry', undef );
    my ( $vok, $vout ) = verify();
    ok !$vok, "verify fails on registry's cleared row";
    like $vout, qr/registry\.tenant-storefront first step has no home metadata/, 'naming registry';
    set_metadata( $_, $HOME ) for qw( sfh_null registry );
    ( $vok, $vout ) = verify();
    ok $vok, 'and passes once they are back' or diag $vout;
};

subtest 'other storefronts and edited copies untouched' => sub {
    is metadata('sfh_other'), undef, 'a tenant serving registry-storefront keeps no metadata';
    unlike $out, qr/sfh_other\.tenant-storefront/, 'and is not named as kept';

    my $operator = { %$HOME, menu => [ { slug => 'session-checkout', label => 'Enrol', group => 'Book' } ] };
    set_metadata( 'sfh_empty', $operator );
    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    ok !deployed(), 'the change is no longer recorded';
    is metadata($_), undef, "$_: back to no metadata" for qw( registry sfh_null sfh_other_off );
    is_deeply metadata('sfh_empty'),  $operator, "an operator's menu set after the deploy is kept";
    is_deeply metadata('sfh_edited'), $EDITED,   'the copy the deploy skipped is kept';
    is metadata('sfh_other'), undef, 'the other storefront tenant is still untouched';
};

subtest 'operator edits survive a re-run' => sub {
    my $operator = metadata('sfh_empty');
    my ( $dok, $dout ) = deploy();
    ok $dok, 'deploys again' or diag $dout;
    is_deeply metadata('sfh_empty'), $operator, "the operator's menu is kept";
    like $dout, qr/sfh_empty\.tenant-storefront/, 'and named as kept';
    is_deeply metadata($_), $HOME, "$_: the default again" for qw( registry sfh_null );
    is metadata('sfh_other'), undef, 'the other storefront tenant stays untouched';
    my ( $vok, $vout ) = verify();
    ok $vok, 'verifies' or diag $vout;
};

done_testing;
