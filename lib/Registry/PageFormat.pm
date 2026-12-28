# ABOUTME: Reads a page's Markdown into a tree of plain data, and lists every mistake in it with its line.
# ABOUTME: CommonMark reads the Markdown; only the types of node listed here are copied out of what it returns.
use 5.42.0;

package Registry::PageFormat;

use Carp       qw(croak);
use CommonMark qw(:event :list);
use List::Util qw(any first);
use Registry::PageFormat::Component;
use Registry::PageFormat::Definitions;
use Registry::PageFormat::Document;
use Registry::PageFormat::Form;
use Registry::PageFormat::Kinds qw(%SCHEMES %NAMES $FORM $HIDDEN $NO_PHOTOS $SEEN cut);
use Registry::PageFormat::Mistakes;
use Registry::PageFormat::Values;

# The types that have children.
my %HOLDS_OTHERS = map { $_ => 1 } qw(document paragraph heading block_quote list item emph strong link image);

# How much a page may hold: characters, and levels inside each other.
my $MAX_LENGTH = 102_400;
my $MAX_LEVELS = 20;
my $TOO_DEEP   = 'Too many quotes, lists, links, photos or pieces of emphasis stand inside each other here: use 20 levels at most.';

# What CommonMark takes time over that grows with the square of a page: quotes
# and lists inside each other, for every line after them, and descriptions of
# photos left open, for every link after them. A page has none of it near this.
my $MOST_MARKS = 200;
my $MOST_PAIRS = 50_000_000;

# The types that are a level.
my %IS_LEVEL = map { $_ => 1 } qw(block_quote list emph strong link image);

# The types that lead to something besides their words.
my %IS_LINKED = map { $_ => 1 } qw(link image);

# What each type that may appear in a tree holds, besides its type, line and
# children. The names are CommonMark's own.
my %FIELDS = (
    ( map { $_ => sub ($from) { return } } qw(document paragraph block_quote item emph strong softbreak linebreak thematic_break) ),
    ( map { $_ => sub ($from) { return ( text => $from->get_literal ) } } qw(code code_block) ),
    heading => sub ($from) { return ( level => $from->get_header_level ) },
    list    => sub ($from) {
        return (
            ordered => $from->get_list_type == ORDERED_LIST ? 1 : 0,
            start   => $from->get_list_start,
            tight   => $from->get_list_tight,
        );
    },
    link  => sub ($from) { return ( url   => $from->get_url, title => $from->get_title ) },
    image => sub ($from) { return ( photo => $from->get_url, title => $from->get_title ) },
);

# The types that end a line inside a paragraph or heading.
my $BREAK = qr/\A(?:soft|line)break\z/;

# An element's name, as CommonMark reads one.
my $TAG = qr/[a-z][a-z0-9-]*/i;

# The two subs below look at the page's source before CommonMark does. They protect
# CommonMark itself, which would take a minute over some pages. So they may refuse
# a page, and never decide what a page means.

# Whether a line may open more than $MOST_MARKS quotes and lists inside each other.
# Two columns of space before a mark can stand for one opened on a line above.
my sub _is_deep ($line) {
    my $deep = 0;
    while ( $line =~ /\G([ \t]*+)(?:>|([-+*]|[0-9]{1,9}[.)])(?=[ \t]|\z))/gc ) {
        my ( $space, $mark ) = ( $1, $2 );

        # The rest may be one dividing line, such as * * *.
        return if defined $mark && $mark =~ /[-*]/ && $line =~ /\G[ \t]*+(?:\Q$mark\E[ \t]*+){2,}+\z/;
        $deep += 1 + int( ( length($space) + 3 * $space =~ tr/\t// ) / 2 );
        return 1 if $deep > $MOST_MARKS;
    }
    return;
}

# The first line of a paragraph with so many photos and links that each open ![
# may be passed for each ] after it, or nothing. A blank line ends a paragraph.
my sub _crowded_line ($lines) {
    my ( $first, $photos, $ends ) = ( 1, 0, 0 );
    for my $number ( keys @$lines ) {
        ( $first, $photos, $ends ) = ( $number + 2, 0, 0 ) if $lines->[$number] !~ /[^ \t]/;
        $photos += () = $lines->[$number] =~ /!\[/g;
        $ends   += $lines->[$number] =~ tr/]//;
        return $first if $photos * $ends > $MOST_PAIRS;
    }
    return;
}

# The error for a piece of HTML, or nothing when it is only closing tags whose
# elements were already reported on this page. %$reported collects those.
my sub _html_errors ( $html, $line, $reported ) {
    return if $html =~ m{\A(?:\s*</$TAG\s*>)+\s*\z} && !grep { !$reported->{ lc $_ } } $html =~ m{</($TAG)}g;

    my ($tag) = $html =~ m{\A\s*</?($TAG)};
    $reported->{ lc $tag } = 1 if defined $tag;
    return {
        line    => $line,
        code    => 'html',
        message => 'A page cannot hold HTML: take it out, and write what you need in Markdown.',
        ( defined $tag ? ( tag => lc $tag ) : () ),
        ( lc( $tag // '' ) eq 'img' ? ( no_photos => $NO_PHOTOS ) : () ),
    };
}

# CommonMark loses count of lines inside a paragraph or heading, so parse counts
# the breaks from its first line, $first. When the block covers more lines than
# its breaks explain, the line of a node or error in it cannot be known: it gets
# that first line and the block's last. This gives the last, or nothing when each
# line can be known.
my sub _last_of_range ( $block, $first ) {
    my $last = $block->get_end_line;
    return if $last <= $first;
    my $explained = $first;

    # A heading over more than one line is an underlined one. CommonMark ends it
    # on the line after its underline, which parse makes sure there is.
    if ( $block->get_type_string eq 'heading' ) {
        $last--;
        $explained++;
    }
    my $walk = $block->iterator;
    while ( my ( $event, $part ) = $walk->next ) {
        $explained++ if $part->get_type_string =~ $BREAK;
    }
    return $last > $explained ? $last : undef;
}

# Whether a code block was made by indenting it, which CommonMark does not say.
# Then the page's line where it starts is the first line of its text; a fence
# never is, or it would have closed the block, unless indented too far to. A
# tab may have become spaces, so only whether a line starts with some counts.
# $lines are the page's lines.
my sub _is_indented ( $block, $lines ) {
    return if length $block->get_fence_info;

    # The column counts bytes, but nothing before a block takes more than one.
    my $start = substr $lines->[ $block->get_start_line - 1 ], $block->get_start_column - 1;
    my ($text) = $block->get_literal =~ /\A([^\n]*)/;
    s/\A[ \t]+/ /, s/(?<![ \t])[ \t]+\z// for $start, $text;
    return $start eq $text;
}

# Whether a fenced block has its closing fence. Without one, CommonMark ends it
# with the page, or with the quote or list item that holds it.
my sub _is_closed ($block) {
    my $lines_of_text = $block->get_literal =~ tr/\n//;
    return $block->get_end_line - $block->get_start_line + 1 == $lines_of_text + 2
        && $block->get_end_line <= $block->parent->get_end_line;
}

# The error for a named block whose end lost some of its marks, and the text above
# that end, or nothing. No line of a form or component holds only one or two marks.
# $line is where the block starts.
my sub _short_end ( $text, $line, $name ) {
    return if $text !~ /^[^\S\n]*+(?:`{1,2}|~{1,2})[^\S\n]*+$/m;
    my $above = substr $text, 0, $-[0];
    return ( $above, {
        line    => $line + 1 + $above =~ tr/\n//,
        code    => 'unclosed',
        message => 'The block `' . cut($name) . "` that starts on line $line has no end, because this line has too few marks: write as many as the block starts with, such as ```.",
        lost    => $name =~ $FORM ? 'form' : 'component',
        opened  => $line,
    } );
}

# The error for a fenced block that is never closed. Its name, if it has one,
# tells what the page has lost with it.
my sub _unclosed_error ($block) {
    my ($name) = split ' ', $block->get_fence_info;
    my ( undef, $short ) = defined $name ? _short_end( $block->get_literal, $block->get_start_line, $name ) : ();
    return $short if $short;
    return {
        line    => $block->get_start_line,
        code    => 'unclosed',
        message => 'This block is never closed: end it with a line that holds only the marks it starts with, such as ```.',
        ( defined $name ? ( lost => $name =~ $FORM ? 'form' : 'component' ) : () ),
    };
}

# The text of a fenced block up to a line that opens another, and an error for
# that line, if any: the block that starts on line $line was not closed, and the
# end of the next closed it. A form or component can hold no such line. A block
# with no name can show one, with other marks than its own or with fewer. $opening
# is the page's line that opens it.
my sub _until_fence ( $text, $line, $name, $opening ) {
    my $fence = qr/^[^\S\n]*+(?:```|~~~)/m;
    if ( !defined $name ) {
        my ($marks) = $opening =~ /(`{3,}|~{3,})[ \t]*\z/ or return $text;
        my $many = length $marks;
        $fence = $marks =~ /`/ ? qr/^ {0,3}+`{$many,}+[ \t]*+([^`\s]++)[^`\n]*+$/m : qr/^ {0,3}+~{$many,}+[ \t]*+([^~\s]\S*+)/m;
    }
    return $text if $text !~ $fence;
    my ( $above, $holds ) = ( substr( $text, 0, $-[0] ), $name // $1 );
    my @short = defined $name ? _short_end( $above, $line, $name ) : ();
    return @short if @short;
    return ( $above, {
        line    => $line + 1 + $above =~ tr/\n//,
        code    => 'unclosed',
        message => 'The block ' . ( defined $name ? '`' . cut($name) . '` ' : '' ) . "that starts on line $line is not closed above this line:"
            . ' end it with a line that holds only the marks it starts with, such as ```.',
        lost   => $holds =~ $FORM ? 'form' : 'component',
        opened => $line,
    } );
}

# The error for a numbered list that would show other numbers than were typed, on
# its first item that would, or nothing. A list counts up from its first number,
# whatever stands before the others. Many people type 1 for each, or 0, so that
# is right too; any other number again is more likely a date. $lines are the page's lines.
my sub _number_error ( $list, $lines ) {
    return if $list->get_list_type != ORDERED_LIST;

    my $first = $list->get_list_start;
    my ( $shown, $is_same, $wrong ) = ( $first, $first <= 1 );
    for ( my $item = $list->first_child->next; $item; $item = $item->next ) {
        $shown++;

        # The column counts bytes, but nothing before an item takes more than one.
        my $line = $item->get_start_line;
        my ( $typed, $rest ) = substr( $lines->[ $line - 1 ], $item->get_start_column - 1 ) =~ /\A([0-9]+)(.*)/;
        $is_same &&= $typed == $first;
        $wrong //= { line => $line, shown => $shown, typed => $typed, rest => $rest } if $typed != $shown;
        last if $wrong && !$is_same;
    }
    return if !$wrong || $is_same;

    # Two lists with only a blank line between them are one.
    my $new_list = $wrong->{typed} == 1 ? 'put a line of text with a blank line above it here if a new list starts, ' : '';
    return {
        line    => $wrong->{line},
        code    => 'list',
        message => "This line would show the number $wrong->{shown} and not $wrong->{typed}, because a list counts up from its first number."
            . " Write $wrong->{shown} if that is meant, $new_list" . "or show the numbers as typed: put a \\ after the number in every line of the list,"
            . ' as in ' . cut("$wrong->{typed}\\$wrong->{rest}") . ', and a blank line between them.',
    };
}

# What is wrong with a link's address, or nothing when it may be used.
# CommonMark has decoded it, so this sees what a browser would.
my sub _address_problem ($url) {
    return 'This link has no address: write one after its words, as in [Our classes](/classes).' if $url eq '';
    return 'The address of a link cannot hold a {{value}}: write the address out.' if $url =~ /\{\{/;

    # A browser drops some of these, and reads a backslash as a slash.
    return 'The address of a link cannot hold a space, a backslash or a hidden character: take it out, or write a space as %20.'
        if $url =~ /[\s\\]|$HIDDEN/;
    return 'An address that starts with // leads to another site: start it with https:// for that, or with one / for a page of this site.'
        if $url =~ m{\A//};

    # Not /i, which warns of half a character.
    my $small = $url =~ tr/A-Z/a-z/r;
    return 'An address that starts with www. leads to a page of this site: start it with https:// for another site, as in '
        . cut("https://$url") . '.'
        if $small =~ /\Awww\./;

    return 'An email address needs mailto: before it, as in ' . cut("mailto:$url") . '.'
        if $small =~ m{\A[^/?#:@]++@([^/?#:@]++)(?:[?#]|\z)} && $1 =~ /[^.]\.[^.]/;

    # A colon after a /, ? or # does not end a scheme.
    my ($scheme) = $small =~ m{\A([^/?#:]*):};
    return 'A link cannot use this kind of address: start it with https:, http:, mailto: or tel:, or with / for a page of this site.'
        if defined $scheme && !$SCHEMES{$scheme};
    return "The address of this link is missing after $scheme:, so write the rest of it, as in $SCHEMES{$scheme}."
        if defined $scheme && $small =~ m{\A(?:https?:/*(?:[?#].*)?|mailto:|tel:)\z}s;
    return;
}

# Whether a link or an image has words, or something of one of the @other types.
# This asks CommonMark's node, because the tree may lack a part that was refused.
my sub _has_words ( $holder, @other ) {
    my $walk = $holder->iterator;
    $walk->next;    # the link or image itself
    while ( my ( $event, $part ) = $walk->next ) {
        my $type = $part->get_type_string;
        return 1 if any { $_ eq $type } @other;
        return 1 if $type =~ /\A(?:text|code)\z/ && $part->get_literal =~ $SEEN;
    }
    return;
}

# Of these nodes, each inside the one before, the first photo and the links and photos in it.
my sub _from_photo (@open) {
    my @linked = grep { $IS_LINKED{ $_->{type} } } @open;
    shift @linked while @linked && $linked[0]{type} ne 'image';
    return @linked;
}

# too_long($source) -> the error that this text is longer than a page may be, or undef. A line end counts once, however
# it is written. It takes no longer for a longer text, so ask it before anything else is done with one from a browser.
sub too_long ( $class, $source ) {
    my $length = length $source;
    return undef if $length <= $MAX_LENGTH;
    if ( $length <= 2 * $MAX_LENGTH + 1 ) {
        $length -= () = $source =~ /\r\n/g;
        $length-- if $source =~ /\A\x{feff}/;
        return undef if $length <= $MAX_LENGTH;
    }
    return { line => 1, code => 'too_long', message => 'This page is too long to read: shorten it to 102,400 characters or fewer.' };
}

# parse($source) -> a Registry::PageFormat::Document. $source is characters, not bytes.
sub parse ( $class, $source ) {
    croak q{parse needs the page's source as a string} if !defined $source || ref $source;
    my $too_long = $class->too_long($source);

    # Read these as CommonMark does, so that its lines and columns fit ours.
    $source =~ s/\A\x{feff}//;
    $source =~ s/\r\n?/\n/g;
    $source =~ tr/\0/\x{fffd}/;

    # CommonMark takes these as spaces after an opening fence but not after a
    # closing one. A line break pasted from Word can arrive as the first.
    $source =~ tr/\x0b\x0c/ /;

    my $mistakes = Registry::PageFormat::Mistakes->new;
    my $unread   = sub ( $line, $code, $message ) {
        $mistakes->add( { line => $line, code => $code, message => $message } );
        return Registry::PageFormat::Document->new( tree => { type => 'document', line => 1, children => [] }, mistakes => $mistakes );
    };
    return $unread->( @$too_long{qw(line code message)} ) if $too_long;

    my @lines = split /\n/, $source;
    my $deep  = first { _is_deep( $lines[$_] ) } keys @lines;
    return $unread->( $deep + 1, 'too_deep', $TOO_DEEP ) if defined $deep;
    my $crowded = _crowded_line( \@lines );
    return $unread->( $crowded, 'too_deep', 'There are too many photos and links in this paragraph to read it: put a blank line between some of them.' )
        if defined $crowded;

    # Definitions are not in CommonMark's tree. A block counts those right above it as its own first lines.
    my ( $defined, $wrong_ones, $refused ) = Registry::PageFormat::Definitions->read($source);
    $mistakes->add(@$wrong_ones);

    my ( $tree, @open );
    my %form_ids;     # the ids of the forms so far
    my %reported;     # the HTML elements reported so far
    my $line;         # inside a paragraph or heading, the line reached so far
    my $to;           # and its last, when the line reached is only known to be up to there
    my $text = '';    # text not yet looked through for values
    my $in_photo;     # whether text that looks like a photo's description is open, as in ![a *b*
    my $level = 0;    # how many levels are open, in the tree or left out of it
    my $was_too_deep;

    my $refuse = sub (@wrong) {
        if ( defined $to ) { $_->{to} = $to for @wrong }
        $mistakes->add(@wrong);
    };

    # The blank line at the end is for _last_of_range.
    my $walk = CommonMark->parse_document("$source\n\n")->iterator;
    while ( my ( $event, $from ) = $walk->next ) {
        my $type = $from->get_type_string;

        # CommonMark cuts text into pieces, so join them before looking for {{.
        if ( $type eq 'text' ) {
            $text .= $from->get_literal if $level <= $MAX_LEVELS;
            next;
        }
        if ( length $text ) {
            my ( $parts, $wrong ) = Registry::PageFormat::Values->read( $text, $line );
            if ( defined $to ) { $_->{to} = $to for @$parts }
            push @{ $open[-1]{children} }, @$parts;
            $refuse->(@$wrong);

            # A link or photo that CommonMark could not read comes back as text.
            $refuse->( {
                line    => $line,
                code    => 'link',
                message => 'This would show as it is typed, because an address cannot hold a space, a bracket or a quotation mark:'
                    . ' correct the address, or put a space between ] and ( when no link is meant.',
                ( $text =~ /!\[[^\[\]]*+\]\(/ || $in_photo && $text =~ /\A[^\[\]]*+\]\(/ ? ( no_photos => $NO_PHOTOS ) : () ),
            } ) if $text =~ /\]\(/;
            $in_photo = $text =~ /!\[[^\[\]]*+\z/ || $in_photo && $text !~ /[\[\]]/;
            $text = '';
        }

        # What is too deep is left out with all it holds: the level that starts it
        # still counts when it closes, so nothing after it is left out too.
        $level++ if $IS_LEVEL{$type} && $event == EVENT_ENTER;
        my $is_too_deep = $level > $MAX_LEVELS;
        $level-- if $IS_LEVEL{$type} && $event == EVENT_EXIT;
        my $ends_line = $type =~ $BREAK && !defined $to;
        if ($is_too_deep) {
            $refuse->( {
                line    => $line // $from->get_start_line,
                code    => 'too_deep',
                message => $TOO_DEEP,
            } ) if !$was_too_deep++;
            $line++ if $ends_line;
            next;
        }

        my $has_lines_of_text = $type eq 'paragraph' || $type eq 'heading';

        if ( $event == EVENT_EXIT ) {
            my $done = $HOLDS_OTHERS{$type} ? pop @open : undef;    # as on entry: a type not listed was never put there

            # Only the text of a photo's description is shown, so the address of a link
            # or the name of a photo in it would be lost. Their words take their place.
            # What one of them holds goes with it, so only the outermost has an error.
            if ( $IS_LINKED{$type} && ( my @around = _from_photo(@open) ) ) {
                splice @{ $open[-1]{children} }, -1, 1, @{ $done->{children} };
                my $what = $type eq 'image' ? 'photo' : 'link';
                $refuse->( {
                    line    => $done->{line},
                    code    => 'image',
                    message => "The description of a photo holds only words: take this $what out of it, and put it before or after the photo.",
                    no_photos => $NO_PHOTOS,
                } ) if @around == 1;
                next;
            }

            # The words of a refused link take its place.
            if ( $type eq 'link' ) {
                # What a refused definition gave its address to has no error beside that one.
                my $is_told = $refused->{ $done->{url} };
                my $problem = _address_problem( $done->{url} );

                # A photo or HTML in it is right, or has an error of its own.
                $problem //= 'This link has no words to press: write them between [ and ], as in [Our classes](/classes).'
                    if !_has_words( $from, qw(image html_inline) );
                if ( $is_told || defined $problem ) {
                    splice @{ $open[-1]{children} }, -1, 1, @{ $done->{children} };
                    $refuse->( { line => $done->{line}, code => 'link', message => $problem } ) if !$is_told;
                }
            }

            # A photo's name is never an address, so a photo cannot come from another site.
            if ( $type eq 'image' && $refused->{ $done->{photo} } && $done->{photo} !~ $NAMES{photo}{is} ) {
                splice @{ $open[-1]{children} }, -1, 1, @{ $done->{children} };
            }
            elsif ( $type eq 'image' && !( $done->{photo} =~ $NAMES{photo}{is} && _has_words($from) ) ) {
                pop @{ $open[-1]{children} };
                $refuse->( {
                    line    => $done->{line},
                    code    => 'image',
                    message => 'Write a photo as ![What it shows](photo-name): it needs a description,'
                        . " and the name of one of your photos in $NAMES{photo}{holds}.",
                    no_photos => $NO_PHOTOS,
                } );
            }
            undef $line if $has_lines_of_text;
            undef $to   if $has_lines_of_text;
            next;
        }

        if ($has_lines_of_text) {
            $in_photo = 0;
            $line = $from->get_start_line;
            while ( @$defined && $defined->[0] < $from->get_end_line ) {
                my $above = shift @$defined;
                $line = $above + 1 if $above >= $line;
            }
            $to = _last_of_range( $from, $line );
        }
        my $at = $line // $from->get_start_line;

        if ( $type eq 'html_block' || $type eq 'html_inline' ) {
            $refuse->( _html_errors( $from->get_literal, $at, \%reported ) );
            next;
        }

        my $is_fenced = $type eq 'code_block' && !_is_indented( $from, \@lines );
        if ( $is_fenced && !_is_closed($from) ) {
            $refuse->( _unclosed_error($from) );
            next;
        }

        my %above;    # the text of a fenced block, only up to the next when that starts in it
        if ($is_fenced) {
            my ( $name, $rest ) = split ' ', $from->get_fence_info, 2;
            my ( $written, @unclosed ) = _until_fence( $from->get_literal, $at, $name, $lines[ $at - 1 ] );
            $refuse->(@unclosed);
            $above{text} = $written;
            if ( ( $name // '' ) =~ $FORM ) {
                my ( $form, $wrong ) = Registry::PageFormat::Form->read(
                    name => $name,
                    rest => $rest // '',
                    text => $written,
                    line => $at + 1,
                );
                $refuse->(@$wrong);
                next if !$form;
                push @{ $open[-1]{children} }, $form;
                $refuse->( {
                    line    => $form->{line},
                    code    => 'form',
                    message => qq(The id "@{[ cut( $form->{id} ) ]}" is already used by another form on this page: give each form its own.),
                } ) if $form_ids{ $form->{id} }++;
                next;
            }
            if ( defined $name ) {
                my $component = Registry::PageFormat::Component->read(
                    name     => $name,
                    rest     => $rest // '',
                    text     => $written,
                    line     => $at + 1,
                    mistakes => $mistakes,
                );
                push @{ $open[-1]{children} }, $component // ();
                next;
            }
        }

        # Nothing CommonMark reads today comes here: this keeps out what a later version may add.
        my $fields = $FIELDS{$type};
        if ( !$fields ) {
            $refuse->( { line => $at, code => 'unsupported', message => 'A page cannot hold what is written here: write it another way.' } );
            next;
        }

        my $node = { type => $type, line => $at, ( defined $to && !$has_lines_of_text ? ( to => $to ) : () ), $fields->($from), %above };
        push @{ $open[-1]{children} }, $node if @open;
        $refuse->( { line => $at, code => 'value', message => 'A title cannot hold a {{value}}: write it out, or leave it out.' } )
            if ( $node->{title} // '' ) =~ /\{\{/;
        $refuse->( _number_error( $from, \@lines ) ) if $type eq 'list';
        if ( $HOLDS_OTHERS{$type} ) {
            $node->{children} = [];
            $tree //= $node;
            push @open, $node;
        }
        $line++ if $ends_line;
    }

    return Registry::PageFormat::Document->new( tree => $tree, mistakes => $mistakes );
}

1;
