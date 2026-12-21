#!/usr/bin/env perl
# ABOUTME: Every workflow and every page GET route is driven by a Playwright test tagged @journey:<slug> or @route:<name>,
# ABOUTME: or is excluded in t/playwright/journey-exclusions.json with a reason; the fixture proves each tag at run time.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Mojo::File qw(path);
use Mojo::JSON qw(decode_json);
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Audiences;
use Test::Registry::RouteTable qw( get_routes );
use Registry::DAO;
use Registry::DAO::Workflow;

my $SPEC_DIR   = 't/playwright';
my $EXCLUSIONS = "$SPEC_DIR/journey-exclusions.json";

# The fixture's own proof tags routes it deliberately never reaches; its tags cover nothing.
my %NOT_COVERAGE = ( 'coverage-tags.spec.js' => 1 );

# Routes that are not pages by what they serve, whatever they answer: endpoints for other machines
# (/.well-known/*, /mcp), a tenant's logo file, and the workflow routes, which the workflows
# themselves stand for in the inventory.
my @NOT_PAGES = ( qr{\A/\.well-known/}, qr{\A/mcp\z}, qr{\A/brand/logo/}, qr{\A/:workflow\b} );

# ---- The pure checks, proven on made-up inputs before they judge the real ones ----

# Every coverage tag in the spec files under $dir: { 'route:<name>' or 'journey:<slug>' => [ files ] }.
sub tags_in ($dir) {
    my %tagged;
    for my $file ( path($dir)->list->grep(qr/\.spec\.js\z/)->sort->each ) {
        next if $NOT_COVERAGE{ $file->basename };
        my %once = map { $_ => 1 } $file->slurp =~ m{['"\s]@((?:route|journey):[\w.\-]+)}g;
        push @{ $tagged{$_} }, $file->basename for sort keys %once;
    }
    return \%tagged;
}

# The item an exclusion entry names, 'route:<name>' or 'journey:<slug>', or undef when it names
# neither or both.
sub excluded_item ($entry) {
    my @kinds = grep { defined $entry->{$_} } qw( route journey );
    return @kinds == 1 ? "$kinds[0]:$entry->{$kinds[0]}" : undef;
}

# What is wrong with the exclusion entries, given the tagged items: an entry naming no single item,
# without a reason, naming an item a second time, or naming an item a test is also tagged with.
sub exclusion_problems ( $entries, $tagged ) {
    my ( @problems, %seen );
    for my $entry (@$entries) {
        my $item = excluded_item($entry);
        unless ( defined $item ) { push @problems, 'an exclusion names no single route or journey'; next }
        push @problems, "$item is excluded without a reason" unless ( $entry->{reason} // '' ) =~ /\S/;
        push @problems, "$item is excluded twice" if $seen{$item}++ == 1;
        push @problems, "$item is excluded and also tagged in " . join( ', ', @{ $tagged->{$item} } ) if $tagged->{$item};
    }
    return \@problems;
}

# The names among @$names that are not items of the inventory.
sub unknown_names ( $names, $items ) { [ grep { !$items->{$_} } @$names ] }

# The inventory items neither tagged nor excluded.
sub uncovered ( $items, $tagged, $excluded ) { [ grep { !$tagged->{$_} && !$excluded->{$_} } sort keys %$items ] }

subtest 'the gap list and the tags, on made-up inputs' => sub {
    is_deeply uncovered( { 'route:a' => 1, 'route:b' => 1, 'route:c' => 1 }, { 'route:a' => [] }, { 'route:b' => 1 } ), ['route:c'],
        'an item neither tagged nor excluded is a gap';

    my $dir = Mojo::File::tempdir;
    $dir->child('x.spec.js')->spew(qq{test('t', { tag: ['\@route:terms', '\@journey:tenant-signup'] }, () => {});\n// mail\@route:no\n});
    $dir->child('coverage-tags.spec.js')->spew(qq{test('t', { tag: ['\@route:login'] }, () => {});\n});
    is_deeply tags_in($dir), { 'route:terms' => ['x.spec.js'], 'journey:tenant-signup' => ['x.spec.js'] },
        "tags are read from spec files, not from the fixture's own proof or an address";
};

# ---- The inventory: every workflow, and every GET route that serves a page ----

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
my $audiences = Test::Registry::Audiences->new( db => $db, slug => 'coverage_tenant' );

my %items;    # 'route:<name>' or 'journey:<slug>' => what it is
for my $schema ( 'registry', $audiences->slug ) {
    my $sdb = Registry::DAO->new( url => $test_db->uri, schema => $schema )->db;
    $items{"journey:$_->{slug}"} = "/$_->{slug}" for Registry::DAO::Workflow->rows_in_schema( $sdb, $schema );
}

# Whether a placeholder-free path serves a page: an HTML document some audience gets. A path every
# audience that may use it is redirected from (an old address) or answered with a fragment, JSON or a
# file is no page. A path no audience may use is kept, to be tagged or excluded with its reason.
sub serves_page ($path) {
    my $usable;
    for my $who ( $audiences->names ) {
        my $answer = $audiences->answer( $who, $path ) or next;
        return 1 if $answer->{code} < 300 && $answer->{page};
        $usable = 1;
    }
    return !$usable;
}

my $app = Test::Registry::Mojo->new('Registry')->app;
for my $route ( get_routes($app) ) {
    my $path = $route->{path};
    next if grep { $path =~ $_ } @NOT_PAGES;
    # A placeholder route names a record; no audience here holds one, so it is kept to be judged by hand.
    next unless $path =~ m{[:*<]} || serves_page($path);
    $items{"route:$route->{name}"} = $path;
}
ok scalar( grep {/^route:/} keys %items ) > 20, 'the inventory holds the page routes (' . scalar( keys %items ) . ' items)';

# ---- What covers them ----

my $tagged   = tags_in($SPEC_DIR);
my $entries  = -e $EXCLUSIONS ? decode_json( path($EXCLUSIONS)->slurp ) : [];
my %excluded = map { my $item = excluded_item($_); defined $item ? ( $item => $_ ) : () } @$entries;

subtest 'exclusions are reasoned and unique' => sub {
    my $tagged_terms = { 'route:terms' => ['a.spec.js'] };
    is_deeply exclusion_problems( [ { route => 'login', reason => 'a reason' } ], $tagged_terms ), [],
        'made up: a reasoned exclusion of an untagged item passes';
    is_deeply exclusion_problems( [ { route => 'login' } ], $tagged_terms ), ['route:login is excluded without a reason'],
        'made up: an exclusion without a reason fails';
    is_deeply exclusion_problems( [ { route => 'login', reason => ' ' } ], $tagged_terms ),
        ['route:login is excluded without a reason'], 'made up: a blank reason fails';
    is_deeply exclusion_problems( [ { route => 'login', reason => 'r' }, { route => 'login', reason => 'r' } ], $tagged_terms ),
        ['route:login is excluded twice'], 'made up: a duplicate exclusion fails';
    is_deeply exclusion_problems( [ { route => 'terms', reason => 'r' } ], $tagged_terms ),
        ['route:terms is excluded and also tagged in a.spec.js'], 'made up: an exclusion of a tagged item fails';
    is_deeply exclusion_problems( [ { route => 'terms', journey => 'x', reason => 'r' }, { reason => 'r' } ], {} ),
        [ ('an exclusion names no single route or journey') x 2 ], 'made up: an entry naming both or neither fails';

    is_deeply exclusion_problems( $entries, $tagged ), [], "each exclusion in $EXCLUSIONS names one untagged item, once, with a reason";
};

subtest 'tags name real items' => sub {
    is_deeply unknown_names( [ 'route:terms', 'journey:gone', 'route:gone' ], { 'route:terms' => 1 } ),
        [ 'journey:gone', 'route:gone' ], 'made up: a tag naming no workflow or route fails';

    is_deeply unknown_names( [ sort keys %$tagged ], \%items ), [], 'every tag names a workflow or a page route';
    is_deeply unknown_names( [ sort keys %excluded ], \%items ), [], 'every exclusion names a workflow or a page route';
};

is_deeply uncovered( \%items, $tagged, \%excluded ), [], 'every workflow and page route has a tag or a reasoned exclusion'
    or diag "the gap list:\n" . join( "\n", map {"  $_ ($items{$_})"} @{ uncovered( \%items, $tagged, \%excluded ) } );

note "gaps no journey drives yet, excluded until one does:\n"
    . join( "\n", map { "  " . excluded_item($_) } grep { $_->{gap} } @$entries );

done_testing;
