#!/usr/bin/env perl
# ABOUTME: The record of processed steps: who did each, through which app or job, and how it ended.
# ABOUTME: It is read by run, oldest first, and by app for one person, newest first. A row is never changed.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::WorkflowRunStep;

my $test_db = Test::Registry::DB->new;
my $STEPS   = 'Registry::DAO::WorkflowRunStep';
Registry::DAO::Tenant->provision( $test_db->db->db, { name => 'East', slug => 'east', users => [] } );
my $dao = Registry::DAO->new( url => $test_db->uri, schema => 'east' );
my $db  = $dao->db;

my ( $ADA, $BEN )   = map {"$_$_$_$_$_$_$_$_-2222-4333-8444-555555555555"} qw( a b );
my ( $APP, $OTHER ) = map {"$_$_$_$_$_$_$_$_-2222-4333-8444-555555555555"} qw( c d );

# A workflow of this name with these steps, each [ slug, label, description ]. Gives the id of a run of it.
my sub run_of ( $name, @steps ) {
    my $workflow = $db->insert( 'workflows', { name => $name, slug => lc $name, description => '' }, { returning => 'id' } )->hash->{id};
    $db->insert( 'workflow_steps', { workflow_id => $workflow, slug => $_->[0], label => $_->[1], description => $_->[2] } ) for @steps;
    return $db->insert( 'workflow_runs', { workflow_id => $workflow }, { returning => 'id' } )->hash->{id};
}
my $run = run_of( 'Offering', [ price => 'Name your price', 'The price page' ], [ review => undef, 'The review page' ], [ done => ' ', undef ], [ gone => 'Gone soon', '' ] );

my sub record (%but) { return $STEPS->record( $db, { run_id => $run, step => 'price', outcome => 'moved', %but } ) }
my sub rows   ()     { return $db->query('SELECT count(*) FROM workflow_run_steps')->array->[0] }
my sub clear  ()     { $db->query('DELETE FROM workflow_run_steps'); return }
my sub who    ($step) { return [ map { $step->$_ } qw( person_id client_id job ) ] }

# What $code dies of, or '' when it does not. Nothing may be stored by it.
my sub refusal ($code) {
    my $before = rows();
    my $why    = eval { $code->(); 1 } ? '' : $@;
    is rows(), $before, 'nothing is stored';
    return $why;
}

subtest 'a step is recorded with who did it' => sub {
    my $step = record( by => { person => $ADA, client => $APP, job => 'made_job' } );
    is_deeply who($step), [ $ADA, $APP, 'made_job' ], 'a person, a client and a job';
    is_deeply [ map { $step->$_ } qw( run_id step outcome ) ], [ $run, 'price', 'moved' ], 'the run, the step and how it ended';
    like $step->id,           qr/\A[0-9a-f-]{36}\z/, 'it has an id';
    like $step->processed_at, qr/\A20\d\d-/,         'and a time';

    is_deeply who( record() ), [ undef, undef, undef ], 'a visitor who is not signed in has none of them';
    is_deeply who( record( by => $_ ) ), [ undef, undef, undef ], 'also when that is said' for {}, { person => undef };
    is_deeply who( record( by => { job => 'made_job' } ) ), [ undef, undef, 'made_job' ], 'a job alone';
    is $STEPS->record( $dao, { run_id => $run, step => 'price', outcome => 'moved' } )->run_id, $run, 'a Registry::DAO will do for the connection';

    is record( outcome => $_ )->outcome, $_, "it $_" for qw( moved stayed refused failed );
    like refusal( sub { record( outcome => 'ended' ) } ), qr/workflow_run_steps_outcome_check/, 'the database refuses a fifth outcome';
    clear();
};

subtest 'the steps of a run come oldest first' => sub {
    my $other = run_of('Other');
    my $tx    = $db->begin;
    record( step => $_ ) for qw( one two three );
    $tx->commit;
    record( step => 'elsewhere', run_id => $other );
    record( step => 'four' );

    my $steps = $STEPS->of_run( $db, $run );
    is_deeply [ map { $_->step } @$steps ], [qw( one two three four )], 'also three of one transaction, and none of another run';
    is keys %{ { map { $_->processed_at => 1 } @$steps } }, 4, 'each has a time of its own';
    isa_ok $steps->[0], $STEPS;
    is_deeply $STEPS->of_run( $db, $ADA ), [], 'a run without steps has none';
    like refusal( sub { $STEPS->of_run( $db, undef ) } ), qr/of_run needs a run_id/, 'no run at all is a fault';
    clear();
};

subtest 'the steps of an app come newest first' => sub {
    my %by = ( by => { person => $ADA, client => $APP } );
    record( %by, step => $_ ) for qw( price review done gone );
    record( %by, step => 'price', outcome => 'refused' );
    record( by => { person => $BEN, client => $APP } );
    record( by => { person => $ADA, client => $OTHER } );
    record( by => { person => $ADA } );
    record( by => { client => $APP } );
    $db->query(q{DELETE FROM workflow_steps WHERE slug = 'gone'});

    my %asked = ( client_id => $APP, person_id => $ADA, limit => 50 );
    my $steps = $STEPS->by_client( $db, \%asked );
    is_deeply [ map { [ @$_{qw( step label outcome )} ] } @$steps ],
        [
            [ price  => 'Name your price', 'refused' ],
            [ gone   => 'gone',            'moved' ],     # its row is gone, and the slug is what is left
            [ done   => 'done',            'moved' ],     # neither a label nor a description
            [ review => 'The review page', 'moved' ],     # a description alone
            [ price  => 'Name your price', 'moved' ],
        ],
        'only those of this app and this person, each with a label';
    is_deeply [ sort keys $steps->[0]->%* ], [qw( label outcome processed_at run_id step workflow )], 'what each has';
    is_deeply [ @{ $steps->[0] }{qw( workflow run_id )} ], [ 'Offering', $run ], 'the name of its workflow, and its run';
    like $steps->[0]{processed_at}, qr/\A20\d\d-/, 'and its time';

    is_deeply [ map { $_->{step} } $STEPS->by_client( $db, { %asked, limit => 2 } )->@* ], [qw( price gone )], 'the limit leaves the newest';
    for my $key ( sort keys %asked ) {
        like refusal( sub { $STEPS->by_client( $db, { %asked, $key => undef } ) } ), qr/by_client needs $key/, "$key must be given";
    }
    like refusal( sub { $STEPS->by_client( $db, { %asked, person => $ADA } ) } ), qr/by_client has no person\b/, 'and nothing else';
    like refusal( sub { $STEPS->by_client( $db, { %asked, limit => $_ } ) } ), qr/limit must be a whole number above 0, not '\Q$_\E'/, "a limit of $_ is refused"
        for qw( 0 -1 1.5 many );
    clear();
};

subtest 'an unknown key is refused' => sub {
    like refusal( sub { record( by => { who => 1 } ) } ), qr/by has no who\b/, 'of who did it';
    like refusal( sub { record( by => { person => $ADA, person_id => $ADA } ) } ), qr/by has no person_id\b/, 'also beside one that is known';
    like refusal( sub { record( by => { job => '' } ) } ), qr/by has an empty job/, 'and one without a value';
    like refusal( sub { record( by => $ADA ) } ),       qr/by must be a hash/,         'and what is no hash';
    like refusal( sub { record( person => $ADA ) } ),   qr/record has no person\b/,    'and one of the step itself';
    for my $key (qw( run_id step outcome )) {
        like refusal( sub { record( $key => $_ ) } ), qr/record needs $key/, "$key must be given" for undef, '';
    }
    like refusal( sub { record( $_ => \'now()' ) } ), qr/record has a reference as $_/, "a reference as $_ is refused" for qw( run_id step outcome );
    like refusal( sub { record( by => { $_ => [$ADA] } ) } ), qr/by has a reference as $_/, "and as $_" for qw( person client job );
};

subtest 'a row is never changed' => sub {
    my $step = record();
    like refusal( sub { $step->update( $db, { outcome => 'failed' } ) } ), qr/a processed step is never changed/, 'update dies';
    is $STEPS->of_run( $db, $run )->[0]->outcome, 'moved', 'and the row is as it was';
};

done_testing;
