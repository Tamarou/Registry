# ABOUTME: What a page without a mistake may show otherwise than its writer meant: pasted bullets, rows of a table, and indented lines.
# ABOUTME: A hint looks like an error, with a line and a message, and refuses nothing.
use 5.42.0;
use utf8;

package Registry::PageFormat::Hints;

use Registry::PageFormat::Kinds qw($SEEN);

# How many hints are told at once.
my $MOST = 10;

# The marks that word processors put before the lines of a list. A letter or a dash is one only before a tab or wide space.
my $BULLET = qr/\A[\s>]*(?:([•·▪▫●○◦‣⁃■□➢])|([o–—])(?=\t|[ \x{a0}]{2}))/;

# A line with a tab between words, or with | at both ends.
my $ROW = qr/\A(?:[^\t]*[^\s>][ ]*\t\s*\S|[\s>]*\|.*\|\s*\z)/;

my %MESSAGE = (
    bullet => [ 'This line begins with %s. Begin it with - and a space to make a list.', 'These lines begin with %s. Begin each with - and a space to make a list.' ],
    row    => [ undef, 'These lines look like rows of a table, which a page cannot show, so they run together. Begin each with - and a space to make a list.' ],
    indent => [
        'This line begins with spaces or a tab, so it shows in a grey box. Take them out if you do not want that.',
        'These lines begin with spaces or a tab, so they show in a grey box. Take them out if you do not want that.',
    ],
);

my sub hint ( $kind, $from, $to, $mark = '' ) {
    return { line => $from, ( $to > $from ? ( to => $to ) : () ), code => $kind, message => $MESSAGE{$kind}[ $to > $from ] =~ s/%s/$mark/r };
}

# How many lines a paragraph has after its first.
my sub breaks_in ($node) {
    my ( $many, @todo ) = ( 0, $node );
    while ( my $part = shift @todo ) {
        $many++ if $part->{type} =~ /\A(?:soft|line)break\z/;
        push @todo, @{ $part->{children} // [] };
    }
    return $many;
}

# of( $document, $source ) -> \@hints in line order, each { line, to, code, message }, with to for more than one line. $source
# is the text of the document, with one kind of line end.
sub of ( $class, $document, $source ) {
    my @lines = ( undef, split /\n/, $source );
    my ( @hints, @bullets );

    for my $paragraph ( $document->nodes('paragraph') ) {
        my @rows;
        for my $number ( $paragraph->{line} .. $paragraph->{line} + breaks_in($paragraph) ) {
            my $line = $lines[$number] // last;
            if ( $line =~ $BULLET ) {
                my $mark = $1 // $2;

                # Word puts an empty line between them.
                my $last = $bullets[-1];
                if ( $last && $last->{mark} eq $mark && !grep { $_ =~ $SEEN } @lines[ $last->{to} + 1 .. $number - 1 ] ) { $last->{to} = $number }
                else                                                                                                     { push @bullets, { mark => $mark, from => $number, to => $number } }
            }
            elsif ( $line =~ $ROW ) {
                if   ( @rows && $rows[-1][1] == $number - 1 ) { $rows[-1][1] = $number }
                else                                          { push @rows, [ $number, $number ] }
            }
        }
        push @hints, map { hint( 'row', @$_ ) } grep { $_->[1] > $_->[0] } @rows;
    }
    push @hints, map { hint( 'bullet', @$_{qw(from to mark)} ) } @bullets;

    # A block between marks is meant to show as it was typed.
    for my $block ( grep { ( $lines[ $_->{line} ] // '' ) !~ /`{3}|~{3}/ } $document->nodes('code_block') ) {
        push @hints, hint( 'indent', $block->{line}, $block->{line} + ( $block->{text} =~ tr/\n// ) - 1 );
    }

    @hints = sort { $a->{line} <=> $b->{line} } @hints;
    splice @hints, $MOST if @hints > $MOST;
    return \@hints;
}

1;
