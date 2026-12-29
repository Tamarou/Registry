# ABOUTME: Only one call of WorkflowRun->alone at a time works on a run, and any other is told at once, in this process or another.
# ABOUTME: Its lock has a database connection of its own, and is gone however the code ends, also when its promise never settles.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::Pg;
use Mojo::Promise;
use POSIX ();
use Test::Registry::Async qw( settle );
use Test::Registry::DB;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::Mojo;
use Registry::DAO;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $watch   = Mojo::Pg->new( $test_db->uri )->db;

my $workflow = Registry::DAO::Workflow->create( $db, { name => 'Alone', slug => "alone-$$", description => 'one call at a time' } );
$workflow->add_step( $db, { slug => $_, class => 'Registry::DAO::WorkflowStep' } ) for qw( first second );

sub a_run () { $workflow->new_run( $db, {} ) }

# The backends that hold an advisory lock.
sub holders () { $watch->query(q{SELECT pid FROM pg_locks WHERE locktype = 'advisory' AND granted ORDER BY pid})->arrays->flatten->to_array }

sub connections () {
    $watch->query(q{SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND backend_type = 'client backend'})->array->[0];
}

# Waits up to five seconds until $is_so.
sub until_so ($is_so) {
    for ( 1 .. 500 ) { return 1 if $is_so->(); $watch->query('SELECT pg_sleep(0.01)') }
    return 0;
}

# Runs $code in a process of its own, with a database handle of its own. What it gives waits for the answer.
sub started_elsewhere ($code) {
    pipe( my $reads, my $writes ) or die "pipe: $!";
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        my $said = eval { forget_inherited_handles(); $code->( Registry::DAO->new( url => $test_db->uri )->db ) } // "died: $@";
        syswrite $writes, $said;
        POSIX::_exit(0);
    }
    close $writes;
    return sub {
        my $said = do { local $/; <$reads> };
        reap($pid);
        return $said;
    };
}
sub elsewhere ($code) { started_elsewhere($code)->() }

subtest 'a second call does not get the run' => sub {
    my ( $run, $other ) = ( a_run(), a_run() );
    my $again = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } );
    my $second = 0;
    my ( %said, @list );

    my $first = $run->alone( $db, sub ($) {
        my $code = sub ($) { $second++; 'got it' };
        $said{'with the same $db'}         = $run->alone( $db, $code );
        $said{'from another object'}       = $again->alone( $db, $code );
        $said{'with a $db of its own'}     = $run->alone( $test_db->db->db, $code );
        $said{'with a Registry::DAO'}      = $run->alone( $dao, $code );
        @list                              = $run->alone( $db, $code );
        is elsewhere( sub ($own) { $run->alone( $own, sub ($) { 'got it' } ) // 'undef' } ), 'undef', 'undef from another process';
        is elsewhere( sub ($own) { $other->alone( $own, sub ($) { 'got it' } ) // 'undef' } ), 'got it', 'where another run gets through';
        is $other->alone( $db, sub ($) { 'got it' } ), 'got it', 'as it does with the same $db';
        return 'the first';
    } );

    is $first, 'the first', 'the first call answers what its code answers';
    is $said{$_}, undef, "undef $_" for sort keys %said;
    is_deeply \@list, [undef], 'also in a list';
    is $second, 0, 'the code of a second call is not run';

    my $promise = Mojo::Promise->new;
    my $waiting = $run->alone( $db, sub ($) { $promise } );
    is $run->alone( $db, sub ($) { $second++ } ), undef, 'a step that answers with a promise is at work until that settles';
    is elsewhere( sub ($own) { $run->alone( $own, sub ($) { 'got it' } ) // 'undef' } ), 'undef', 'also for another process';
    $promise->resolve('settled');
    is settle($waiting), 'settled', 'and what the promise gives comes out';
    is $second, 0, 'the code of the second call was not run';

    # Twenty runs at once in one process, and each of them asked for twice.
    my $before = connections();
    my @runs   = map { a_run() } 1 .. 20;
    my @open   = map { Mojo::Promise->new } @runs;
    my @first  = map { my $open = $open[$_]; $runs[$_]->alone( $db, sub ($) { $open } ) } 0 .. $#runs;
    is scalar( grep { defined $_->alone( $db, sub ($) { $second++ } ) } @runs ), 0, 'twenty runs are worked on at once, and none is given twice';
    is scalar holders()->@*, 20, 'each with a lock';
    $open[$_]->resolve($_) for reverse 0 .. $#open;
    is_deeply [ map { settle($_) } @first ], [ 0 .. 19 ], 'each call gets its own answer';
    is_deeply holders(), [], 'no lock is left';
    ok until_so( sub { connections() <= $before + 1 } ), 'and of their connections one at most is kept';
};

subtest 'the lock is on a connection of its own' => sub {
    my $run = a_run();
    my ( $works_on, $holders );
    $run->alone( $db, sub ($) { $works_on = $db->pid; $holders = holders(); 1 } );
    is scalar @$holders, 1, 'one backend holds the lock';
    isnt $holders->[0], $works_on, 'and it is not the one that the code works on';

    my $tx = $db->begin;
    $run->alone( $db, sub ($now) { $now->update_data( $db, { said => 'in a transaction' } ); $holders = holders(); 1 } );
    isnt $holders->[0], $db->pid, 'nor in a transaction of the caller';
    is_deeply holders(), [], 'which does not keep it';
    undef $tx;
    is Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data->{said}, undef, 'and is still the caller\'s to end';
};

subtest 'the lock is gone whatever happens' => sub {
    my $run = a_run();

    # Asked for with a connection of its own, because one that already has the lock would get it again.
    my $is_free = sub ($after) {
        is_deeply holders(), [], "nothing is locked after $after";
        is $run->alone( Registry::DAO->new( url => $test_db->uri ), sub ($) { 'free' } ), 'free', "and the run is free";
    };

    is $run->alone( $db, sub ($) { 'done' } ), 'done', 'a return comes out';
    $is_free->('a return');

    is eval { $run->alone( $db, sub ($) { die "no such class\n" } ); 1 }, undef, 'a death comes out';
    is $@, "no such class\n", 'as it was';
    $is_free->('a death');

    my $error = bless { why => 'an object' }, 'Test::Registry::RunAlone::Error';
    eval { $run->alone( $db, sub ($) { die $error } ) };
    is $@, $error, 'an error that is an object is the same object';

    my $rejected = $run->alone( $db, sub ($) { Mojo::Promise->reject($error) } );
    is scalar holders()->@*, 1, 'a promise that was already rejected still has its lock until its news is out';
    is eval { settle($rejected); 1 }, undef, 'a rejection comes out';
    is $@, $error, 'as it was';
    $is_free->('a rejected promise');

    my $failed = Registry::DAO->new( url => $test_db->uri )->db;
    eval { $run->alone( $failed, sub ($) { $failed->query('BEGIN'); $failed->query('SELECT 1 / 0') } ) };
    like $@, qr/division by zero/, 'the error of a transaction that failed comes out';
    like eval { $failed->query('SELECT 1'); '' } // $@, qr/current transaction is aborted/, 'which the code left as it was';
    $is_free->('a transaction that was left failed');

    my $gone = a_run();
    $db->query( 'DELETE FROM workflow_runs WHERE id = ?', $gone->id );
    like eval { $gone->alone( $db, sub ($) { 'worked on' } ) } // $@, qr/no longer there/, 'a run that is gone is not taken for one that is at work';
    $is_free->('a run that is gone');

    # A promise that nobody can settle any more: Perl frees it, and the lock with it.
    my $forgotten = Mojo::Promise->new;
    my $waits     = $run->alone( $db, sub ($) { $forgotten } );
    is scalar holders()->@*, 1, 'a promise that does not settle has its lock while somebody may settle it';
    undef $forgotten;
    $is_free->('a promise that nobody holds');

    # Whoever asked has gone, and what the step waits for has not.
    my $late = Mojo::Promise->new;
    $run->alone( $db, sub ($) { $late } );
    is scalar holders()->@*, 1, 'the step is still at work when nobody waits for its answer';
    $late->resolve(1);
    settle( Mojo::Promise->timer(0) );
    $is_free->('that step');

    # The lock's connection is lost while the code works.
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    is $run->alone( $db, sub ($) { $watch->query( 'SELECT pg_terminate_backend(?)', holders()->[0] ); 'saved' } ), 'saved',
        'what was saved is not answered with an error when the connection of the lock is lost';
    is $run->alone( $db, sub ($) { 'again' } ), 'again', 'and that connection is not used again';
    $is_free->('a lost connection');
    is_deeply \@warned, [], 'nor is anything written about it';

    # A process that the code starts, as one that reads a page, takes nothing away when it ends.
    my $me = $$;
    eval {
        $run->alone( $db, sub ($) {
            my $child = fork() // die "fork: $!";
            die "the child lets go of all it was given\n" if !$child;
            reap($child);
            is $?, 0, 'a process that the code started has ended';
            is scalar holders()->@*, 1, 'and the lock is still there';
        } );
    };
    POSIX::_exit(0) if $$ != $me;
    is $@, '', 'nor does it disturb the connection';
    $is_free->('a process of the code');

    # A server that is stopped while a step is at work.
    my $program = <<~'PERL';
        use 5.42.0;
        use Mojo::Promise;
        use Registry::DAO;
        my ( $url, $id ) = @ARGV;
        our $dao     = Registry::DAO->new( url => $url );
        our $step    = Mojo::Promise->new;
        our $waiting = Registry::DAO::WorkflowRun->find( $dao->db, { id => $id } )->alone( $dao, sub ($) { $step } );
        print defined $waiting ? 'at work' : 'shut out';
        PERL
    open my $server, '-|', 'sh', '-c', 'exec "$@" 2>&1', 'sh', $^X, '-Ilib', '-e', $program, $test_db->uri, $run->id or die "sh: $!";
    is do { local $/; <$server> }, 'at work', 'a process that ends with a step at work says nothing of it';
    close $server;
    is $?, 0, 'and ends well';
    until_so( sub { !holders()->@* } );
    $is_free->('a process that ended');

    # A process that is killed at work.
    pipe( my $reads, my $writes ) or die "pipe: $!";
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        eval {
            forget_inherited_handles();
            $run->alone( Registry::DAO->new( url => $test_db->uri ), sub ($) { syswrite $writes, 'at work'; sleep 60 } );
        };
        POSIX::_exit(1);
    }
    close $writes;
    sysread $reads, my $at, 7;
    is $at, 'at work', 'a process works on the run';
    is $run->alone( $db, sub ($) { 'got it' } ), undef, 'and has it';
    kill KILL => $pid;
    reap($pid);
    until_so( sub { !holders()->@* } );
    $is_free->('a process that was killed');
};

subtest 'a job that drives the run is not shut out' => sub {
    my $run    = a_run();
    my $minion = Test::Registry::Mojo->new('Registry')->app->minion;

    my $holder = $test_db->db->db;
    Registry::DAO::WorkflowRun->take_driver_lock( $holder, $run->id );
    is $run->alone( $db, sub ($) { 'got it' } ), 'got it', 'alone does not wait for a job, nor is it refused';
    Registry::DAO::WorkflowRun->release_driver_lock( $holder, $run->id );

    my $id = $minion->enqueue( continue_workflow_run => [ { tenant => 'registry', run_id => $run->id } ] );
    $run->alone( $db, sub ($) { $minion->perform_jobs( { id => $id } ); 1 } );
    my $info = $minion->job($id)->info;
    is $info->{state}, 'finished', 'a job drives the run while a call has it' or diag explain $info->{result};
    is $info->{result}{reason}, 'completed', 'to its end';
};

subtest 'the code gets the run as it is now' => sub {
    my $run = a_run();
    Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->process( $db, $workflow->first_step($db), { said => 'since' } );
    is $run->data->{said}, undef, 'the run was read before it was changed';

    my @given;
    $run->alone( $db, sub (@args) { @given = @args; 1 } );
    is scalar @given, 1, 'the code is given one thing';
    is $given[0]->id, $run->id, 'the run';
    is $given[0]->data->{said}, 'since', 'with what was saved since';
    is $given[0]->latest_step($db)->slug, 'first', 'where it stands now';

    # Read before the lock, it would miss what the call before it saved. The table is shut until the change is in it.
    my $gate = $test_db->db->db;
    my $tx   = $gate->begin;
    $gate->query('LOCK TABLE workflow_runs IN ACCESS EXCLUSIVE MODE');
    my $answer = started_elsewhere( sub ($own) { $run->alone( $own, sub ($now) { $now->data->{said} } ) } );
    ok until_so( sub { $watch->query(q{SELECT 1 FROM pg_locks WHERE NOT granted AND relation = 'registry.workflow_runs'::regclass})->rows } ),
        'a call is about to read the run';
    is scalar holders()->@*, 1, 'and has the lock by then';
    $gate->query( q{UPDATE workflow_runs SET data = '{"said":"just now"}' WHERE id = ?}, $run->id );
    $tx->commit;
    is $answer->(), 'just now', 'so it gets what was saved last';
};

done_testing;
