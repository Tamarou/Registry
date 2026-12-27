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

# Contracts, each with a name for people and a sentence for all that it holds, unless it has a describe of its own, and
# with an example, if it has data and none of its own. What is no contract is left as it is, for the theme to refuse.
sub filled_in ($contracts) {
    return $contracts if ref $contracts ne 'HASH';
    my %whole = %$contracts;
    $_ = { example => sub ($db) { return {} }, %$_ } for grep { ref eq 'HASH' && $_->{data} } values %whole;
    for my $name ( grep { ref $whole{$_} eq 'HASH' && !exists $whole{$_}{describe} } keys %whole ) {
        my ( $values, $lists, $forms ) = map { $_ // {} } $whole{$name}->@{qw(values lists forms)};
        my $say = sub (@things) { return { map { $_ => "What $_ is." } @things } };
        $whole{$name} = {
            $whole{$name}->%*,
            describe => {
                page   => "The page $name",
                values => $say->( ref $values eq 'ARRAY' ? @$values : () ),
                lists  => $say->( ref $lists eq 'ARRAY'  ? @$lists  : () ),
                fields => { map { $_ => $say->( keys %{ $forms->{$_}{fields} // {} } ) } keys %$forms },
            },
        };
    }
    return \%whole;
}

# Writes the class of version $number of a theme. %has holds the Perl that each
# method returns, and besides, more Perl for the file. A contract without describe,
# or without an example it needs, gets one, unless bare is true.
sub write_version ( $namespace, $number, %has ) {
    my %returns = ( contracts => '{}', components => '()', general => '()', %has );
    my $besides = delete $returns{besides} // '';
    $returns{contracts} = __PACKAGE__ . "::filled_in($returns{contracts})" if !delete $returns{bare};
    my $methods = join '', map {"sub $_ { return $returns{$_} }\n"} sort keys %returns;
    write_file( $classes->child( split( /::/, $namespace ), "V$number.pm" ),
        "use 5.42.0;\nuse Object::Pad;\nuse Registry::Theme::Component;\n$besides\npackage ${namespace}::V$number;\n$methods\n1;\n" );
    return;
}

# Options, each with a sentence, unless it has a describe of its own.
sub with_option_sentences ($options) {
    return $options if ref $options ne 'HASH';
    return { map { $_ => { describe => "What $_ is.", %{ $options->{$_} // {} } } } keys %$options };
}

# The Perl of a platform web component's class. %methods holds what each method returns. An option without describe
# gets one, and so does a component without an example that is not for everyone, unless bare is true.
sub component_class ( $class, %methods ) {
    my $is_bare = delete $methods{bare};
    $methods{options} = __PACKAGE__ . "::with_option_sentences($methods{options})" if defined $methods{options} && !$is_bare;
    my %returns = ( name => q{'made-note'}, describe => q{'A note.'}, roles => q{'everyone'}, %methods );
    $returns{example} //= '{}' if !$is_bare && ( $returns{roles} // '' ) ne q{'everyone'};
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
