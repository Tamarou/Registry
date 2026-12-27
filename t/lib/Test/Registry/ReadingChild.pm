# ABOUTME: Finds the process that Registry::PageReader reads a text in, for a test that stops or kills it.
# ABOUTME: It gives only children of the test that were not there before, so no process of anyone else.
use 5.42.0;

package Test::Registry::ReadingChild;

use Exporter   qw(import);
use Mojo::File qw(path);
use Mojo::IOLoop;
use Mojo::Promise;
use Mojo::Util qw(steady_time);

our @EXPORT_OK = qw( children reading_child );

my $EVERY   = 0.003;    # seconds between two looks
my $AT_MOST = 1;        # and until it gives up

# The processes that this one has started and not yet waited for, among them the test's PostgreSQL.
sub children () { return split ' ', path("/proc/$$/task/$$/children")->slurp }

# A promise of the first child that is not in @$before. Call it before the text is given to the reader. A test that wants
# several, one after another, keeps one list and adds each that it got.
sub reading_child ( $before = [ children() ] ) {
    my %was_there = map { $_ => 1 } @$before;
    my $found     = Mojo::Promise->new;
    my $deadline  = steady_time() + $AT_MOST;
    my $look;
    $look = Mojo::IOLoop->recurring( $EVERY => sub ($loop) {
        my ($pid) = grep { !$was_there{$_} } children();
        return if !defined $pid && steady_time() < $deadline;
        $loop->remove($look);
        return defined $pid ? $found->resolve($pid) : $found->reject("No process started to read within $AT_MOST s");
    } );
    return $found;
}

1;
