# ABOUTME: Finds the link definitions of a page, such as [map]: /find-us, which CommonMark reads and leaves out of its tree.
# ABOUTME: Says where each stands and whether a link or photo uses it: words written like one would vanish with no error.
use 5.42.0;

package Registry::PageFormat::Definitions;

use CommonMark;
use Registry::PageFormat::Kinds qw(cut);

# Lines that may start a definition, with any quotes and lists they stand in, and
# its name. This only finds what to ask about: CommonMark decides what is one.
my $OPENING = qr/^(?:[ \t>]|(?:[-+*]|[0-9]{1,9}[.)])(?=[ \t]))*+\[/m;
my $NAME    = qr/(?>\\[!-\/:-@\[-`{-~]|[^\[\]])++/;

my $WHY = 'A line that starts with words in brackets and a colon is not shown: it only gives an address to links, and no link uses this one.';

# The numbers of the marks that CommonMark's tree of this page holds, in any
# text, address or title. The XML has all of these.
my sub marks_in ( $page, $mark ) {
    return { map { $_ => 1 } CommonMark->parse_document($page)->render_xml =~ /$mark([0-9]+)x/g };
}

# The page with two blank lines at most in a row, which say as much as more do.
my sub few_blank ($page) { return $page =~ s/^[ \t]*+\n(?:[ \t]*+\n){2,}+/\n\n/gmr }

# The name without case and with single spaces, as links compare it.
my sub plain ($name) {
    no warnings 'utf8';    # of half a character
    return fc trim( $name =~ s/\s+/ /gr );
}

# The error for a definition that nothing uses. $used is the line of the one
# with its name that links use, if any.
my sub error_for ( $definition, $used ) {
    my ( $line, $name, $rest ) = @$definition{qw(line name rest)};

    # Without its brackets, a name that starts with a mark could mean something else.
    my $is_plain = $name !~ /\n/ && $name =~ /\A\s*[^\W_]/ && $name !~ /\A\s*[0-9]+[.)](?:\s|\z)/;
    my $shown    = $is_plain ? cut( trim($name) . $rest ) : undef;
    my $message =
        defined $used
        ? 'Links to "' . cut( trim( $name =~ s/\s+/ /gr ) ) . qq(" use the address on line $used, so this line is not shown. Take it out, or )
            . ( $is_plain ? "write it as $shown to show it." : 'put \ before the [ to show it.' )
        : $is_plain ? "$WHY Write it as $shown, or put \\ before the [ to show the brackets too."
        :             "$WHY Put \\ before the [ to show it as it is typed.";
    return { line => $line, code => 'link', message => $message };
}

# read($source) -> ( \@lines, \@errors ): the line on which each definition
# starts, in order, and an error for each that no link or photo uses.
#
# It asks CommonMark twice, about copies of the page. In the first, each name
# that may be a definition's is a mark with a number. One that is nowhere in the
# tree was in a definition. In the second, the address of each definition starts
# with its mark, and one that is nowhere in the tree is not used.
sub read ( $class, $source ) {

    # $texts[$n] stands before the name of $maybe[$n], and one more after the
    # last. Splitting takes time in proportion to the page; asking where each
    # match stands would count the characters before it every time.
    my ( $text, @pieces ) = split /($OPENING)($NAME)(?=\]:)/, $source;
    my ( $line, @texts, @maybe ) = (1);
    while ( my ( $opening, $name, $after ) = splice @pieces, 0, 3 ) {
        $text .= $opening;

        # A blank name is none, and a mark in its place would make it one.
        if ( $name !~ /\A[^\n]*[^ \t\n]|[^ \t\n>]/ ) {
            $text .= $name . $after;
            next;
        }
        $line += $text =~ tr/\n//;
        my ($rest) = $after =~ /\A\]([^\n]*)/;
        push @maybe, { line => $line, name => $name, rest => $rest };
        push @texts, $text;
        $line += $name =~ tr/\n//;
        $text = $after;
    }
    return ( [], [] ) if !@maybe;
    push @texts, $text;

    # Letters and digits that stand nowhere in the page, then the number.
    my %is_there = map { $_ => 1 } $source =~ /q([0-9]+)x/g;
    my $free     = 0;
    $free++ while $is_there{$free};
    my $mark = "q${free}x";

    # The mark takes the place of as many letters, because a name has a limit of
    # bytes. A name without them gets it right after its [, where it cannot
    # change what the line is. The name's spaces and brackets have to stay: in a
    # line that is no definition, they may end one that starts above it.
    my $asked = $texts[0];
    for my $number ( keys @maybe ) {
        my $written = "$mark${number}x";
        my $many    = length $written;
        my $name    = $maybe[$number]{name};
        $name =~ s/\A([^\n]*?)[A-Za-z0-9]{$many}/$1$written/ or $name = $written . $name;
        $asked .= $name . $texts[ $number + 1 ];
    }

    # CommonMark takes long over many blank lines in lists inside each other, and
    # over photos left open. No definition depends on either.
    my $is_shown = marks_in( few_blank($asked) =~ s/(?<!<)!\[|!\[(?!CDATA\[)/.[/gr, $mark );
    my @are      = grep { !$is_shown->{$_} } keys @maybe;
    return ( [], [] ) if !@are;

    my %is_one = map { $_ => 1 } @are;
    my $marked = $texts[0];
    for my $number ( keys @maybe ) {
        my $after = $texts[ $number + 1 ];

        # The address may stand on the next line, after the marks of its quotes.
        $after =~ s/\A(\]:[ \t]*+(?:\n[ \t>]*)?(?=[^ \t\n])<?)/$1$mark${number}x/ if $is_one{$number};
        $marked .= $maybe[$number]{name} . $after;
    }

    # CommonMark limits what all links together take from definitions to the
    # length of the page. The marks count too, so make room for one in each link.
    my $room = ( $source =~ tr/]// ) * length "$mark${\ scalar @maybe}x";
    my $is_used = marks_in( few_blank($marked) . "\n\n" . 'x' x $room, $mark );

    my %used;    # the line of the first of each name that is used
    $used{ plain( $maybe[$_]{name} ) } //= $maybe[$_]{line} for grep { $is_used->{$_} } @are;
    return ( [ map { $maybe[$_]{line} } @are ], [ map { error_for( $maybe[$_], $used{ plain( $maybe[$_]{name} ) } ) } grep { !$is_used->{$_} } @are ] );
}

1;
