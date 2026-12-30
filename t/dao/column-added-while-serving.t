#!/usr/bin/env perl
# ABOUTME: A migration may add or drop a column while a connection serves that has read the table before, in a transaction too.
# ABOUTME: Each case runs in a process of its own, because DBD::Pg can end the process here and not only fail.
use 5.42.0;
use utf8;
use lib qw(lib t/lib);
use Mojo::JSON qw( decode_json encode_json );
use POSIX ();
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fork qw( forget_inherited_handles );
use Minion;
use Registry::DAO;
use Registry::DAO::ProgramType;

my $test_db = Test::Registry::DB->new;
$ENV{DB_URL} = $test_db->uri;
sub migrate ($sql) { Registry::DAO->new->db->query($sql); return }

# What $code gives in a process of its own, or how that ended.
sub in_a_process ($code) {
    pipe my $read, my $write or die $!;
    my $pid = fork // die $!;
    if ( !$pid ) {
        forget_inherited_handles();
        print {$write} encode_json( [ eval { $code->() } // "died: $@" ] );
        close $write;
        POSIX::_exit(0);
    }
    close $write;
    my $said = do { local $/; <$read> };
    waitpid $pid, 0;
    return $? ? 'ended by signal ' . ( $? & 127 ) : decode_json($said)->[0];
}

my %CHANGES = (
    added   => 'ALTER TABLE registry.program_types ADD COLUMN IF NOT EXISTS extra text DEFAULT \'here\'',
    dropped => 'ALTER TABLE registry.program_types DROP COLUMN IF EXISTS extra',
);
my %READS = (
    'by a value'      => sub ($db) { return Registry::DAO::ProgramType->find_by_slug( $db, 'summer-camp' )->name },    # prepared at the server from the second time on
    'without a value' => sub ($db) { return scalar Registry::DAO::ProgramType->list($db)->@* },                       # never prepared there
    'as a row'        => sub ($db) { return $db->query( 'SELECT * FROM program_types WHERE slug = ?', 'summer-camp' )->hash->{extra} // 'none' },
);
my %EXPECT = ( 'by a value' => 'Summer Camp', 'without a value' => $test_db->db->db->query('SELECT count(*) FROM program_types')->array->[0] );

for my $change ( sort keys %CHANGES ) {
    for my $how ( sort keys %READS ) {
        my $expect = $EXPECT{$how} // ( $change eq 'added' ? 'here' : 'none' );
        for my $times ( 1, 3 ) {
            for my $in_tx ( 0, 1 ) {
                migrate( $CHANGES{ $change eq 'added' ? 'dropped' : 'added' } );
                my $given = in_a_process( sub {
                    my $db = Registry::DAO->new->db;
                    $READS{$how}->($db) for 1 .. $times;
                    my $tx = $in_tx && $db->begin;    # it began before, and reads the table first after
                    migrate( $CHANGES{$change} );
                    return join ', ', map { $READS{$how}->($db) } 1 .. 3;
                } );
                is $given, "$expect, $expect, $expect", "$how, read $times times before a column is $change" . ( $in_tx ? ', then in a transaction' : '' );
            }
        }
    }
}

# Minion has a Mojo::Pg of its own, whose statements stay cached: they name their columns. This fails if a new Minion does not.
my $given = in_a_process( sub {
    my $minion = Minion->new( Pg => $ENV{DB_URL} );
    $minion->add_task( noop => sub ($job) { $job->finish('done') } );
    $minion->backend->schedule( 'nightly', '0 4 * * *', 'noop' );
    my $round = sub {
        my $id = $minion->enqueue('noop');
        $minion->perform_jobs;
        $minion->lock( 'one', 60 );
        $minion->unlock('one');
        $minion->repair;
        my $backend = $minion->backend;
        $backend->$_( 0, 5 ) for qw( list_jobs list_workers list_locks list_schedules );
        $minion->stats;
        $minion->history;
        return $minion->job($id)->info->{result};
    };
    $round->() for 1 .. 3;
    migrate("ALTER TABLE public.$_ ADD COLUMN extra text DEFAULT 'here'") for qw( minion_jobs minion_workers minion_locks minion_schedules );
    return join ', ', map { $round->() } 1 .. 3;
} );
is $given, 'done, done, done', 'Minion works on after a column is added to each of its tables';

done_testing;
