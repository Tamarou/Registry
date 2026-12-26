#!/usr/bin/env perl
# ABOUTME: Every stored template row a deploy's import will not update is listed, in registry and in each tenant.
# ABOUTME: An inline script and a missing template file are marked, and `template import registry` prints each row.

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Digest::SHA qw( sha256_hex );
use Encode      qw( encode );
use Mojo::Home;
use YAML::XS qw( Load );
use Registry;
use Registry::Command::template;
use Registry::DAO::Template;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Test::Registry::DB;
use Test::Registry::SoloVersion qw( accept_solo );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
local $ENV{DB_URL} = $test_db->uri;
my $app = Registry->new;

# What `registry template import registry @names` prints.
sub import_output (@names) {
    my $out = '';
    local *STDOUT;
    open STDOUT, '>', \$out or die $!;
    Registry::Command::template->new( app => $app )->run( import => 'registry', @names );
    return $out;
}
sub edited_lines (@names) { [ grep {/^edited template:/} split /\n/, import_output(@names) ] }

# Workflows and templates in registry, then a tenant that has copied the workflows, and that
# holds the templates too, as each did that copied them before copies stopped bringing any.
for my $file ( Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each ) {
    next if Load( $file->slurp )->{draft};
    Registry::DAO::Workflow->from_yaml( $dao, $file->slurp );
}
import_output();
my $owner = Registry::DAO::User->create( $db,
    { username => 'rows_owner', name => 'Rows Owner', user_type => 'admin', email => 'owner@rows.test' } );
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Rows', slug => 'rows_tenant', users => [$owner] } );
accept_solo( $db, $tenant );
$db->query( 'INSERT INTO rows_tenant.templates (name, slug, content, metadata) SELECT name, slug, content, metadata FROM registry.templates' );
# Tenants whose schema is gone, or was made and never filled, are passed over.
$db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', $_, $_ ) for qw( gone half );
$db->query('CREATE SCHEMA half');

my $dir     = $app->home->child('templates');
my %shipped = map { $_->to_rel($dir) =~ s/\.html\.ep\z//r => 1 } $dir->list_tree->grep(qr/\.html\.ep\z/)->each;

my ( $LOGIN, $LOCATIONS ) = ( 'auth/login', 'location-management/list-or-create' );

sub edited () { [ Registry::DAO::Template->edited_rows( $db, \%shipped ) ] }
sub listed ( $schema, $name, $inline_script, $no_file = 0 ) {
    return { schema => $schema, name => $name, inline_script => $inline_script, no_file => $no_file };
}
sub set_content ( $schema, $name, $content ) {
    is $db->update( "$schema.templates", { content => $content }, { name => $name } )->rows, 1, "$schema $name is edited";
}
# A row as an import leaves it: stamped with the content it holds.
sub put_stamped ( $schema, $name, $content ) {
    $db->insert( "$schema.templates",
        { name => $name, slug => $name =~ s{\W+}{-}gr, content => $content,
          metadata => { -json => { imported_sha256 => sha256_hex( encode( 'UTF-8', $content ) ) } } } );
}
# A subtest whose edits are undone when it ends.
sub undone ($test) { return sub { my $tx = $db->begin; $test->() } }

ok $db->select( "rows_tenant.templates", ['id'], { name => $LOCATIONS } )->rows, "the tenant has a copy of $LOCATIONS"
    or BAIL_OUT 'the tenant has no template rows, so nothing below would test one';

is_deeply edited(), [], 'with nothing edited, nothing is listed';

subtest 'an edited row is listed, in registry and in a tenant' => undone sub {
    set_content( registry    => $LOGIN,     '<script>alert(1)</script>' );
    set_content( rows_tenant => $LOCATIONS, 'Plain text ✓' );
    is_deeply edited(), [ listed( registry => $LOGIN, 1 ), listed( rows_tenant => $LOCATIONS, 0 ) ],
        'exactly those two, by schema then name';
};

subtest 'an unstamped tenant row is listed, edited or not' => undone sub {
    $db->update( 'rows_tenant.templates', { metadata => { -json => {} } }, { name => $LOCATIONS } );
    is_deeply edited(), [ listed( rows_tenant => $LOCATIONS, 0 ) ], "one that equals registry's row";
    set_content( rows_tenant => $LOCATIONS, 'Plain text' );
    is_deeply edited(), [ listed( rows_tenant => $LOCATIONS, 0 ) ], 'one that differs from it';
    $db->query( 'UPDATE rows_tenant.templates SET metadata = NULL WHERE name = ?', $LOCATIONS );
    is_deeply edited(), [ listed( rows_tenant => $LOCATIONS, 0 ) ], 'one with no metadata at all';
};

subtest 'an unedited row whose template file is gone is listed' => undone sub {
    put_stamped( $_, 'old/page', '<p>Old ✓</p>' ) for qw( registry rows_tenant );
    is_deeply edited(), [ listed( registry => 'old/page', 0, 1 ), listed( rows_tenant => 'old/page', 0, 1 ) ],
        'in registry and in the tenant';
};

subtest 'a stored row of a page that is Markdown now is not listed' => undone sub {
    my $converted = 'location-management/location-details';
    ok !$shipped{$converted}, 'the page has no template file';
    for my $schema (qw( registry rows_tenant )) {
        # Production has rows of this name from before the page was converted; a new database may have none.
        $db->delete( "$schema.templates", { name => $converted } );
        put_stamped( $schema, $converted, '<p>Old</p>' );
    }
    is_deeply edited(), [], 'not as an import left it';
    set_content( $_ => $converted, '<script>go()</script>' ) for qw( registry rows_tenant );
    is_deeply edited(), [], 'nor edited, as nothing shows it';
    put_stamped( registry => "$converted-old", '<p>Old</p>' );
    is_deeply edited(), [ listed( registry => "$converted-old", 0, 1 ) ], 'a name that is only like it is listed';
};

# Whether a row holding $content is marked, in registry and in a tenant.
sub marked_is ( $content, $expected, $label ) {
    $db->update( "$_->[0].templates", { content => $content }, { name => $_->[1] } )
        for [ registry => $LOGIN ], [ rows_tenant => $LOCATIONS ];
    is_deeply edited(), [ listed( registry => $LOGIN, $expected ), listed( rows_tenant => $LOCATIONS, $expected ) ], $label;
}

subtest 'only what the policy stops is marked as an inline script' => undone sub {
    marked_is( '<script src="/js/a.js"></script>',                        0, 'a script file' );
    marked_is( '<script type="application/ld+json">{"a":1}</script>',     0, 'linked data' );
    marked_is( '<button onclick="go()">Go</button>',                      1, 'an event attribute' );
    marked_is( '<a href="javascript:go()">Go</a>',                        1, 'a javascript: link' );
    marked_is( '<p hx-on:click="go()"></p>',                              1, 'an hx-on attribute' );
    marked_is( q{<p hx-vals='js:{a: go()}'></p>},                         1, 'an hx-vals starting js:' );
    marked_is( '<p hx-trigger="click[ctrlKey]"></p>',                     1, 'an hx-trigger filter' );
};

subtest 'an unusual inline script is still marked' => undone sub {
    marked_is( '<SCRIPT>go()</SCRIPT>',                             1, 'in capitals' );
    marked_is( '<script type="text/javascript">go()</script>',      1, 'with a type' );
    marked_is( qq{<script\n  type="text/javascript"\n>go()</script>}, 1, 'its tag split over lines' );
    marked_is( qq{<button\n  onclick\n  =\n  "go()">Go</button>},   1, 'an event attribute split over lines' );
};

# Last, and not undone: the command has its own connection, so it sees only what is committed.
subtest 'the import prints each row' => sub {
    is_deeply edited_lines(), [], 'none when nothing is edited';

    set_content( registry    => $LOGIN,     '<script>alert(1)</script>' );
    set_content( rows_tenant => $LOCATIONS, 'Plain text' );
    put_stamped( registry    => 'old/page',   '<p>Old</p>' );
    put_stamped( rows_tenant => 'old/script', '<script>go()</script>' );
    my @lines = (
        'edited template: registry auth/login (has an inline script)',
        'edited template: registry old/page (no template file)',
        'edited template: rows_tenant location-management/list-or-create',
        'edited template: rows_tenant old/script (has an inline script) (no template file)',
    );
    is_deeply edited_lines(), \@lines, 'with its marks';
    is_deeply edited_lines($LOGIN), \@lines, 'and the same when the import names one template';
};

done_testing;
