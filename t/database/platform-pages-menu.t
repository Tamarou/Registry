#!/usr/bin/env perl
# ABOUTME: platform-pages-menu puts the page editor last into the menu of the platform's home, and into no tenant's.
# ABOUTME: A menu that was changed is kept and named; verify finds a menu without the entry; revert takes out only what the deploy put in.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use App::Sqitch;
use Mojo::File qw(tempfile);
use Mojo::JSON qw( decode_json encode_json );
use Mojo::Pg;
use Test::More;
use Test::Registry::Postgres;
use YAML::XS ();

my $CHANGE = 'platform-pages-menu';
my $sqitch = App::Sqitch->new;
my $pg     = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

# The home that the YAML gives a fresh install, and the default before this change: the same without the entry.
my $NEW = YAML::XS::LoadFile('workflows/platform-dashboard.yml')->{steps}[0]{metadata};
my @old = grep { $_->{slug} ne 'page-editor' } $NEW->{menu}->@*;
my $OLD = { %$NEW, menu => \@old };

# platform-dashboard in $schema, with a second step whose metadata is the same.
my sub dashboard ( $schema, $metadata ) {
    my $id = $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description, first_step, roles, authored_by)
                            VALUES ('Home', 'platform-dashboard', 'x', 'landing', '{admin}', 'registry') RETURNING id} )->array->[0];
    $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, description, class, metadata)
                   VALUES (?, ?, 'x', 'Registry::DAO::WorkflowSteps::Home', ?::jsonb)}, $id, $_, $metadata && encode_json($metadata) )
        for qw( landing later );
}

my sub metadata ( $schema, $step = 'landing' ) {
    my $json = $db->query( qq{SELECT metadata::text FROM "$schema".workflow_steps WHERE slug = ?}, $step )->array->[0];
    return defined $json ? decode_json($json) : undef;
}

my sub set_menu ($metadata) {
    $db->query( q{UPDATE registry.workflow_steps SET metadata = ?::jsonb WHERE slug = 'landing'}, $metadata && encode_json($metadata) );
}

# Every step of $schema as text.
my sub steps ($schema) { return $db->query(qq{SELECT to_jsonb(s)::text FROM "$schema".workflow_steps s ORDER BY 1})->arrays->flatten->to_array }

# Runs sqitch with its output kept, NOTICEs too, and answers ( ok, output ). Its own "not ok" is no line of this test.
my sub sqitch_says (@args) {
    my $file = tempfile;
    open my $out, '>&', \*STDOUT or die $!;
    open my $err, '>&', \*STDERR or die $!;
    open STDOUT, '>',  "$file"   or die $!;
    open STDERR, '>&', \*STDOUT  or die $!;
    my $ok    = eval { $sqitch->run( 'sqitch', @args ); 1 };
    my $error = $@;
    open STDOUT, '>&', $out or die $!;
    open STDERR, '>&', $err or die $!;
    return ( $ok, $file->slurp . ( $ok ? '' : $error ) );
}

my sub ok_so ( $what, $ok, $out ) { ok $ok, $what or diag $out; return $out }
my sub deploy () { return ok_so( 'deploys, verified', sqitch_says( 'deploy', '--verify', '-t', $pg->uri, '--to', $CHANGE ) ) }
my sub revert () { return ok_so( 'reverts',           sqitch_says( 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" ) ) }
my sub verify () { return sqitch_says( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ) }

subtest 'the platform menu gets the entry' => sub {
    is_deeply [ $NEW->{menu}[-1], scalar @old ], [ { slug => 'page-editor', label => 'Pages', group => 'Platform tenant' }, 7 ], 'the YAML has it last';

    unlike deploy(), qr/NOTICE/, 'before the platform has a home, with nothing to say';
    revert();
    dashboard( registry => $OLD );
    unlike deploy(), qr/NOTICE/, 'nor of the default menu';
    is_deeply metadata('registry'), $NEW, 'which is now what the YAML gives a fresh install';
    is_deeply metadata( 'registry', 'later' ), $OLD, 'and only that of the first step';
    revert();
};

subtest 'a menu that was changed is kept and named' => sub {
    my $entry = $NEW->{menu}[-1];
    my %kept  = (
        'another order'       => { %$OLD, menu => [ reverse @old ] },
        'an entry less'       => { %$OLD, menu => [ @old[ 1 .. $#old ] ] },
        'another key'         => { %$OLD, note => 'kept' },
        'no menu'             => { home_for => ['admin'] },
        'no metadata'         => undef,
        'the entry elsewhere' => { %$OLD, menu => [ $entry, @old ] },
        'the new default'     => $NEW,
    );
    my %is_quiet = map { $_ => 1 } 'the entry elsewhere', 'the new default';
    for my $how ( sort keys %kept ) {
        set_menu( $kept{$how} );
        my $out = deploy();
        is_deeply metadata('registry'), $kept{$how}, "$how: kept";
        if ( $is_quiet{$how} ) { unlike $out, qr/NOTICE/, 'and not named, because it has the entry' }
        else {
            like $out, qr/NOTICE:.*$CHANGE: kept registry\.platform-dashboard/, 'and named';
            like $out, qr/registry home set registry platform-dashboard/, 'with the command that adds the entry';
            like $out, qr/\{ "slug": "page-editor", "label": "Pages", "group": "Platform tenant" \}/, 'and the entry';
        }

        # Straight back to before the change, without its revert, which a later subtest looks at.
        set_menu( $kept{$how} && { $kept{$how}->%*, reverted => 1 } );
        revert();
    }
};

subtest 'no tenant is touched' => sub {
    set_menu($OLD);
    for my $slug (qw( ppm_tenant ppm_bare )) {
        $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', "Tenant $slug", $slug );
    }
    $db->query( 'SELECT registry.clone_schema(?)', 'ppm_tenant' );
    $db->query('CREATE SCHEMA ppm_bare');
    dashboard( ppm_tenant => $OLD );
    my $before = steps('ppm_tenant');
    unlike deploy(), qr/NOTICE/, 'nothing is said of one, or of a schema without tables';
    is_deeply metadata('registry'), $NEW, "the platform's menu has the entry";
    is_deeply steps('ppm_tenant'), $before, "a tenant's workflow of that name has not";
    my ( $ok, $out ) = verify();
    ok_so( 'and verify does not ask it to', $ok, $out );
};

subtest 'verify finds what is missing' => sub {
    set_menu($OLD);
    my ( $ok, $out ) = verify();
    ok !$ok, 'fails on the old default';
    like $out, qr/$CHANGE: registry\.platform-dashboard .*has no entry for page-editor/, 'and says so';

    for ( [ 'the new default', $NEW ], [ 'a menu that was changed', { %$OLD, menu => [ reverse @old ] } ], [ 'no metadata', undef ] ) {
        my ( $how, $metadata ) = @$_;
        set_menu($metadata);
        ok_so( "passes with $how", verify() );
    }
};

subtest 'it reverts and deploys again' => sub {
    set_menu($NEW);
    revert();
    is_deeply metadata('registry'), $OLD, 'the entry is out again';
    is_deeply metadata('ppm_tenant'), $OLD, 'and a tenant is as it was';
    deploy();
    is_deeply metadata('registry'), $NEW, 'and in again';

    my $changed = { %$NEW, menu => [ reverse $NEW->{menu}->@* ] };
    set_menu($changed);
    revert();
    is_deeply metadata('registry'), $changed, 'a menu that was changed since keeps its entry';
    unlike deploy(), qr/NOTICE/, 'so a second deploy has nothing to say of it';
    is_deeply metadata('registry'), $changed, 'and leaves it';
};

# Before its server stops, or its cached statements warn as they go.
$db->disconnect;

done_testing;
