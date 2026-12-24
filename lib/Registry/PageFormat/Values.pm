# ABOUTME: Cuts text into the words to show and the {{name}} values to fill in.
# ABOUTME: A name that cannot be one, or a {{ with no }}, is an error, and stays in the text as it was typed.
use 5.42.0;

package Registry::PageFormat::Values;

use Registry::PageFormat::Kinds qw(cut);

my $NAME = qr/\A[a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)*\z/;

# read($text, $line) -> (\@parts, \@errors). The parts are text and value
# nodes, in order. Every part and error gets the line given.
sub read ( $class, $text, $line ) {
    my ( @parts, @errors );
    my $words = '';    # text not yet in @parts

    my $keep = sub {
        push @parts, { type => 'text', line => $line, text => $words } if length $words;
        $words = '';
    };

    # A {{ runs to its }}, or to the next {{ when it has none of its own.
    # Splitting takes time in proportion to the text; asking where each match
    # stands would count the characters before it every time.
    for my $piece ( split /(\{\{.*?(?:\}\}|(?=\{\{)|\z))/s, $text ) {
        my ( $inside, $closed ) = $piece =~ /\A\{\{(.*?)(\}\})?\z/s;
        if ( $closed && trim($inside) =~ $NAME ) {
            $keep->();
            push @parts, { type => 'value', line => $line, name => trim($inside) };
            next;
        }
        $words .= $piece;
        next if !defined $inside;
        push @errors, {
            line    => $line,
            code    => 'value',
            message => $closed
            ? cut($piece) . ' is not the name of a value: a name holds only small letters, numbers, underscores and dots, as in {{tenant.name}}.'
            : 'This {{ has no }} after it: write a value as {{tenant.name}}.',
        };
    }
    $keep->();

    return ( \@parts, \@errors );
}

1;
