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
    choices   => 'list',
    required  => 'yes_no',
    step      => 'above_zero',
    maxlength => 'whole',
);

# Every key there is.
my %IS_KEY = map { $_ => 1 } @EVERY, map { ( @{ $_->{order} }, @{ $_->{also} // [] } ) } values %KINDS;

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

my $ANY = sub ($text) { return 1 };

# Each type of value: what it must be, for a message, an example, and which text
# is one. A type that is_text may need quotes, and one that is_quoted always does
# where it stands in a place of its own, not after a key. One that has_order can
# have a min and a max.
my %TYPES = (
    text       => { must_be => 'text in straight double quotes', such_as => '"..."', is => $ANY, is_text => 1, is_quoted => 1 },
    choice     => { must_be => 'one of the choices, with no brackets', such_as => 'red', is => $ANY, is_text => 1 },
    choices    => { must_be => 'one of the choices, or several in brackets, as in [red blue]', such_as => 'red', is => $ANY, is_text => 1 },
    list       => { must_be => 'a list in brackets, as in [red blue], or the name of one, as in @time_zones', such_as => '[red blue]' },
    yes_no     => { must_be => 'yes or no', such_as => 'yes', is => sub ($text) { return $text =~ /\A(?:yes|no)\z/ } },
    number     => { has_order => 1, must_be => 'a number, such as 5 or -1.5', such_as => '5', is => sub ($text) { return $text =~ $NUMBER } },
    above_zero => { must_be => 'a number above 0, such as 0.5', such_as => '0.5', is => sub ($text) { return $text =~ $NUMBER && $text > 0 } },
    whole      => { must_be => 'a whole number above 0, such as 80', such_as => '80', is => sub ($text) { return $text =~ /\A0*[1-9][0-9]*\z/ } },
    date       => { has_order => 1, must_be => 'a day that exists, written as 2026-05-01', such_as => '2026-05-01', is => \&is_day },
    time       => { has_order => 1, must_be => 'a time from 00:00 to 23:59, written as 09:30', such_as => '09:30', is => sub ($text) { return $text =~ /\A$TIME\z/ } },
    datetime   => {
        has_order => 1,
        must_be => 'a day that exists and a time, written as 2026-05-01T09:30',
        such_as => '2026-05-01T09:30',
        is      => sub ($text) { return $text =~ /\A(.*)T$TIME\z/ && is_day("$1") },
    },
);

# The keys a kind of field takes, and the type of each.
my sub keys_of ($kind) { return uniq( @{ $KINDS{$kind}{order} }, @{ $KINDS{$kind}{also} // [] }, @EVERY ) }
my sub type_of ( $kind, $key ) { return $TYPE_OF{$key} // $KINDS{$kind}{answer} // 'text' }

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

my $TWICE = sub ($key) { return "This field has its $key twice: take one out." };

my sub wrong_type ( $key, $type ) { return "The $key of this field must be $TYPES{$type}{must_be}." }

my sub unknown_key ( $kind, $key ) {
    my @takes = keys_of($kind);
    my $near  = Registry::PageFormat::Nearest::nearest( $key, @takes );
    return "This $kind does not take $key: "
        . ( defined $near ? "did you mean $near?" : 'it takes ' . join( ', ', @takes[ 0 .. $#takes - 1 ] ) . " and $takes[-1]." );
}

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

# A part as a person would write it.
my sub as_written ($part) {
    return '@' . $part->{name} if $part->{is} eq 'ref';
    return $part->{text} if $part->{is} eq 'word';
    return '"' . ( $part->{text} =~ s/(["\\])/\\$1/gr ) . '"' if $part->{is} eq 'string';
    return '[' . join( ' ', map { my $item = $_; join '=', map { /\A[^\s"\[\]=,]+\z/ ? $_ : qq("$_") } uniq( @$item{qw(value label)} ) } @{ $part->{items} } ) . ']';
}

# Whether a part may stand in the place of a value of this type. Text there
# needs quotes: without them, words meant as something else would be taken for it.
my sub fits ( $type, $part ) {
    return $part->{is} eq 'list' || $part->{is} eq 'ref' if $type eq 'list';
    return $part->{is} eq 'string' if $TYPES{$type}{is_quoted};
    return $TYPES{$type}{is}->( $part->{text} ) if defined $part->{text};
    return $type eq 'choices' && $part->{is} eq 'list';
}

# The words in a row among @$parts from number $from, as one string part, and
# how many they are. The name of a key ends them, and so does a number, day or
# time that answers this type, when one is given.
my sub words_in ( $parts, $from, $answer = 'text' ) {
    my @words;
    for my $at ( $from .. $#$parts ) {
        my $part = $parts->[$at];
        last if $part->{is} ne 'word';
        last if @words && ( $IS_KEY{ $part->{text} } || $TYPES{$answer}{has_order} && $TYPES{$answer}{is}->( $part->{text} ) );
        push @words, $part->{text};
    }
    return ( { is => 'string', text => join ' ', @words }, scalar @words );
}

# The key that a word names, and what follows a colon in it, or nothing. In
# capitals it is one only where the word $has_no_place.
my sub key_named ( $part, $has_no_place ) {
    return if $part->{is} ne 'word';
    my ( $key, $value ) = $part->{text} =~ /\A\W*([A-Za-z]+)(?::(.+)|\W*)\z/ or return;
    $key = lc $key if $has_no_place;
    return $IS_KEY{$key} ? ( $key, $value // '' ) : ();
}

# What to say when the name of a key stands alone, with no = after it. $after
# is the number among @$parts of the one that follows it.
my sub key_alone ( $kind, $key, $value, $is_there, $may_be_text, $parts, $after ) {
    my @takes = keys_of($kind);
    return unknown_key( $kind, $key ) if !any { $_ eq $key } @takes;
    return $TWICE->($key) if $is_there;

    my $type = type_of( $kind, $key );
    my ( $words, $many ) = words_in( $parts, $after );
    my $next = $value ne '' ? { is => 'word', text => $value } : $many && $TYPES{$type}{is_quoted} ? $words : $parts->[$after];
    $next = { is => 'string', text => $next->{text} } if $next && defined $next->{text} && $TYPES{$type}{is_quoted};
    $next = undef if $next && ( $next->{is} eq 'pair' || !fits( $type, $next ) );
    my $shown = $type eq 'list' && $many ? "[$words->{text}]" : $next ? as_written($next) : $TYPES{$type}{such_as};
    return "Write $key with = and its value, as in $key=$shown" . ( $may_be_text && !$next ? qq(, or "$key" in quotes if you mean the word itself.) : '.' );
}

# What is wrong with a part where it stands, or nothing when it may stand there.
# $at is its number among @$parts, $key the key of its place, if one is left,
# $given what was placed before it, and $pairs the keys that are written with =.
my sub misplaced ( $kind, $id, $parts, $at, $key, $given, $pairs ) {
    my ( $part, @after ) = @$parts[ $at .. $#$parts ];
    my $before  = $at ? $parts->[ $at - 1 ] : undef;
    my $type    = defined $key ? type_of( $kind, $key ) : undef;
    my $is_late = any { $_->{is} eq 'pair' } @$parts[ 0 .. $at - 1 ];
    my $does_fit = defined $type && fits( $type, $part );
    my $is_word  = $part->{is} eq 'word';
    my $answer   = $KINDS{$kind}{answer} // 'text';
    my ( $words, $many ) = words_in( $parts, $at, $answer );
    my $text  = $is_word ? $words : $part;
    my $shown = as_written($text);

    # label=Time zone
    if ( $is_word && $before && $before->{is} eq 'pair' && $before->{part}{is} eq 'word' && $IS_KEY{ $before->{key} } ) {
        my ($rest) = words_in( $parts, $at );
        my $all = { is => 'string', text => "$before->{part}{text} $rest->{text}" };
        return "Text of more than one word needs straight double quotes: write $before->{key}=" . as_written($all) . '.'
            if $TYPES{ type_of( $kind, $before->{key} ) }{is_text};
    }

    # A number, day, time, yes or no that belongs to a key
    if ( $is_word && !$TYPES{$answer}{is_text} && $TYPES{$answer}{is}->( $part->{text} ) && ( $is_late || !$does_fit ) ) {
        my @takes = keys_of($kind);
        my @left  = grep { my $name = $_; !$given->{$name} && !$pairs->{$name} && any { $_ eq $name } @takes } qw(min max default);
        my $next  = $after[0];
        my $both  = @left > 1 && $left[1] eq 'max' && $next && $next->{is} eq 'word' && $TYPES{$answer}{is}->( $next->{text} );
        return $both
            ? "Say what $part->{text} and $next->{text} are, as in min=$part->{text} max=$next->{text}."
            : "Say what $part->{text} is, as in " . join( ' or ', map {"$_=$part->{text}"} @left ) . '.'
            if @left;
    }

    # An id of two words
    if ( $at == 0 && $is_word && defined $key && !$does_fit ) {
        my $one  = join '_', $id, split ' ', $words->{text};
        my $next = $after[ $many - 1 ];
        my $has_label = $pairs->{label} || $given->{label};
        return ( $has_label ? "Take $words->{text} out" : $key eq 'label' ? "Put $shown in straight double quotes if it is the label" : "Write label=$shown if $shown is the label" )
            . ", or write the id as one word, as in $one."
            if $one =~ $ID && ( $pairs->{$key} || $next && fits( $type, $next ) );
    }

    # A label where the kind has no place for one
    if ( defined $part->{text} && !$given->{label} && !$pairs->{label} && !any { $_ eq 'label' } @{ $KINDS{$kind}{order} } ) {
        my %is_choice = map { $_ => 1 } map { @$_{qw(value label)} } @{ ( $given->{choices} // {} )->{items} // [] };
        my $is_label =
            !defined $type ? 1
            : $type eq 'list' ? !$is_word || any { fits( 'list', $_ ) } @after
            : $does_fit       ? $TYPES{$type}{is_text} && !$is_choice{ $part->{text} }
            :                   1;
        return "The label of a $kind is written with =: write label=$shown if $shown is the label." if $is_label;
    }

    return wrong_type( $key, $type ) if defined $type && $type eq 'list' && !$does_fit && !$pairs->{$key};

    if ($is_late) {
        my $fitting = first { my $name = $_; !$given->{$name} && !$pairs->{$name} && fits( type_of( $kind, $name ), $text ) } @{ $KINDS{$kind}{order} };
        return defined $fitting
            ? "After a part with = every part is written that way: write $fitting=$shown, or take $shown out."
            : "This $kind has no place for $shown: take it out.";
    }
    return "This $kind has no place for $shown: take it out." if !defined $key;
    return $TWICE->($key) if $pairs->{$key};
    if ( $is_word && ( $TYPES{$type}{is_quoted} || $TYPES{$type}{is_text} && $many > 1 ) ) {
        return "Text needs straight double quotes: write $kind $id $shown." if $key eq 'label';
        return "Several choices need brackets: write [$words->{text}], or $shown if it is one choice." if $type eq 'choices';
        return "Text needs straight double quotes: write $shown if it is the $key, or take it out.";
    }
    return $does_fit ? undef : wrong_type( $key, $type );
}

# The parts after a field's id by their keys, a message for each mistake in how
# they are placed, and whether there is one that leaves the rest uncertain.
# After such a one the rest is kept where it fits, and nothing is said of it.
my sub place ( $kind, $id, @parts ) {
    my @free  = @{ $KINDS{$kind}{order} };
    my %pairs = map { $_->{key} => 1 } grep { $_->{is} eq 'pair' } @parts;
    my ( %given, @wrong, $is_unsure, $is_unsure_of_keys );
    for my $at ( keys @parts ) {
        my $part = $parts[$at];
        if ( $part->{is} eq 'pair' ) {
            push @wrong, $TWICE->( $part->{key} ) if $given{ $part->{key} } && !$is_unsure;
            $given{ $part->{key} } //= $part->{part};
            next;
        }

        shift @free while @free && $given{ $free[0] };
        my $key  = $free[0];
        my $type = defined $key ? type_of( $kind, $key ) : undef;
        my $does_fit = defined $type && fits( $type, $part );

        if ( !$is_unsure_of_keys && ( my ( $named, $value ) = key_named( $part, !$does_fit ) ) ) {
            push @wrong, key_alone( $kind, $named, $value, $given{$named} || $pairs{$named}, defined $type && $TYPES{$type}{is_text}, \@parts, $at + 1 );
            $is_unsure = 1;
            next;
        }
        if ( !$is_unsure && defined( my $message = misplaced( $kind, $id, \@parts, $at, $key, \%given, \%pairs ) ) ) {
            push @wrong, $part->{is} eq 'word' ? wrong_word( $part->{text}, $message ) : $message;
            $is_unsure = $is_unsure_of_keys = 1;
        }
        $given{$key} = $part if $does_fit;
    }
    return ( \%given, $is_unsure, @wrong );
}

# Whether any of these parts holds a {{.
my sub holds_value (@parts) {
    return any { /\{\{/ } map { $_->{text} // (), map { @$_{qw(value label)} } @{ $_->{items} // [] } } map { $_->{part} // $_ } @parts;
}

# The fields as they were written, one { line, kind, id, given, wrong,
# is_unsure } for each. given holds the parts by their keys, as Line gives them, and wrong a
# message for each mistake made in writing them. given is undef when the line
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
            ( $given, $is_unsure, @wrong ) = place( $kind, $id, @$parts[ 2 .. $#$parts ] );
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

    # min=1, max=5
    my ($before_comma) = ( $text // '' ) =~ /\A(.+),\z/;
    return ( undef, qq(Put a space and no comma after "$before_comma".) )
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
    return wrong_word( $other, qq("$other" is not one of the choices: write the default as the choice is saved, which is the part before = if it has one.) );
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
        return ( \%known, wrong_word( $kind, qq(There is no kind of field called "$kind": )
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
        return ( @read, "Button text needs straight double quotes: write form $id $shown." ) if $many > @more;
        my $one = join '_', $id, split ' ', $words->{text};
        return ( @read, "An id is one word: write $one, or put all the words of the button in one pair of straight double quotes." )
            if $one =~ $ID && $more[ $many - 1 ]{is} eq 'string';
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
