# ABOUTME: Writes the HTML of a page that Registry::PageFormat has read, with the values, photos and components it is given.
# ABOUTME: Everything typed in the page, and every value, is only text here: all of it is escaped, in attributes too.
use 5.42.0;
use Object::Pad;

# One of these writes one page once, and keeps what it needs to know on the way.
# It only reads the document, which is kept and shown to everyone.
class Registry::PageHtml :strict(params) {
    use Carp       qw(croak);
    use List::Util qw(first);
    use Mojo::ByteStream;
    use Mojo::Util qw(xml_escape);

    field $values :param //= {};
    field $photo  :param //= undef;
    field $title_is_shown :param //= 0;

    field $title;         # the node of the heading that is the page's title, if it has one
    field $title_html;    # and what is inside it

    # Escapes this text. Mojolicious leaves a Mojo::ByteStream as it is, so make it a string first.
    my sub escaped ($text) { return xml_escape("$text") }

    my sub attribute ( $name, $text ) { return qq( $name=") . escaped($text) . '"' }

    # The title that Markdown lets an author give a link or photo.
    my sub title_of ($node) { return length $node->{title} ? attribute( title => $node->{title} ) : '' }

    # What a value or a photo's address is given as, or it dies: a page never shows a gap.
    my sub given ( $what, $text ) {
        croak "This page was not given $what as text" if !defined $text || ref $text;
        return $text;
    }

    method value_of ($node) { return given( "the value $node->{name}", $values->{ $node->{name} } ) }

    # The plain text of what is inside this node, for a place that cannot hold elements.
    method text_in ($node) {
        return join '', map {
              $_->{type} eq 'value'            ? $self->value_of($_)
            : $_->{type} =~ /\A(?:soft|line)break\z/ ? ' '
            : $_->{text} // $self->text_in($_)
        } @{ $node->{children} };
    }

    # The HTML of what is inside this node.
    method html_in ($node) { return join '', map { $self->html_of($_) } @{ $node->{children} } }

    my sub element ( $name, $end = '' ) {
        return method ($node) { return "<$name>" . $self->html_in($node) . "</$name>$end" };
    }

    # How each type of node is written.
    my %HTML_OF = (
        document       => method ($node) { return $self->html_in($node) },
        paragraph      => element( 'p', "\n" ),
        block_quote    => element( 'blockquote', "\n" ),
        emph           => element('em'),
        strong         => element('strong'),
        text           => method ($node) { return escaped( $node->{text} ) },
        value          => method ($node) { return escaped( $self->value_of($node) ) },
        code           => method ($node) { return '<code>' . escaped( $node->{text} ) . '</code>' },
        code_block     => method ($node) { return '<pre><code>' . escaped( $node->{text} ) . "</code></pre>\n" },
        softbreak      => method ($node) { return ' ' },
        linebreak      => method ($node) { return '<br>' },
        thematic_break => method ($node) { return "<hr>\n" },
        heading        => method ($node) {
            my $html     = $self->html_in($node);
            my $is_title = $title && $node == $title;
            $title_html = $html if $is_title;
            return '' if $is_title && $title_is_shown;

            # A page has one h1.
            my $level = $node->{level} == 1 && !$is_title ? 2 : $node->{level};
            return "<h$level>$html</h$level>\n";
        },
        link           => method ($node) {
            return '<a' . attribute( href => $node->{url} ) . title_of($node) . '>' . $self->html_in($node) . '</a>';
        },
        image => method ($node) {
            my $url = $photo && $photo->( $node->{photo} );
            croak "This page was not given an address for the photo $node->{photo}" if !length $url;
            return '<img' . attribute( src => $url ) . attribute( alt => $self->text_in($node) ) . title_of($node) . '>';
        },
        list => method ($node) {
            my $name  = $node->{ordered} ? 'ol' : 'ul';
            my $start = $node->{ordered} && $node->{start} != 1 ? attribute( start => $node->{start} ) : '';
            return "<$name$start>" . join( '', map { $self->item( $_, $node->{tight} ) } @{ $node->{children} } ) . "</$name>\n";
        },
        form => method ($node) {
            return '<form method="POST" action=""><button type="submit">' . escaped( $node->{submit} ) . "</button></form>\n";
        },
    );

    # An item of a list. In a tight list its own paragraphs have no <p>.
    method item ( $item, $is_tight ) {
        return '<li>'
            . join( '', map { $is_tight && $_->{type} eq 'paragraph' ? $self->html_in($_) : $self->html_of($_) } @{ $item->{children} } )
            . "</li>\n";
    }

    method html_of ($node) {
        my $write = $HTML_OF{ $node->{type} } or croak "Nothing writes a node of type $node->{type}";
        return $self->$write($node);
    }

    method write ($document) {
        $title = first { $_->{type} eq 'heading' && $_->{level} == 1 } @{ $document->tree->{children} };
        my $html = $self->html_of( $document->tree );
        return {
            title      => $title && $self->text_in($title),
            title_html => defined $title_html ? Mojo::ByteStream->new($title_html) : undef,
            html       => Mojo::ByteStream->new($html),
        };
    }

    # render( $document, \%with ) -> { title => $text, title_html => $bytestream, html => $bytestream }.
    # The first two are undef when the page has no title.
    sub render ( $class, $document, $with = {} ) { return $class->new(%$with)->write($document) }
}

1;
