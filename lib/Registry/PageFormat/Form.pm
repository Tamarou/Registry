# ABOUTME: Reads a form: its id and the words of its button, then its fields, one on each line or in JSON.
# ABOUTME: What was written becomes one list of fields first; every rule for a field is then checked over that list, here only.
use 5.42.0;

package Registry::PageFormat::Form;

use List::Util qw(any first);
use Registry::PageFormat::Kinds qw(%KINDS %IS_REFUSED $REFUSED %TYPES $ID $HIDDEN $SEEN keys_of type_of cut wrong_word wrong_type unknown_key);
use Registry::PageFormat::Json qw(read_json part_for written_out);
use Registry::PageFormat::Line;
use Registry::PageFormat::Nearest;
use Registry::PageFormat::Slips qw(as_written words_in);

my $MAX_FIELDS  = 100;
my $MAX_CHOICES = 200;

# Every kind of field, in order. A page may have tens of thousands of words in the
# place of one, so these are not sorted for each.
my @KINDS     = sort keys %KINDS;
my $ANY_KIND  = 'use one of ' . join( ', ', @KINDS ) . '.';

# How many mistakes of one line are told at once, when it holds many unknown keys.
my $MOST_TOLD = 8;

# What to say when something a field needs is not there, and other messages that
# show how to write it: in the short form, then in JSON.
my %SHORT = (
    label    => 'A field needs a label: add label="..." with the words to show beside it.',
    choices  => 'This field needs choices: write them in brackets, as in [red blue], or name a list, as in @time_zones.',
    min      => 'A slider needs its lowest number: add one, as in min=1.',
    max      => 'A slider needs its highest number: add one, as in max=10.',
    field_id => 'A field needs an id after its kind, as in text-input name "Name": letters, digits, - and _ with no quotes,'
        . ' starting with a letter, and 64 at most.',
    default  => 'write the default as the choice is saved, which is the part before = if it has one.',
);
my %JSON = (
    label    => 'A field needs a label: add "label": "..." with the words to show beside it.',
    choices  => 'This field needs choices: write them as in "choices": ["red", "blue"], where one may be'
        . ' { "value": "red", "label": "Dark red" }, or name a list in small letters, digits and underscores, as in "choices": "@time_zones".',
    choice   => 'Each choice must be text in double quotes, as in "choices": ["1", "2"], or a value and a label'
        . ' in double quotes and nothing else, as in { "value": "1", "label": "One" }.',
    min      => 'A slider needs its lowest number: add one, as in "min": 1.',
    max      => 'A slider needs its highest number: add one, as in "max": 10.',
    field_id => 'A field needs an id, as in "id": "name": letters, digits, - and _, starting with a letter, and no more than 64.',
    form_id  => 'A form needs an id, as in "id": "location": letters, digits, - and _, starting with a letter, and no more than 64.',
    default  => 'write the default as the value of the choice.',
    kind     => 'A field needs its kind, as in "type": "text-input".',
    field    => 'Each field is written in { }, as in { "type": "text-input", "id": "name", "label": "Name" }.',
    fields   => 'The fields of a form must be a list in brackets, as in "fields": [ { "type": "text-input", "id": "name", "label": "Name" } ].',
    submit   => 'The submitLabel of a form must be text in double quotes.',
    list     => 'This block must hold one form in { }, and not a list.',
    no_form  => 'This block must hold a form: write it as in { "type": "form", "id": "location", "fields": [ ... ] }.',
    alone    => 'A field must stand in a form: put this one in the list of its fields, as in { "type": "form", "id": "contact", "fields": [ ... ] }.',
);

my %MESSAGE = (
    form_id  => 'A form needs an id, as in form location "Continue": letters, digits, - and _ with no quotes,'
        . ' starting with a letter, and 64 at most.',
    button   => 'After its id a form takes only the words of its button, as in form location "Continue",'
        . ' and button text cannot hold quotation marks.',
    value    => 'A form cannot hold a {{value}}: write the words out.',
    single   => 'Use straight double quotes, as in "Name", in place of single quotes.',
    hidden   => 'There is a character in this line that cannot be seen: delete the line and type it again.',
    no_name  => 'A key here has no name: write one before its colon, or take the key out.',
    null     => 'A form cannot hold the character \u0000: take it out.',
    named    => 'Write nothing after the name of this block: start the form on the line below, as in form location "Continue".',
    no_form  => 'This block must hold a form: write a first line such as form location "Continue", and its fields below.',
    alone    => 'A field must stand in a form: write a line such as form contact "Send" above this one.',
    json     => 'A form in JSON needs a block of its own kind: change this line to ``` markdown-ui-widget, with nothing after it.',
);

# How JSON starts, a character that cannot be seen before it or not. A form block
# may start so and hold none: with a {{value}}, or with a list of choices.
my $UNSEEN  = qr/(?:\s|$HIDDEN)*+/;
my $JSON    = qr/\A$UNSEEN[\{\[]/;
my $NO_JSON = qr/\A$UNSEEN(?:\{\{|\[$UNSEEN(?!\{))/;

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

# What these parts hold that no form can, as a message, or nothing.
my sub cannot_hold (@parts) {
    my @texts = map { $_->{text} // (), map { @$_{qw(value label)} } @{ $_->{items} // [] } } map { $_->{part} // $_ } @parts;
    return ( any { /\{\{/ } @texts ) ? $MESSAGE{value} : ( any { /\0/ } @texts ) ? $MESSAGE{null} : ();
}

# What to say of text that must be on one line and is not, or nothing. Only JSON
# can hold such text, and a browser would send it back changed.
my sub not_one_line ( $what, @texts ) {
    return ( any { /[\n\r]/ } @texts ) ? "The $what must be on one line: take out the \\n or \\r in it." : undef;
}

# The message for a key that JSON gives and $what does not take.
my sub wrong_key ( $what, $key, @takes ) {
    return $key =~ $SEEN ? wrong_word( $key, unknown_key( $what, $key, @takes ) ) : $MESSAGE{no_name};
}

# The fields as they were written, one { line, kind, id, given, wrong, is_unsure }
# for each. given holds the parts by their keys, as Line gives them, and wrong
# a message for each mistake made in writing them. given is undef when the line
# cannot be read, or when what follows the kind and id cannot be placed.
# is_unsure says that something was misplaced, so that what seems to be missing
# may only be that. say holds the messages for the way it was written, and
# is_json whether that was JSON. A form with too many has one more than it may hold.
my sub fields_in ( $text, $line ) {
    my @fields;
    for my $written ( split /\n/, $text ) {
        next if $written !~ $SEEN;
        last if @fields > $MAX_FIELDS;
        my ( $kind, $id ) = split ' ', $written;
        my ( $parts, $message ) = read_line($written);
        my ( $given, $is_unsure, @wrong ) = ( undef, undef, $message // () );
        if ( $parts && ( my $cannot = cannot_hold(@$parts) ) ) {
            @wrong = $cannot;
        }
        elsif ( $parts && $KINDS{$kind} && @$parts > 1 && $parts->[1]{is} eq 'word' ) {
            ( $given, $is_unsure, @wrong ) = Registry::PageFormat::Slips->new( kind => $kind, id => $id, parts => [ @$parts[ 2 .. $#$parts ] ] )->place;
        }
        push @fields, { say => \%SHORT, line => $line, kind => $kind, id => $id, given => $given, is_unsure => $is_unsure, wrong => \@wrong };
    }
    continue { $line++ }
    return @fields;
}

# The text of a value as read_json gives it, or '' when it is not text.
my sub text_of ($written) { return $written && $written->{is} eq 'string' ? $written->{text} : '' }

# The same as fields_in, from the list of fields of a form in JSON. All have the block's line.
my sub fields_in_json ( $list, $line ) {
    my @fields;
    for my $written (@$list) {
        last if @fields > $MAX_FIELDS;
        my %of = %{ $written->{is} eq 'object' ? $written->{of} : {} };
        my ( $kind, $id ) = map { text_of( delete $of{$_} ) } qw(type id);
        my $wrong = $written->{is} ne 'object' ? $JSON{field} : $kind eq '' ? $JSON{kind} : undef;
        my $given = $KINDS{$kind} && { map { $_ => part_for( type_of( $kind, $_ ), $of{$_} ) } keys %of };
        push @fields, { say => \%JSON, is_json => 1, line => $line, kind => $kind, id => $id, given => $given, wrong => [ $wrong // () ] };
    }
    return @fields;
}

# The choices of a field, or undef and a message.
my sub read_choices ( $part, $say ) {
    return ( undef, $say->{choice} ) if $part->{has_wrong_item};
    my $items = $part->{items} // [];
    return ( undef, $say->{choices} ) if !@$items;
    return ( undef, "A list can hold $MAX_CHOICES choices at most: take some out." ) if @$items > $MAX_CHOICES;

    # Without a value, a choice could not be told from no answer.
    return ( undef, 'Each choice needs words to show and a value to save: fill in the empty one, or take it out.' )
        if any { $_->{label} !~ $SEEN || $_->{value} !~ $SEEN } @$items;

    my $not_one_line = not_one_line( 'words and the value of each choice', map { @$_{qw(value label)} } @$items );
    return ( undef, $not_one_line ) if $not_one_line;

    my %times;
    my $twice = first { $times{ $_->{value} }++ } @$items;
    return ( undef, qq(The choice "@{[ cut( $twice->{value} ) ]}" is here twice: take one out.) ) if $twice;
    return $items;
}

# The value of a key, or undef and a message.
my sub read_value ( $key, $type, $part, $field ) {
    my $text = $part->{text};
    return ( undef, $field->{say}{label} ) if $key eq 'label' && defined $text && $text !~ $SEEN;

    if ( $TYPES{$type}{is_text} && $key ne 'help' && !( $key eq 'default' && $KINDS{ $field->{kind} }{has_lines} ) ) {
        my $not_one_line = not_one_line( "$key of this field", $text // (), map { $_->{value} } @{ $part->{items} // [] } );
        return ( undef, $not_one_line ) if $not_one_line;
    }

    if ( defined $text && $TYPES{$type}{is}->($text) ) {
        return $type eq 'yes_no' ? ( $text eq 'yes' ? 1 : 0 ) : $type eq 'choices' ? [$text] : $text;
    }

    # What is chosen at first has no labels of its own.
    my $items = $part->{items};
    return [ map { $_->{value} } @$items ] if $type eq 'choices' && $items && !grep { $_->{value} ne $_->{label} } @$items;

    # min=1, max=5
    my ($before_comma) = ( $text // '' ) =~ /\A(.+),\z/;
    return ( undef, qq(Put a space and no comma after "@{[ cut($before_comma) ]}".) )
        if defined $before_comma && !$field->{is_json} && $TYPES{$type}{is} && $TYPES{$type}{is}->($before_comma);

    # 1e3, which JSON takes as a number only without quotes
    my $number = written_out( $text // '' );
    return ( undef, "Write the $key of this field as $number: a number is written out, with no e in it." )
        if $TYPES{$type}{is_number} && $TYPES{$type}{is}->($number);
    return ( undef, wrong_word( $text // '', wrong_type( $key, $type, $field->{is_json} ) ) );
}

# What is wrong between the values of a field, or nothing.
my sub check_together ( $answer, $values, $say ) {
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
    return wrong_word( $other, qq("@{[ cut($other) ]}" is not one of the choices: $say->{default}) );
}

# What a field holds, by key, and a message for each mistake in it.
my sub check_values ($field) {
    my ( $kind, $given, $is_unsure, $say ) = @$field{qw(kind given is_unsure say)};
    my $about = $KINDS{$kind};
    my @takes = keys_of($kind);
    my %values = %{ $about->{unless_given} // {} };
    my ( @wrong, %is_there );
    for my $key ( sort keys %$given ) {
        my $part = $given->{$key};
        if ( !any { $_ eq $key } @takes ) {
            my $near = Registry::PageFormat::Nearest::nearest( $key, @takes ) // 'label';    # as in name="Your name"
            next if @wrong >= $MOST_TOLD;
            push @wrong, wrong_key( "This $kind", $key, $field->{is_json} ? qw(type id) : (), @takes );
            $is_there{$near} = 1;
            next;
        }
        $is_there{$key} = 1;
        if ( $key eq 'choices' && $part->{is} eq 'ref' ) {
            $values{list} = $part->{name};
            next;
        }
        my ( $value, $message ) = $key eq 'choices' ? read_choices( $part, $say ) : read_value( $key, type_of( $kind, $key ), $part, $field );
        push @wrong, $message // ();
        $values{$key} = $value if defined $value;
    }
    return ( \%values, @wrong ) if $is_unsure;

    push @wrong, map { $say->{$_} } grep { !$is_there{$_} } 'label', @{ $about->{needs} // [] };
    push @wrong, check_together( $about->{answer}, \%values, $say );
    return ( \%values, @wrong );
}

# One of fields_in, checked: the field as a page's tree holds it, and a message
# for each mistake.
my sub check_field ($field) {
    my ( $line, $kind, $id, $given ) = @$field{qw(line kind id given)};
    my @wrong = @{ $field->{wrong} };
    my %known = ( line => $line, kind => $kind, id => $id );
    return ( \%known, $REFUSED ) if $IS_REFUSED{$kind};
    return ( \%known, @wrong ) if @wrong && !$given;    # the line cannot be read

    my $cannot = cannot_hold( { text => $kind }, { text => $id // '' }, values %{ $given // {} } );
    return ( \%known, $cannot ) if $cannot;

    if ( !$KINDS{$kind} ) {
        my $near = Registry::PageFormat::Nearest::nearest( $kind, @KINDS );
        return ( \%known, wrong_word( $kind, qq(There is no kind of field called "@{[ cut($kind) ]}": )
                . ( defined $near ? "did you mean $near?" : $ANY_KIND ) ) );
    }
    push @wrong, wrong_word( $id // '', $field->{say}{field_id} ) if ( $id // '' ) !~ $ID;
    return ( \%known, @wrong ) if !$given;

    my ( $values, @wrong_values ) = check_values($field);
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

# The same from a form in JSON, and its list of fields, or undef when it is not one.
my sub read_top (%of) {
    my ( $id, $submit, $fields ) = map { delete $of{$_} } qw(id submitLabel fields);
    delete $of{type};

    my $cannot = cannot_hold( grep { defined } $id, $submit );
    my @wrong  = $cannot // ();
    my $is_id  = text_of($id) =~ $ID;
    push @wrong, wrong_word( text_of($id), $JSON{form_id} ) if !$is_id && !$cannot;
    push @wrong, $JSON{submit} if $submit && $submit->{is} ne 'string';
    push @wrong, not_one_line( 'text of the button', text_of($submit) ) // ();
    push @wrong, $JSON{fields} if $fields && $fields->{is} ne 'list';

    my @unknown = sort keys %of;
    push @wrong, map { wrong_key( 'A form', $_, qw(type id submitLabel fields) ) } splice @unknown, 0, $MOST_TOLD;

    my $words = text_of($submit) =~ $SEEN ? text_of($submit) : 'Continue';
    return ( $is_id ? $id->{text} : undef, $words, !$fields ? [] : $fields->{is} eq 'list' ? $fields->{of} : undef, @wrong );
}

# The form with these fields, or undef when its id or its list of fields is not
# known, and every error in it. $line is the form's own.
my sub form_with ( $line, $form_id, $submit, $written, @wrong_opening ) {
    my @errors  = map { { line => $line, code => 'form', message => $_ } } @wrong_opening;
    my $is_lost = !defined $form_id || !$written;

    # What says that a field of this form is lost.
    my @lost_field = ( lost => 'field', defined $form_id ? ( form => $form_id ) : () );
    if ( @{ $written // [] } > $MAX_FIELDS ) {
        push @errors, {
            line    => $line,
            code    => 'form',
            message => "A form can hold $MAX_FIELDS fields at most, so the rest of these are not read: take some out, or ask for them on another page.",
            @lost_field,
        };
        $written = [ @$written[ 0 .. $MAX_FIELDS - 1 ] ];
    }
    $errors[0]{lost} = 'form' if $is_lost;

    my ( @fields, %used, $number );
    for my $written ( @{ $written // [] } ) {
        $number++;
        my ( $field, @wrong ) = check_field($written);
        my $id = $field->{id} // '';

        # When its id is not known, the first of its errors says that a field is lost.
        my @lost = $id =~ $ID ? () : @lost_field;
        if ( !@lost ) {
            push @wrong, qq(The id "@{[ cut($id) ]}" is already used in this form: give each field its own.) if $used{$id} && $written->{given};
            push @fields, $field if !$used{$id}++;
        }

        my $is_refused = $IS_REFUSED{ $written->{kind} };

        # In JSON the line does not tell which field it is.
        my $where = !$written->{is_json} || $is_refused ? undef : @lost ? "In field $number of this form" : qq(In the field "@{[ cut($id) ]}");
        for my $message (@wrong) {
            push @errors, {
                line    => $field->{line},
                code    => $is_refused ? 'unsupported' : 'field',
                message => defined $where ? "$where: " . lcfirst $message : $message,
                splice @lost,
            };
        }
    }
    return ( undef, \@errors ) if $is_lost;
    return ( { type => 'form', line => $line, id => $form_id, submit => $submit, fields => \@fields }, \@errors );
}

# What reading a block gives when a page cannot hold what is in it.
my sub refused ($line) { return ( undef, [ { line => $line, code => 'unsupported', message => $REFUSED } ] ) }

# A block that Markdown UI's tools would read: a form in the short form, its
# first line among the lines in the block, or a form in JSON.
my sub read_theirs ( $rest, $text, $line ) {
    my $opening = $line - 1;
    my $refuse  = sub ( $message, $at = $opening ) { return ( undef, [ { line => $at, code => 'form', message => $message, lost => 'form' } ] ) };
    return $refuse->( $MESSAGE{named} ) if $rest =~ $SEEN;

    my ( $kind, $say, $read ) = ( '', \%MESSAGE );
    if ( $text =~ $JSON ) {
        my ( $json, $lines, $message ) = read_json($text);
        return $refuse->( $message, $line + $lines ) if !$json;
        return $refuse->( $JSON{list} ) if $json->{is} eq 'list';
        ( $kind, $say ) = ( text_of( $json->{of}{type} ), \%JSON );
        $read = sub {
            my ( $id, $submit, $list, @wrong ) = read_top( %{ $json->{of} } );
            return form_with( $opening, $id, $submit, $list && [ fields_in_json( $list, $opening ) ], @wrong );
        };
    }
    elsif ( $text =~ $SEEN ) {
        my @lines = split /\n/, $text;
        my $first = first { $lines[$_] =~ $SEEN } keys @lines;
        ( $kind, my $after ) = split ' ', $lines[$first], 2;
        $read = sub {
            my ( $id, $submit, @wrong ) = read_opening( $after // '' );
            my @fields = fields_in( join( "\n", @lines[ $first + 1 .. $#lines ] ), $line + $first + 1 );
            return form_with( $line + $first, $id, $submit, \@fields, @wrong );
        };
    }
    return refused($opening) if $IS_REFUSED{$kind};
    return $refuse->( $say->{alone} ) if $KINDS{$kind};
    return $refuse->( wrong_word( $kind, $say->{no_form} ) ) if $kind ne 'form';
    return $read->();
}

# read( name => ..., rest => ..., text => ..., line => ... ) -> ( $form | undef, \@errors )
# name is the block's name, rest what follows it on the opening line, text the
# lines in the block, and line the line of the first of them.
sub read ( $class, %args ) {
    my ( $name, $rest, $text, $line ) = @args{qw(name rest text line)};
    return read_theirs( $rest, $text, $line ) if $name ne 'form';

    if ( $text =~ $JSON && $text !~ $NO_JSON ) {

        # The block for JSON would refuse a quiz or a chart, so it is not named for one.
        my ($json) = read_json($text);
        return refused( $line - 1 ) if $json && $json->{is} eq 'object' && $IS_REFUSED{ text_of( $json->{of}{type} ) };
        return ( undef, [ { line => $line - 1, code => 'form', message => $MESSAGE{json}, lost => 'form' } ] );
    }

    my ( $id, $submit, @wrong ) = read_opening($rest);
    return form_with( $line - 1, $id, $submit, [ fields_in( $text, $line ) ], @wrong );
}

1;
