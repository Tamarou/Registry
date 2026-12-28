#!/usr/bin/env perl
# ABOUTME: remove-old-layout-rows deletes registry's rows for layouts/dashboard, default and teacher, which the shell replaced.
# ABOUTME: Other layouts and tenant rows stay; verify fails while any of the three remains; revert writes nothing back.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::File qw( tempfile );
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE = 'remove-old-layout-rows';
my @OLD    = map {"layouts/$_"} qw( dashboard default teacher );
my @KEPT   = map {"layouts/$_"} qw( app workflow _menu );
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

sub add_template ( $schema, $name ) {
    $db->query( qq{INSERT INTO "$schema".templates (name, slug, content) VALUES (?, ?, ?)},
        $name, $name =~ s{/}{-}gr, "<p>$name</p>" );
}

sub names ($schema) {
    return [ sort map { $_->{name} } $db->query(qq{SELECT name FROM "$schema".templates WHERE name LIKE 'layouts/%'})->hashes->each ];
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

# registry holds every layout, as `template import registry` leaves it; a tenant
# holds a stray copy of one, which nothing serves (the renderer indexes registry's names).
add_template( 'registry', $_ ) for @OLD, @KEPT;
$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Old Layouts', 'olr_tenant')} );
$db->query( q{SELECT registry.clone_schema('olr_tenant')} );
add_template( 'olr_tenant', 'layouts/dashboard' );

is_deeply names('registry'), [ sort @OLD, @KEPT ], 'before: registry holds the old layouts';

my ( $ok, $out ) = deploy();

subtest 'registry holds no row for the removed layouts' => sub {
    ok $ok, 'deploys' or diag $out;
    ok deployed(), 'and the change is recorded';
    is_deeply names('registry'), [ sort @KEPT ], 'the three are gone and the shell layouts stay';
};

subtest 'tenant rows are not touched' => sub {
    is_deeply names('olr_tenant'), ['layouts/dashboard'], 'a tenant row is left as it was';
};

subtest 'verify fails while a removed layout row remains' => sub {
    my ( $vok, $vout ) = verify();
    ok $vok, 'verifies with none left' or diag $vout;

    add_template( 'registry', 'layouts/teacher' );
    ( $vok, $vout ) = verify();
    ok !$vok, 'fails with layouts/teacher back';
    like $vout, qr{layouts/teacher}, 'naming it';
    $db->query(q{DELETE FROM registry.templates WHERE name = 'layouts/teacher'});
};

subtest 'revert writes nothing back, and deploy runs again' => sub {
    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    ok !deployed(), 'the change is no longer recorded';
    is_deeply names('registry'), [ sort @KEPT ], 'the old release reads the removed layouts from its own files';

    add_template( 'registry', 'layouts/default' );
    my ( $dok, $dout ) = deploy();
    ok $dok, 'redeploys' or diag $dout;
    is_deeply names('registry'), [ sort @KEPT ], 'and removes a row imported again meanwhile';
};

done_testing;
