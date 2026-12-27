# ABOUTME: Writes the HTML of a page that Registry::PageFormat has read, with the values, photos and components it is given.
# ABOUTME: Everything typed in the page, and every value, is only text here: all of it is escaped, in attributes too.
use 5.42.0;
use Object::Pad;

# One of these writes one page once, and keeps what it needs to know on the way.
# It only reads the document, which is kept and shown to everyone.
class Registry::PageHtml :strict(params) {
    use Carp       qw(croak);
    use List::Util qw(any first min pairs);
    use Mojo::ByteStream;
    use Mojo::Util qw(xml_escape);
    use Registry::PageFormat::Kinds qw($SEEN);
    use overload ();

    field $title_is_shown :param //= 0;
    field $values         :param //= {};
    field $photo          :param //= undef;
    field $component      :param //= undef;
    field $errors         :param //= {};
    field $fields         :param //= {};       # the answers so far, by form and then field
    field $lists          :param //= {};
    field $form           :param //= undef;
    field $required       :param //= {};       # the fields that must be answered whatever their lines say, by form and then field
    field $refused        :param //= {};

    field @untold = @{ $errors->{form} // [] };    # the errors to list, until they are
    field %many;                                   # how many components of each name so far
    field $level = 1;                              # the level of the last heading so far; 1 is the title's
    field $title;                                  # the node of the heading that is the page's title, if it has one
    field $title_html;                             # and what is inside it
    field $has_title;                              # whether the reader sees a main heading, of the page or its layout

    # A misspelt key, or answers that are not kept by form, would lose something without a word.
    my sub check_keys ( $what, $hash, @keys ) {
        croak "This page was not given $what as a hash" if ref $hash ne 'HASH';
        my $unknown = first { my $key = $_; !any { $_ eq $key } @keys } sort keys %$hash;
        croak "Nothing reads the key $unknown of $what" if defined $unknown;
    }

    ADJUST {
        check_keys( 'the errors', $errors, qw(form fields) );
        for my $of ( [ answers => $fields ], [ errors => $errors->{fields} // {} ] ) {
            my ( $what, $by_form ) = @$of;
            ref $by_form->{$_} eq 'HASH' or croak "This page was not given the $what of the form $_ as a hash" for sort keys %$by_form;
        }
    }

    # Escapes this text. Mojolicious leaves a Mojo::ByteStream as it is, so make it a string first.
    my sub escaped ($text) { return xml_escape("$text") }

    my sub attribute ( $name, $text ) { return qq( $name=") . escaped($text) . '"' }

    # Those of these names and texts that have a text.
    my sub attributes (@pairs) { return join '', map { defined $_->[1] ? attribute(@$_) : () } pairs @pairs }

    # The title that Markdown lets an author give a link or photo.
    my sub title_of ($node) { return length $node->{title} ? attribute( title => $node->{title} ) : '' }

    # This text, which has to be there: a page never shows a gap.
    my sub given ( $what, $text ) {
        croak "This page was not given $what as text" if !defined $text || ref $text;
        return $text;
    }

    # The list of errors the first time, and nothing after that.
    method list_of_errors () {
        my @errors = map { '<li>' . escaped( given( 'an error', $_ ) ) . '</li>' } splice @untold;
        return @errors ? join '', '<ul class="errors alert alert-error" role="alert">', @errors, "</ul>\n" : '';
    }

    method value_of ($node) { return given( "the value $node->{name}", $values->{ $node->{name} } ) }

    # The plain text of what is inside this node, for a place that cannot hold elements.
    method text_in ($node) {
        return join '', map {
            $_->{type} eq 'value' ? $self->value_of($_) : $_->{type} =~ /break\z/ ? ' ' : $_->{text} // $self->text_in($_)
        } @{ $node->{children} };
    }

    # Whether a heading with this HTML inside it shows something: words or a photo. Typed text has no < here.
    method is_seen ( $node, $html ) { return $self->text_in($node) =~ $SEEN || $html =~ /<img / }

    # The HTML of what is inside this node.
    method html_in ($node) { return join '', map { $self->html_of($_) } @{ $node->{children} } }

    my sub element ( $name, $end = '' ) {
        return method ($node) { return "<$name>" . $self->html_in($node) . "</$name>$end" };
    }

    # How each type of node is written.
    my %HTML_OF = (
        document => method ($node) {
            my @blocks = map { $self->html_of($_) } @{ $node->{children} };

            # The first form has listed the errors, if there is one.
            my $opens_with_title = $title && $node->{children}[0] == $title;
            splice @blocks, $opens_with_title ? 1 : 0, 0, $self->list_of_errors;
            return join '', @blocks;
        },
        paragraph => element( 'p', "\n" ),
        block_quote => element( 'blockquote', "\n" ),
        emph => element('em'),
        strong => element('strong'),
        text => method ($node) { return escaped( $node->{text} ) },
        value => method ($node) { return escaped( $self->value_of($node) ) },
        code => method ($node) { return '<code>' . escaped( $node->{text} ) . '</code>' },
        code_block => method ($node) { return '<pre><code>' . escaped( $node->{text} ) . "</code></pre>\n" },
        softbreak => method ($node) { return ' ' },
        linebreak => method ($node) { return '<br>' },
        thematic_break => method ($node) { return "<hr>\n" },
        heading => method ($node) {
            my $html = $self->html_in($node);

            # A heading that shows nothing is left out.
            return '' if !$self->is_seen( $node, $html );

            # A page has one h1.
            my $is_title = $title && $node == $title;
            $level      = $node->{level} == 1 && !$is_title ? 2 : $node->{level};
            $title_html = $html if $is_title;
            return $is_title && $title_is_shown ? '' : "<h$level>$html</h$level>\n";
        },
        link => method ($node) {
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
            my $id     = $node->{id};
            my $to     = $form ? $form->($node) : { action => '' };
            check_keys( "where the form $id goes", $to, qw(action hidden) );
            my $hidden = $to->{hidden} // {};
            my $holds_file = any { $_->{kind} eq 'file-input' } @{ $node->{fields} };

            # The hook that adds the CSRF field does so in every form.
            return join '', $self->list_of_errors,
                '<form method="POST"', attributes(
                    action  => given( "the address of the form $id", $to->{action} ),
                    enctype => $holds_file ? 'multipart/form-data' : undef,
                ), ">\n",
                ( map { '<input' . attributes( type => 'hidden', name => $_, value => given( "the hidden value $_ of the form $id", $hidden->{$_} ) ) . ">\n" } sort keys %$hidden ),
                ( map { $self->field_html( $id, $_ ) } @{ $node->{fields} } ),
                '<button type="submit">', escaped( $node->{submit} ), "</button></form>\n";
        },
        component => method ($node) {
            my $html = $component && $component->( $node, ++$many{ $node->{name} }, min( $level + 1, 6 ), $has_title );
            croak "This page was not given the HTML of the component $node->{name} as a Mojo::ByteStream" if !( $html isa Mojo::ByteStream );
            return $html;
        },
    );

    # What this field was answered, or its default when it was not: a list of text,
    # where a blank answer is ''. An answer may be a list whatever the kind, when
    # its name was sent twice, and one that was stored may be the true of JSON.
    method answers_of ( $form_id, $field ) {
        my $answers = $fields->{$form_id} // {};
        my $answer  = exists $answers->{ $field->{id} } ? $answers->{ $field->{id} } : $field->{default};
        return map {
            croak "This page was not given the answer of $form_id.$field->{id} as text" if ref && !overload::Overloaded($_);
            defined ? "$_" : ''
        } ref $answer eq 'ARRAY' ? @$answer : $answer;
    }

    # The one answer of a field that has one, which is the last it was given.
    method answer_of ( $form_id, $field ) { return ( $self->answers_of( $form_id, $field ) )[-1] // '' }

    # The choices of this field, { value, label, is_chosen }. An answer that is no
    # longer among them stands first, so that saving does not change it. A select
    # has an empty choice when it starts on that, or when it may go back to it.
    method choices_of ( $form_id, $field ) {
        my $offered = $field->{choices} // $lists->{ $field->{list} };
        croak "This page was not given the list $field->{list}" if ref $offered ne 'ARRAY';

        my @answers = grep { length } $field->{kind} eq 'select-multi' ? $self->answers_of( $form_id, $field ) : $self->answer_of( $form_id, $field );
        my %is_left = map { $_ => 1 } @answers;
        my @choices = map {
            my ( $value, $label ) = map { given( "the values and labels of the choices of $form_id.$field->{id}", $_ ) } @$_{qw(value label)};
            { value => $value, label => $label, is_chosen => delete $is_left{$value} }
        } @$offered;

        # A default that is not among them counts as none.
        my $is_answered = exists( ( $fields->{$form_id} // {} )->{ $field->{id} } );
        my @gone        = map { { value => $_, label => "$_ (current)", is_chosen => 1 } } grep { delete $is_left{$_} && $is_answered } @answers;
        return ( @gone, @choices ) if $field->{kind} ne 'select';

        my $starts_empty = !any { $_->{is_chosen} } @gone, @choices;
        my @empty        = $starts_empty || !$field->{required} ? { value => '', label => 'Choose one', is_chosen => $starts_empty } : ();
        return ( @gone, @empty, @choices );
    }

    # The name of a field, or of one of its choices, as this element. The design system puts a mark on what is required.
    my sub name_as ( $element, $name, $is_required, $for = undef ) {
        return "<$element" . attributes( class => $is_required ? 'form-label required' : 'form-label', for => $for ) . '>' . escaped($name) . "</$element>";
    }

    # The choices as buttons of this type, in a box of their own.
    my sub choices_as ($type) {
        return method ( $form_id, $field, $attributes ) {
            my $id = "$form_id.$field->{id}";

            # A browser would ask for every box of a set to be ticked.
            my $is_required = $type eq 'radio' && $field->{required} ? ' required' : '';
            my $number;
            return "<fieldset$attributes>" . name_as( legend => $field->{label}, $field->{required} ) . join( '', map {
                my $own = "$id." . ++$number;
                '<div><input' . attributes( type => $type, id => $own, name => $field->{id}, value => $_->{value} )
                    . ( $_->{is_chosen} ? ' checked' : '' ) . "$is_required>" . name_as( label => $_->{label}, 0, $own ) . '</div>'
            } $self->choices_of( $form_id, $field ) ) . '</fieldset>';
        };
    }

    # An <input> of this type, which stands at what the code gives for its answer.
    my sub input ( $type, $state = sub ( $answer, $field ) { return attribute( value => $answer ) } ) {
        return method ( $form_id, $field, $attributes ) {
            return '<input' . attribute( type => $type ) . $attributes . $state->( $self->answer_of( $form_id, $field ), $field ) . '>';
        };
    }

    # How the control of each kind of field is written. $attributes are those that every control has.
    my %CONTROL_OF = (
        'text-input'     => input('text'),
        'email-input'    => input('email'),
        'tel-input'      => input('tel'),
        'number-input'   => input('number'),
        'date-input'     => input('date'),
        'time-input'     => input('time'),
        'datetime-input' => input('datetime-local'),
        'button-group'   => choices_as('radio'),
        'select-multi'   => choices_as('checkbox'),

        # A file cannot be put back.
        'file-input' => method ( $form_id, $field, $attributes ) { return qq(<input type="file"$attributes>) },
        checkbox     => input( checkbox => sub ( $answer, @ ) { return ' value="1"' . ( $answer ? ' checked' : '' ) } ),

        # Without a value a browser shows, and sends, the middle.
        slider => input( range => sub ( $answer, $field ) { return attribute( value => length $answer ? $answer : $field->{min} ) } ),

        # A browser drops the first line break in a <textarea>.
        textarea => method ( $form_id, $field, $attributes ) {
            return "<textarea$attributes>\n" . escaped( $self->answer_of( $form_id, $field ) ) . '</textarea>';
        },
        select => method ( $form_id, $field, $attributes ) {
            return "<select$attributes>" . join( '', map {
                '<option' . attribute( value => $_->{value} ) . ( $_->{is_chosen} ? ' selected' : '' ) . '>' . escaped( $_->{label} ) . '</option>'
            } $self->choices_of( $form_id, $field ) ) . '</select>';
        },
    );

    # A field with its label, and below it what there is to say about it. A box to tick stands before its label.
    method field_html ( $form_id, $field ) {
        my ( $kind, $id ) = ( $field->{kind}, "$form_id.$field->{id}" );
        my $write  = $CONTROL_OF{$kind} or croak "Nothing writes a field of kind $kind";

        # A copy, because the document is everyone's.
        $field = { %$field, required => 1 } if ( $required->{$form_id} // {} )->{ $field->{id} };
        my $error  = ( ( $errors->{fields} // {} )->{$form_id} // {} )->{ $field->{id} };
        my $is_set = $kind eq 'button-group' || $kind eq 'select-multi';
        my @notes  = grep { length $_->[2] } (
            [ help  => 'form-help', $field->{help} ],
            [ needs => 'form-help', $kind eq 'select-multi' && $field->{required} ? 'Choose at least one.' : undef ],
            [ again => 'form-help', $kind eq 'file-input' && $refused->{$form_id} ? 'Choose the file again. Your browser did not keep it.' : undef ],
            [ error => 'error',     defined $error ? given( "the error of $id", $error ) : undef ],
        );
        my $attributes = attributes(
            id => $id,
            ( $is_set ? () : ( name => $field->{id}, map { $_ => $field->{$_} } qw(placeholder min max step maxlength) ) ),
            'aria-describedby' => @notes ? join( ' ', map {"$id.$_->[0]"} @notes ) : undef,
            'aria-invalid'     => length $error ? 'true' : undef,
        ) . ( $field->{required} && !$is_set ? ' required' : '' );

        my @parts = ( $is_set ? () : name_as( label => $field->{label}, $field->{required}, $id ), $self->$write( $form_id, $field, $attributes ) );
        return '<div class="form-group">' . join( '', $kind eq 'checkbox' ? reverse @parts : @parts )
            . join( '', map { '<small' . attributes( id => "$id.$_->[0]", class => $_->[1] ) . '>' . escaped( $_->[2] ) . '</small>' } @notes )
            . "</div>\n";
    }

    # An item of a list. In a tight list its own paragraphs have no <p>, so a line
    # break keeps their words apart when what is between them shows nothing.
    method item ( $item, $is_tight ) {
        return '<li>'
            . join( "\n", map { $is_tight && $_->{type} eq 'paragraph' ? $self->html_in($_) : $self->html_of($_) } @{ $item->{children} } )
            . "</li>\n";
    }

    method html_of ($node) {
        my $write = $HTML_OF{ $node->{type} } or croak "Nothing writes a node of type $node->{type}";
        return $self->$write($node);
    }

    method write ($document) {
        $title = first { $_->{type} eq 'heading' && $_->{level} == 1 } @{ $document->tree->{children} };
        $has_title = !!( $title_is_shown || $title && $self->is_seen( $title, $self->html_in($title) ) );
        my $html = $self->html_of( $document->tree );
        my $text = $title && $self->text_in($title);
        return {
            title      => defined $text && $text =~ $SEEN ? $text : undef,
            title_html => defined $title_html ? Mojo::ByteStream->new($title_html) : undef,
            html       => Mojo::ByteStream->new($html),
        };
    }

    # render( $document, \%with ) -> { title => $text, title_html => $bytestream, html => $bytestream }.
    # The first two are undef when the page has no title, or one that shows nothing.
    # The tree of a page with mistakes is not safe to show, so that dies.
    sub render ( $class, $document, $with = {} ) {
        my ($mistake) = @{ $document->errors };
        croak "A page with a mistake cannot be shown: $mistake->{message} (line $mistake->{line})" if $mistake;
        return $class->new(%$with)->write($document);
    }
}

1;
