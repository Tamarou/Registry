# ABOUTME: Reads a platform web component block: its name on the opening line, then a heading and one option on each line.
# ABOUTME: What can be read is kept beside every mistake, so that a mistaken block or option is not also called missing.
use 5.42.0;

package Registry::PageFormat::Component;

use Registry::PageFormat::Kinds qw($HIDDEN $SEEN cut wrong_word);
use Registry::PageFormat::Values;

my $NAME        = qr/\A[a-z][a-z0-9]*(?:-[a-z0-9]+)*\z/;
my $OPTION_NAME = qr/\A[a-z][a-z0-9-]*\z/;

my %MESSAGE = (
    name => 'The name of a platform web component holds only small letters, digits and single hyphens, and starts with a letter, as in program-list:'
        . ' write it that way, or take it out to show this block as it is typed.',
    opening => 'Only its name stands on the opening line of a platform web component: put a heading and each option on lines of their own below it.',
    heading => 'Write a heading as one #, a space and its words, as in "# Open for registration".',
    second  => 'A platform web component has one heading: take this one out.',
    option  => 'Start this line with the name of an option in small letters, digits and hyphens, starting with a letter, then a space and its value, as in "location main-studio".',
);

# The words of a line that starts with #, or undef and a message.
my sub read_heading ($written) {
    my ($words) = $written =~ /\A#\s+(.*)/;
    return $words if ( $words // '' ) =~ $SEEN;
    return ( undef, $MESSAGE{heading} );
}

# The name and value of an option, and a message when it is written wrongly.
# The name is undef when it cannot be told.
my sub read_option ($written) {

    # location: main-studio and location = main-studio are slips. Taken as they
    # stand, the second would give a value that starts with =.
    my ( $typed, $sign, $value ) = $written =~ /\A([^\s:=]*+)\s*+([:=]*+)\s*+(.*)\z/;
    $value = '' if $value !~ $SEEN;

    # Capitals, underscores and what cannot be seen leave no doubt which name is meant.
    my $name = lc( $typed =~ s/$HIDDEN//gr ) =~ tr/_/-/r;
    return ( undef, '', wrong_word( $typed, $MESSAGE{option} ) ) if $name !~ $OPTION_NAME;
    return ( $name, '', 'Write a space and a value after "' . cut($name) . '", as in "location main-studio".' ) if $value eq '';
    return ( $name, $value ) if $name eq $typed && $sign eq '';
    return ( $name, $value, wrong_word( $typed,
        'Write an option as its name in small letters, digits and hyphens, then a space and its value, as in "' . cut("$name $value") . '".' ) );
}

# read( name => ..., rest => ..., text => ..., line => ... ) -> ( $component | undef, \@errors )
# name is the block's name, rest what follows it on the opening line, text the
# lines in the block, and line the line of the first of them.
sub read ( $class, %args ) {
    my $line = $args{line} - 1;
    return ( undef, [ { line => $line, code => 'component', message => wrong_word( $args{name}, $MESSAGE{name} ), lost => 'component' } ] )
        if $args{name} !~ $NAME;

    my %component = ( type => 'component', line => $line, name => $args{name}, heading => undef, options => [] );
    my ( @errors, %is_there );
    my $refuse = sub ($message) { push @errors, { line => $line, code => 'component', message => $message } };
    my $cut_up = sub ($text) {
        my ( $parts, $wrong ) = Registry::PageFormat::Values->read( $text, $line );
        push @errors, @$wrong;
        return $parts;
    };

    $refuse->( $MESSAGE{opening} ) if $args{rest} =~ $SEEN;
    for my $written ( map {trim($_)} split /\n/, $args{text} ) {
        $line++;
        next if $written !~ $SEEN;

        if ( $written =~ /\A#/ ) {
            my ( $words, $message ) = read_heading($written);
            $message //= $MESSAGE{second} if $component{heading};
            $refuse->($message) if defined $message;
            $component{heading} //= $cut_up->($words) if defined $words;
            next;
        }

        my ( $name, $value, $message ) = read_option($written);
        $message = 'The option "' . cut($name) . '" is here twice: take one out.' if defined $name && $is_there{$name}++;
        $refuse->($message) if defined $message;
        next if !defined $name || $is_there{$name} > 1;
        push @{ $component{options} }, { line => $line, name => $name, text => $value, parts => $cut_up->($value) };
    }
    return ( \%component, \@errors );
}

1;
