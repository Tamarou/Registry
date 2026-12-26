# ABOUTME: Makes themes for a test in temporary folders: a version's class from pieces of Perl, and its files.
# ABOUTME: Nothing here is shipped. The folders go when the test ends.
use 5.42.0;

package Test::Registry::MadeTheme;

use Exporter 'import';
use Mojo::File qw(tempdir);

our @EXPORT_OK = qw( component_class keep_folder make_theme write_file write_version );

# Where the classes of the themes made here are found.
my $classes = tempdir;
push @INC, "$classes";

my @kept;    # the folders, which go when nothing holds them
sub keep_folder () {
    push @kept, my $folder = tempdir;
    return $folder;
}

sub write_file ( $file, $bytes ) {
    $file->dirname->make_path;
    $file->spew($bytes);
    return $file;
}

# Writes the class of version $number of a theme. %has holds the Perl that each
# method returns, and besides, more Perl for the file.
sub write_version ( $namespace, $number, %has ) {
    my %returns = ( contracts => '{}', components => '()', general => '()', %has );
    my $besides = delete $returns{besides} // '';
    my $methods = join '', map {"sub $_ { return $returns{$_} }\n"} sort keys %returns;
    write_file( $classes->child( split( /::/, $namespace ), "V$number.pm" ),
        "use 5.42.0;\nuse Object::Pad;\nuse Registry::Theme::Component;\n$besides\npackage ${namespace}::V$number;\n$methods\n1;\n" );
    return;
}

# The Perl of a platform web component's class. %methods holds what each method returns.
sub component_class ( $class, %methods ) {
    my %returns = ( name => q{'made-note'}, describe => q{'A note.'}, roles => q{'everyone'}, %methods );
    my $methods = join ' ', map {"method $_ { return $returns{$_} }"} grep { defined $returns{$_} } sort keys %returns;
    return "class $class :isa(Registry::Theme::Component) { $methods }\n";
}

# A theme with one version and a name of its own, made of the Perl in %has and
# the files in %$files, by their path in the version's folder. Returns the
# arguments that Registry::Theme->version takes after the number.
my $made = 0;
sub make_theme ( $files, %has ) {
    my $namespace = 'MadeForTest::Theme' . ++$made;
    write_version( $namespace, 1, %has );
    my $root = keep_folder();
    write_file( $root->child( 1, $_ ), $files->{$_} ) for keys %$files;
    return ( root => "$root", namespace => $namespace );
}

1;
