# ABOUTME: Turns the HTML of a page into what the Claude connector gives of it: text in lines, the fields of its forms, and names.
# ABOUTME: HTML goes in and a structure comes out: it knows nothing of the web, of a run or of the database.
use 5.42.0;
use warnings;

package Registry::MCP::PageText;

use List::Util   qw(any first uniq);
use Scalar::Util qw(refaddr);
use Mojo::DOM;
use Registry::MCP::Stops;

# The text has marks of its own: "#" before a heading, "- " before a list item,
# "|" around the cells of a row, and "[hidden: ...]" for what is private. In words
# from the page a backslash stands before each "|", "[" and "\", and before a "#"
# or "- " that starts a line, so nothing that a person typed can look like one.
my $PRIVATE  = q{[hidden: a person's details]};
my $TOO_DEEP = 'This page cannot be read here, because its elements are nested too deeply.';

# Mojo::DOM makes elements below level 512 siblings of the one around them, and
# their end tags then close what is further out. What is private would get out so.
my $MAX_DEPTH = 500;
my $MAX_PART  = 20_000;    # characters

# Characters that show nothing, which could carry words that no person sees, or
# hide that a "#" starts the line. Emoji and some scripts need the three left here.
my $JOINER = qr/[\x{200c}\x{200d}\x{fe0f}]/;
my $STARTS = qr/$JOINER*+(?:#|-$JOINER*+(?:\s|\z))/;    # words that would look like a heading or an item
my $UNSEEN = qr/(?!$JOINER)[\p{Default_Ignorable_Code_Point}\p{Cf}]|(?!\s)\p{Cc}/;

my %INERT   = map { $_ => 1 } qw( script style template svg noscript datalist );
my %CONTROL = map { $_ => 1 } qw( input select textarea button );
my %BLOCK   = map { $_ => 1 } qw(
    address article aside blockquote body br caption dd details dialog div dl dt fieldset figcaption figure footer
    form header hr html label legend li main ol p pre section summary table tbody tfoot thead ul
);
my $TIME    = qr/\A(?:[01][0-9]|2[0-3]):[0-5][0-9](?::[0-5][0-9](?:\.[0-9]{1,3})?)?\z/;
my %TYPE = ( ( map { $_ => $_ } qw( number date time email ) ), range => 'number', 'datetime-local' => 'datetime' );    # every other is text

sub read ( $class, $html, $opt ) {
    my $dom  = Mojo::DOM->new( $html // '' );    # holds the tree, whose own links up are weak
    my $page = {
        gone    => {},    # what is not read at all, by address: the line that stands for it, or ''
        dropped => {},    # labels and legends, which say nothing without their control
        id      => {}, label => {}, forms => [], controls => [], panels => [],
    };
    my $from = _take_out_private( $page, $dom->tree )
        // return { text => $TOO_DEEP, map { $_ => [] } qw( forms filters panels follow_ups ) };
    _collect( $page, $from, {} );
    for my $control ( @{ $page->{controls} } ) {
        my $form = delete $control->{form};    # each would keep the other in memory
        push @{ $form->{controls} }, $control if $form;

        # Of the radios with one name a browser leaves the last ticked, whatever else is said of it.
        if ( $form && $control->{kind} eq 'radio' && $control->{is_checked} && length( $control->{attr}{name} // '' ) ) {
            my $last = \$form->{checked}{ $control->{attr}{name} };
            $$last->{is_checked} = 0 if $$last;
            $$last = $control;
        }
        $page->{dropped}{ refaddr $_ } = 1 for _labels( $page, $control );
    }

    my %own = map { $_ => _path( $opt->{$_} ) } qw( action own_path );
    my ( @forms, @steps, @filters, @follow_ups, %followed );
    for my $form ( @{ $page->{forms} } ) {
        my $path = _path( $form->{attr}{action} );
        next unless length $path;    # a script sends it
        if ( lc( $form->{attr}{method} // '' ) ne 'post' ) {
            push @filters, @{ _fields( $page, $form )->{fields} } if $path eq $own{own_path};
        }
        elsif ( $path eq $own{action} ) {
            push @forms, _is_for_browser($form) ? { browser_only => 1 } : _fields( $page, $form );
            push @steps, [ $form, $forms[-1] ];
        }
        elsif ( $path =~ m{/callcc/([\w-]+)\z}a ) { push @forms, { starts => $1 } }
        elsif ( $path =~ m{\A/([\w-]+)\z}a ) {
            my %start = ( workflow => $1, label => _button_text( $page, $form ) );
            push @follow_ups, \%start unless $followed{ join ' ', @start{qw( workflow label )} }++;
        }
    }
    _name_options( $page, @steps ) if @steps > 1;

    # What sends the only form for the step. Of several each has it in its name, and a button with a name is a field.
    my $button = @steps == 1 && !$steps[0][1]{buttons} ? _button_text( $page, $steps[0][0] ) : '';

    return {
        text       => join( "\n", _lines( $page, $from ) ),
        forms      => \@forms,
        filters    => \@filters,
        panels     => $page->{panels},
        follow_ups => \@follow_ups,
        length $button ? ( button => $button ) : (),
    };
}

# Part $n of $text, and how many there are. Without $n it is the first, and the
# text of a part that is not there is undef. Parts are cut between lines, and a
# line that is longer than a part at a space, or where it must be.
sub part ( $class, $text, $n = undef ) {
    $n //= 1;
    my ( $at, $length, $in_line, @parts ) = ( 0, length $text, 0 );
    while ( $at < $length || !@parts ) {
        # What was typed inside a line may not start a heading or an item now.
        my $mark  = $in_line && substr( $text, $at, $MAX_PART ) =~ /\A$STARTS/ ? '\\' : '';
        my $most  = $MAX_PART - length $mark;
        my $piece = substr $text, $at, $most + 1;
        my $cut   = length $piece;
        my $skip  = 0;
        if ( $cut > $most ) {
            $cut     = rindex $piece, "\n";
            $in_line = $cut < 0;
            $cut     = rindex $piece, ' ' if $in_line;
            $skip    = $cut > 0;
            if ( !$skip ) {
                $cut = $most;
                $cut-- if substr( $piece, 0, $cut ) =~ /(?<!\\)(?:\\\\)*\\\z/;    # a mark keeps its backslash
            }
        }
        push @parts, $mark . substr $piece, 0, $cut;
        $at += $cut + $skip;
    }
    my $is_there = $n =~ /\A[1-9][0-9]*\z/a && $n <= @parts;
    return { text => $is_there ? $parts[ $n - 1 ] : undef, part => $n, parts => scalar @parts };
}

# An element of Mojo::DOM's tree is [ 'tag', name, attributes, parent, children ... ],
# the root [ 'root', children ... ], and a text [ 'text', characters, parent ].
sub _children ($node) { return @$node[ ( $node->[0] eq 'root' ? 1 : 4 ) .. $#$node ] }

sub _words ($value) { return split ' ', $value // '' }

sub _path ($address) { return ( $address // '' ) =~ s/[?#].*//sr }

# Whether an element and all that is in it is left out of the text.
sub _is_hidden ( $tag, $attr ) {
    return $tag eq 'nav' || exists $attr->{hidden} || any { $_ eq 'hidden' } _words( $attr->{class} );
}

sub _loads_itself ($attr) { return ( $attr->{'hx-trigger'} // '' ) =~ /(?:\A|,)\s*load(?=[\s,\[]|\z)/ }

# Marks every private element before anything else is read. Returns the element to
# read, or undef when elements are nested so deeply that one could get out of it.
# This is the second line: a template writes no private words for the connector at
# all, and an empty element in their place. The parser does not hold everything in
# the element that it seems to stand in, such as a <div> in a <p>.
sub _take_out_private ( $page, $root ) {
    my ( %found, $too_deep );
    my $walk = sub ( $walk, $node, $depth, $is_private, $form, $select ) {
        no warnings 'recursion';
        return if $too_deep ||= $depth > $MAX_DEPTH;
        for my $child ( grep { $_->[0] eq 'tag' } _children($node) ) {
            my $is_in_private = $is_private;
            if ( !$is_private && exists $child->[2]{'data-private'} ) {
                $page->{gone}{ refaddr( $select // $child ) } = $PRIVATE;    # without one of its options it would show another as chosen
                $page->{withheld}{ refaddr $form } = 1 if $form;
                $is_in_private = 1;
            }
            $found{ $child->[1] } //= $child
                if !$is_private && ( $child->[1] eq 'main' || $child->[1] eq 'body' );
            $walk->( $walk, $child, $depth + 1, $is_in_private, $child->[1] eq 'form' ? $child : $form, $child->[1] eq 'select' ? $child : $select );
        }
    };
    $walk->( $walk, $root, 0, 0, undef, undef );
    return undef if $too_deep;

    # The element may be private itself, so it is read as the child of another.
    my $from = $found{main} // $found{body} // return $root;
    return [ 'root', $from ];
}

# Finds the forms, controls, labels and panels, in the order of the page. $in says
# what is around an element: its form, group, label, box, and whether it is unseen.
sub _collect ( $page, $node, $in ) {
    no warnings 'recursion';
    for my $child ( grep { $_->[0] eq 'tag' } _children($node) ) {
        my ( undef, $tag, $attr ) = @$child;
        next if $INERT{$tag} || exists $page->{gone}{ refaddr $child };

        my %in = %$in;
        $in{is_unseen} ||= _is_hidden( $tag, $attr );
        if ( _loads_itself($attr) ) {
            $page->{gone}{ refaddr $child } = '';
            next if $in{is_unseen};
            my ($slug) = ( $attr->{'hx-get'} // '' ) =~ m{\A/([\w-]+)(?:[?#]|\z)}a;
            push @{ $page->{panels} }, {
                name => $page->{heading} ? _plain( $page, $page->{heading} ) : '',
                Registry::MCP::Stops->is_page($slug) ? ( page => $slug ) : (),
            };
            next;
        }

        $page->{id}{ $attr->{id} } //= $child if length( $attr->{id} // '' );
        $page->{heading} = $child if $tag =~ /\Ah[1-6]\z/ && !$in{is_unseen};
        $in{box} = $child if $tag eq 'li' || $tag eq 'tr' || $tag eq 'article';
        if ( $tag eq 'label' ) {
            $in{label} = $child;
            push @{ $page->{label}{ $attr->{for} } }, $child if length( $attr->{for} // '' );
        }
        elsif ( $tag eq 'fieldset' || ( $attr->{role} // '' ) =~ /\A(?:radio)?group\z/ ) {
            $in{group} = { node => $child, is_disabled => $in{is_disabled}, attr => $attr, around => $in{group}, depth => 1 + ( $in{group} ? $in{group}{depth} : 0 ) };
            $in{is_disabled} ||= $tag eq 'fieldset' && exists $attr->{disabled};
        }
        elsif ( $tag eq 'legend' && $in{group} && !$in{group}{legend} ) {
            $in{group}{legend} = $child;
            $in{is_disabled} = $in{group}{is_disabled} if $in{group}{node} == $node;    # a fieldset does not disable its own
        }
        elsif ( $tag eq 'form' ) {
            push @{ $page->{forms} }, $in{form} = { node => $child, attr => $attr, box => $in{box}, controls => [] };
            $page->{form_id}{ $attr->{id} } //= $in{form} if length( $attr->{id} // '' );
        }

        if ( $CONTROL{$tag} ) { push @{ $page->{controls} }, _control( $page, $child, \%in ) }
        else                  { _collect( $page, $child, \%in ) }
    }

    # A form that a control names may come after it, so this waits for the whole page.
    if ( !%$in ) {
        $_->{form} = $page->{form_id}{ $_->{attr}{form} } for grep { defined $_->{attr}{form} } @{ $page->{controls} };
    }
    return;
}

sub _control ( $page, $node, $in ) {
    my ( undef, $tag, $attr ) = @$node;
    my $type = lc( $attr->{type} // '' );
    my $kind
        = $type eq 'button' || $type eq 'reset'            ? 'none'
        : $tag ne 'input'                                  ? $tag
        : $type eq 'submit' || $type eq 'image'            ? 'button'
        : $type =~ /\A(?:hidden|file|radio|checkbox)\z/ ? $type
        :                                                    'text';
    return {
        node => $node, attr => $attr, kind => $kind, type => $TYPE{$type} // 'text',
        heading     => $page->{heading},
        is_checked  => ( $kind eq 'radio' || $kind eq 'checkbox' ) && exists $attr->{checked},
        is_disabled => $in->{is_disabled} || exists $attr->{disabled},
        %$in{qw( form group label is_unseen )},
    };
}

sub _is_for_browser ($form) { return any { $_->{kind} eq 'file' } @{ $form->{controls} } }

# What a form holds, as { fields, hidden }, with the names of the fields that are buttons, and of those that take several
# lines, where there are any: a field itself is given to Claude and does not say so. What the person cannot see or change is
# sent as it is: it is among the hidden, by name and value, and is no field. A form
# that held something private is withheld: submitted without it, it could lose what
# is stored.
sub _fields ( $page, $form ) {
    my ( @groups, %group, @hidden );
    for my $control ( grep { !$_->{is_disabled} && length( $_->{attr}{name} // '' ) } @{ $form->{controls} } ) {
        my ( $name, $kind ) = ( $control->{attr}{name}, $control->{kind} );
        next if $kind eq 'none';
        if ( $kind eq 'hidden' || $control->{is_unseen} || ( $kind =~ /\A(?:text|textarea)\z/ && exists $control->{attr}{readonly} ) ) {
            push @hidden, map { { name => $name, value => $_ } } _sent( $page, $control );
        }
        elsif ( $kind =~ /\A(?:radio|checkbox|button)\z/ ) {
            push @groups, $group{$kind}{$name} = [] unless $group{$kind}{$name};
            push @{ $group{$kind}{$name} }, $control;
        }
        else { push @groups, [$control] }
    }
    my $has_plain_button = any { $_->{kind} eq 'button' && !$_->{is_disabled} && !length( $_->{attr}{name} // '' ) } @{ $form->{controls} };
    my @fields = map { _field( $page, $_, $has_plain_button ) } @groups;

    # "Seats" of one place and "Seats" of the next: each takes the legend around it.
    my %alike;
    $alike{ $_->{label} // '' }++ for @fields;
    for my $i ( 0 .. $#fields ) {
        my $label  = $fields[$i]{label} // next;
        my $group  = $groups[$i][0]{group};
        my $legend = _group_label( $page, $group );
        # The legend of radio buttons is their label, so it is the group around that tells them from the next.
        $legend = _group_label( $page, $group = $group->{around} ) while $group && defined $legend && $legend eq $label;
        $fields[$i]{label} = "$legend: $label" if $alike{$label} > 1 && defined $legend && $legend ne $label;
    }
    my $names_of = sub ( $key, $kind ) {
        my @names = uniq map { $_->[0]{attr}{name} } grep { $_->[0]{kind} eq $kind } @groups;
        return @names ? ( $key => \@names ) : ();
    };
    return {
        fields => \@fields, hidden => \@hidden, $names_of->( buttons => 'button' ), $names_of->( multiline => 'textarea' ),
        $page->{withheld}{ refaddr $form->{node} } ? ( withheld => 1 ) : (),
    };
}

# One field, of one control or of several radios, checkboxes or buttons with one name.
sub _field ( $page, $controls, $has_plain_button ) {
    my @sent    = map { _sent( $page, $_ ) } @$controls;
    my $control = $controls->[0];
    my $attr    = $control->{attr};
    my $kind    = $control->{kind};
    my %field   = ( name => $attr->{name}, required => ( any { exists $_->{attr}{required} } @$controls ) ? 1 : 0 );

    if ( $kind eq 'select' ) {
        my $options = _options( $page, $control->{node} );
        $field{choices} = [ map { { value => $_->{value}, label => $_->{label} } } grep { !$_->{is_disabled} } @$options ];
        @field{qw( type value )} = exists $attr->{multiple} ? ( 'choices', \@sent ) : ( 'choice', $sent[0] );
    }
    elsif ( $kind eq 'text' || $kind eq 'textarea' ) {
        @field{qw( type value )} = ( $control->{type}, $sent[0] );
        $field{type} = 'text' if $kind eq 'textarea';
    }
    else {
        $field{choices} = [ map { {
            value => _value($_), label => _label( $page, $_ ) // _value($_),
            $kind eq 'button' && exists $_->{attr}{formnovalidate} ? ( skips_required => 1 ) : (),    # it sends the form as it is
        } } @$controls ];
        @field{qw( type value )} = $kind eq 'checkbox' ? ( 'choices', \@sent ) : ( 'choice', $sent[-1] );
        $field{required} = $has_plain_button ? 0 : 1 if $kind eq 'button';
        @field{qw( type value )} = ( 'yes_no', $sent[0] )
            if $kind eq 'checkbox' && @$controls == 1 && _value($control) =~ /\A(?:1|on|yes)\z/;
    }

    my $is_group = $kind eq 'radio' || ( $kind eq 'checkbox' && $field{type} ne 'yes_no' ) || ( $kind eq 'button' && @$controls > 1 );
    $field{label} = $is_group ? _question( $page, $controls ) : _label( $page, $control );
    $field{$_} = $attr->{$_} for grep { defined $attr->{$_} } qw( min max );
    my $described = first { defined } map { $_->{attr}{'aria-describedby'} } @$controls;
    my $help      = _named( $page, $described );
    $field{help} = $help if defined $help;
    return \%field;
}

# The value of a radio, checkbox or button, whether or not it is sent.
sub _value ($control) {
    my $attr = $control->{attr};
    return exists $attr->{value} ? $attr->{value} // '' : $control->{kind} eq 'button' ? '' : 'on';
}

# The values that a browser would send for a control as the page has it. That of a
# button depends on which is pressed, so there is none.
sub _sent ( $page, $control ) {
    my ( $kind, $attr ) = @$control{qw( kind attr )};
    return () if $kind eq 'button';
    return $control->{is_checked} ? _value($control) : () if $kind eq 'radio' || $kind eq 'checkbox';
    return join( '', map { $_->[1] } grep { $_->[0] eq 'text' } _children( $control->{node} ) ) =~ s/\A\r?\n//r if $kind eq 'textarea';
    return _kept( lc( $attr->{type} // '' ), ( $attr->{value} // '' ) =~ s/[\r\n]+//gr ) if $kind eq 'text';
    return $attr->{value} // '' if $kind ne 'select';

    my $options = _options( $page, $control->{node} );
    my @chosen  = grep { $_->{is_chosen} } @$options;
    if ( !exists $attr->{multiple} ) {
        my $is_list = ( $attr->{size} // '' ) =~ /\A\s*([0-9]+)/ && $1 > 1;
        @chosen = @chosen ? $chosen[-1] : $is_list ? () : first { !$_->{is_disabled} } @$options;
    }
    return map { $_->{value} } grep { defined && !$_->{is_disabled} } @chosen;
}

# What a browser keeps of the value of an input: it empties a number, a date or a time that is written in another way
# than those inputs write it, and does not say so. No page of Registry has a range, a colour, a month or a week.
sub _kept ( $type, $value ) {
    return $value =~ s/\A[ \t\f]+|[ \t\f]+\z//gr if $type eq 'email' || $type eq 'url';
    return $value =~ /\A-?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)(?:[eE][-+]?[0-9]+)?\z/ && abs $value < 9**9**9 ? $value : '' if $type eq 'number';
    return _is_date($value) ? $value : '' if $type eq 'date';
    return $value =~ $TIME ? $value : '' if $type eq 'time';
    return $value if $type ne 'datetime-local';

    my ( $date, $time ) = split /[T ]/, $value, 2;
    return _is_date($date) && ( $time // '' ) =~ $TIME ? "${date}T" . $time =~ s/(\.[0-9]*?)0+\z/$1 eq '.' ? '' : $1/er =~ s/\A(.{5}):00\z/$1/r : '';
}

sub _is_date ($text) {
    my ( $year, $month, $day ) = ( $text // '' ) =~ /\A([0-9]{4,6})-([0-9]{2})-([0-9]{2})\z/ or return 0;
    return 0 if $year < 1 || $month < 1 || $month > 12 || $day < 1;
    my $is_leap = $year % 4 == 0 && ( $year % 100 != 0 || $year % 400 == 0 );
    return $day <= ( 31, $is_leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 )[ $month - 1 ];
}

sub _options ( $page, $node, $is_disabled = 0 ) {
    my @options;
    for my $child ( grep { $_->[0] eq 'tag' } _children($node) ) {
        my $attr = $child->[2];
        my $off  = $is_disabled || exists $attr->{disabled};
        if ( $child->[1] eq 'optgroup' ) { push @options, @{ _options( $page, $child, $off ) } }
        elsif ( $child->[1] eq 'option' ) {
            my $text = _plain( $page, $child );
            push @options, {
                value => exists $attr->{value} ? $attr->{value} // '' : $text,
                label => length( $attr->{label} // '' ) ? _clean( $attr->{label} ) : $text,
                is_chosen => exists $attr->{selected}, is_disabled => $off,
            };
        }
    }
    return \@options;
}

# The <label> elements of a control: those that name it, and the one around it.
sub _labels ( $page, $control ) {
    my $id       = $control->{attr}{id} // '';
    my $is_first = length $id && $page->{id}{$id} == $control->{node};    # of the elements with this id
    my $around   = $control->{label};
    return (
        $is_first                             ? @{ $page->{label}{$id} // [] } : (),
        $around && !defined $around->[2]{for} ? $around                         : (),
    );
}

# What a control is called: by its labels, else by the name that ARIA gives it.
sub _label ( $page, $control ) {
    my $text = join ' ', grep { length } map { _plain( $page, $_ ) } _labels( $page, $control );
    $text = _button_words( $page, $control ) if $control->{kind} eq 'button' && !length $text;
    return length $text ? $text : _aria_label( $page, $control->{attr} );
}

sub _aria_label ( $page, $attr ) {
    return _clean( $attr->{'aria-label'} ) if ( $attr->{'aria-label'} // '' ) =~ /\S/;
    return _named( $page, $attr->{'aria-labelledby'} );
}

# The text of the elements that these ids name, or undef.
sub _named ( $page, $ids ) {
    my $text = join ' ', grep { length } map { _plain( $page, $_ ) } grep { defined } map { $page->{id}{$_} } _words($ids);
    return length $text ? $text : undef;
}

# What a group of controls asks: the legend of the group around all of them, else
# the heading before the first.
sub _question ( $page, $controls ) {
    my ( $group, @others ) = map { $_->{group} } @$controls;
    for my $other (@others) {
        while ( $group && ( !$other || $other != $group ) ) {
            if   ( $other && $other->{depth} > $group->{depth} ) { $other = $other->{around} }
            else                                                 { $group = $group->{around} }
        }
    }
    my $label = _group_label( $page, $group );
    if ( defined $label ) {
        $page->{dropped}{ refaddr $group->{legend} } = 1 if $group->{legend};
        return $label;
    }
    my $heading = $controls->[0]{heading};
    return $heading ? _plain( $page, $heading ) : undef;
}

sub _group_label ( $page, $group ) {
    return undef unless $group;
    my $legend = $group->{legend} ? _plain( $page, $group->{legend} ) : '';
    return length $legend ? $legend : _aria_label( $page, $group->{attr} );
}

sub _button_words ( $page, $button ) {
    return $button->{node}[1] eq 'input' ? _clean( $button->{attr}{value} // '' ) : _plain( $page, $button->{node} );
}

# The text of the button that sends a form, which is its first.
sub _button_text ( $page, $form ) {
    my $button = first { $_->{kind} eq 'button' } @{ $form->{controls} };
    return $button ? _label( $page, $button ) // '' : '';
}

# Gives each form for the step the name of what it stands in and of its button.
sub _name_options ( $page, @steps ) {
    my ( %count, %is_taken );
    for my $step (@steps) {
        my ( $form, $given ) = @$step;
        my $box  = $form->{box};
        my $name = join ': ', grep { length } $box ? _first_line( $page, $box ) : (), _button_text( $page, $form );
        my $option = $name;
        $option = $name . ' (' . ++$count{$name} . ')' while $is_taken{$option};
        $count{$name} ||= 1;
        $is_taken{$option} = 1;
        $given->{option} = $option;
    }
    return;
}

# Characters without what nobody sees, and as one line.
sub _clean ($text) {
    return $text =~ s/$UNSEEN//gr =~ s/\s+/ /gr =~ s/\A //r =~ s/ \z//r;
}

# The text inside an element as one line. It is for a value of its own, such as a
# label, so it has no backslashes. The same element may name many controls.
sub _plain ( $page, $node ) {
    return $page->{plain}{ refaddr $node } //= do {
        my $out = { page => $page, buffer => '', is_plain => 1, is_flat => 1 };
        _write( $out, $node );
        _clean( $out->{buffer} );
    };
}

# The first line of the text of an element; of a row, its first cell that has one.
sub _first_line ( $page, $node ) {
    return $page->{first}{ refaddr $node } //= do {
        my $out = { page => $page, buffer => '', lines => [], is_plain => 1, is_first => 1 };
        if   ( $node->[1] eq 'tr' ) { _write_row( $out, $node ) }
        else                        { _write( $out, $node ); _end_line($out) }
        $out->{lines}[0] // '';
    };
}

sub _lines ( $page, $node ) {
    my $out = { page => $page, buffer => '', lines => [] };
    _write( $out, $node );
    _end_line($out);
    return @{ $out->{lines} };
}

# Ends the line that is being written, if there is one, with its mark before it.
sub _end_line ($out) {
    if ( $out->{is_flat} ) { $out->{buffer} .= ' '; return }
    my $text = _clean( delete $out->{buffer} );
    $out->{buffer} = '';
    return unless length $text;
    if ( !$out->{is_plain} ) {
        $text =~ s/\A(?:$JOINER| )+//;
        return unless length $text;
        $text = "\\$text" if $text =~ /\A$STARTS/;
        $text = ( delete $out->{mark} // '' ) . $text;
    }
    push @{ $out->{lines} }, $text;
    return;
}

# Writes what is inside an element. For a first line it stops when there is one.
sub _write ( $out, $node ) {
    no warnings 'recursion';
    my $page = $out->{page};
    for my $child ( _children($node) ) {
        return if $out->{is_first} && @{ $out->{lines} };
        if ( $child->[0] eq 'text' ) {
            $out->{buffer} .= $out->{is_plain} ? $child->[1] : $child->[1] =~ s/([\\|\[])/\\$1/gr;
            next;
        }
        next if $child->[0] ne 'tag';

        my ( undef, $tag, $attr ) = @$child;
        my $line = $page->{gone}{ refaddr $child };
        if ( defined $line ) {
            next unless length $line;
            _end_line($out);
            if   ( $out->{lines} ) { push @{ $out->{lines} }, $line }
            else                   { $out->{buffer} .= "$line " }
            next;
        }
        next if $INERT{$tag} || $CONTROL{$tag} || _is_hidden( $tag, $attr );
        next if $page->{dropped}{ refaddr $child };

        if ( $tag eq 'tr' && !$out->{is_flat} ) {
            _end_line($out);
            _write_row( $out, $child );
        }
        elsif ( $tag eq 'td' || $tag eq 'th' || $tag eq 'tr' || $tag =~ /\Ah[1-6]\z/ || $BLOCK{$tag} ) {
            _end_line($out);
            my $mark = $tag eq 'li' ? '- ' : $tag =~ /\Ah([1-6])\z/ ? '#' x $1 . ' ' : undef;
            $out->{mark} = $mark if defined $mark;
            _write( $out, $child );
            _end_line($out);
            delete $out->{mark} if defined $mark;
        }
        elsif ( $out->{is_plain} && $out->{is_flat} && ( $tag eq 'small' || ( $attr->{class} // '' ) =~ /(?<!\S)item-meta(?!\S)/ ) ) {
            # What a choice says of itself stands under its name on the screen, and after a dash in a label.
            my $said = { %$out, buffer => '' };
            _write( $said, $child );
            $out->{buffer} .= ' - ' if $out->{buffer} =~ /\S/ && $said->{buffer} =~ /\S/;
            $out->{buffer} .= $said->{buffer};
        }
        else { _write( $out, $child ) }
    }
    return;
}

# Writes a table row as one line, each cell as one line inside it.
sub _write_row ( $out, $row ) {
    my @cells;
    for my $cell ( grep { $_->[0] eq 'tag' } _children($row) ) {
        my $in_cell = { page => $out->{page}, buffer => '', is_flat => 1, is_plain => $out->{is_plain} };
        _write( $in_cell, [ 'root', $cell ] );
        my $text = _clean( $in_cell->{buffer} );
        if ( $out->{is_first} ) {
            next unless length $text;
            push @{ $out->{lines} }, $text;
            return;
        }
        push @cells, $text if length $text || $cell->[1] eq 'td' || $cell->[1] eq 'th';
    }
    push @{ $out->{lines} }, '| ' . join( ' | ', @cells ) . ' |' if any { length } @cells;
    return;
}

1;
