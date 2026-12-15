#!/usr/bin/env perl
# ABOUTME: tenant-not-studio-labels changes stored copy that still holds the old studio default to the tenant text, in every schema.
# ABOUTME: A tenant's edited copy is kept and named in a NOTICE; the verify fails on a default row; revert restores only what deploy changed.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::File qw( tempfile );
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE = 'tenant-not-studio-labels';
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

my %OLD = (
    profile => 'Your studio',
    review  => 'Review and create your studio',
    dayview => q{One studio-local day's occurrences, seats held and bookings},
);
my %NEW = (
    profile => 'Your tenant',
    review  => 'Review and create your tenant',
    dayview => q{One local day's occurrences, seats held and bookings},
);

# A schema whose stored tenant-signup and in-studio-day-view hold the YAML's old text.
sub seed ($schema) {
    my $signup = $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description) VALUES ('Tenant Onboarding', 'tenant-signup', 'A workflow to onboard new tenants') RETURNING id} )->array->[0];
    $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, label, description) VALUES (?, 'profile', ?, 'Tenant profile page')}, $signup, $OLD{profile} );
    $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, label, description) VALUES (?, 'review', 'Review and create', ?)}, $signup, $OLD{review} );
    my $day = $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description) VALUES ('In-studio Day View', 'in-studio-day-view', ?) RETURNING id}, $OLD{dayview} )->array->[0];
    $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, label, description) VALUES (?, 'day', 'In-studio day', 'One in-studio day')}, $day );
}

sub tenant ($slug) {
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES (?, ?)}, "Tenant $slug", $slug );
    $db->query( q{SELECT registry.clone_schema(?)}, $slug );
}

sub step ( $schema, $step, $col ) {
    $db->query( qq{SELECT st."$col" FROM "$schema".workflow_steps st JOIN "$schema".workflows w ON w.id = st.workflow_id
                    WHERE w.slug IN ('tenant-signup', 'in-studio-day-view') AND st.slug = ?}, $step )->array->[0];
}

sub workflow ( $schema, $slug, $col ) {
    $db->query( qq{SELECT "$col" FROM "$schema".workflows WHERE slug = ?}, $slug )->array->[0];
}

# Runs a sqitch command with its output captured: stderr is where psql prints
# NOTICEs and errors, and stdout carries sqitch's own "not ok" on a failed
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

tenant($_) for qw( ts_default ts_edited ts_never );
seed($_) for qw( registry ts_default ts_edited );
$db->query( q{UPDATE ts_edited.workflow_steps SET label = 'Your school' WHERE slug = 'profile'} );

# A tenant row whose schema has workflows but no workflow_steps table.
$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'ts_bare')} );
$db->query( q{CREATE SCHEMA ts_bare} );
$db->query( q{CREATE TABLE ts_bare.workflows (LIKE registry.workflows INCLUDING DEFAULTS)} );
$db->query( q{INSERT INTO ts_bare.workflows (name, slug, description) VALUES ('In-studio Day View', 'in-studio-day-view', ?)}, $OLD{dayview} );

# A schema whose copy of the columns is NULL: nothing a tenant edited.
tenant('ts_null');
my $null_signup = $db->query( q{INSERT INTO ts_null.workflows (name, slug) VALUES ('Tenant Onboarding', 'tenant-signup') RETURNING id} )->array->[0];
$db->query( q{INSERT INTO ts_null.workflow_steps (workflow_id, slug, label) VALUES (?, 'review', 'Review and create')}, $null_signup );
$db->query( q{INSERT INTO ts_null.workflows (name, slug) VALUES ('In-studio Day View', 'in-studio-day-view')} );

my ( $deployed, $deploy_out ) = sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE );

subtest 'schemas without the workflow deploy' => sub {
    ok $deployed, 'deploy succeeds with a schema that never got the workflow and one with no workflow_steps table' or diag $deploy_out;
    is $db->query( q{SELECT count(*) FROM ts_never.workflows WHERE slug IN ('tenant-signup', 'in-studio-day-view')} )->array->[0], 0,
        'the schema that never got the workflows still has none';
    is workflow( 'ts_bare', 'in-studio-day-view', 'description' ), $OLD{dayview}, 'a schema with no workflow_steps table is skipped whole';
};

subtest 'default rows change in every schema' => sub {
    for my $schema (qw( registry ts_default )) {
        is step( $schema, 'profile', 'label' ),       $NEW{profile}, "$schema: tenant-signup's profile label";
        is step( $schema, 'review',  'description' ), $NEW{review},  "$schema: tenant-signup's review description";
        is workflow( $schema, 'in-studio-day-view', 'description' ), $NEW{dayview}, "$schema: in-studio-day-view's description";
    }
    is step( 'ts_edited', 'review', 'description' ), $NEW{review}, 'ts_edited: its unedited review description changes';
};

subtest 'edited copies are skipped' => sub {
    is step( 'ts_edited', 'profile', 'label' ), 'Your school', 'the edited profile label is kept';
    like $deploy_out, qr/NOTICE:.*kept ts_edited\.tenant-signup\/profile label \(Your school\)/, 'and a NOTICE names the schema and step';
    unlike $deploy_out, qr/kept (?:registry|ts_default)\b/, 'no NOTICE for a row the deploy changed';
    unlike $deploy_out, qr/kept ts_null\b/, 'no NOTICE for a NULL column, which no tenant edited';
    is workflow( 'ts_null', 'in-studio-day-view', 'description' ), undef, 'and the NULL is left as it was';
};

subtest 'in-studio labels untouched' => sub {
    for my $schema (qw( registry ts_default ts_edited )) {
        is workflow( $schema, 'in-studio-day-view', 'name' ), 'In-studio Day View', "$schema: in-studio-day-view's name";
        is step( $schema, 'day', 'label' ),       'In-studio day',     "$schema: its step's label";
        is step( $schema, 'day', 'description' ), 'One in-studio day', "$schema: its step's description";
    }
};

subtest 'verify passes' => sub {
    my ( $ok, $out ) = sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE );
    ok $ok, 'with the edited copy still in place' or diag $out;
};

subtest 'verify fails on an unchanged default row' => sub {
    tenant('ts_late');
    seed('ts_late');
    my ( $ok, $out ) = sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE );
    ok !$ok, 'a default row inserted after deploy fails the verify';
    like $out, qr/ts_late\.tenant-signup\/profile label still says "Your studio"/, 'naming the schema and step';

    $db->query( q{UPDATE ts_late.workflow_steps SET label = 'Your school' WHERE slug = 'profile'} );
    $db->query( q{UPDATE ts_late.workflow_steps SET description = 'Look it over' WHERE slug = 'review'} );
    $db->query( q{UPDATE ts_late.workflows SET description = 'Our day' WHERE slug = 'in-studio-day-view'} );
    ( $ok, $out ) = sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE );
    ok $ok, 'an edited copy does not' or diag $out;
};

subtest 'revert leaves edited copies alone' => sub {
    my ( $ok, $out ) = sqitch_captured( 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" );
    ok $ok, 'reverts' or diag $out;
    for my $schema (qw( registry ts_default )) {
        is step( $schema, 'profile', 'label' ),       $OLD{profile}, "$schema: the profile label is restored";
        is step( $schema, 'review',  'description' ), $OLD{review},  "$schema: the review description is restored";
        is workflow( $schema, 'in-studio-day-view', 'description' ), $OLD{dayview}, "$schema: the day view description is restored";
    }
    is step( 'ts_edited', 'profile', 'label' ), 'Your school', 'the edited copy is left as it was';
    is step( 'ts_late',   'profile', 'label' ), 'Your school', 'as is one edited after deploy';
    is step( 'ts_late', 'review', 'description' ), 'Look it over', 'and its other edits';

    ( $ok, $out ) = sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE );
    ok $ok, 'deploys again' or diag $out;
    is step( 'ts_default', 'profile', 'label' ), $NEW{profile}, 'with the same result';
    is step( 'ts_edited',  'profile', 'label' ), 'Your school', 'the edited copy still kept';
    ( $ok, $out ) = sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE );
    ok $ok, 'and a second deploy is a no-op' or diag $out;
};

done_testing;
