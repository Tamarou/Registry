# ABOUTME: Reads JSON into plain data that says what each value was written as, and turns the values of a field into parts.
# ABOUTME: The parts are those that a line of the short form gives, so that the same rules can check both.
use 5.42.0;

package Registry::PageFormat::Json;

use Cpanel::JSON::XS       qw();
use Cpanel::JSON::XS::Type qw(JSON_TYPE_BOOL JSON_TYPE_STRING);
use Exporter               qw(import);
use Registry::PageFormat::Kinds qw(%TYPES $HIDDEN);
use Registry::PageFormat::Line;

our @EXPORT_OK = qw(read_json part_for);

# What to say of JSON that cannot be read, by what the module says of it.
my @WHY = (
    [ qr/\ADuplicate keys/      => 'The name that stands here is already used inside the same { }: take one of the two out.' ],
    [ qr/maximum nesting/       => 'Too many { or [ stand inside each other here: take some out.' ],
    [ qr/\Ainvalid character/   => 'Text needs its closing quotation mark on the line it starts on: add it, or write \n for a new line inside the text and \t for a tab.' ],
    [ qr/surrogate|hex|escape/  => 'There is a \ in this text that does not belong there: write \\\\ for a \ itself, \" for a quotation mark, and any other character, one written with \u too, as it is.' ],
    [ qr/\Agarbage/             => 'There is something here after the end of the JSON: take it out, and write a second form in a block of its own.' ],
);
my $CANNOT_READ = 'This JSON cannot be read: look in this line, and in the one before, for a comma that is missing or one too many,'
    . ' a missing bracket or quotation mark, or text with no quotation marks around it.';

# What to say when the character that cannot be read is one of these.
my @CHARACTERS = (
    [ $HIDDEN                       => 'There is a character here that cannot be seen: delete the start of this line and type it again.' ],
    [ qr/[^\S \t\r\n]/              => 'There is a character here that looks like a space and is not one: delete it and type a space.' ],
    [ qr/['\x{2018}\x{2019}]/       => 'Use double quotes, as in "id", in place of single quotes.' ],
    [ qr/[\x{201a}-\x{201f}]/       => 'Use plain double quotes, as in "id", in place of curly quotes.' ],
);

# The number as it would be typed. Perl writes a small one as 1e-05.
my sub typed ($number) {
    return "$number" =~ /e-/ ? sprintf( '%.20f', $number ) =~ s/0+\z//r : "$number";
}

# What was read, as { is, and text or of }. The module gives a large number as
# a string, so only the types that it gives apart tell the two from each other.
my sub plain ( $value, $type ) {
    no warnings 'recursion';    # the module stops at 512 levels
    return { is => 'object', of => { map { $_ => __SUB__->( $value->{$_}, $type->{$_} ) } keys %$value } } if ref $value eq 'HASH';
    return { is => 'list', of => [ map { __SUB__->( $value->[$_], $type->[$_] ) } keys @$value ] } if ref $value eq 'ARRAY';
    return { is => 'null' } if !defined $value;
    return { is => 'bool',   text => $value ? 'yes' : 'no' } if $type == JSON_TYPE_BOOL;
    return { is => 'string', text => $value } if $type == JSON_TYPE_STRING;
    return { is => 'number', text => typed($value) };
}

# read_json($text) -> what it holds, or undef, how many lines stand before the
# one that cannot be read, and a message.
sub read_json ($text) {

    # So that what is missing at the end is missing from the last line. Without
    # the look behind, a long run of spaces would be tried from each of them.
    $text =~ s/(?<!\s)\s++\z//;

    my ( $value, $type );
    my $is_read = eval { $value = Cpanel::JSON::XS->new->decode( $text, $type ); 1 };
    return plain( $value, $type ) if $is_read;

    my $error = $@;
    my ($offset) = $error =~ /at character offset ([0-9]+)/;
    my $before   = substr $text, 0, $offset // 0;
    my $there    = substr $text, $offset // 0, 1;
    my ($why) = ( ( grep { $error =~ $_->[0] } @WHY ), ( grep { $there =~ $_->[0] } @CHARACTERS ) );
    return ( undef, $before =~ tr/\n//, $why ? $why->[1] : $CANNOT_READ );
}

# A choice, or undef when it is not written as one. What it lacks is left empty.
my sub choice_in ($written) {
    return { value => $written->{text}, label => $written->{text} } if $written->{is} eq 'string';
    return undef if $written->{is} ne 'object';    # undef and not nothing, as part_for looks for it in a list
    my %of     = %{ $written->{of} };
    my %choice = map { $_ => delete $of{$_} // { is => 'string', text => '' } } qw(value label);
    return undef if %of || grep { $_->{is} ne 'string' } values %choice;
    return { map { $_ => $choice{$_}{text} } keys %choice };
}

# The part that a line of the short form would give for this value of a key of
# this type. One that the type cannot be written as gives a part with no text.
sub part_for ( $type, $written ) {
    my $is      = $written->{is};
    my $nothing = { is => 'nothing' };
    if ( $is eq 'string' && $type eq 'list' ) {
        my ($parts) = $written->{text} =~ /\A@/ ? Registry::PageFormat::Line->read( $written->{text} ) : ();
        return $parts && @$parts == 1 ? $parts->[0] : $nothing;
    }
    return $type ne 'yes_no' ? $written : $nothing if $is eq 'string';
    return $type eq 'yes_no' ? $written : $nothing if $is eq 'bool';
    return $TYPES{$type}{is_number} ? $written : $nothing if $is eq 'number';
    return $nothing if $is ne 'list' || $type ne 'list' && $type ne 'choices';

    # What is chosen at first is named by its value alone.
    my @items = map { $type eq 'list' || $_->{is} eq 'string' ? choice_in($_) : undef } @{ $written->{of} };
    return ( grep { !defined } @items ) ? $nothing : { is => 'list', items => \@items };
}

1;
