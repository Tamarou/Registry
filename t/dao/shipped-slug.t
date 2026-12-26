#!/usr/bin/env perl
# ABOUTME: A slug Registry ships a page, a template file or a row for is taken, so no tenant may make a workflow under it.
# ABOUTME: The files count without any row, because a converted page never gets one, and from whatever directory is asked.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);

use IPC::Open3 qw(open3);
use Mojo::File qw(curfile path tempdir);
use Test::More;

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( as_platform_copy );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowSteps::CreateWorkflow;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my %PROBE = ( root => 't/fixtures/themes', namespace => 'Test::Registry::Theme' );

my $warned = 0;
$SIG{__WARN__} = sub { $warned++; print STDERR @_ };

sub taken ( $slug, %where ) { Registry::DAO::Workflow->shipped_slug( $db, $slug, %where ) ? 1 : 0 }

sub rows_for ($slug) {
    return $db->query( q{SELECT (SELECT count(*) FROM registry.workflows WHERE slug = $1)
        + (SELECT count(*) FROM registry.templates WHERE starts_with(name, $1 || '/'))}, $slug )->array->[0];
}

subtest 'a slug with a page and no row' => sub {
    is rows_for('probe'), 0, 'no row says anything about probe';
    is taken('probe'), 0, q{not taken: Registry's own themes have no such page};
    is taken( 'probe', %PROBE ), 1, q{taken: the test theme has its pages};
    is taken('probe'), 0, 'and still free without that theme';
    is taken( 'pro', %PROBE ), 0, 'part of a name is not the name';
    is taken( 'probe/plain', %PROBE ), 0, q{nor is a page's whole name a slug};
    ok !eval { taken( 'probe', %PROBE, rot => 't' ); 1 }, 'a misspelt key is refused, not ignored';
};

subtest 'a slug with a template file and no row' => sub {
    is rows_for('location-management'), 0, 'no row says anything about location-management';
    is taken('location-management'), 1, 'taken: templates/ has a folder of that name';
    is taken('layouts'), 1, 'and so is a folder that is no workflow';
    my $before = $warned;
    for my $slug ( 'location', 'Location-Management', '../templates', 'location-management/', '', undef ) {
        is taken($slug), 0, 'free: ' . ( defined $slug ? "'$slug'" : 'undef' );
    }
    is $warned, $before, 'and none warned';
};

subtest 'a slug with a row and no file' => sub {
    is taken($_), 0, "$_ is free before it has a row" for qw( only-a-workflow only-a-template );
    $db->insert( 'registry.workflows', { slug => 'only-a-workflow', name => 'Only a workflow', description => '' } );
    $db->insert( 'registry.templates', { name => 'only-a-template/index', slug => 'only-a-template-index', content => '' } );
    is taken('only-a-workflow'), 1, 'a row in registry.workflows';
    is taken('only-a-template'), 1, 'a row in registry.templates';
};

my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'ss_admin', name => 'Admin', email => 'ss@x.test', user_type => 'admin' } );
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Slug Tenant', slug => 'slugtenant', users => [$admin] } );
my $in  = $dao->connect_schema( $tenant->slug );
my $tdb = $in->db;

my $authoring = Registry::DAO::Workflow->find_or_create( $tdb, { slug => 'workflow-creation' },
    { slug => 'workflow-creation', name => 'Workflow Creation', description => '', roles => ['admin'] } );
$authoring = as_platform_copy( $in, $authoring );
$authoring->add_step( $tdb, { slug => 'complete', class => 'Registry::DAO::WorkflowSteps::CreateWorkflow' } );
my $create = $authoring->get_step( $tdb, { slug => 'complete' } );

# What a tenant's admin gets from pressing Create with $slug on the review page.
my $made = 0;
sub author ($slug) {
    my $run = $authoring->new_run($tdb);
    $run->update_data( $tdb, { name => 'Mine ' . ++$made, slug => 'first-answer', steps => [ { slug => 'only' } ] } );
    my $result = $create->process( $tdb, { slug => $slug }, $run );
    my $stored = $result->{workflow}
        && $tdb->query( 'SELECT slug FROM workflows WHERE id = ?', $result->{workflow} )->array->[0];
    return ( $result->{errors}, $stored );
}

subtest 'a slug is judged as it is saved' => sub {
    my ( $errors, $stored ) = author('location-management');
    is_deeply $errors, ['location-management is a slug Registry already uses. Choose another slug.'],
        'the slug itself is refused';
    ok !$stored, 'and nothing is made';

    my %typed = (
        'words with a capital and a space' => 'Location Management',
        'a space at its end'               => 'location-management ',
        'a line break at its end'          => "location-management\n",
        'all in capitals'                  => 'LOCATION-MANAGEMENT',
        'a look-alike letter'              => "l\N{CYRILLIC SMALL LETTER O}cation-management",
        'a zero-width space'               => "location\N{ZERO WIDTH SPACE}-management",
    );
    for my $how ( sort keys %typed ) {
        my ( $errors, $stored );
        ok eval { ( $errors, $stored ) = author( $typed{$how} ); 1 }, "$how: does not die" or diag $@;
        ok $errors || ( defined $stored && !taken($stored) ), "$how: refused, or stored as a slug Registry does not ship";
    }
    is $tdb->query(q{SELECT count(*) FROM workflows WHERE slug = 'location-management'})->array->[0], 0,
        'none is stored as location-management';
};

my $repo = curfile->to_abs->dirname->dirname->dirname;

# What a new perl says of each slug: it loads Registry from $lib, then moves to $dir.
sub ask_elsewhere ( $lib, $dir ) {
    my $code = <<~'PERL';
        use 5.42.0;
        use Mojo::Pg;
        use Registry::DAO::Workflow;
        my ( $uri, $dir ) = @ARGV;
        chdir $dir or die "no $dir: $!";
        my $db = Mojo::Pg->new($uri)->db;
        say "$_ ", Registry::DAO::Workflow->shipped_slug( $db, $_ ) ? 'taken' : 'free'
            for qw( location-management my-own-class );
        PERL
    my $pid = open3( my $to, my $from, undef, $^X, "-I$lib", '-e', $code, $test_db->uri, "$dir" );
    close $to;
    my $said = do { local $/; <$from> };
    waitpid $pid, 0;
    return ( $said, $? );
}

subtest 'a slug asked from another directory' => sub {
    my $empty  = tempdir;
    my $answer = "location-management taken\nmy-own-class free\n";
    is_deeply [ ask_elsewhere( 'lib', $empty ) ], [ $answer, 0 ], 'moved after Registry was loaded by a relative path';
    {
        my $back = path->to_abs;
        chdir $empty or die $!;
        is_deeply [ ask_elsewhere( $repo->child('lib'), $empty ) ], [ $answer, 0 ], 'started there';
        chdir $back or die $!;
    }

    # The same code beside no templates/, beside one that holds nothing, and beside no themes/.
    for my $case ( 'no templates folder', 'an empty templates folder', 'no themes folder' ) {
        my $bare = tempdir;
        # A copy, not a link: curfile would follow a link back to the repository.
        for my $file ( $repo->child('lib')->list_tree->each ) {
            my $copy = $bare->child( $file->to_rel($repo) );
            $copy->dirname->make_path;
            $file->copy_to($copy);
        }
        $bare->child('templates')->make_path if $case =~ /empty/;
        $bare->child('templates/location-management')->make_path if $case =~ /themes/;
        my ( $said, $status ) = ask_elsewhere( $bare->child('lib'), $empty );
        isnt $status, 0, "$case: dies";
        like $said, $case =~ /themes/ ? qr/There is no folder \S+\/themes\b/ : qr/Cannot read the shipped templates/, "$case: and says why";
        unlike $said, qr/ free$/m, "$case: calls no slug free";
    }
};

done_testing;
