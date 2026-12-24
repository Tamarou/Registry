# ABOUTME: Reads a page's Markdown into a tree of plain data, and lists every mistake in it with its line.
# ABOUTME: CommonMark reads the Markdown; only the types of node listed here are copied out of what it returns.
use 5.42.0;

package Registry::PageFormat;

use Carp       qw(croak);
use CommonMark qw(:event :list);
use Registry::PageFormat::Component;
use Registry::PageFormat::Document;
use Registry::PageFormat::Form;
use Registry::PageFormat::Kinds qw(cut);
use Registry::PageFormat::Values;

# The types that have children.
my %HOLDS_OTHERS = map { $_ => 1 } qw(document paragraph heading block_quote list item emph strong link image);

# How much a page may hold: characters, and levels inside each other.
my $MAX_LENGTH = 102_400;
my $MAX_LEVELS = 20;

# The types that are a level.
my %IS_LEVEL = map { $_ => 1 } qw(block_quote list emph strong link image);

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

# An element's name, as CommonMark reads one.
my $TAG = qr/[a-z][a-z0-9-]*/i;

# The names of a block that holds a form: ours, and Markdown UI's.
my $FORM = qr/\A(?:form|markdown-ui-widget)\z/;

# A photo's name. It is never an address, so a photo cannot come from another site.
my $PHOTO = qr/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/;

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
    };
}

# CommonMark loses count of lines inside a paragraph or heading, so parse counts
# the breaks. When the block covers more lines than its breaks explain, the
# line of a node or error in it cannot be known: it gets the block's first and last.
my sub _give_range ( $block, $reached, @inside ) {
    my ( $first, $last ) = ( $block->get_start_line, $block->get_end_line );

    # A heading over more than one line is an underlined one. CommonMark ends it
    # on the line after its underline, which parse makes sure there is.
    if ( $block->get_type_string eq 'heading' && $last > $first ) {
        $last--;
        $reached++;
    }
    return if $last <= $reached;
    @$_{qw(line to)} = ( $first, $last ) for @inside;
    return;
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

# The error for a fenced block that is never closed. Its name, if it has one,
# tells what the page has lost with it.
my sub _unclosed_error ($block) {
    my ($name) = split ' ', $block->get_fence_info;
    return {
        line    => $block->get_start_line,
        code    => 'unclosed',
        message => 'This block is never closed: end it with a line that holds only the marks it starts with, such as ```.',
        ( defined $name ? ( lost => $name =~ $FORM ? 'form' : 'component' ) : () ),
    };
}

# What is wrong with a link's address, or nothing when it may be used.
# CommonMark has decoded it, so this sees what a browser would.
my sub _address_problem ($url) {
    return 'This link has no address: write one after its words, as in [Our classes](/classes).' if $url eq '';
    return 'The address of a link cannot hold a {{value}}: write the address out.' if $url =~ /\{\{/;

    # A browser drops some of these, and reads a backslash as a slash.
    return 'The address of a link cannot hold a space, a backslash or a hidden character: take it out, or write a space as %20.'
        if $url =~ /[\s\\\p{Cc}]/;
    return 'An address that starts with // leads to another site: start it with https:// for that, or with one / for a page of this site.'
        if $url =~ m{\A//};

    return 'An address that starts with www. leads to a page of this site that is not there: start it with https:// for another site, as in '
        . cut("https://$url") . '.'
        if $url =~ /\Awww\./i;

    # A colon after a /, ? or # does not end a scheme.
    my ($scheme) = $url =~ m{\A([^/?#:]*):};
    return 'A link cannot use this kind of address: start it with https:, http:, mailto: or tel:, or with / for a page of this site.'
        if defined $scheme && $scheme !~ /\A(?:https?|mailto|tel)\z/i;
    return;
}

# Whether an image's description says anything. This asks CommonMark's node,
# because the tree may lack a part that was refused.
my sub _is_described ($image) {
    my $walk = $image->iterator;
    while ( my ( $event, $part ) = $walk->next ) {
        return 1 if $part->get_type_string =~ /\A(?:text|code)\z/ && $part->get_literal =~ /\S/;
    }
    return;
}

# parse($source) -> a Registry::PageFormat::Document. $source is characters, not bytes.
sub parse ( $class, $source ) {
    croak q{parse needs the page's source as a string} if !defined $source || ref $source;

    # Read these as CommonMark does, so that its lines and columns fit ours.
    $source =~ s/\A\x{feff}//;
    $source =~ s/\r\n?/\n/g;
    $source =~ tr/\0/\x{fffd}/;

    # CommonMark takes these as spaces after an opening fence but not after a
    # closing one. A line break pasted from Word can arrive as the first.
    $source =~ tr/\x0b\x0c/ /;

    return Registry::PageFormat::Document->new(
        tree   => { type => 'document', line => 1, children => [] },
        errors => [ {
            line    => 1,
            code    => 'too_long',
            message => 'This page is too long to read: shorten it to 102,400 characters or fewer, or split it into several pages.',
        } ],
    ) if length $source > $MAX_LENGTH;

    my @lines = split /\n/, $source;

    my ( $tree, @open, @errors );
    my %form_ids;     # the ids of the forms so far
    my %reported;     # the HTML elements reported so far
    my $line;         # inside a paragraph or heading, the line reached so far
    my @inside;       # and the nodes and errors in it
    my $text = '';    # text not yet looked through for values
    my $level = 0;    # how many levels are open, in the tree or left out of it
    my $was_too_deep;

    my $refuse = sub (@wrong) {
        push @errors, @wrong;
        push @inside, @wrong if defined $line;
    };

    # The blank line at the end is for _give_range.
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
            push @{ $open[-1]{children} }, @$parts;
            push @inside, @$parts;
            $refuse->(@$wrong);

            # A link or photo that CommonMark could not read comes back as text.
            $refuse->( {
                line    => $line,
                code    => 'link',
                message => 'This would show as it is typed, because an address cannot hold a space, a bracket or a quotation mark:'
                    . ' correct the address, or put a space between ] and ( when no link is meant.',
            } ) if $text =~ /\]\(/;
            $text = '';
        }

        # What is too deep is left out with all it holds: the level that starts it
        # still counts when it closes, so nothing after it is left out too.
        $level++ if $IS_LEVEL{$type} && $event == EVENT_ENTER;
        my $is_too_deep = $level > $MAX_LEVELS;
        $level-- if $IS_LEVEL{$type} && $event == EVENT_EXIT;
        my $is_break = $type eq 'softbreak' || $type eq 'linebreak';
        if ($is_too_deep) {
            $refuse->( {
                line    => $line // $from->get_start_line,
                code    => 'too_deep',
                message => 'Too many quotes, lists, links, photos or pieces of emphasis stand inside each other here: use 20 levels at most.',
            } ) if !$was_too_deep++;
            $line++ if $is_break && defined $line;
            next;
        }

        my $has_lines_of_text = $type eq 'paragraph' || $type eq 'heading';

        if ( $event == EVENT_EXIT ) {
            my $done = $HOLDS_OTHERS{$type} ? pop @open : undef;    # as on entry: a type not listed was never put there

            # The words of a refused link take its place.
            if ( $type eq 'link' && defined( my $problem = _address_problem( $done->{url} ) ) ) {
                splice @{ $open[-1]{children} }, -1, 1, @{ $done->{children} };
                $refuse->( { line => $done->{line}, code => 'link', message => $problem } );
            }

            if ( $type eq 'image' && !( $done->{photo} =~ $PHOTO && _is_described($from) ) ) {
                pop @{ $open[-1]{children} };
                $refuse->( {
                    line    => $done->{line},
                    code    => 'image',
                    message => 'Write a photo as ![What it shows](photo-name): it needs a description,'
                        . ' and the name of one of your photos in small letters, digits and single hyphens.',
                } );
            }
            if ($has_lines_of_text) {
                _give_range( $from, $line, @inside );
                undef $line;
                @inside = ();
            }
            next;
        }

        $line = $from->get_start_line if $has_lines_of_text;
        my $at = $line // $from->get_start_line;

        if ( $type eq 'html_block' || $type eq 'html_inline' ) {
            $refuse->( _html_errors( $from->get_literal, $at, \%reported ) );
            next;
        }

        if ( $type eq 'code_block' && !_is_indented( $from, \@lines ) && !_is_closed($from) ) {
            $refuse->( _unclosed_error($from) );
            next;
        }

        if ( $type eq 'code_block' ) {
            my ( $name, $rest ) = split ' ', $from->get_fence_info, 2;
            if ( ( $name // '' ) =~ $FORM ) {
                my ( $form, $wrong ) = Registry::PageFormat::Form->read(
                    name => $name,
                    rest => $rest // '',
                    text => $from->get_literal,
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
            if ( defined $name && $name ne 'markdown-ui-widget' ) {
                my ( $component, $wrong ) = Registry::PageFormat::Component->read(
                    name => $name,
                    rest => $rest // '',
                    text => $from->get_literal,
                    line => $at + 1,
                );
                $refuse->(@$wrong);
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

        my $node = { type => $type, line => $at, $fields->($from) };
        push @{ $open[-1]{children} }, $node if @open;
        push @inside, $node if defined $line && !$has_lines_of_text;
        $refuse->( { line => $at, code => 'value', message => 'A title cannot hold a {{value}}: write it out, or leave it out.' } )
            if ( $node->{title} // '' ) =~ /\{\{/;
        if ( $HOLDS_OTHERS{$type} ) {
            $node->{children} = [];
            $tree //= $node;
            push @open, $node;
        }
        $line++ if $is_break;
    }

    return Registry::PageFormat::Document->new( tree => $tree, errors => \@errors );
}

1;
