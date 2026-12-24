# ABOUTME: Finds the known name nearest to one that is not known, so that a message can suggest it.
# ABOUTME: Near means two letters or fewer to add, take out or change.
use 5.42.0;

package Registry::PageFormat::Nearest;

use List::Util qw(min);

my $NEAR = 2;

# How many letters to add, take out or change to make one word the other, or
# undef when that is more than $NEAR.
my sub distance ( $from, $to ) {
    return if abs( length($from) - length $to ) > $NEAR;

    # $row[$n] is the distance from what was read of $from to the first $n letters of $to.
    my @letters = split //, $to;
    my @row     = ( 0 .. @letters );
    for my $letter ( split //, $from ) {
        my @next = ( $row[0] + 1 );
        push @next, min( $row[ $_ + 1 ] + 1, $next[$_] + 1, $row[$_] + ( $letter ne $letters[$_] ) ) for keys @letters;
        @row = @next;

        # The distance never falls below the smallest in a row.
        return if min(@row) > $NEAR;
    }
    return $row[-1] <= $NEAR ? $row[-1] : undef;
}

# nearest( $word, @known ) -> the known name nearest to $word, the first of a tie, or undef when none is near.
sub nearest ( $word, @known ) {
    my ( $nearest, $least );
    for my $name (@known) {
        my $distance = distance( $word, $name ) // next;
        ( $nearest, $least ) = ( $name, $distance ) if !defined $least || $distance < $least;
    }
    return $nearest;
}

1;
