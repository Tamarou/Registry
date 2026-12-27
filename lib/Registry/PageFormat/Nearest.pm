# ABOUTME: Finds the known name nearest to one that is not known, so that a message can suggest it.
# ABOUTME: Near means two letters or fewer to add, take out or change, and fewer than were typed.
use 5.42.0;

package Registry::PageFormat::Nearest;

my $NEAR = 2;

# How many letters to add, take out or change to make one word the other, or
# undef when that is more than $NEAR. Their lengths differ by no more than that.
#
# Letters that are the same at the start and at the end cost nothing, so they
# are passed over. Then the first letters left differ, and so do the last: with
# two changes at most, one must be at each end, and what is between is the same.
# That is much faster than the usual table when many names are alike.
my sub distance ( $from, $to ) {
    return 0 if $from eq $to;
    my ( $long, $short ) = length $from < length $to ? ( $to, $from ) : ( $from, $to );
    my $longer_by = length($long) - length $short;

    my $start = 0;
    $start++ while $start < length $short && substr( $long, $start, 1 ) eq substr( $short, $start, 1 );
    my $end = length $short;
    $end-- while $end > $start && substr( $long, $end + $longer_by - 1, 1 ) eq substr( $short, $end - 1, 1 );

    # What is left of the longer word, and of the shorter.
    my $left  = $end - $start;
    my $extra = $left + $longer_by;
    return $extra if $left == 0 || $extra == 1;

    # A letter comes off the longer word at each end. One comes off the shorter
    # too where a letter is changed, and none where it is only in the longer; two
    # words of one length may also have a letter out at one end and in at the other.
    my $between = substr $long, $start + 1, $extra - 2;
    return 2 if $longer_by == 0 && $between eq substr $short, $start + 1, $left - 2;
    return 2 if $longer_by == 2 && $between eq substr $short, $start, $left;
    if ( $longer_by == 1 ) {
        return 2 if $between eq substr( $short, $start, $left - 1 ) || $between eq substr $short, $start + 1, $left - 1;
    }
    if ( $longer_by == 0 ) {
        my ( $one, $other ) = map { substr $_, $start, $left } $long, $short;
        return 2 if substr( $one, 1 ) eq substr( $other, 0, -1 ) || substr( $other, 1 ) eq substr( $one, 0, -1 );
    }
    return;
}

# nearest( $word, @known ) -> the known name nearest to $word, the first of a tie, or undef when none is near.
sub nearest ( $word, @known ) {
    my ( $nearest, $least );
    my $length = length $word;
    for my $name (@known) {
        next if abs( length($name) - $length ) > $NEAR;    # most are passed over here, without a call
        my $distance = distance( $word, $name ) // next;
        next if $distance >= $length;    # nothing of it would be left
        ( $nearest, $least ) = ( $name, $distance ) if !defined $least || $distance < $least;
    }
    return $nearest;
}

1;
