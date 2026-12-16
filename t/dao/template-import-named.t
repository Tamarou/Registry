#!/usr/bin/env perl
# ABOUTME: `registry template import <tenant> <name>...` imports only the named templates into that schema.
# ABOUTME: Every other copy, unstamped and differing from its file included, is left exactly as it was.

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Test::Registry::DB;
use Registry;
use Registry::Command::template;
use Mojo::Home;
use Mojo::Util ();
use Digest::SHA qw( sha256_hex );
use Encode      qw( encode );

sub sha_of ($text) { sha256_hex( encode( 'UTF-8', $text ) ) }

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
$ENV{DB_URL} = $test_db->uri;

$db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'Named', 'named_import' );
$db->query( 'SELECT registry.clone_schema(?)', 'named_import' );

my $home = Mojo::Home->new;
sub on_disk ($name) { Mojo::Util::decode( 'UTF-8', $home->child("templates/$name.html.ep")->slurp ) }

sub put ( $name, $content, $stamp = undef ) {
    $db->query( 'DELETE FROM named_import.templates WHERE name = ?', $name );
    $db->insert( 'named_import.templates',
        { name => $name, slug => $name =~ s{\W+}{-}gr, content => $content,
          metadata => { -json => defined $stamp ? { imported_sha256 => $stamp } : {} } } );
}
sub row ($name) {
    $db->query( 'SELECT content, metadata, updated_at FROM named_import.templates WHERE name = ?', $name )->expand->hash;
}
sub all_rows () {
    $db->query( q{SELECT coalesce(json_agg(t ORDER BY t.name), '[]')::text FROM named_import.templates t} )->array->[0];
}

# Returns what the command printed.
sub import_named (@args) {
    my $out = '';
    {
        local *STDOUT;
        open STDOUT, '>', \$out or die $!;
        Registry::Command::template->new( app => Registry->new )->run( 'import', 'named_import', @args );
    }
    return $out;
}

my $named   = 'admin-dashboard/dashboard-overview';
my $current = 'tenant-storefront/program-listing';
my $other   = 'admin-dashboard/todays_events';

subtest 'only the named templates are imported' => sub {
    put( $named,   '<h1>an older dashboard</h1>' );    # unstamped, differs from its file
    put( $current, on_disk($current) );                # unstamped, already the file
    put( $other,   '<ul>this tenant’s own events</ul>' );    # unstamped, differs: an edit nothing marks
    my $other_before = row($other);

    my $out = import_named( $named, $current );

    is row($named)->{content}, on_disk($named), 'the named copy takes its file';
    is row($named)->{metadata}{imported_sha256}, sha_of( on_disk($named) ), 'and is stamped';
    is row($current)->{content}, on_disk($current), 'a named copy already equal to its file keeps its content';
    is row($current)->{metadata}{imported_sha256}, sha_of( on_disk($current) ), 'and is stamped';
    is_deeply row($other), $other_before, 'an unnamed, unstamped copy that differs from its file is untouched';
    like $out, qr/Imported template '\Q$named\E\.html\.ep'/, 'the command reports the named templates';
    unlike $out, qr/\Q$other\E/, 'and no other';
};

subtest 'a name with no template file imports nothing' => sub {
    put( $named, '<h1>an older dashboard</h1>' );
    my $before = all_rows();
    throws_ok { import_named( $named, 'admin-dashboard/no-such-template' ) }
        qr{no template file for admin-dashboard/no-such-template}, 'the command dies naming it';
    is all_rows(), $before, 'having changed no row, the valid name included';
};

subtest 'a name must be a template name, not a path' => sub {
    my $before = all_rows();
    throws_ok { import_named('../lib/Registry') } qr{not a template name: \.\./lib/Registry}, 'a path outside templates/ is refused';
    is all_rows(), $before, 'having changed no row';
};

done_testing;
