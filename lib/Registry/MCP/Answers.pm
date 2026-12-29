# ABOUTME: Lays the answers of the Claude connector over the values that a form holds, as a browser sends every field of it.
# ABOUTME: What is left out keeps its value, and what the form does not have is refused, in sentences that say what to answer.
use 5.42.0;
use warnings;
no warnings 'experimental::builtin';    # is_bool
use utf8;

package Registry::MCP::Answers;

use List::Util   qw(any);
use Scalar::Util qw(blessed);

my $MOST_LISTED = 20;     # choices or names in one refusal
my $MOST_QUOTED = 100;    # characters of a name or a value that was made up

my %INSTEAD_OF_NULL = ( yes_no => 'false to untick it', choices => '[] to untick all of it', choice => 'one of its choices' );

my $IN_BROWSER = 'The person can fill it in themselves in Registry, in the browser.';

# lay( $form, \%answers ) -> { data => \%data } or { refused => \@sentences }
#
# $form is one of the forms of Registry::MCP::PageText->read, and %answers has a value by the name of a field. %data is what
# a browser would post: a text for each name, or a list of them where a name has several. The hidden values are in it, and
# no refusal says that there are any.
sub lay ( $class, $form, $answers ) {
    return { refused => ["This form holds details of a person that are not shown here, and without them they could be lost. $IN_BROWSER"] } if $form->{withheld};
    return { refused => ["This form takes a file, which cannot be sent from here. $IN_BROWSER"] } if $form->{browser_only};
    return { refused => ['The answers are an object with the name of each field and its value.'] } if ref $answers ne 'HASH';

    my @fields = @{ $form->{fields} // [] };
    my ( %count, @refused );
    $count{ $_->{name} }++ for @fields;
    my %is_answered = map { $_ => 1 } grep { $count{$_} } keys %$answers;
    push @refused, _no_such_fields( [ grep { !$count{$_} } sort keys %$answers ], [ map { $_->{name} } @fields ] );
    push @refused, map { "The form has $count{$_} fields named " . _whole($_) . ", so an answer cannot say which it is for. $IN_BROWSER" }
        grep { $count{$_} > 1 } sort keys %is_answered;

    # In a browser a hidden input stands before the checkbox whose name it shares.
    my @pairs = map { [ $_->{name}, $_->{value} ] } @{ $form->{hidden} // [] };
    my %is_multiline = map { $_ => 1 } @{ $form->{multiline} // [] };
    for my $field (@fields) {
        my $name  = $field->{name};
        my $value = $field->{value};
        if ( $is_answered{$name} && $count{$name} == 1 ) {
            ( $value, my $sentence ) = _answer( $field, $answers->{$name}, $is_multiline{$name} );
            if ( defined $sentence ) { push @refused, $sentence; next }
        }
        push @pairs, map { [ $name, $_ ] } grep { defined } ref $value ? @$value : $value;
    }
    push @refused, _wrong_buttons( $form, \%is_answered );
    return { refused => \@refused } if @refused;

    my %data;
    push @{ $data{ $_->[0] } }, $_->[1] =~ s/\r\n?|\n/\r\n/gr for @pairs;    # the line ends of a form that is posted
    return { data => { map { $_ => @{ $data{$_} } == 1 ? $data{$_}[0] : $data{$_} } keys %data } };
}

sub _no_such_fields ( $unknown, $names ) {
    return if !@$unknown;
    my @named = splice @$unknown, 0, $MOST_LISTED;
    return (
        ( map { 'The form has no field ' . _quoted($_) . '.' } @named ),
        @$unknown ? 'Nor has it ' . @$unknown . ' more that were answered.' : (),
        @$names   ? 'Its fields are: ' . _few( $MOST_LISTED, map { _whole($_) } @$names ) . '.' : 'It has none that can be answered.',
    );
}

# What $answer makes the value of $field, a text or a list of texts, or undef and the sentence that says why it is none.
sub _answer ( $field, $answer, $is_multiline ) {
    my $name = _whole( $field->{name} );
    my $type = $field->{type};
    my $kind = _kind($answer);
    return undef, "$name was answered with null: leave it out to keep its value, or send " . ( $INSTEAD_OF_NULL{$type} // '"" to empty it' ) . '.' if $kind eq 'null';

    if ( $type eq 'yes_no' ) {
        my $tick = $field->{choices}[0]{value};
        return [] if $kind eq 'false' || $kind eq 'a list' && !@$answer;
        return $tick if $kind eq 'true' || $kind eq 'text' && $answer eq $tick;
        return undef, "$name takes true or false, and " . ( $kind eq 'text' ? _quoted($answer) : $kind ) . ' was given.';
    }

    my $is_list = $type eq 'choices';
    my @given   = $kind eq 'text' ? $answer : ();
    if ($is_list) {
        return [] if $kind eq 'false';
        @given = @$answer if $kind eq 'a list';
        my ($odd) = grep { $_ ne 'text' } map { _kind($_) } @given;
        $kind = "$odd in a list" if defined $odd;
    }
    return undef, "$name takes " . ( $is_list ? 'a list of values' : 'one value' ) . ", and $kind was given."
        if $kind ne 'text' && !( $is_list && $kind eq 'a list' );

    if ( $is_list || $type eq 'choice' ) {
        my $choices = $field->{choices};
        my %is_choice = map { $_->{value} => 1 } @$choices;
        my %is_given  = map { $_ => 1 } @given;
        my @wrong     = grep { !$is_choice{$_} } sort keys %is_given;
        return undef, _no_choice( $name, $choices, @wrong ) if @wrong;
        return "$answer" if !$is_list;
        return [ map { $_->{value} } grep { delete $is_given{ $_->{value} } } @$choices ];
    }

    return undef, "$name holds a character that no form can send." if $answer =~ /[\0\x{d800}-\x{dfff}]/;
    return undef, "$name takes one line, and a text with a line break was given." if !$is_multiline && $answer =~ /[\r\n]/;
    return "$answer";
}

# What was given as a value: text, which a number is too, or the words for what is none.
sub _kind ($value) {
    return 'null' if !defined $value;
    return $value ? 'true' : 'false' if builtin::is_bool($value) || blessed $value && $value isa JSON::PP::Boolean;
    return !ref $value ? 'text' : ref $value eq 'ARRAY' ? 'a list' : 'an object';
}

sub _no_choice ( $name, $choices, @wrong ) {
    my $which = @wrong == 1 ? 'is not a choice' : 'are not choices';
    my $has
        = !@$choices                ? 'It has none now.'
        : @$choices > $MOST_LISTED ? 'Its ' . @$choices . ' choices are with the field, where the form was given.'
        :                             'Its choices are: ' . join( ', ', map { _whole( $_->{value} ) . ' (' . _short( $_->{label} ) . ')' } @$choices ) . '.';
    return _few( 5, map { _quoted($_) } @wrong ) . " $which of $name. $has";
}

# Of the buttons that have a name a person presses one, unless one without a name sends the form.
sub _wrong_buttons ( $form, $is_answered ) {
    my %is_button = map { $_ => 1 } @{ $form->{buttons} // [] } or return;
    my @buttons = grep { $is_button{ $_->{name} } } @{ $form->{fields} };
    my @pressed = grep { $is_answered->{ $_->{name} } } @buttons;
    return 'Only one button can be pressed, and ' . _few( 5, map { _whole( $_->{name} ) } @pressed ) . ' were answered.' if @pressed > 1;
    return if @pressed || !any { $_->{required} } @buttons;
    my @choices = map { my $field = $_; map { [ $field->{name}, $_ ] } @{ $field->{choices} } } @buttons;
    return 'Say which: ' . _or( map { _short( $_->[1]{label} ) } @choices ) . '. That is '
        . _or( map { _whole( $_->[0] ) . ' with ' . _whole( $_->[1]{value} ) } @choices ) . '.';
}

# The first $most of @parts, and how many there are besides.
sub _few ( $most, @parts ) {
    my $more = @parts - $most;
    splice @parts, $most, $more, "$more more" if $more > 0;
    my $last = pop @parts;
    return @parts ? join( ', ', @parts ) . " and $last" : $last;
}

sub _or (@parts) { return join ', ', @parts[ 0 .. $#parts - 1 ], @parts > 1 ? "or $parts[-1]" : @parts }

# A name or a value in quotes and on one line, with the code of each character that shows as nothing.
sub _whole ($text) {
    return '"' . $text =~ s/(["\\])/\\$1/gr =~ s/([\p{C}\p{Default_Ignorable_Code_Point}\x{2800}]|(?! )\s)/sprintf '\u{%x}', ord $1/ger . '"';
}

# The same of one that was made up, which may be of any length.
sub _quoted ($text) { return _whole( _short($text) ) }

sub _short ($text) { return length $text > $MOST_QUOTED ? substr( $text, 0, $MOST_QUOTED ) . '…' : $text }

1;
