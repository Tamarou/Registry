# ABOUTME: What the page format's rules share: the kinds of field a form may hold, the types of value, and what a name or an address may be.
# ABOUTME: Also which characters cannot be seen, how a message quotes what was typed, and messages that more than one reader gives.
use 5.42.0;

package Registry::PageFormat::Kinds;

use Exporter   qw(import);
use List::Util qw(uniq);
use Registry::PageFormat::Nearest;

our @EXPORT_OK = qw(%SCHEMES %NAMES $LIST_NAME $FORM %KINDS %IS_REFUSED $REFUSED %TYPES %IS_KEY $ID $HIDDEN $NO_PHOTOS $SEEN keys_of type_of fits is_long_number cut wrong_word wrong_type unknown_key twice);

# What each kind of field takes: in order after its id, and then only as
# key=value. answer is the type of its answer, so of its default, min and max.
# Every kind takes @EVERY too, and needs a label.
my @EVERY = qw(label help required);
our %KINDS = (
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

# The only kind whose default may be more than one line.
$KINDS{textarea}{has_lines} = 1;

# Kinds that Markdown UI has and a page cannot hold, and what to say of one.
our %IS_REFUSED = map { $_ => 1 }
    qw(chart-line chart-bar chart-pie chart-scatter multiple-choice-question short-answer-question quiz);
our $REFUSED = 'Registry does not support charts, quizzes or questions.';

# The type of each key that has the same one in every kind.
my %TYPE_OF = (
    ( map { $_ => 'text' } qw(label placeholder help) ),
    choices   => 'list',
    required  => 'yes_no',
    step      => 'above_zero',
    maxlength => 'whole',
);

# Every key there is.
our %IS_KEY = map { $_ => 1 } @EVERY, map { ( @{ $_->{order} }, @{ $_->{also} // [] } ) } values %KINDS;

my $MOST_QUOTED = 60;

# What is said of anything written for a photo, on a page whose contract has none.
our $NO_PHOTOS = 'Photos cannot be used yet: leave them out.';

our $ID = qr/\A[A-Za-z][A-Za-z0-9_-]{0,63}\z/;

# What the name of each thing may be, for a page that uses it and for a contract
# that lists it, and what it holds in words, for a message. A list's stands
# inside a line, so that is also here on its own.
our $LIST_NAME = qr/[a-z][a-z0-9_]*+/;
my %AN_ID   = ( is => $ID, holds => 'letters, digits, hyphens and underscores, starting with a letter, 64 at most' );
our %NAMES  = (
    value => {
        is    => qr/\A[a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)*\z/,
        holds => 'small letters, digits and underscores, in parts joined by dots that each start with a letter',
    },
    list      => { is => qr/\A$LIST_NAME\z/,                       holds => 'small letters, digits and underscores, starting with a letter' },
    photo     => { is => qr/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/,         holds => 'small letters, digits and single hyphens' },
    form      => \%AN_ID,
    field     => \%AN_ID,
    component => { is => qr/\A[a-z][a-z0-9]*(?:-[a-z0-9]+)*\z/,    holds => 'small letters, digits and single hyphens, starting with a letter' },
    option    => { is => qr/\A[a-z][a-z0-9-]*\z/,                  holds => 'small letters, digits and hyphens, starting with a letter' },
);

# The kinds of address a link may have besides one of this site, and an example of each.
our %SCHEMES = (
    https  => 'https://www.example.com',
    http   => 'http://www.example.com',
    mailto => 'mailto:office@example.com',
    tel    => 'tel:+15550100',
);

# The names of a block that holds a form: ours, and Markdown UI's.
our $FORM = qr/\A(?:form|markdown-ui-widget)\z/;

my $NUMBER = qr/\A-?[0-9]+(?:\.[0-9]+)?\z/;
my $TIME   = qr/(?:[01][0-9]|2[0-3]):[0-5][0-9]/;

# A character that takes no room, such as one that text copied from the web may
# hold, and one that can be seen.
our $HIDDEN = qr/[\p{Default_Ignorable_Code_Point}\p{Cc}]/;
our $SEEN   = qr/(?!$HIDDEN)\S/;

# Whether this is a number with no more digits than Perl and a browser both keep.
my $MOST_DIGITS = 15;
my sub is_number ($text) { return $text =~ $NUMBER && $text =~ tr/0-9// <= $MOST_DIGITS }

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
# have a min and a max. in_json is what it must be in JSON, where that differs,
# and one that is_number may be a number there.
our %TYPES = (
    text => {
        must_be   => 'text in straight double quotes',
        in_json   => 'text in double quotes',
        such_as   => '"..."',
        is        => $ANY,
        is_text   => 1,
        is_quoted => 1,
    },
    choice => {
        must_be => 'one of the choices, with no brackets',
        in_json => 'one of the choices, in double quotes and with no brackets',
        such_as => 'red',
        is      => $ANY,
        is_text => 1,
    },
    choices => {
        must_be => 'one of the choices, or several in brackets, as in [red blue]',
        in_json => 'one of the choices in double quotes, or several in brackets, as in ["red", "blue"]',
        such_as => 'red',
        is      => $ANY,
        is_text => 1,
    },
    list => {
        must_be => 'a list in brackets, as in [red blue], or the name of one, as in @time_zones',
        such_as => '[red blue]',
    },
    yes_no => {
        must_be => 'yes or no, in small letters',
        in_json => 'true or false, with no quotes',
        such_as => 'yes',
        is      => sub ($text) { return $text =~ /\A(?:yes|no)\z/ },
    },
    number => {
        has_order => 1,
        is_number => 1,
        must_be   => 'a number of no more than 15 digits, such as 5 or -1.5',
        such_as   => '5',
        is        => sub ($text) { return is_number($text) },
    },
    above_zero => {
        is_number => 1,
        must_be   => 'a number above 0 of no more than 15 digits, such as 0.5',
        such_as   => '0.5',
        is        => sub ($text) { return is_number($text) && $text > 0 },
    },
    whole => {
        is_number => 1,
        must_be   => 'a whole number above 0 of no more than 15 digits, such as 80',
        such_as   => '80',
        is        => sub ($text) { return is_number($text) && $text =~ /\A0*[1-9][0-9]*\z/ },
    },
    date => {
        has_order => 1,
        must_be   => 'a day that exists, written as 2026-05-01',
        in_json   => 'a day that exists, written as "2026-05-01"',
        such_as   => '2026-05-01',
        is        => \&is_day,
    },
    time => {
        has_order => 1,
        must_be   => 'a time from 00:00 to 23:59, written as 09:30',
        in_json   => 'a time from 00:00 to 23:59, written as "09:30"',
        such_as   => '09:30',
        is        => sub ($text) { return $text =~ /\A$TIME\z/ },
    },
    datetime => {
        has_order => 1,
        must_be   => 'a day that exists and a time, written as 2026-05-01T09:30',
        in_json   => 'a day that exists and a time, written as "2026-05-01T09:30"',
        such_as   => '2026-05-01T09:30',
        is        => sub ($text) { return $text =~ /\A(.*)T$TIME\z/ && is_day("$1") },
    },
);

# Whether this would be a number, had it fewer digits.
sub is_long_number ($text) { return $text =~ $NUMBER && !is_number($text) }

# The keys a kind of field takes, and the type of each.
sub keys_of ($kind) { return uniq( @{ $KINDS{$kind}{order} }, @{ $KINDS{$kind}{also} // [] }, @EVERY ) }
sub type_of ( $kind, $key ) { return $TYPE_OF{$key} // $KINDS{$kind}{answer} // 'text' }

# Whether a part may stand in the place of a value of this type. Text there
# needs quotes: without them, words meant as something else would be taken for it.
sub fits ( $type, $part ) {
    return $part->{is} eq 'list' || $part->{is} eq 'ref' if $type eq 'list';
    return $part->{is} eq 'string' if $TYPES{$type}{is_quoted};
    return $TYPES{$type}{is}->( $part->{text} ) if defined $part->{text};
    return $type eq 'choices' && $part->{is} eq 'list';
}

# What was typed, as a message quotes it: never more than a line or so of it.
sub cut ($typed) { return length $typed > $MOST_QUOTED ? substr( $typed, 0, $MOST_QUOTED ) . "\x{2026}" : $typed }

# The message for a word that is wrong, unless a character that cannot be seen
# may be all that is wrong with it.
sub wrong_word ( $word, $message ) {
    return $message if $word !~ $HIDDEN;
    return 'There is a character here that cannot be seen: delete "' . cut( $word =~ s/$HIDDEN//gr ) . '" and type it again.';
}

sub twice ($key) { return "This field has its $key twice: take one out." }

sub wrong_type ( $key, $type, $is_json = 0 ) {
    return "The $key of this field must be " . ( $is_json && $TYPES{$type}{in_json} || $TYPES{$type}{must_be} ) . '.';
}

# $what does not take $key, but @takes.
sub unknown_key ( $what, $key, @takes ) {
    my $near = Registry::PageFormat::Nearest::nearest( $key, @takes );
    return "$what does not take " . cut($key) . ': '
        . ( defined $near ? "did you mean $near?" : 'it takes ' . join( ', ', @takes[ 0 .. $#takes - 1 ] ) . " and $takes[-1]." );
}

1;
