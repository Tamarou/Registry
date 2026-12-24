# ABOUTME: Reads a form block: its id and the words of its button on the opening line, then one field on each line.
# ABOUTME: What was written becomes one list of fields first; every rule for a field is then checked over that list, here only.
use 5.42.0;

package Registry::PageFormat::Form;

use List::Util qw(any first uniq);
use Registry::PageFormat::Line;
use Registry::PageFormat::Nearest;

# What each kind of field takes: in order after its id, and then only as
# key=value. answer is the type of its answer, so of its default, min and max.
# Every kind takes @EVERY too, and needs a label.
my @EVERY = qw(label help required);
my %KINDS = (
    ( map { $_ => { answer => 'text', order => [qw(label placeholder default)], also => ['maxlength'] } }
            qw(text-input email-input tel-input textarea) ),
    ( map { $_ => { answer => s/-input//r, order => [qw(label default)], also => [qw(min max)] } }
            qw(date-input time-input datetime-input) ),
    ( map { $_ => { answer => 'choice', order => [qw(choices default)], needs => ['choices'] } } qw(select button-group) ),
    'select-multi' => { answer => 'choices', order => [qw(choices default)], needs => ['choices'] },
    'number-input' => { answer => 'number', order => [qw(label placeholder default)], also => [qw(min max step)] },
    'slider'       => {
        answer       => 'number',
        order        => [qw(min max step default)],
        needs        => [qw(min max)],
        unless_given => { step => 1 },
    },
    'checkbox'   => { answer => 'yes_no', order => [qw(label default)] },
    'file-input' => { order  => ['label'] },
);

# The type of each key that has the same one in every kind.
my %TYPE_OF = (
    ( map { $_ => 'text' } qw(label placeholder help) ),
    required  => 'yes_no',
    step      => 'above_zero',
    maxlength => 'whole',
);

my $MAX_FIELDS  = 100;
my $MAX_CHOICES = 200;

my $ID     = qr/\A[A-Za-z][A-Za-z0-9_-]{0,63}\z/;
my $NUMBER = qr/\A-?[0-9]+(?:\.[0-9]+)?\z/;
my $TIME   = qr/(?:[01][0-9]|2[0-3]):[0-5][0-9]/;

# A character that takes no room, such as one that text copied from the web may
# hold, and one that can be seen.
my $HIDDEN = qr/[\p{Default_Ignorable_Code_Point}\p{Cc}]/;
my $SEEN   = qr/(?!$HIDDEN)\S/;

# Whether a day such as 2026-02-28 exists.
my sub is_day ($text) {
    my ( $year, $month, $day ) = $text =~ /\A([0-9]{4})-([0-9]{2})-([0-9]{2})\z/ or return;
    my $is_leap = $year % 4 == 0 && ( $year % 100 != 0 || $year % 400 == 0 );
    my $days    = ( 0, 31, $is_leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 )[$month];
    return $year > 0 && $day > 0 && $day <= ( $days // 0 );
}

# Each type of value: what it must be, for a message, and which text is one.
my %TYPES = (
    text       => { must_be => 'text, in quotes when it has a space, as in "Two words"', is => sub ($text) { return 1 } },
    choice     => { must_be => 'one of the choices', is => sub ($text) { return 1 } },
    choices    => { must_be => 'one of the choices, or several in brackets, as in [red blue]', is => sub ($text) { return 1 } },
    yes_no     => { must_be => 'yes or no', is => sub ($text) { return $text =~ /\A(?:yes|no)\z/ } },
    number     => { must_be => 'a number, such as 5 or -1.5', is => sub ($text) { return $text =~ $NUMBER } },
    above_zero => { must_be => 'a number above 0, such as 0.5', is => sub ($text) { return $text =~ $NUMBER && $text > 0 } },
    whole      => { must_be => 'a whole number above 0, such as 80', is => sub ($text) { return $text =~ /\A0*[1-9][0-9]*\z/ } },
    date       => { must_be => 'a day that exists, written as 2026-05-01', is => \&is_day },
    time       => { must_be => 'a time from 00:00 to 23:59, written as 09:30', is => sub ($text) { return $text =~ /\A$TIME\z/ } },
    datetime   => {
        must_be => 'a day that exists and a time, written as 2026-05-01T09:30',
        is      => sub ($text) { return $text =~ /\A(.*)T$TIME\z/ && is_day("$1") },
    },
);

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

# The message for a word that is wrong, unless a character that cannot be seen
# may be all that is wrong with it.
my sub wrong_word ( $word, $message ) {
    return $message if $word !~ $HIDDEN;
    return 'There is a character here that cannot be seen: delete "' . ( $word =~ s/$HIDDEN//gr ) . '" and type it again.';
}

# A line in parts, as Line->read gives them, or undef and a message. This knows
# two mistakes that Line does not: its message for them would not help.
my sub read_line ($line) {
    my $unquoted = $line =~ s/"[^"\\]*+(?:\\.[^"\\]*+)*+(?:"|\z)//gr;
    return ( undef, $MESSAGE{single} ) if $unquoted =~ /(?<![^\s\[=,])'/;

    my ( $parts, $message ) = Registry::PageFormat::Line->read($line);
    $message = $MESSAGE{hidden}
        if !$parts && $line =~ $HIDDEN && ( Registry::PageFormat::Line->read( $line =~ s/$HIDDEN//gr ) )[0];
    return ( $parts, $message );
}

# The parts after a field's id by their keys, and a message for each mistake in
# how they are placed.
my sub place ( $kind, @parts ) {
    my @order = @{ $KINDS{$kind}{order} };
    my ( %given, @wrong, $is_after_pair, $is_told );
    for my $part (@parts) {
        if ( $part->{is} eq 'pair' ) {
            $is_after_pair = 1;
            push @wrong, "This field has its $part->{key} twice: take one out." if $given{ $part->{key} };
            $given{ $part->{key} } //= $part->{part};
            next;
        }

        # One that comes too late still gets a place, so that nothing is called missing.
        shift @order while $is_after_pair && @order && $given{ $order[0] };
        my $key = shift @order;
        $given{$key} = $part if defined $key;
        next if defined $key && !$is_after_pair || $is_told++;

        my $what = defined $part->{text} ? qq("$part->{text}") : 'the list';
        push @wrong, wrong_word( $part->{text} // '',
            $is_after_pair
            ? "Put $what before the parts written with =, and put text of more than one word in quotes."
            : "A $kind has no place for $what: take it out, or put text of more than one word in quotes." );
    }
    return ( \%given, @wrong );
}

# The fields as they were written, one { line, kind, id, given, wrong } for
# each. given holds the parts by their keys, as Line gives them, and wrong a
# message for each mistake made in writing them. given is undef when the line
# cannot be read, or when what follows the kind and id cannot be placed.
my sub fields_in ( $text, $line ) {
    my @fields;
    for my $written ( split /\n/, $text ) {
        next if $written !~ $SEEN;
        my ( $kind, $id ) = split ' ', $written;
        my ( $parts, $message ) = read_line($written);
        my ( $given, @wrong ) = ( undef, $message // () );
        ( $given, @wrong ) = place( $kind, @$parts[ 2 .. $#$parts ] )
            if $parts && $KINDS{$kind} && @$parts > 1 && $parts->[1]{is} eq 'word';
        push @fields, { line => $line, kind => $kind, id => $id, given => $given, wrong => \@wrong };
    }
    continue { $line++ }
    return @fields;
}

# Whether any of these parts holds a {{.
my sub holds_value (@parts) {
    return any { /\{\{/ } map { $_->{text} // (), map { @$_{qw(value label)} } @{ $_->{items} // [] } } @parts;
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
    return ( undef, qq(The choice "$twice->{value}" is here twice: take one out.) ) if $twice;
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

    return ( undef, wrong_word( $text // '', "The $key of this field must be $TYPES{$type}{must_be}." ) );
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

    return if !$values->{choices} || !defined $default;
    my %is_choice = map { $_->{value} => 1 } @{ $values->{choices} };
    my $other     = first { !$is_choice{$_} } ref $default ? @$default : $default;
    return if !defined $other;
    return wrong_word( $other, qq("$other" is not one of the choices: write the default as the choice is saved, which is the part before = if it has one.) );
}

# What a field holds, by key, and a message for each mistake in it.
my sub check_values ( $kind, $given ) {
    my $about = $KINDS{$kind};
    my @takes = uniq( @{ $about->{order} }, @{ $about->{also} // [] }, @EVERY );
    my %values = %{ $about->{unless_given} // {} };
    my ( @wrong, %is_there );
    for my $key ( sort keys %$given ) {
        my $part = $given->{$key};
        if ( !any { $_ eq $key } @takes ) {
            my $near = Registry::PageFormat::Nearest::nearest( $key, @takes );
            push @wrong, "A $kind does not take $key: "
                . ( defined $near ? "did you mean $near?" : 'it takes ' . join( ', ', @takes[ 0 .. $#takes - 1 ] ) . " and $takes[-1]." );
            $is_there{$near} = 1 if defined $near;
            next;
        }
        $is_there{$key} = 1;
        if ( $key eq 'choices' && $part->{is} eq 'ref' ) {
            $values{list} = $part->{name};
            next;
        }
        my ( $value, $message ) = $key eq 'choices' ? read_choices($part) : read_value( $key, $TYPE_OF{$key} // $about->{answer}, $part );
        push @wrong, $message // ();
        $values{$key} = $value if defined $value;
    }
    push @wrong, map { $MISSING{$_} } grep { !$is_there{$_} } 'label', @{ $about->{needs} // [] };
    push @wrong, check_together( $about->{answer}, \%values );
    return ( \%values, @wrong );
}

# One of fields_in, checked: the field as a page's tree holds it, and a message
# for each mistake.
my sub check_field ($field) {
    my ( $line, $kind, $id, $given ) = @$field{qw(line kind id given)};
    my @wrong = @{ $field->{wrong} };
    my %known = ( line => $line, kind => $kind, id => $id );
    return ( \%known, @wrong ) if @wrong && !$given;    # the line cannot be read

    return ( \%known, $MESSAGE{value} ) if holds_value( { text => $kind }, { text => $id // '' }, values %{ $given // {} } );

    if ( !$KINDS{$kind} ) {
        my @kinds = sort keys %KINDS;
        my $near  = Registry::PageFormat::Nearest::nearest( $kind, @kinds );
        push @wrong, wrong_word( $kind, qq(There is no kind of field called "$kind": )
                . ( defined $near ? "did you mean $near?" : 'start the line with one of ' . join( ', ', @kinds ) . '.' ) );
    }
    push @wrong, wrong_word( $id // '', $MESSAGE{field_id} ) if ( $id // '' ) !~ $ID;
    return ( \%known, @wrong ) if !$given;

    my ( $values, @wrong_values ) = check_values( $kind, $given );
    return ( { %$values, %known }, @wrong, @wrong_values );
}

# The id and button text of a form from what follows its name, and a message for
# each mistake there. The id is undef when it cannot be told.
my sub read_opening ($rest) {
    my ( $parts, $unread ) = read_line($rest);
    my ( undef, $button, @more ) = @{ $parts // [] };

    # CommonMark takes the backslash out of \", so text that holds one now has
    # more quotation marks than the two around it, and may still be readable.
    $unread = $MESSAGE{button} if $rest =~ tr/"// > 2;
    $unread = $MESSAGE{value}  if $rest =~ /\{\{/;

    my ($id) = split ' ', $rest;
    my $is_id = ( $id // '' ) =~ $ID;
    my @wrong = $unread // (
        ( $is_id ? () : wrong_word( $id // '', $MESSAGE{form_id} ) ),
        ( @more || $button && !defined $button->{text} ? $MESSAGE{button} : () ),
    );
    my $submit = $button->{text} // '';
    return ( $is_id ? $id : undef, $submit =~ $SEEN ? $submit : 'Continue', @wrong );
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

        # The check cannot tell which field an error is about when its id is not known.
        my @lost = $id =~ $ID ? () : ( lost => 'field', defined $form_id ? ( form => $form_id ) : () );
        if ( !@lost ) {
            push @wrong, qq(The id "$id" is already used in this form: give each field its own.) if $used{$id} && $written->{given};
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
