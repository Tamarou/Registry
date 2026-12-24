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

# parse($source) -> a Registry::PageFormat::Document. $source is characters, not bytes.
sub parse ( $class, $source ) {
    croak q{parse needs the page's source as a string} if !defined $source || ref $source;

    my ( $tree, @open, @errors );
    my $line;         # inside a paragraph or heading, the line reached so far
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
            undef $line if $has_lines_of_text;
            next;
        }

        $line = $from->get_start_line if $has_lines_of_text;
        my $node = { type => $type, line => $line // $from->get_start_line, $FIELDS{$type}->($from) };
        push @{ $open[-1]{children} }, $node if @open;
        push @errors, { line => $node->{line}, code => 'value', message => 'A title cannot hold a {{value}}: write it out, or leave it out.' }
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
