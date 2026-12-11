#!/usr/bin/env perl
# ABOUTME: A tenant's unedited copy of a registry template follows registry's current content after a deploy.
# ABOUTME: A copy edited since it was stamped, an unstamped one, or one registry no longer has, is left alone.

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Test::Registry::DB;
use Registry::DAO::Template;
use Digest::SHA qw( sha256_hex );
use Encode      qw( encode );

sub sha_of ($text) { sha256_hex( encode( 'UTF-8', $text ) ) }

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;

$db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'Refresh', 'refreshed' );
$db->query( 'SELECT registry.clone_schema(?)', 'refreshed' );
# A tenant whose schema is gone: the refresh passes over it.
$db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'Gone', 'gone' );
# And one whose schema was made but never filled.
$db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'Half', 'half' );
$db->query('CREATE SCHEMA half');

my $now = '<p>registry now ✓</p>';
sub put ( $schema, $name, $content, $stamp ) {
    $db->query( qq{DELETE FROM "$schema".templates WHERE name = ?}, $name );
    $db->insert( "$schema.templates",
        { name => $name, slug => $name =~ s{\W+}{-}gr, content => $content,
          metadata => { -json => defined $stamp ? { imported_sha256 => $stamp } : {} } } );
}
sub row ( $schema, $name ) { $db->query( qq{SELECT content, metadata FROM "$schema".templates WHERE name = ?}, $name )->expand->hash }

put( registry  => "t/$_", $now, sha_of($now) ) for qw( unedited edited unstamped current );
put( refreshed => 't/unedited',  '<p>as copied</p>', sha_of('<p>as copied</p>') );
put( refreshed => 't/edited',    '<p>changed here</p>', sha_of('<p>as copied</p>') );
put( refreshed => 't/unstamped', '<p>as copied</p>', undef );
put( refreshed => 't/current',   $now, sha_of($now) );
put( refreshed => 't/tenant-only', '<p>ours</p>', sha_of('<p>ours</p>') );

my $refreshed = Registry::DAO::Template->refresh_tenant_copies($db);
is $refreshed, 1, 'one copy refreshed';

my $unedited = row( refreshed => 't/unedited' );
is $unedited->{content}, $now, "an unedited copy takes registry's current content";
is $unedited->{metadata}{imported_sha256}, sha_of($now), 'and its stamp moves with it, so a later edit is still seen';

is row( refreshed => 't/edited' )->{content},      '<p>changed here</p>', 'a copy edited since its stamp is kept';
is row( refreshed => 't/unstamped' )->{content},   '<p>as copied</p>',   'an unstamped copy is kept: nothing says it is unedited';
is row( refreshed => 't/current' )->{content},     $now,                 'a current copy stays current';
is row( refreshed => 't/tenant-only' )->{content}, '<p>ours</p>',        'a template registry does not have is kept';

is Registry::DAO::Template->refresh_tenant_copies($db), 0, 'a second run has nothing to do';

subtest 'boot carries a deploy into tenant copies' => sub {
    my $app = Test::Mojo->new('Registry')->app;
    put( refreshed => 'tenant-signup/review', '<p>last release</p>', sha_of('<p>last release</p>') );
    $app->import_templates;    # what before_server_start runs, as `registry template import registry` does
    is row( refreshed => 'tenant-signup/review' )->{content}, row( registry => 'tenant-signup/review' )->{content},
        "the tenant's unedited copy now says what registry's does";
};

done_testing;
