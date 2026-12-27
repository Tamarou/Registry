# ABOUTME: Finds the link definitions of a page, such as [map]: /find-us, which CommonMark reads and leaves out of its tree.
# ABOUTME: Says where each stands, and which are wrong: words written like one, such as [Kids]: $12.50, would vanish with no error.
use 5.42.0;

package Registry::PageFormat::Definitions;

use CommonMark qw(:event);
use Registry::PageFormat::Kinds qw(%SCHEMES %NAMES cut);

# Lines that may start a definition, with any quotes and lists they stand in, and
# its name. This only finds what to ask about: CommonMark decides what is one.
my $OPENING = qr/^(?:[ \t>]|(?:[-+*]|[0-9]{1,9}[.)])(?=[ \t]))*+\[/m;
my $NAME    = qr/(?>\\[!-\/:-@\[-`{-~]|[^\[\]])++/;

# A character that can give way to a letter without changing what CommonMark
# reads, and one that can where a word and a space stand before it.
my $LETTER = qr/[A-Za-z0-9]|[^\x00-\x7f]/;
my $PLAIN  = qr{$LETTER|[ ,.;:?!%\$+=/\@#-]};

# What every tree holds of a page, in any text, address or title.
my sub all_in ($page) { return CommonMark->parse_document($page)->render_xml }

# What uses each definition of this page, by its number, and the address it
# gives. The XML has no character that cannot be seen, so this asks the nodes.
my sub uses_in ( $page, $mark ) {
    my ( %by, %address );
    my $walk = CommonMark->parse_document($page)->iterator;
    while ( my ( $event, $node ) = $walk->next ) {
        next if $event != EVENT_ENTER;
        my $type = $node->get_type_string;
        next if $type ne 'link' && $type ne 'image';

        # A mark in a title is of what only looks like a definition.
        $by{$_} //= {} for $node->get_title =~ /$mark([0-9]+)x/g;
        my ( $before, $number, $after ) = $node->get_url =~ /\A(.*?)$mark([0-9]+)x(.*)\z/s or next;
        $by{$number}{$type} = 1;
        $address{$number} //= $before . $after;
    }
    return ( \%by, \%address );
}

# The page with two blank lines at most in a row, which say as much as more do.
my sub few_blank ($page) { return $page =~ s/^[ \t]*+\n(?:[ \t]*+\n){2,}+/\n\n/gmr }

# The name without case and with single spaces, as links compare it.
my sub plain ($name) {
    no warnings 'utf8';    # of half a character
    return fc trim( $name =~ s/\s+/ /gr );
}

# Whether an address is one that a definition can be meant to give: it must say
# so by how it starts, or $12.50 would be one as well.
my sub is_address ($address) {
    my ($scheme) = $address =~ tr/A-Z/a-z/r =~ /\A([a-z]+):/;
    return $address =~ m{\A[/?#]} || defined $scheme && $SCHEMES{$scheme};
}

# The error for a wrong definition. $used is the line of the right one with its
# name that links use, if any, and $by what uses this one: links, only photos,
# or nothing.
my sub error_for ( $definition, $used, $by ) {
    my ( $line, $name, $rest ) = @$definition{qw(line name rest)};

    # Without its brackets, a name that starts with a mark could mean something else.
    my $is_plain = $name !~ /\n/ && $name =~ /\A\s*[^\W_]/ && $name !~ /\A\s*[0-9]+[.)](?:\s|\z)/;
    my $do       = $is_plain ? 'write it as ' . cut( trim($name) . $rest ) : 'put \ before the [';
    my $Do       = ucfirst $do;
    my $apart    = 'with a blank line between such lines';
    my $is_photo = !defined $used && defined $by && $by ne 'link';
    my $message  =
        defined $used ? 'Links to "' . cut( trim( $name =~ s/\s+/ /gr ) ) . qq(" use the address on line $used, so this line is not shown. Take it out, or $do to show it.)
        : defined $by ? 'This line is not shown: it only gives an address to the words in brackets where they stand on this page, and this is no '
            . ( $is_photo ? 'name of a photo' : 'address' ) . ". $Do to show it, $apart, or "
            . (
              $is_photo        ? ''
            : $rest =~ /@/   ? 'start the address with / for a page of this site, with https:// for another, or with mailto: for an email address.'
            :                  'start the address with / for a page of this site, or with https:// for another.'
            )
        : 'A line that starts with words in brackets and a colon is not shown: it only gives an address to links, and no link uses this one. '
            . ( $is_plain ? "$Do, or put \\ before the [ to show the brackets too, $apart." : "$Do to show it as it is typed, $apart." );
    my %error = ( line => $line, code => 'link', message => $message );
    return \%error if !$is_photo;
    return {
        %error,
        message   => "${message}write the name of one of your photos in $NAMES{photo}{holds}.",
        no_photos => "${message}take this line and the photo out.",
    };
}

# read($source) -> ( \@lines, \@errors, \%refused ): the line on which each
# definition starts, in order, an error for each that is wrong, and the
# addresses of those that are used and wrong. One is right when a link uses it
# and it is an address, or when only photos do and it is the name of one.
#
# It asks CommonMark twice, about copies of the page. In the first, each name
# that may be a definition's holds a mark with a number. One that is nowhere in
# the tree was in a definition. In the second, the address of each definition
# starts with its mark, so the links and photos in the tree tell which they use.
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
    return ( [], [], {} ) if !@maybe;
    push @texts, $text;

    # Letters and digits that stand nowhere in the page, then the number. Those
    # written as &#48; are only there once CommonMark has read them.
    my $written  = $source =~ /&#/ ? $source . all_in( few_blank($source) ) : $source;
    my %is_there = map { $_ => 1 } $written =~ /q([0-9]+)x/g;
    my $free     = 0;
    $free++ while $is_there{$free};
    my $mark = "q${free}x";

    # The mark takes the place of as many bytes, because a name has a limit of
    # them. A name with no room for it gets it right after its [, where it cannot
    # change what the line is. The name's spaces and brackets have to stay: in a
    # line that is no definition, they may end one that starts above it. A second
    # space after a word can end nothing more.
    my $asked = $texts[0];
    for my $number ( keys @maybe ) {
        my $letters = "$mark${number}x";
        my $many    = length $letters;
        my $name    = $maybe[$number]{name};
        if ( $name =~ /(?:$LETTER){$many}/ || $name =~ /(?<=[A-Za-z0-9][ ])(?:$PLAIN){$many}/ ) {
            my ( $from, $length ) = ( $-[0], $+[0] - $-[0] );
            utf8::encode( my $bytes = substr $name, $from, $length );
            substr $name, $from, $length, $letters . 'x' x ( length($bytes) - $many );
        }
        else { $name = $letters . $name }
        $asked .= $name . $texts[ $number + 1 ];
    }

    # CommonMark takes long over many blank lines in lists inside each other, and
    # over photos left open. No definition depends on either.
    my %is_shown = map { $_ => 1 } all_in( few_blank($asked) =~ s/(?<!<)!\[|!\[(?!CDATA\[)/.[/gr ) =~ /$mark([0-9]+)x/g;
    my @are      = grep { !$is_shown{$_} } keys @maybe;
    return ( [], [], {} ) if !@are;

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
    my ( $by, $address ) = uses_in( few_blank($marked) . "\n\n" . 'x' x $room, $mark );

    my ( %is_right, %refused );
    for my $number ( grep { $by->{$_} } @are ) {
        my $gives = $address->{$number};
        $is_right{$number} = 1 if !defined $gives || ( $by->{$number}{link} ? is_address($gives) : $gives =~ $NAMES{photo}{is} );
        $refused{$gives} = 1 if !$is_right{$number};
    }

    my %used;    # the line of the right one of each name
    $used{ plain( $maybe[$_]{name} ) } //= $maybe[$_]{line} for grep { $is_right{$_} } @are;
    my @errors = map {
        error_for( $maybe[$_], $used{ plain( $maybe[$_]{name} ) }, $by->{$_} && ( $by->{$_}{link} ? 'link' : 'image' ) )
    } grep { !$is_right{$_} } @are;
    return ( [ map { $maybe[$_]{line} } @are ], \@errors, \%refused );
}

1;
