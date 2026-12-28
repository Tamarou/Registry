#!/usr/bin/env perl
# ABOUTME: remove-landing-page-row deletes registry's template row named index, whose page is deleted.
# ABOUTME: A row a registry workflow step points to is kept and named; tenant rows stay; verify fails while an unused one remains.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::File qw( tempfile );
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE = 'remove-landing-page-row';

# Live landing pages, whose names end in index.
my @LIVE   = qw( platform-tenants/index tenant-signup/index );
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

sub add_template ( $schema, $name ) {
    return $db->query( qq{INSERT INTO "$schema".templates (name, slug, content) VALUES (?, ?, ?) RETURNING id},
        $name, $name =~ s{/}{-}gr, "<p>$name</p>" )->hash->{id};
}

# A workflow with one step, slugged index as the row is.
sub add_step ( $schema, $workflow, $template_id = undef ) {
    my $id = $db->query( qq{INSERT INTO "$schema".workflows (slug, name) VALUES (?, ?) RETURNING id}, $workflow, $workflow )->hash->{id};
    $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, template_id) VALUES (?, 'index', ?)}, $id, $template_id );
}

sub names ($schema) {
    return [ sort map { $_->{name} } $db->query(qq{SELECT name FROM "$schema".templates})->hashes->each ];
}

# Runs a sqitch command with its output captured: stderr is where psql prints
# notices and errors, and stdout carries sqitch's own "not ok" on a failed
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

$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Landing', 'lpr_tenant')} );
$db->query( q{SELECT registry.clone_schema('lpr_tenant')} );
add_step( 'lpr_tenant', 'lpr-own', add_template( 'lpr_tenant', 'index' ) );
my $tenant_rows = names('lpr_tenant');

add_template( 'registry', $_ ) for @LIVE;
my $others = names('registry');
add_template( 'registry', 'index' );
add_step( 'registry', 'lpr-unlinked' );

my ( $ok, $out ) = deploy();

subtest 'the row is deleted and the others stay' => sub {
    ok $ok, 'deploys' or diag $out;
    is_deeply names('registry'), $others, 'it is gone, though a step is slugged index, and every other row stays';
    unlike $out, qr{kept}, 'and the deploy names none as kept';
};

subtest 'tenant rows are not touched' => sub {
    is_deeply names('lpr_tenant'), $tenant_rows, 'a tenant keeps its own row named index';
};

subtest 'verify fails while an unused row remains' => sub {
    my ( $vok, $vout ) = verify();
    ok $vok, 'verifies with none left' or diag $vout;

    add_template( 'registry', 'index' );
    ( $vok, $vout ) = verify();
    ok !$vok, 'fails with it back';
    like $vout, qr{still holds index$}m, 'naming it';
    $db->query( q{DELETE FROM registry.templates WHERE name = 'index'} );
};

subtest 'revert writes nothing back' => sub {
    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    is_deeply names('registry'), $others, 'the deleted row stays deleted';
};

subtest 'a deploy with no such row does nothing' => sub {
    my ( $dok, $dout ) = deploy();
    ok $dok, 'deploys, its verify included' or diag $dout;
    is_deeply names('registry'), $others, 'and every row stays';
    revert();
};

subtest 'a row a registry step points to is kept and named' => sub {
    add_step( 'registry', 'lpr-linked', add_template( 'registry', 'index' ) );

    my ( $dok, $dout ) = deploy();
    ok $dok, 'deploys, its verify included' or diag $dout;
    is_deeply names('registry'), [ sort @$others, 'index' ], 'it stays';
    is_deeply [ $dout =~ /NOTICE:.*kept (\S+),/g ], ['index'], 'the deploy names it';

    my ( $vok, $vout ) = verify();
    ok $vok, 'verifies with it kept' or diag $vout;
};

done_testing;
