# ABOUTME: Puts the parts of one line of a form, in the short form, under the keys they stand for.
# ABOUTME: When a part is misplaced, works out what was most likely meant, so that the message can show it.
use 5.42.0;
use Object::Pad;

package Registry::PageFormat::Slips;

use Exporter   qw(import);
use List::Util qw(any first uniq);
use Registry::PageFormat::Json qw(written_out);
use Registry::PageFormat::Kinds qw(%KINDS %TYPES %IS_KEY $ID keys_of type_of fits is_long_number cut wrong_word wrong_type unknown_key twice);

our @EXPORT_OK = qw(as_written words_in);

# A part as a person would write it, cut short when it is long.
sub as_written ($part) {
    return '@' . cut( $part->{name} ) if $part->{is} eq 'ref';
    return cut( $part->{text} ) if $part->{is} eq 'word';
    return '"' . ( cut( $part->{text} ) =~ s/(["\\])/\\$1/gr ) . '"' if $part->{is} eq 'string';

    my @items = map { join '=', map { /\A[^\s"\[\]=,]+\z/ ? $_ : qq("$_") } uniq( @$_{qw(value label)} ) } @{ $part->{items} };
    return '[' . cut( join ' ', @items ) . ']';
}

# The words in a row that start with number $from of @$parts, as one string
# part, and how many they are. They end before the first that $is_end says.
sub words_in ( $parts, $from, $is_end = sub ($text) { return } ) {
    my @words;
    for my $at ( $from .. $#$parts ) {
        my $part = $parts->[$at];
        last if $part->{is} ne 'word' || @words && $is_end->( $part->{text} );
        push @words, $part->{text};
    }
    return ( { is => 'string', text => join ' ', @words }, scalar @words );
}

# One line, whose first misplaced part is the only one that gets a message: what
# follows it is uncertain. So everything here that looks through the parts does
# it once for a line, however long the line is.
class Registry::PageFormat::Slips {
    field $kind  :param;
    field $id    :param;
    field $parts :param;    # what follows the id, as Line gives it

    field $order  = $KINDS{$kind}{order};
    field $answer = $KINDS{$kind}{answer} // 'text';
    field %given;           # what was placed so far, by key
    field %pairs;           # the keys written with =
    field %is_choice;       # the values and labels of the field's own choices

    ADJUST {
        $pairs{ $_->{key} } = 1 for grep { $_->{is} eq 'pair' } @$parts;
        if ( any { $_ eq 'choices' } @$order ) {
            my $list = first { $_->{is} eq 'list' } map { $_->{part} // $_ } grep { ( $_->{key} // 'choices' ) eq 'choices' } @$parts;
            $is_choice{$_} = 1 for map { @$_{qw(value label)} } @{ $list ? $list->{items} : [] };
        }
    }

    # Whether a word ends the words before it: the name of a key does, and so
    # does a number, day or time where one is the answer.
    method ends_words ($text) {
        return !$is_choice{$text} if $IS_KEY{$text};
        return $TYPES{$answer}{has_order} && $TYPES{$answer}{is}->($text);
    }

    method words_from ($at) {
        return words_in( $parts, $at, sub ($text) { return $self->ends_words($text) } );
    }

    # Whether a key has no value yet, on the whole line.
    method is_free ($key) { return !$given{$key} && !$pairs{$key} }

    # The key that a word names, in capitals or not, and what follows a colon in it, or nothing.
    method key_named ($part) {
        return if $part->{is} ne 'word' || $is_choice{ $part->{text} };
        my ( $key, $value ) = $part->{text} =~ /\A\W*+([A-Za-z]++)(?::(.+)|\W*+)\z/ or return;
        $key = lc $key;
        return $IS_KEY{$key} ? ( $key, $value // '' ) : ();
    }

    # What to say when the name of a key stands alone, as number $at, with no = after it.
    method key_alone ( $at, $key, $value, $may_be_text ) {
        return unknown_key( "This $kind", $key, keys_of($kind) ) if !any { $_ eq $key } keys_of($kind);
        return twice($key) if !$self->is_free($key);

        my $type = type_of( $kind, $key );
        my ( $words, $many ) = $self->words_from( $at + 1 );
        my $next = $value ne '' ? { is => 'word', text => $value } : $many && $TYPES{$type}{is_quoted} ? $words : $parts->[ $at + 1 ];
        $next = { is => 'string', text => $next->{text} } if $next && defined $next->{text} && $TYPES{$type}{is_quoted};
        $next = undef if $next && ( $next->{is} eq 'pair' || !fits( $type, $next ) );
        my $shown = $type eq 'list' && $many ? '[' . cut( $words->{text} ) . ']' : $next ? as_written($next) : $TYPES{$type}{such_as};
        return "Write $key with = and its value, as in $key=$shown"
            . ( $may_be_text && !$next ? qq(, or "$key" in quotes if you mean the word itself.) : '.' );
    }

    # What is wrong with part number $at, which does not fit the place of $key,
    # or comes late, after a part with =. $key is undef when no place is left.
    method misplaced ( $at, $key, $does_fit, $is_late ) {
        my $part    = $parts->[$at];
        my $type    = defined $key ? type_of( $kind, $key ) : undef;
        my $is_word = $part->{is} eq 'word';
        my ( $words, $many ) = $self->words_from($at);
        my $text  = $is_word ? $words : $part;
        my $shown = as_written($text);

        return wrong_type( $key, $type ) if defined $type && $TYPES{$type}{is_number} && $self->is_free($key) && is_long_number( $part->{text} // '' );

        # 1e3
        if ( $is_word && $TYPES{$answer}{is_number} && $part->{text} =~ /\A-?[0-9.]+[eE][-+]?[0-9]+\z/ ) {
            my $number = written_out( $part->{text} );
            return 'Write ' . cut( $part->{text} ) . " as $number: a number is written out, with no e in it." if $TYPES{$answer}{is}->($number);
            return wrong_type( $key, $type ) if defined $type && $TYPES{$type}{is_number};
        }

        # label=Time zone
        my $before = $at ? $parts->[ $at - 1 ] : { is => 'none' };
        if ( $is_word && $before->{is} eq 'pair' && $before->{part}{is} eq 'word'
            && $IS_KEY{ $before->{key} } && $TYPES{ type_of( $kind, $before->{key} ) }{is_text} )
        {
            my ($rest) = words_in( $parts, $at, sub ($text) { return $IS_KEY{$text} } );
            my $all = { is => 'string', text => "$before->{part}{text} $rest->{text}" };
            return "Text of more than one word needs straight double quotes: write $before->{key}=" . as_written($all) . '.';
        }

        # A number, day, time, yes or no that belongs to a key
        my $is_long = $is_word && $TYPES{$answer}{is_number} && is_long_number( $part->{text} );
        if ( $is_word && !$TYPES{$answer}{is_text} && ( $is_long || $TYPES{$answer}{is}->( $part->{text} ) ) && ( $is_late || !$does_fit ) ) {
            my %takes = map { $_ => 1 } keys_of($kind);
            my @left  = grep { $takes{$_} && $self->is_free($_) } qw(min max default);
            my $one = as_written($part);
            return "$one is too long: write a number of no more than 15 digits, after its key and =, as in " . join( ' or ', map {"$_=5"} @left ) . '.'
                if $is_long && @left;
            my $next  = $parts->[ $at + 1 ];
            if ( @left > 1 && $left[1] eq 'max' && $next && $next->{is} eq 'word' && $TYPES{$answer}{is}->( $next->{text} ) ) {
                my $other = as_written($next);
                return "Say what $one and $other are, as in min=$one max=$other.";
            }
            return "Say what $one is, as in " . join( ' or ', map {"$_=$one"} @left ) . '.' if @left;
        }

        # An id of two words
        if ( $at == 0 && $is_word && defined $key && !$does_fit ) {
            my $one  = join '_', $id, split ' ', $words->{text};
            my $next = $parts->[ $at + $many ];
            return (
                  !$self->is_free('label') ? 'Take ' . cut( $words->{text} ) . ' out'
                : $key eq 'label' ? "Put $shown in straight double quotes if it is the label"
                :                   "Write label=$shown if $shown is the label"
                )
                . ", or write the id as one word, as in $one."
                if $one =~ $ID && $one eq cut($one) && ( $pairs{$key} || $next && fits( $type, $next ) );
        }

        # A label where the kind has no place for one
        if ( defined $part->{text} && $self->is_free('label') && !any { $_ eq 'label' } @$order ) {
            my $is_label =
                !defined $type ? 1
                : $type eq 'list' ? !$is_word || any { fits( 'list', $_ ) } @$parts
                : $does_fit       ? $TYPES{$type}{is_text} && !$is_choice{ $part->{text} }
                :                   1;
            return "The label of a $kind is written with =: write label=$shown if $shown is the label." if $is_label;
        }

        return wrong_type( $key, $type ) if defined $type && $type eq 'list' && !$does_fit && $self->is_free($key);

        if ($is_late) {
            my $fitting = first { $self->is_free($_) && fits( type_of( $kind, $_ ), $text ) } @$order;
            return "After a part with = every part is written that way: write $fitting=$shown, or take $shown out." if defined $fitting;
        }
        return "This $kind has no place for $shown: take it out." if $is_late || !defined $key;
        return twice($key) if $pairs{$key};

        if ( $is_word && ( $TYPES{$type}{is_quoted} || $TYPES{$type}{is_text} && $many > 1 ) ) {
            return "Text needs straight double quotes: write $kind " . cut($id) . " $shown." if $key eq 'label';
            return 'Several choices need brackets: write [' . cut( $words->{text} ) . "], or $shown if it is one choice." if $type eq 'choices';
            return "Text needs straight double quotes: write $shown if it is the $key, or take it out.";
        }
        return $does_fit ? undef : wrong_type( $key, $type );
    }

    # What is wrong with part number $at, or nothing.
    method slip ( $at, $key, $does_fit, $is_late ) {
        my $part = $parts->[$at];
        if ( my ( $named, $value ) = $self->key_named($part) ) {
            return $self->key_alone( $at, $named, $value, defined $key && $TYPES{ type_of( $kind, $key ) }{is_text} );
        }
        my $message = $self->misplaced( $at, $key, $does_fit, $is_late );
        return defined $message && $part->{is} eq 'word' ? wrong_word( $part->{text}, $message ) : $message;
    }

    # Returns the parts by their keys, whether one was misplaced, and the
    # messages. After a misplaced part the rest is kept where it fits, and
    # nothing is said of it.
    method place () {
        my @free = @$order;
        my ( %is_twice, $slip, $is_late );
        for my $at ( keys @$parts ) {
            my $part = $parts->[$at];
            if ( $part->{is} eq 'pair' ) {
                $is_late = 1;
                $is_twice{ $part->{key} } = 1 if $given{ $part->{key} } && !defined $slip;
                $given{ $part->{key} } //= $part->{part};
                next;
            }
            shift @free while @free && $given{ $free[0] };
            my $key      = $free[0];
            my $does_fit = defined $key && fits( type_of( $kind, $key ), $part );
            $slip //= $self->slip( $at, $key, $does_fit, $is_late );
            $given{$key} = $part if $does_fit;
        }
        return ( \%given, defined $slip, ( map { twice($_) } grep { $is_twice{$_} } keys_of($kind) ), $slip // () );
    }
}

1;
