# ABOUTME: Reads a page's Markdown into a tree of plain data, and lists every mistake in it with its line.
# ABOUTME: CommonMark reads the Markdown; only the types of node listed here are copied out of what it returns.
use 5.42.0;

package Registry::PageFormat;

use Carp       qw(croak);
use CommonMark qw(:event :list);
use Registry::PageFormat::Document;
use Registry::PageFormat::Values;

# The types that have children.
my %HOLDS_OTHERS = map { $_ => 1 } qw(document paragraph heading block_quote list item emph strong link image);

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
# line of an error in it cannot be known: it gets the block's first and last.
my sub _give_range ( $block, $reached, @errors ) {
    my ( $first, $last ) = ( $block->get_start_line, $block->get_end_line );

    # A heading over more than one line has its underline as the last.
    my $explained = $block->get_type_string eq 'heading' && $last > $first ? $reached + 1 : $reached;
    return if $last <= $explained;
    @$_{qw(line to)} = ( $first, $last ) for @errors;
    return;
}

# parse($source) -> a Registry::PageFormat::Document. $source is characters, not bytes.
sub parse ( $class, $source ) {
    croak q{parse needs the page's source as a string} if !defined $source || ref $source;

    my ( $tree, @open, @errors );
    my %reported;     # the HTML elements reported so far
    my $line;         # inside a paragraph or heading, the line reached so far
    my $before;       # and how many errors there were before it
    my $text = '';    # text not yet looked through for values

    my $walk = CommonMark->parse_document($source)->iterator;
    while ( my ( $event, $from ) = $walk->next ) {
        my $type = $from->get_type_string;

        # CommonMark cuts text into pieces, so join them before looking for {{.
        if ( $type eq 'text' ) {
            $text .= $from->get_literal;
            next;
        }
        if ( length $text ) {
            my ( $parts, $wrong ) = Registry::PageFormat::Values->read( $text, $line );
            push @{ $open[-1]{children} }, @$parts;
            push @errors, @$wrong;
            $text = '';
        }

        my $has_lines_of_text = $type eq 'paragraph' || $type eq 'heading';

        if ( $event == EVENT_EXIT ) {
            pop @open;
            if ($has_lines_of_text) {
                _give_range( $from, $line, @errors[ $before .. $#errors ] );
                undef $line;
            }
            next;
        }

        ( $line, $before ) = ( $from->get_start_line, scalar @errors ) if $has_lines_of_text;
        my $at = $line // $from->get_start_line;

        if ( $type eq 'html_block' || $type eq 'html_inline' ) {
            push @errors, _html_errors( $from->get_literal, $at, \%reported );
            next;
        }

        # Nothing CommonMark reads today comes here: this keeps out what a later version may add.
        my $fields = $FIELDS{$type};
        if ( !$fields ) {
            push @errors, { line => $at, code => 'unsupported', message => 'A page cannot hold what is written here: write it another way.' };
            next;
        }

        my $node = { type => $type, line => $at, $fields->($from) };
        push @{ $open[-1]{children} }, $node if @open;
        push @errors, { line => $at, code => 'value', message => 'A title cannot hold a {{value}}: write it out, or leave it out.' }
            if ( $node->{title} // '' ) =~ /\{\{/;
        if ( $HOLDS_OTHERS{$type} ) {
            $node->{children} = [];
            $tree //= $node;
            push @open, $node;
        }
        $line++ if $type eq 'softbreak' || $type eq 'linebreak';
    }

    return Registry::PageFormat::Document->new( tree => $tree, errors => \@errors );
}

1;
