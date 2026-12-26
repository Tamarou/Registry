#!/usr/bin/env perl
# ABOUTME: retire-template-editor deletes registry's template-editor workflow, its steps and runs, and its home menu entries, in every schema.
# ABOUTME: A tenant's own workflow of that slug stays, with its menu entry; other rows and every template stay; verify names what is left.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::File qw( tempfile );
use Mojo::JSON qw( encode_json );
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE = 'retire-template-editor';
my $EDITOR = { slug => 'template-editor', label => 'Templates', group => 'Site' };
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

sub tenant ($slug) {
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES (?, ?)}, "Tenant $slug", $slug );
    $db->query( q{SELECT registry.clone_schema(?)}, $slug );
}

# A workflow with one step, linked to a template, and one open run; returns the run's id.
sub workflow_in ( $schema, $slug, %with ) {
    my $template = $db->query( qq{INSERT INTO "$schema".templates (name, slug, content) VALUES (?, ?, 'x') RETURNING id},
        "$slug/first", "$slug-first" )->array->[0];
    my $workflow = $db->query( qq{INSERT INTO "$schema".workflows (slug, name, first_step, authored_by)
                                  VALUES (?, ?, 'first', ?) RETURNING id}, $slug, $slug, $with{author} // 'registry' )->array->[0];
    my $step = $db->query( qq{INSERT INTO "$schema".workflow_steps (slug, workflow_id, template_id, metadata)
                              VALUES ('first', ?, ?, ?::jsonb) RETURNING id},
        $workflow, $template, $with{metadata} && encode_json( $with{metadata} ) )->array->[0];
    return $db->query( qq{INSERT INTO "$schema".workflow_runs (workflow_id, latest_step_id, continuation_id)
                          VALUES (?, ?, ?) RETURNING id}, $workflow, $step, $with{continues} )->array->[0];
}

sub home (@menu) { return { home_for => ['admin'], home_rank => 10, menu => \@menu } }

# Every row of the tables the change writes to, or might, as text by id.
sub rows ($schema) {
    return { map { my $table = $_; $table => { map { @$_ }
        $db->query(qq{SELECT id::text, to_jsonb(x)::text FROM "$schema"."$table" x})->arrays->each } }
        qw( workflows workflow_steps workflow_runs templates ) };
}

sub metadata ( $schema, $slug ) {
    return $db->query( qq{SELECT s.metadata FROM "$schema".workflow_steps s JOIN "$schema".workflows w ON w.id = s.workflow_id
                           WHERE w.slug = ?}, $slug )->expand->hash->{metadata};
}

sub set_metadata ( $schema, $slug, $value ) {
    $db->query( qq{UPDATE "$schema".workflow_steps s SET metadata = ?::jsonb FROM "$schema".workflows w
                    WHERE w.id = s.workflow_id AND w.slug = ?}, encode_json($value), $slug );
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

my %DEFAULT = ( slug => 'user-creation', label => 'People', group => 'People' );

# registry and rte_default: the home as shipped. rte_changed: a menu the tenant arranged itself,
# with the entry in the middle under its own label, a second home, and another run that continues
# the editor's. rte_own: a workflow of the tenant's own has the slug.
my @RETIRED_IN = qw( registry rte_default rte_changed );
tenant($_) for qw( rte_default rte_changed rte_own );
my %editor_run = map { $_ => workflow_in( $_, 'template-editor' ) } @RETIRED_IN;
workflow_in( rte_own => 'template-editor', author => 'rte_own' );

workflow_in( $_ => 'admin-dashboard', metadata => home( \%DEFAULT, $EDITOR ) ) for qw( registry rte_default rte_own );
my @before = ( { slug => 'zeta', label => 'Last things first' }, { slug => 'template-editor-notes', label => 'Notes' } );
my @after  = ( { slug => 'alpha', label => 'template-editor', group => 'Ours' }, \%DEFAULT );
workflow_in( rte_changed => 'admin-dashboard',
    metadata => { home( @before, { slug => 'template-editor', label => 'Our pages' }, @after )->%*, note => 'kept' } );
workflow_in( rte_changed => 'second-home', metadata => home($EDITOR) );
my $continuing = workflow_in( rte_changed => 'user-creation', continues => $editor_run{rte_changed} );

# A tenant row whose schema has no tables at all.
$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'rte_bare')} );
$db->query( q{CREATE SCHEMA rte_bare} );

my %was = map { $_ => rows($_) } @RETIRED_IN, 'rte_own';
my ( $ok, $out ) = deploy();
my %now = map { $_ => rows($_) } @RETIRED_IN, 'rte_own';

subtest 'the workflow, its step and its open run are gone from every schema' => sub {
    ok $ok, 'deploys, its verify included' or diag $out;
    for my $schema (@RETIRED_IN) {
        is $db->query(qq{SELECT count(*) FROM "$schema".workflows WHERE slug = 'template-editor'})->array->[0], 0,
            "$schema has no such workflow";
        ok !$now{$schema}{workflow_runs}{ $editor_run{$schema} }, 'nor its run';
        is scalar( keys $now{$schema}{$_}->%* ), scalar( keys $was{$schema}{$_}->%* ) - 1, "and one row went from $_"
            for qw( workflows workflow_steps workflow_runs );
    }
};

subtest 'its entry is gone from every home menu, and the rest stays in order' => sub {
    is_deeply metadata( $_, 'admin-dashboard' ), home( \%DEFAULT ), "$_: the default menu less the entry"
        for qw( registry rte_default );
    is_deeply metadata( 'rte_changed', 'admin-dashboard' ), { home( @before, @after )->%*, note => 'kept' },
        'a changed menu loses the entry and nothing else';
    is_deeply metadata( 'rte_changed', 'second-home' ), home(), 'a menu that held nothing else is an empty list';
};

subtest 'a run of another workflow that continued its run stays' => sub {
    my $run = $db->query( q{SELECT * FROM rte_changed.workflow_runs WHERE id = ?}, $continuing )->hash;
    ok $run, 'the run is there';
    is $run->{continuation_id}, undef, 'and continues nothing';
};

subtest 'every other row is as it was' => sub {
    for my $schema (@RETIRED_IN) {
        is_deeply $now{$schema}{templates}, $was{$schema}{templates}, "$schema: each template stays, the editor's too";
        for my $table (qw( workflows workflow_steps workflow_runs )) {
            my %left = $was{$schema}{$table}->%{ keys $now{$schema}{$table}->%* };
            # The rows the two subtests above look at: a step with a menu, and the continuing run.
            my @changed = ( $continuing, grep { $left{$_} =~ /"menu"/ } keys %left );
            delete $now{$schema}{$table}->@{@changed};
            delete @left{@changed};
            is_deeply $now{$schema}{$table}, \%left, "$schema: $table";
        }
    }
};

subtest "a tenant's own workflow of the same slug stays" => sub {
    is_deeply $now{rte_own}, $was{rte_own}, 'with its step, run and template, and the menu entry that leads to it';
};

subtest 'verify names a schema that still has the workflow or an entry' => sub {
    my ( $vok, $vout ) = verify();
    ok $vok, 'verifies' or diag $vout;
    for my $schema ( 'registry', 'rte_changed' ) {
        $db->query(qq{INSERT INTO "$schema".workflows (slug, name, authored_by) VALUES ('template-editor', 'x', 'registry')});
        ( $vok, $vout ) = verify();
        ok !$vok, "fails with the workflow back in $schema";
        like $vout, qr/$CHANGE: \Q$schema\E still holds the workflow/, 'naming the schema';
        $db->query(qq{DELETE FROM "$schema".workflows WHERE slug = 'template-editor'});

        my $home = metadata( $schema, 'admin-dashboard' );
        set_metadata( $schema, 'admin-dashboard', home( \%DEFAULT, $EDITOR ) );
        ( $vok, $vout ) = verify();
        ok !$vok, "fails with the entry back in $schema";
        like $vout, qr/$CHANGE: \Q$schema.admin-dashboard\E still lists it in its menu/, 'naming the schema and the home';
        set_metadata( $schema, 'admin-dashboard', $home );
    }
    ( $vok, $vout ) = verify();
    ok $vok, 'and verifies once they are gone' or diag $vout;
};

subtest 'revert writes nothing back, and a second deploy changes nothing' => sub {
    my %then = map { $_ => rows($_) } @RETIRED_IN, 'rte_own';
    for my $step ( [ reverts => \&revert ], [ 'deploys again' => \&deploy ] ) {
        my ( $name, $run ) = @$step;
        my ( $sok, $sout ) = $run->();
        ok $sok, $name or diag $sout;
        is_deeply { map { $_ => rows($_) } @RETIRED_IN, 'rte_own' }, \%then, 'and every row is as it was';
    }
};

done_testing;
