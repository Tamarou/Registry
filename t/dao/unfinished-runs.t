#!/usr/bin/env perl
# ABOUTME: The runs that a person can go on with, found by the person that their data names: for the connector, which has no cookie.
# ABOUTME: Not those that are over, that rest on their last page, that nobody answered, or that are of somebody else.
use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowRunStep;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my $RUNS    = 'Registry::DAO::WorkflowRun';
import_all_workflows( $test_db->db );

my ( $ADA, $BEN, $CY, $APP ) = map {"$_$_$_$_$_$_$_$_-2222-4333-8444-555555555555"} qw( a b c d );

# A run of $slug that names $person, in which each of @answered was processed, as the step "slug" or "slug client".
my $minutes = 0;
my sub run_of ( $slug, $data, @answered ) {
    my $workflow = Registry::DAO::Workflow->find( $db, { slug => $slug } );
    my $run      = $workflow->new_run( $db, { started_by => 'staff' } );
    $run->update_data( $db, $data );
    my $latest;
    for my $step ( map { $workflow->get_step( $db, { slug => $_ } ) } @answered ) { $latest = $step->id }
    $db->update( 'workflow_runs', { latest_step_id => $latest, created_at => \"now() - interval '1 day' + interval '@{[ ++$minutes ]} minutes'" }, { id => $run->id } );
    return $run->id;
}
my sub touched ( $run, $outcome, %by ) { Registry::DAO::WorkflowRunStep->record( $db, { run_id => $run, step => 'x', outcome => $outcome, by => \%by } ); return $run }
my sub of ($person)        { return { user => { id => $person } } }
my sub found ( $person, @limit ) { return [ map { $_->id } $RUNS->unfinished_for( $db, $person, @limit )->@* ] }

subtest 'the unfinished runs of a person' => sub {
    my $browser = run_of( 'session-setup', of($ADA), 'program' );
    my $by_app  = touched( run_of( 'session-setup', { user_id => $ADA, of($ADA)->%* }, 'program', 'sessions' ), 'moved', person => $ADA, client => $APP );
    my $place   = run_of( 'location-management', { user_id => '', of($ADA)->%* }, 'location-details' );
    my $begun   = touched( run_of( 'session-setup', of($ADA) ), 'stayed', person => $ADA, client => $APP );
    is_deeply found($ADA), [ $begun, $place, $by_app, $browser ], 'newest first, begun in the browser or by an app, also one that an app only began';
    is_deeply found( $ADA, 2 ), [ $begun, $place ], 'at most as many as asked for, the newest';

    my ($run) = $RUNS->unfinished_for( $db, $ADA, 1 )->@*;
    isa_ok $run, $RUNS;
    is $run->data->{user}{id}, $ADA, 'each is the whole run';
    is $RUNS->unfinished_for( $test_db->db, $ADA, 1 )->[0]->id, $begun, 'a Registry::DAO will do for the connection';

    my @many = map { run_of( 'session-setup', of($CY), 'program' ) } 1 .. 22;
    is_deeply found($CY), [ reverse @many[ 2 .. 21 ] ], 'twenty when nobody says how many';

    for my $bad ( undef, '', { '!=' => $ADA }, [$ADA] ) {
        ok !eval { $RUNS->unfinished_for( $db, $bad ); 1 }, 'who is asked for has to be said';
        like $@, qr/needs the id of a person/, 'by id';
    }
    for my $bad ( 0, -1, 'all', '2; DROP', undef ) {
        ok !eval { $RUNS->unfinished_for( $db, $ADA, $bad ); 1 }, 'a limit that is none dies';
        like $@, qr/limit must be a whole number/, 'and is named';
    }
};

subtest 'what is not unfinished' => sub {
    my $left = run_of( 'session-setup', of($BEN), 'publish' );
    is_deeply found($BEN), [], 'one that rests on its last page';
    run_of( 'session-setup', of($BEN), 'complete' );
    is_deeply found($BEN), [], 'one that is complete';
    touched( run_of( 'program-setup', of($BEN) ), 'stayed', person => $BEN, client => $APP );
    run_of( 'program-setup', of($BEN), 'overview' );
    is_deeply found($BEN), [], 'one of a workflow of one step, begun or answered';
    touched( run_of( 'session-setup', of($BEN) ), 'stayed', person => $BEN );
    is_deeply found($BEN), [], 'one that nobody answered, as opening a page in the browser makes';

    my $open = run_of( 'session-setup', of($BEN), 'expiry-policy' );
    run_of( 'session-setup', of($BEN), 'complete' ) for 1 .. 3;
    is_deeply found( $BEN, 1 ), [$open], 'newer ones that are left out do not take the place of one that is not';
};

subtest 'the limit is of the runs that count' => sub {
    my $DEE = 'eeeeeeee-2222-4333-8444-555555555555';
    my $old = run_of( 'location-management', of($DEE), 'location-details' );
    run_of( 'session-setup', of($DEE), 'program' ) for 1 .. 3;
    my ( $places, @asked ) = ( Registry::DAO::Workflow->find( $db, { slug => 'location-management' } )->id );
    my $ids = sub (%opt) { return [ map { $_->id } $RUNS->unfinished_for( $db, $DEE, 2, %opt )->@* ] };
    is_deeply $ids->( among => sub (@ids) { push @asked, @ids; return $places } ), [$old], 'newer ones of a workflow that does not count do not hide an older one';
    is scalar @asked, 2, 'each workflow is asked about once';
    is_deeply $ids->( among => sub (@) { return } ), [], 'none counts';
    ok !eval { $ids->( amogn => 1 ); 1 }, 'a slip in an option dies';

    my $step = sub ($class) { $db->query( q{UPDATE workflow_steps SET class = ? WHERE slug = 'sessions' RETURNING class}, $class ) };
    $step->('Registry::DAO::WorkflowSteps::Gone');
    my @failed;
    is_deeply $ids->( failed => sub ( $run, $e ) { push @failed, $e } ), [$old], 'a step that cannot be read does not take the others';
    is scalar @failed, 1, 'and is told once for its place';
    like $failed[0], qr/Gone/, 'with the reason';
    ok !eval { $ids->(); 1 }, 'without somebody to tell it dies';
    $step->('Registry::DAO::WorkflowSteps::SessionDays');
};

subtest 'the run of somebody else is not in it' => sub {
    my $nobody = '00000000-0000-4000-8000-000000000000';
    my $theirs = run_of( 'session-setup', of($BEN), 'program' );
    ok !grep( { $_ eq $theirs } found($ADA)->@* ), 'one that names another person';
    ok grep( { $_ eq $theirs } found($BEN)->@* ), 'who finds it';

    my $of_two = run_of( 'session-setup', { user_id => $BEN, of($ADA)->%* }, 'program' );
    my $turned = run_of( 'session-setup', { user_id => $ADA, of($BEN)->%* }, 'program' );
    for my $who ( $ADA, $BEN ) {
        ok !grep( { $_ eq $of_two || $_ eq $turned } found($who)->@* ), 'one whose data.user_id and data.user.id are two people is found for neither';
    }
    run_of( 'session-setup', $_, 'program' ) for {}, { user_id => $nobody }, { user => $nobody }, { user => { name => 'Ada' } };
    is_deeply found($nobody), [], 'a run that names nobody as its user is in no list';
    is_deeply found("$nobody' OR true --"), [], 'and the id is no SQL';

    # Another tenant has runs of its own.
    Registry::DAO::Tenant->provision( $db, { name => 'East', slug => 'east', users => [] } );
    my $east = Registry::DAO->new( url => $test_db->uri, schema => 'east' );
    is_deeply $RUNS->unfinished_for( $east->db, $ADA ), [], 'the runs of one tenant are not found in another';
};

subtest 'it uses the index' => sub {
    my $east = Registry::DAO->new( url => $test_db->uri, schema => 'east' );
    for my $db ( $db, $east->db ) {
        my $schema = $db->query('SELECT current_schema()')->array->[0];

        # What unfinished_for asks, taken from the connection.
        my ( @asked, %seen );
        my $note = sub { push @asked, $_[1] if $_[1] =~ /'user'/ && !$seen{ $_[1] }++; return };
        $db->dbh->{Callbacks} = { prepare_cached => $note, prepare => $note };
        $RUNS->unfinished_for( $db, $ADA );
        $db->dbh->{Callbacks} = undef;
        is scalar @asked, 2, "$schema: both of its questions name the person";
        my $tx = $db->begin;
        $db->query('SET LOCAL enable_seqscan = off');
        for my $sql (@asked) {
            my $filled = $sql =~ s/ANY\(\?/ANY('{}'/gr =~ s/LIMIT \?/LIMIT 20/r =~ s/= \?/= '$ADA'/r;
            my $plan   = join "\n", $db->query("EXPLAIN $filled")->arrays->map( sub { $_->[0] } )->each;
            like $plan, qr/workflow_runs_expr_created_at_idx.*Index Cond: \(\(\(data -> 'user'::text\) ->> 'id'::text\) = '$ADA'/s, "$schema: the index finds the person";
        }
    }
};

done_testing;
