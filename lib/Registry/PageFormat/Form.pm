# ABOUTME: Reads a form block: its id and the words of its button on the opening line, then one field on each line.
# ABOUTME: What was written becomes one list of fields first; every rule for a field is then checked over that list, here only.
use 5.42.0;

package Registry::PageFormat::Form;

use List::Util qw(any first);
use Registry::PageFormat::Kinds qw(%KINDS %TYPES $ID $HIDDEN $SEEN keys_of type_of cut wrong_word wrong_type unknown_key twice);
use Registry::PageFormat::Line;
use Registry::PageFormat::Nearest;
use Registry::PageFormat::Slips qw(as_written words_in);

my $MAX_FIELDS  = 100;
my $MAX_CHOICES = 200;

# How many mistakes of one line are told at once, when it holds many unknown keys.
my $MOST_TOLD = 8;

# What to say when something a field needs is not there.
my %MISSING = (
    label   => 'A field needs a label: add label="..." with the words to show beside it.',
    choices => 'This field needs choices: write them in brackets, as in [red blue], or name a list, as in @time_zones.',
    min     => 'A slider needs its lowest number: add one, as in min=1.',
    max     => 'A slider needs its highest number: add one, as in max=10.',
);

my %MESSAGE = (
    field_id => 'A field needs an id after its kind, as in text-input name "Name": letters, digits, - and _ with no quotes,'
        . ' starting with a letter, and 64 at most.',
    form_id => 'A form needs an id, as in form location "Continue": letters, digits, - and _ with no quotes,'
        . ' starting with a letter, and 64 at most.',
    button => 'After its id a form takes only the words of its button, as in form location "Continue",'
        . ' and button text cannot hold quotation marks.',
    value  => 'A form cannot hold a {{value}}: write the words out.',
    single => 'Use straight double quotes, as in "Name", in place of single quotes.',
    hidden => 'There is a character in this line that cannot be seen: delete the line and type it again.',
);

# A line in parts, as Line->read gives them, or undef and a message. This knows
# two mistakes that Line does not: its message for them would not help.
my sub read_line ($line) {

    # A string that never closes runs to the end, so that none is read twice.
    my $unquoted = $line =~ s/"[^"\\]*+(?:\\.[^"\\]*+)*+\\?(?:"|\z)//gsr;
    return ( undef, $MESSAGE{single} ) if $unquoted =~ /(?<![^\s\[=,])'/;

    my ( $parts, $message ) = Registry::PageFormat::Line->read($line);
    $message = $MESSAGE{hidden}
        if !$parts && $line =~ $HIDDEN && ( Registry::PageFormat::Line->read( $line =~ s/$HIDDEN//gr ) )[0];
    return ( $parts, $message );
}

# Whether any of these parts holds a {{.
my sub holds_value (@parts) {
    return any { /\{\{/ } map { $_->{text} // (), map { @$_{qw(value label)} } @{ $_->{items} // [] } } map { $_->{part} // $_ } @parts;
}

# The fields as they were written, one { line, kind, id, given, wrong, is_unsure }
# for each. given holds the parts by their keys, as Line gives them, and wrong
# a message for each mistake made in writing them. given is undef when the line
# cannot be read, or when what follows the kind and id cannot be placed.
# is_unsure says that something was misplaced, so that what seems to be missing
# may only be that.
my sub fields_in ( $text, $line ) {
    my @fields;
    for my $written ( split /\n/, $text ) {
        next if $written !~ $SEEN;
        my ( $kind, $id ) = split ' ', $written;
        my ( $parts, $message ) = read_line($written);
        my ( $given, $is_unsure, @wrong ) = ( undef, undef, $message // () );
        if ( $parts && holds_value(@$parts) ) {
            @wrong = $MESSAGE{value};
        }
        elsif ( $parts && $KINDS{$kind} && @$parts > 1 && $parts->[1]{is} eq 'word' ) {
            ( $given, $is_unsure, @wrong ) = Registry::PageFormat::Slips->new( kind => $kind, id => $id, parts => [ @$parts[ 2 .. $#$parts ] ] )->place;
        }
        push @fields, { line => $line, kind => $kind, id => $id, given => $given, is_unsure => $is_unsure, wrong => \@wrong };
    }
    continue { $line++ }
    return @fields;
}

# The choices of a field, or undef and a message.
my sub read_choices ($part) {
    my $items = $part->{items} // [];
    return ( undef, $MISSING{choices} ) if !@$items;
    return ( undef, "A list can hold $MAX_CHOICES choices at most: take some out." ) if @$items > $MAX_CHOICES;

    # Without a value, a choice could not be told from no answer.
    return ( undef, 'Each choice needs words to show and a value to save: fill in the empty one, or take it out.' )
        if any { $_->{label} !~ $SEEN || $_->{value} !~ $SEEN } @$items;

    my %times;
    my $twice = first { $times{ $_->{value} }++ } @$items;
    return ( undef, qq(The choice "@{[ cut( $twice->{value} ) ]}" is here twice: take one out.) ) if $twice;
    return $items;
}

# The value of a key, or undef and a message.
my sub read_value ( $key, $type, $part ) {
    my $text = $part->{text};
    return ( undef, $MISSING{label} ) if $key eq 'label' && defined $text && $text !~ $SEEN;

    if ( defined $text && $TYPES{$type}{is}->($text) ) {
        return $type eq 'yes_no' ? ( $text eq 'yes' ? 1 : 0 ) : $type eq 'choices' ? [$text] : $text;
    }

    # What is chosen at first has no labels of its own.
    my $items = $part->{items};
    return [ map { $_->{value} } @$items ] if $type eq 'choices' && $items && !grep { $_->{value} ne $_->{label} } @$items;

    # min=1, max=5
    my ($before_comma) = ( $text // '' ) =~ /\A(.+),\z/;
    return ( undef, qq(Put a space and no comma after "@{[ cut($before_comma) ]}".) )
        if defined $before_comma && $TYPES{$type}{is} && $TYPES{$type}{is}->($before_comma);
    return ( undef, wrong_word( $text // '', wrong_type( $key, $type ) ) );
}

# What is wrong between the values of a field, or nothing.
my sub check_together ( $answer, $values ) {
    my ( $min, $max, $default ) = @$values{qw(min max default)};
    my $is_above = sub ( $one, $other ) {
        return if !defined $one || !defined $other;
        return $answer eq 'number' ? $one > $other : $one gt $other;
    };
    return 'The min of this field is above its max: change one of them.' if $is_above->( $min, $max );
    return 'The default of this field is above its max: change one of them.' if $is_above->( $default, $max );
    return 'The default of this field is below its min: change one of them.' if $is_above->( $min, $default );

    if ( defined $min && defined $max && defined $values->{step} ) {

        # Decimals are not kept exactly, so 0.3 - 0.1 is a little less than 0.2.
        my $step = $values->{step};
        return 'The step of this field is larger than the distance from its min to its max: change one of them. A step is 1 when left out.'
            if $step - ( $max - $min ) > $step * 1e-9;
    }
    return 'The default of this field is longer than its maxlength allows: change one of them.'
        if defined $default && defined $values->{maxlength} && length $default > $values->{maxlength};

    return if !$values->{choices} || !defined $default;
    my %is_choice = map { $_->{value} => 1 } @{ $values->{choices} };
    my $other     = first { !$is_choice{$_} } ref $default ? @$default : $default;
    return if !defined $other;
    return wrong_word( $other, qq("@{[ cut($other) ]}" is not one of the choices: write the default as the choice is saved, which is the part before = if it has one.) );
}

# What a field holds, by key, and a message for each mistake in it.
my sub check_values ( $kind, $given, $is_unsure ) {
    my $about = $KINDS{$kind};
    my @takes = keys_of($kind);
    my %values = %{ $about->{unless_given} // {} };
    my ( @wrong, %is_there );
    for my $key ( sort keys %$given ) {
        my $part = $given->{$key};
        if ( !any { $_ eq $key } @takes ) {
            my $near = Registry::PageFormat::Nearest::nearest( $key, @takes ) // 'label';    # as in name="Your name"
            next if @wrong >= $MOST_TOLD;
            push @wrong, unknown_key( $kind, $key );
            $is_there{$near} = 1;
            next;
        }
        $is_there{$key} = 1;
        if ( $key eq 'choices' && $part->{is} eq 'ref' ) {
            $values{list} = $part->{name};
            next;
        }
        my ( $value, $message ) = $key eq 'choices' ? read_choices($part) : read_value( $key, type_of( $kind, $key ), $part );
        push @wrong, $message // ();
        $values{$key} = $value if defined $value;
    }
    return ( \%values, @wrong ) if $is_unsure;

    push @wrong, map { $MISSING{$_} } grep { !$is_there{$_} } 'label', @{ $about->{needs} // [] };
    push @wrong, check_together( $about->{answer}, \%values );
    return ( \%values, @wrong );
}

# One of fields_in, checked: the field as a page's tree holds it, and a message
# for each mistake.
my sub check_field ($field) {
    my ( $line, $kind, $id, $given, $is_unsure ) = @$field{qw(line kind id given is_unsure)};
    my @wrong = @{ $field->{wrong} };
    my %known = ( line => $line, kind => $kind, id => $id );
    return ( \%known, @wrong ) if @wrong && !$given;    # the line cannot be read

    return ( \%known, $MESSAGE{value} ) if holds_value( { text => $kind }, { text => $id // '' }, values %{ $given // {} } );

    if ( !$KINDS{$kind} ) {
        my @kinds = sort keys %KINDS;
        my $near  = Registry::PageFormat::Nearest::nearest( $kind, @kinds );
        return ( \%known, wrong_word( $kind, qq(There is no kind of field called "@{[ cut($kind) ]}": )
                . ( defined $near ? "did you mean $near?" : 'start the line with one of ' . join( ', ', @kinds ) . '.' ) ) );
    }
    push @wrong, wrong_word( $id // '', $MESSAGE{field_id} ) if ( $id // '' ) !~ $ID;
    return ( \%known, @wrong ) if !$given;

    my ( $values, @wrong_values ) = check_values( $kind, $given, $is_unsure );
    return ( { %$values, %known }, @wrong, @wrong_values );
}

# The id and button text of a form from what follows its name, and a message for
# each mistake there. The id is undef when it cannot be told.
my sub read_opening ($rest) {
    my ( $parts, $unread ) = read_line($rest);
    my ( undef, $button, @more ) = @{ $parts // [] };

    my ($id) = split ' ', $rest;
    my $is_id = ( $id // '' ) =~ $ID;
    my $submit = $button ? $button->{text} // '' : '';
    $submit = 'Continue' if $submit !~ $SEEN;
    my @read = ( $is_id ? $id : undef, $submit );

    return ( @read, $MESSAGE{value} ) if $rest =~ /\{\{/;
    return ( @read, wrong_word( $id // '', $MESSAGE{form_id} ) ) if $parts && !$is_id;

    # CommonMark takes the backslash out of \", so text that holds one now has
    # more quotation marks than the two around it, and may still be readable.
    return ( @read, $MESSAGE{button} ) if $rest =~ tr/"// > 2;
    return ( @read, $unread ) if !$parts;
    return @read if !$button;

    if ( $button->{is} eq 'word' ) {
        my ( $words, $many ) = words_in( $parts, 1 );
        my $shown = as_written($words);
        return ( @read, "Button text needs straight double quotes: write form @{[ cut($id) ]} $shown." ) if $many > @more;
        my $one = join '_', $id, split ' ', $words->{text};
        return ( @read, "An id is one word: write $one, or put all the words of the button in one pair of straight double quotes." )
            if $one =~ $ID && $one eq cut($one) && $more[ $many - 1 ]{is} eq 'string';
    }
    return ( @read, @more || !defined $button->{text} ? $MESSAGE{button} : () );
}

# read( name => ..., rest => ..., text => ..., line => ... ) -> ( $form | undef, \@errors )
# name is the block's name, rest what follows it on the opening line, text the
# lines in the block, and line the line of the first of them.
sub read ( $class, %args ) {
    my $line = $args{line} - 1;
    my ( $form_id, $submit, @wrong_opening ) = read_opening( $args{rest} );
    my @written = fields_in( @args{qw(text line)} );
    push @wrong_opening, "A form can hold $MAX_FIELDS fields at most: take some out, or ask for them on another page." if @written > $MAX_FIELDS;
    my @errors = map { { line => $line, code => 'form', message => $_ } } @wrong_opening;
    $errors[0]{lost} = 'form' if !defined $form_id;

    my ( @fields, %used );
    for my $written (@written) {
        my ( $field, @wrong ) = check_field($written);
        my $id = $field->{id} // '';

        # When its id is not known, the first of its errors says that a field is lost.
        my @lost = $id =~ $ID ? () : ( lost => 'field', defined $form_id ? ( form => $form_id ) : () );
        if ( !@lost ) {
            push @wrong, qq(The id "@{[ cut($id) ]}" is already used in this form: give each field its own.) if $used{$id} && $written->{given};
            push @fields, $field if !$used{$id}++;
        }
        for my $message (@wrong) {
            push @errors, { line => $field->{line}, code => 'field', message => $message, splice @lost };
        }
    }
    return ( undef, \@errors ) if !defined $form_id;
    return ( { type => 'form', line => $line, id => $form_id, submit => $submit, fields => \@fields }, \@errors );
}

1;
