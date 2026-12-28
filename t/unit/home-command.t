#!/usr/bin/env perl
# ABOUTME: `registry home show|set <tenant> <slug>`: the operator reads a tenant's home and writes one through set_home.
# ABOUTME: Bad tenants, files, JSON and refused homes exit non-zero with the reason and write nothing.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Test::More;
use Capture::Tiny qw(capture);
use Mojo::File qw(tempdir);
use Mojo::JSON qw(decode_json encode_json);
use Test::Registry::DB;
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

Registry::DAO::Tenant->provision( $dao->db, { name => 'Cli Home', slug => 'cli_home', users => [] } );
my $tdb = $dao->connect_schema('cli_home')->db;

for my $slug (qw( cli-home people )) {
    my $wf = Registry::DAO::Workflow->create( $tdb, { slug => $slug, name => $slug, description => 'x', roles => ['admin'] } );
    $wf->add_step( $tdb, { slug => 'landing', description => 'x', class => 'Registry::DAO::WorkflowStep', metadata => { background => 'kept' } } );
}

my $dir  = tempdir;
my $home = { home_for => ['staff'], home_rank => 2, menu => [ { slug => 'people', label => 'People', group => 'Team' } ] };
my $good = $dir->child('good.json')->spew( encode_json($home) );

# Runs ./registry home @args as the operator would: ( exit status, stdout, stderr ).
sub registry_home (@args) {
    my ( $out, $err, $status ) = capture { system $^X, '-Ilib', 'registry', 'home', @args; $? >> 8 };
    return ( $status, $out, $err );
}

sub stored () { Registry::DAO::Workflow->find( $tdb, { slug => 'cli-home' } )->first_step($tdb)->metadata }

subtest 'set writes through set_home' => sub {
    my ( $status, $out, $err ) = registry_home( 'set', 'cli_home', 'cli-home', "$good" );
    is $status, 0, 'exits 0' or diag $err;
    is_deeply stored(), { %$home, background => 'kept' }, 'the first step carries the home, its other keys kept';
    is_deeply [ map { $_->slug } Registry::DAO::Workflow->homes_for_role( $tdb, 'staff' ) ], ['cli-home'],
        'and it resolves as the tenant staff home';
    is_deeply [ map { $_->slug } Registry::DAO::Workflow->homes_for_role( $dao->db, 'staff' ) ], [],
        'registry has no such home';
    like $out, qr/cli-home/, 'it says which home it set';
};

subtest 'show prints the home' => sub {
    my ( $status, $out, $err ) = registry_home( 'show', 'cli_home', 'cli-home' );
    is $status, 0, 'exits 0' or diag $err;
    is_deeply decode_json($out), $home, 'the home keys, as JSON set reads back';
    is $err, '', 'nothing on stderr';

    ( $status, $out, $err ) = registry_home( 'show', 'cli_home', 'people' );
    is $status, 0, 'a workflow that is no home exits 0';
    is_deeply decode_json($out), {}, 'and shows an empty home';
};

# Runs `home @args`, expecting a refusal matching $why that leaves the stored home as it was.
sub refused ( $args, $why, $name ) {
    my $before = stored();
    my ( $status, $out, $err ) = registry_home(@$args);
    isnt $status, 0, "$name: exits non-zero";
    like $err, $why, '  with the reason';
    is_deeply stored(), $before, '  and writes nothing';
}

subtest 'cli refuses bad tenants and files' => sub {
    refused( [ 'set',  'no_such_tenant', 'cli-home', "$good" ], qr/no tenant: no_such_tenant/, 'an unknown tenant' );
    refused( [ 'show', 'no_such_tenant', 'cli-home' ],          qr/no tenant: no_such_tenant/, 'show on an unknown tenant' );
    refused( [ 'set', 'cli_home', 'cli-home', $dir->child('missing.json')->to_string ], qr/cannot read .*missing\.json/,
        'a missing file' );
    # Unreadable whoever runs it, root included: file permissions would not stop root.
    refused( [ 'set', 'cli_home', 'cli-home', $dir->child('dir.json')->make_path->to_string ], qr/cannot read .*dir\.json/,
        'an unreadable file (a directory)' );
    symlink $dir->child('nowhere.json')->to_string, $dir->child('dangling.json')->to_string or die "symlink: $!";
    refused( [ 'set', 'cli_home', 'cli-home', $dir->child('dangling.json')->to_string ], qr/cannot read .*dangling\.json/,
        'an unreadable file (a link to nothing)' );
    refused( [ 'set', 'cli_home', 'cli-home', $dir->child('array.json')->spew( encode_json( [$home] ) )->to_string ],
        qr/must be a JSON object/, 'a top-level JSON array' );
    refused( [ 'set', 'cli_home', 'cli-home', $dir->child('bad.json')->spew('{ "home_for": [')->to_string ],
        qr/not valid JSON/, 'invalid JSON' );
    refused( [ 'set', 'cli_home', 'cli-home' ], qr/usage: .* home set <tenant> <slug> <file\.json>/, 'no file named' );
};

subtest 'cli refuses a home set_home refuses' => sub {
    my $evil = { %$home, menu => [ { slug => 'people', label => 'People' }, { slug => '//evil.example', label => 'Evil' } ] };
    refused( [ 'set', 'cli_home', 'cli-home', $dir->child('evil.json')->spew( encode_json($evil) )->to_string ],
        qr{menu entry is not a workflow slug: //evil\.example}, 'a menu entry that is not a slug' );
    refused( [ 'set', 'cli_home', 'no-such-home', "$good" ], qr/no workflow here: no-such-home/, 'a slug the tenant lacks' );
    refused( [ 'show', 'cli_home', 'no-such-home' ], qr/no workflow here: no-such-home/, 'show on a slug the tenant lacks' );
    refused( [ 'frobnicate', 'cli_home', 'cli-home' ], qr/Unknown command `home frobnicate`/, 'an unknown subcommand' );
};

done_testing;
