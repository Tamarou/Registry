# ABOUTME: Reads a platform web component block: its name on the opening line, then a heading and one option on each line.
# ABOUTME: What was read is kept beside every mistake, so that a mistaken block or option is not also called missing.
use 5.42.0;

package Registry::PageFormat::Component;

use Registry::PageFormat::Values;

# read( name => ..., rest => ..., text => ..., line => ... ) -> ( $component | undef, \@errors )
# name is the block's name, rest what follows it on the opening line, text the
# lines in the block, and line the line of the first of them.
sub read ( $class, %args ) {
    my $line = $args{line} - 1;
    my ( $heading, @options, @errors );
    for my $written ( split /\n/, $args{text} ) {
        $line++;
        my ( $name, $value ) = split ' ', $written, 2;
        next if !defined $name;
        $value = trim($value);
        my ( $parts, $wrong ) = Registry::PageFormat::Values->read( $value, $line );
        push @errors, @$wrong;
        if ( $name eq '#' ) {
            $heading = $parts;
            next;
        }
        push @options, { line => $line, name => $name, text => $value, parts => $parts };
    }
    return ( { type => 'component', line => $args{line} - 1, name => $args{name}, heading => $heading, options => \@options }, \@errors );
}

1;
