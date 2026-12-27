# ABOUTME: Times a piece of code for a test, in CPU seconds, so that neither a busy machine nor a slow one fails it.
# ABOUTME: What is over its limit is tried again beside a fixed piece of work, which tells how slow the machine is just then.
use 5.42.0;

package Test::Registry::CpuTime;

use CommonMark;
use Exporter   qw(import);
use List::Util qw(max min);
use Time::HiRes qw(clock);

our @EXPORT_OK = qw(cpu_time least_cpu_time slowness);

my $TRIES = 3;

# What the fixed work takes on the machine the limits were set on, with nothing
# else running, and how much slower than that a machine may be. Beyond it a limit
# would say little, so a test then fails.
my $USUAL   = 0.070;
my $SLOWEST = 8;

my $TEXT = join "\n\n", ( map {"Line $_ of *plain* text, with [a link](/to/$_) and `code`."} 1 .. 4_000 ), '![' x 2_000 . '[]()' x 4_000;

# The CPU seconds that this code takes, once. Time spent waiting is not counted.
sub cpu_time ($code) {
    my $from = clock();
    $code->();
    return clock() - $from;
}

# How many times slower than usual the machine is now, never less than 1. The
# work is what reading a page is made of, CommonMark and patterns, and none of
# Registry's own code: were that slow, it must not excuse itself.
sub slowness {
    my $time = cpu_time( sub {
        my $html = CommonMark->markdown_to_html($TEXT);
        my %seen;
        $seen{$1}++ while $html =~ /([a-z]+|[0-9]+)/g;
    } );
    return min $SLOWEST, max 1, $time / $USUAL;
}

# The same as cpu_time, tried again up to twice while it is not under $limit: the
# least of them. A time over the limit is divided by how slow the machine is, as
# told right before and after. Code that is truly slow is over the limit each time.
sub least_cpu_time ( $limit, $code ) {
    my @times;
    while ( @times < $TRIES ) {
        my $before = @times ? slowness() : 1;
        my $time   = cpu_time($code);
        $time /= ( $before + slowness() ) / 2 if $time >= $limit;
        push @times, $time;
        last if $time < $limit;
    }
    return min @times;
}

1;
