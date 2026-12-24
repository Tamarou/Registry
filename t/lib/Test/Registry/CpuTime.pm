# ABOUTME: Times a piece of code for a test, in the CPU seconds of this process, so that a busy machine does not fail it.
# ABOUTME: Even those grow when others share the CPU, so what is over its limit is tried again, and its best time counts.
use 5.42.0;

package Test::Registry::CpuTime;

use Exporter   qw(import);
use List::Util qw(min);
use Time::HiRes qw(clock);

our @EXPORT_OK = qw(cpu_time least_cpu_time);

my $TRIES = 3;

# The CPU seconds that this code takes, once. Time spent waiting is not counted.
sub cpu_time ($code) {
    my $from = clock();
    $code->();
    return clock() - $from;
}

# The same, tried again up to twice while it is not under $limit: the least of
# them. Code that is truly slow is over the limit each time.
sub least_cpu_time ( $limit, $code ) {
    my @times;
    while ( @times < $TRIES ) {
        push @times, cpu_time($code);
        last if $times[-1] < $limit;
    }
    return min @times;
}

1;
