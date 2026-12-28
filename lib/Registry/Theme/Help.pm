# ABOUTME: What a page may use, in words for a tenant's admin, each with an example to copy into the page.
# ABOUTME: Reads it all from the page's contract and its shipped text, and asks no database: the caller gives the tenant's records.
use 5.42.0;

package Registry::Theme::Help;

use Carp       qw(croak);
use List::Util qw(first uniq);
use Registry::PageFormat;
use Registry::PageFormat::Check;
use Registry::PageFormat::Kinds qw($SEEN);
use Registry::PageReader;
use Registry::Theme;

my $FENCE = '```';

# What is said of every value.
my $NOTE = 'Use it in headings and sentences, not inside a form.';

# Whether a page may name a record by this short name at all. It takes no time, so that a tenant with thousands that none
# can does not wait while each is tried. Those that pass may still need quotes.
my $LONGEST = 200;
my sub may_be_written ($slug) { return length $slug <= $LONGEST && $slug =~ $SEEN && $slug !~ /\{\{|\v/ }

# How to write, with an example of each to copy, which t/unit/theme-help.t reads as the page is read.
my @WRITING = (
    { name => 'A paragraph', describe => 'Leave an empty line between two paragraphs. Lines without one run together.', example => "Welcome to our classes!\n\nWe open in May." },
    { name => 'A heading', describe => 'One # and a space make the main heading. Use one. Two make a smaller heading.', example => "# Spring classes\n\n## What to bring" },
    { name => 'A list', describe => 'Begin each line with - and a space.', example => "- an apron\n- a snack" },
    { name => 'Bold words', describe => 'Put two stars before the words and two after them.', example => 'Wear clothes that can get **messy**.' },
    { name => 'A link', describe => 'Put the words to press in [ ] and the address right after them in ( ). An address that is typed alone is no link.', example => '[See our map](https://example.com/map)' },
    { name => 'A link to write to you', describe => 'The same, with mailto: before the mail address.', example => '[Write to us](mailto:hello@example.com)' },
);

# writing() -> the list of these, each { name, describe, example }. The same for every page.
sub writing ($class) { return [ map { {%$_} } @WRITING ] }

# An id in words: time_zone is Time zone.
my sub in_words ($id) { return ucfirst trim( $id =~ tr/_-/  /r ) }

# The line that gives this option this value, or undef when no page can. The page format says which: what it reads must be
# the very same text. A value goes in quotes only when it is not read without them.
my sub option_line ( $option, $about, $value ) {
    my %takes = %$about{ grep { exists $about->{$_} } qw(type choices) };
    for my $written ( $value, '"' . $value =~ s/(["\\])/\\$1/gr . '"' ) {
        my $line     = "$option $written";
        my $document = Registry::PageFormat->parse("$FENCE example\n$line\n$FENCE\n");
        my $errors   = Registry::PageFormat::Check->check( $document, { components => { example => { options => { $option => \%takes } } } } );
        next if @$errors;
        my ($component) = $document->nodes('component');
        my ($read)      = @{ $component->{options} };
        return $line if $read && $read->{text} eq $value;
    }
    return undef;
}

# typed($slug) -> this short name as it must be typed after an option, or undef when no page can name it. Nearly all are
# plain words, which are not tried, because a tenant may have thousands.
sub typed ( $class, $slug ) {
    return $slug if $slug =~ /\A[a-z0-9][a-z0-9_-]{0,99}\z/;
    my $line = may_be_written($slug) ? option_line( 'name', { type => 'record' }, $slug ) : undef;
    return defined $line ? $line =~ s/\Aname //r : undef;
}

my sub such_as ($about) { return $Registry::PageFormat::Check::OPTION_TYPES{ $about->{type} // 'text' }{such_as} // $about->{choices}[0] }

# The line to add to a block for this option, or undef when there is none: a record that the tenant does not have would
# pass the check, and then the page could not be saved.
my sub option_example ( $option, $about, $records ) {
    my $type   = $about->{type} // 'text';
    my @values =
          $type eq 'record' ? grep { may_be_written($_) } map { $_->{slug} } @{ $records->{ $about->{of} } // [] }
        : $type eq 'one_of' ? @{ $about->{choices} }
        :                     such_as($about);
    for my $value (@values) {
        my $line = option_line( $option, $about, $value );
        return $line if defined $line;
    }
    return undef;
}

# What is said under the example of an option that names a record, by the kind of the record, when a page can name another.
my %OTHERS = ( location => 'Your other places are listed below.' );
my sub others_note ( $about, $records ) {
    my $note   = $OTHERS{ $about->{of} // '' } // return undef;
    my $can_be = 0;
    for my $record ( @{ $records->{ $about->{of} } // [] } ) {
        return $note if defined __PACKAGE__->typed( $record->{slug} ) && ++$can_be > 1;
    }
    return undef;
}

# What the help says of a component. Its block has only the options that it must have: any other may narrow what the
# component shows, down to nothing, and whoever copies the block would not know why.
my sub component_help ( $component, $about, $records ) {
    my $takes   = $about->{options};
    my @options = map {
        my $note = others_note( $takes->{$_}, $records );
        {
            name     => $_,
            describe => $takes->{$_}{describe},
            example  => option_example( $_, $takes->{$_}, $records ),
            required => $takes->{$_}{required} ? 1 : 0,
            defined $note ? ( note => $note ) : (),
        }
    } sort keys %$takes;
    my @lines = map { $_->{example} // "$_->{name} " . such_as( $takes->{ $_->{name} } ) } grep { $_->{required} } @options;
    return {
        name     => $component->name,
        describe => $component->describe,
        example  => join( "\n", "$FENCE " . $component->name, @lines, $FENCE ),
        required => $about->{required} ? 1 : 0,
        options  => \@options,
    };
}

# The line of the shipped page that holds this field, or undef when it cannot stand in a form as it is: a field in JSON has
# no line of its own.
my sub shipped_line ( $lines, $field ) {
    my $line     = trim( $lines->[ $field->{line} - 1 ] =~ s/\A[\s>]+//r );    # a form may stand in a list or a quote
    my $document = Registry::PageFormat->parse("$FENCE form example\n$line\n$FENCE\n");
    my ($form)   = $document->nodes('form');
    my ($read)   = $form ? @{ $form->{fields} } : ();
    return $read && $read->{id} eq $field->{id} ? $line : undef;
}

# A select with this list: the shipped page's own, or one made for the field that is most likely free for it. That is the
# field that shows the list there in another way, then one that the page leaves out.
my sub list_example ( $list, $shipped, @fields ) {
    my $node_of  = sub ($entry) { return ( $shipped->{ $entry->{form} } // {} )->{ $entry->{name} } };
    my @has_list = grep { ( ( $node_of->($_) // {} )->{list} // '' ) eq $list } @fields;
    my $select   = first { $node_of->($_)->{kind} eq 'select' && defined $node_of->($_)->{example} } @has_list;
    return $select->{example} if $select;

    my @left_out = grep { !$node_of->($_) } @fields;
    my $entry    = first {defined} @has_list, ( grep { $shipped->{ $_->{form} } } @left_out ), @left_out, @fields;
    my $id       = $entry ? $entry->{name} : $list;
    return qq(select $id \@$list label="@{[ in_words($id) ]}");
}

# of( $theme, $page_name, \%records ) -> { values, lists, fields, components }, each a list in the order of names, of
# { name, describe, example, required }. An entry of values has note too, which says where it cannot stand; one of fields
# has form, the id of its form; and one of components has options, a list of the same four, where example is the line to
# add to the block, or undef when the tenant has no record to name, and which has a note when it names a place and there
# are others. \%records is what the tenant
# has, in the order in which it is offered: { location => [ { name, slug }, ... ], 'program-type' => [ ... ] }.
sub of ( $class, $theme, $page_name, $records = {} ) {
    my $page = $theme->page($page_name) // croak 'The theme has no page called ' . ( $page_name // 'nothing' );
    my %is_kind = map { $_ => 1 } Registry::Theme->record_kinds;
    my ($unknown) = sort grep { !$is_kind{$_} } keys %$records;
    croak "There are no records of the kind $unknown: it can be @{[ sort keys %is_kind ]}" if defined $unknown;

    my $contract = $page->{contract};
    my $say      = $contract->{describe};
    my $forms    = $contract->{forms} // {};

    # The fields that the shipped page shows, by form and id, each with the line that shows it.
    my @lines = split /\n/, Registry::PageReader->with_lf( $theme->source($page_name) );
    my %shipped;
    for my $form ( $page->{document}->nodes('form') ) {
        $shipped{ $form->{id} } //= {};
        $shipped{ $form->{id} }{ $_->{id} } //= { %$_, example => shipped_line( \@lines, $_ ) } for @{ $form->{fields} };
    }

    my @fields;
    for my $form ( sort keys %$forms ) {
        my $takes = $forms->{$form}{fields} // {};
        my $shows = $shipped{$form}         // {};
        push @fields, map { {
            name     => $_,
            form     => $form,
            describe => $say->{fields}{$form}{$_},
            example  => ( $shows->{$_} // {} )->{example} // qq(text-input $_ "@{[ in_words($_) ]}"),
            required => $takes->{$_}{required} ? 1 : 0,
        } } keys %$takes;
    }
    @fields = sort { $a->{name} cmp $b->{name} || $a->{form} cmp $b->{form} } @fields;

    return {
        values => [ map { { name => $_, describe => $say->{values}{$_}, example => "{{$_}}", required => 0, note => $NOTE } } sort @{ $contract->{values} } ],
        lists  => [ map { { name => $_, describe => $say->{lists}{$_}, example => list_example( $_, \%shipped, @fields ), required => 0 } }
                sort { $a cmp $b } uniq @{ $contract->{lists} // [] } ],
        fields     => \@fields,
        components => [ map { component_help( $theme->component($_), $contract->{components}{$_}, $records ) } sort keys %{ $contract->{components} } ],
    };
}

1;
