# ABOUTME: Reads a platform web component block: its name on the opening line, then a heading and one option on each line.
# ABOUTME: What can be read is kept beside every mistake, so that a mistaken block or option is not also called missing.
use 5.42.0;

package Registry::PageFormat::Component;

use List::Util qw(any);
use Registry::PageFormat::Kinds qw($HIDDEN $SEEN cut wrong_word);
use Registry::PageFormat::Values;

my $NAME        = qr/\A[a-z][a-z0-9]*(?:-[a-z0-9]+)*\z/;
my $OPTION_NAME = qr/\A[a-z][a-z0-9-]*\z/;

# A character that cannot be seen, or a space.
my $UNSEEN = qr/(?:\s|$HIDDEN)/;

my %MESSAGE = (
    name => 'The name of a platform web component holds only small letters, digits and single hyphens, with no spaces, and starts with a letter, as in program-list:'
        . ' write it that way, or take it out to show this block as it is typed.',
    opening => 'Only its name stands on the opening line of a platform web component: a name has no spaces, as in program-list,'
        . ' and a heading and each option go on lines of their own below it.',
    heading => 'Write a heading as one #, a space and its words, as in "# Open for registration".',
    second  => 'A platform web component has one heading: take this one out.',
    option  => 'Start this line with the name of an option in small letters, digits and hyphens, starting with a letter, then a space and its value,'
        . ' as in "location main-studio"',
);

# The words of a line that starts with #, or undef and a message.
my sub read_heading ($written) {
    my ($words) = $written =~ /\A#\s+(.*)/;
    return $words if ( $words // '' ) =~ $SEEN;
    return ( undef, $MESSAGE{heading} );
}

# Text in straight quotes.
my sub quoted ($text) { return '"' . $text =~ s/(["\\])/\\$1/gr . '"' }

# The value of an option, how a message shows it, and what is wrong with its
# quotes, if anything: curly, open, or hidden for a character beside them.
# Straight ones around all of it are not part of it, and inside them \" is a
# quotation mark, as in forms.
my sub read_value ($typed) {
    if ( $typed =~ /\A"([^"\\]*+(?:\\.[^"\\]*+)*+)"\z/ ) {
        my $inside = $1;
        return ( $inside =~ s/\\(["\\])/$1/gr, $typed );
    }

    # One of the two may be straight, but not both. An apostrophe, as in the
    # '90s, curls the other way from a single one that opens.
    my ($inside) = $typed =~ /\A(?!".*"\z)["\x{201c}-\x{201f}]([^"\x{201c}-\x{201f}]*+)["\x{201c}-\x{201f}]\z/;
    ($inside) = $typed =~ /\A[\x{2018}\x{201a}\x{201b}]([^\x{2018}-\x{201b}]*+)\x{2019}\z/ if !defined $inside;
    return ( $inside, quoted($inside), 'curly' ) if defined $inside;

    # A quotation mark anywhere else may be meant, as in 5" pipe.
    if ( $typed =~ /\A"([^"\\]*+(?:\\.[^"\\]*+)*+\\?)\z/ ) {
        my $text = $1;
        $text =~ s/\\(["\\])/$1/g;
        return ( $text, quoted($text), 'open' );
    }
    my ($unclosed) = $typed =~ /\A[\x{201c}-\x{201f}]([^"\x{201c}-\x{201f}]*+)\z/;
    return ( $unclosed, quoted($unclosed), 'open' ) if defined $unclosed;

    # What cannot be seen beside quotes would make them part of the value.
    my $bare = $typed =~ s/\A$UNSEEN++|(?<!$UNSEEN)$UNSEEN++\z//gr;
    if ( $bare ne $typed ) {
        my ( $value, $shown ) = __SUB__->($bare);
        return ( $value, $shown, 'hidden' ) if $value ne $bare;
    }
    return ( $typed, $typed );
}

# The name and value of an option, and a message when it is written wrongly.
# The name is undef when it cannot be told. A line of a component that
# $has_heading is not told how to be one.
my sub read_option ( $written, $has_heading ) {
    my ( $typed, $rest ) = $written =~ /\A([^\s:=]*+)(.*)\z/;

    # location: main-studio, location=main-studio and location = main-studio are
    # slips. Any other sign belongs to the value, as in text :) does, and so does
    # a second one that differs, as in emoji=:smile:.
    my ( $before, $sign, $after ) = $rest =~ /\A(\s*+)(:++|=*+)(.*)\z/;
    ( $sign, $after ) = ( '', $sign . $after ) if $before ne '' && "$sign$after" !~ /\A[:=](?:\s|\z)/;
    my ( $value, $shown, $slip ) = read_value( trim($after) );

    # Capitals, underscores and what cannot be seen leave no doubt which name is
    # meant. What stands before :// is no name: that is an address. This is not
    # lc, which warns of half a character.
    my $name = $typed =~ s/$HIDDEN//gr =~ tr/A-Z_/a-z-/r;
    return ( undef, '', wrong_word( $typed, $MESSAGE{option} . ( $has_heading ? '.' : ', or with # and a space if it is the heading.' ) ) )
        if $name !~ $OPTION_NAME || $rest =~ m{\A://};

    my $is_empty = $value !~ $SEEN;
    $value = '' if $is_empty;
    my $option = cut( $is_empty ? $name : "$name $shown" );
    my $keep   = $sign eq '' ? '' : ', or put the value in quotes if the ' . cut($sign) . ' is part of it';

    if ( $sign eq '' && $typed ne $name && $typed =~ tr/A-Z/a-z/r eq $name && !$has_heading ) {
        $option .= ', a space and its value' if $is_empty;
        return ( $name, $value, "Write $option if this is an option, or # " . cut($written) . ' if it is the heading.' );
    }
    return ( $name, $value, wrong_word( $typed, qq(Write a space and a value after "$option", as in "location main-studio"$keep.) ) ) if $is_empty;
    return ( $name, $value, wrong_word( $typed, "An option is its name in small letters, digits and hyphens, then a space and its value: write $option$keep." ) )
        if $sign ne '' || $name ne $typed;
    return ( $name, $value, "There is a character beside the quotes of this value that cannot be seen: delete the line and type it again, as in $option." )
        if ( $slip // '' ) eq 'hidden';
    return ( $name, $value, "Use straight quotes in place of curly ones, as in $option, or none: to show them, put them inside straight quotes." )
        if ( $slip // '' ) eq 'curly';
    return ( $name, $value, "The quote before this value is never closed: put one after it too, as in $option, or take it out." ) if defined $slip;
    return ( $name, $value );
}

# read( name => ..., rest => ..., text => ..., line => ..., mistakes => ... ) -> $component | undef
# name is the block's name, rest what follows it on the opening line, text the
# lines in the block, and line the line of the first of them. Each error goes
# into mistakes, because a block may have as many as the page has lines.
sub read ( $class, %args ) {
    my $line     = $args{line} - 1;
    my $mistakes = $args{mistakes};
    my $refuse   = sub ( $message, @lost ) { $mistakes->add( { line => $line, code => 'component', message => $message, @lost } ) };
    if ( $args{name} !~ $NAME ) {
        $refuse->( wrong_word( $args{name}, $MESSAGE{name} ), lost => 'component' );
        return undef;
    }

    my %component = ( type => 'component', line => $line, name => $args{name}, heading => undef, options => [] );
    my %is_there;
    my $cut_up = sub ($text) {
        my ( $parts, $wrong ) = Registry::PageFormat::Values->read( $text, $line );
        $mistakes->add(@$wrong);
        return $parts;
    };

    if ( $args{rest} =~ $SEEN ) {
        $refuse->( $MESSAGE{opening} );

        # program list means program-list. What follows a name that has its
        # hyphen is more likely an option.
        my $joined = join '-', $args{name}, split ' ', $args{rest};
        $component{name} = $joined if $args{name} !~ /-/ && $joined =~ $NAME;
    }
    my @lines       = map {trim($_)} split /\n/, $args{text};
    my $has_heading = any { /\A#/ && defined( ( read_heading($_) )[0] ) } @lines;
    for my $written (@lines) {
        $line++;
        next if $written !~ $SEEN;

        if ( $written =~ /\A#/ ) {
            my ( $words, $message ) = read_heading($written);
            $message = $MESSAGE{second} if $component{heading} || !defined $words && $has_heading;
            $refuse->($message) if defined $message;
            $component{heading} //= $cut_up->($words) if defined $words;
            next;
        }

        my ( $name, $value, $message ) = read_option( $written, $has_heading );
        $message = 'The option "' . cut($name) . '" is here twice: take one out.' if defined $name && $is_there{$name}++;
        $refuse->($message) if defined $message;
        next if !defined $name || $is_there{$name} > 1;
        push @{ $component{options} }, { line => $line, name => $name, text => $value, parts => $cut_up->($value) };
    }
    return \%component;
}

1;
