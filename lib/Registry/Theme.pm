# ABOUTME: One numbered version of a theme: its page sources, their contracts and its platform web components, never mixed with another's.
# ABOUTME: Refuses a version with a fault when it is loaded, and a page with a mistake when it is first asked for.
use 5.42.0;
use Object::Pad;

package Registry::Theme;

use Carp         qw(croak);
use List::Util   qw(any max uniq);
use Mojo::File   qw(curfile path);
use Mojo::Loader qw(find_modules load_class);
use Mojo::Util   qw(decode);
use Registry::DAO::User;
use Registry::PageFormat;
use Registry::PageFormat::Check;
use Registry::PageFormat::Document;
use Registry::PageFormat::Kinds qw($SEEN);
use Registry::PageFormat::Mistakes;
use Registry::Theme::Component;

# Found once, while a relative path to this file still leads here.
my $HOME = curfile->to_abs->dirname->dirname->dirname;

my $NUMBER = qr/[1-9][0-9]*/;
my $PART   = qr/[a-z0-9_-]+/;
my $SCRIPT = qr{\A/js/(?:[\w-]+/)*[\w.-]+\.js\z}a;

# What a contract holds: what Registry::PageFormat::Check takes, and what only a theme reads.
my @CHECKED = qw(values lists photos forms components);
my @OWN     = qw(title layout description frame data example describe);
my %LAYOUTS = map { $_ => 1 } qw(workflow app);
my %FRAMES  = map { $_ => 1 } qw(contained full);

# What the theme says, for people, of the value that it adds to every contract.
my $TENANT_NAME = 'The name of your business.';

# What an option that is a record may be a record of.
my %RECORDS = map { $_ => 1 } qw(location program-type);

# A contract is checked against this page when a theme is loaded, for what is wrong with the contract itself.
my $EMPTY_PAGE = Registry::PageFormat->parse('');

my %loaded;    # each theme there is, by its folder, namespace and number

# The folder and the namespace that these arguments mean.
my sub place (%where) {
    my ($unknown) = sort grep { !/\A(?:root|namespace)\z/ } keys %where;
    croak "Registry::Theme takes root and namespace, not $unknown" if defined $unknown;

    my $root = path( $where{root} // $HOME->child('themes') )->to_abs;
    croak "There is no folder $root" if !-d $root;
    return ( $root, $where{namespace} // __PACKAGE__ );
}

my sub numbers_in ($namespace) {
    return map {/::V($NUMBER)\z/} find_modules($namespace);
}

# The files under a version's pages, by the page's name, and the paths of those
# that no page's name can reach. Hidden files, such as an editor's, are not seen.
my sub page_files ( $root, $number ) {
    my $folder = $root->child( $number, 'pages' );
    my ( %files, @unreachable );
    for my $file ( $folder->list_tree->each ) {
        my $path = $file->to_rel($folder)->to_string;
        if ( $path =~ m{\A($PART/$PART)\.md\z} ) { $files{$1} = $file }
        else                                    { push @unreachable, $path }
    }
    return ( \%files, @unreachable );
}

my sub is_text ($given) { return defined $given && !ref $given && $given =~ $SEEN }

# The options of a component as check takes them, which is without of and describe. What is
# not a hash is left as it is, for check to refuse.
my sub checked_options ($options) {
    return $options if ref $options ne 'HASH';
    my %checked = %$options;
    for my $about ( grep { ref eq 'HASH' } values %checked ) {
        $about = { %$about{ grep { !/\A(?:of|describe)\z/ } keys %$about } };
    }
    return \%checked;
}

# Dies for what is wrong with a contract itself; gives the errors of the page.
my sub check ( $contract, $page = $EMPTY_PAGE ) {
    my %checked = %$contract{ grep { exists $contract->{$_} } @CHECKED };
    if ( ref $checked{components} eq 'HASH' ) {
        my %components = %{ $checked{components} };
        for my $about ( grep { ref eq 'HASH' && exists $_->{options} } values %components ) {
            $about = { %$about, options => checked_options( $about->{options} ) };
        }
        $checked{components} = \%components;
    }
    return Registry::PageFormat::Check->check( $page, \%checked );
}

# Makes a platform web component, or dies for what it may not be.
my sub component_of ($class) {
    my $failure = load_class($class);
    die $failure if ref $failure;
    die "there is no class $class\n" if $failure;
    die "$class is not a Registry::Theme::Component\n" if !$class->isa('Registry::Theme::Component');
    my $component = $class->new;
    die "$class has no name\n" if !is_text( scalar $component->name );
    return $component;
}

my sub check_component ( $component, $file ) {
    die "describe gives no text\n" if !is_text( scalar $component->describe );

    my $options = $component->options;
    check( { components => { $component->name => { options => $options } } } );
    for my $name ( sort keys %{ $options // {} } ) {
        my $about = $options->{$name} // {};
        if ( ( $about->{type} // 'text' ) ne 'record' ) {
            die "the option $name is not a record, so it cannot have of\n" if exists $about->{of};
            next;
        }
        my $of = $about->{of} // 'nothing';
        die "the option $name is a record, and its of is $of: it can be @{[ sort keys %RECORDS ]}\n" if !$RECORDS{$of};
    }
    my ($missing) = sort grep { !is_text( ( $options->{$_} // {} )->{describe} ) } keys %{ $options // {} };
    die "there is no sentence for the option $missing: give it describe\n" if defined $missing;

    my $roles = $component->roles;
    my %known = map { $_ => 1 } @Registry::DAO::User::USER_TYPES;
    my $is_known = ref $roles eq 'ARRAY' ? @$roles && !any { !$known{ $_ // '' } } @$roles : ( $roles // '' ) eq 'everyone';
    die "roles must say who may see it: 'everyone', or a list of @{[ sort keys %known ]}\n" if !$is_known;

    my $is_for_everyone = $roles eq 'everyone';
    my $has_example     = $component->can('example');
    die "it needs example, which stands in for data where nobody real may be shown\n" if !$is_for_everyone && !$has_example;
    die "its example would never be shown, because its roles are everyone\n"          if $is_for_everyone  && $has_example;

    die "there is no file $file\n" if !-f $file;

    my $script = $component->script // return;
    die "the script $script is not a file under /js/ that Registry serves\n" if $script !~ $SCRIPT || !-f $HOME->child("public$script");
    return;
}

# The sentences in $given, by name, or death unless there is one for each of @names, and none besides. $called is what
# a message calls one, with %s where its name stands.
my sub sentences ( $given, $where, $called, @names ) {
    $given //= {};
    die "describe: $where must be a hash\n" if ref $given ne 'HASH';
    my ($missing) = sort grep { !is_text( $given->{$_} ) } @names;
    die sprintf( "describe has no sentence for $called\n", $missing ) if defined $missing;
    my %is_there = map { $_ => 1 } @names;
    my ($needless) = sort grep { !$is_there{$_} } keys %$given;
    die sprintf( "describe has a sentence for $called, which the contract lacks\n", $needless ) if defined $needless;
    return {%$given};
}

# What a contract says of its page for the people who edit it, or death for what is missing or needless.
# $whole has passed check, and holds what the theme adds.
my sub described ($whole) {
    my $given = $whole->{describe} // {};
    die "describe must be a hash\n" if ref $given ne 'HASH';
    my %takes = map { $_ => 1 } qw(page values lists fields);
    my ($unknown) = sort grep { !$takes{$_} } keys %$given;
    die "describe cannot hold $unknown: it takes @{[ sort keys %takes ]}\n" if defined $unknown;
    die "describe needs page, which is what people call the page\n"        if !is_text( $given->{page} );

    my $forms  = $whole->{forms}  // {};
    my $fields = $given->{fields} // {};
    die "describe: its fields must be a hash\n" if ref $fields ne 'HASH';
    my ($needless) = sort grep { !exists $forms->{$_} } keys %$fields;
    die "describe has sentences for the form $needless, which the contract lacks\n" if defined $needless;

    my $values = $given->{values} // {};
    $values = { 'tenant.name' => $TENANT_NAME, %$values } if ref $values eq 'HASH';
    return {
        page   => $given->{page},
        values => sentences( $values,        'its values', 'the value %s', @{ $whole->{values} } ),
        lists  => sentences( $given->{lists}, 'its lists',  'the list %s',  @{ $whole->{lists} // [] } ),
        fields => { map { $_ => sentences( $fields->{$_}, "its fields of the form $_", "the field %s of the form $_", keys %{ $forms->{$_}{fields} // {} } ) } sort keys %$forms },
    };
}

# A contract with all that the theme adds to it, or death for what it may not hold.
my sub complete ( $contract, $components, $general ) {
    die "the contract must be a hash\n" if ref $contract ne 'HASH';
    my %takes = map { $_ => 1 } @CHECKED, @OWN;
    my ($unknown) = sort grep { !$takes{$_} } keys %$contract;
    die "the contract cannot hold $unknown: it takes @{[ sort keys %takes ]}\n" if defined $unknown;

    my %whole = ( frame => 'contained', %$contract );
    die "the contract needs a title\n" if !is_text( $whole{title} );
    for my $case ( [ layout => \%LAYOUTS ], [ frame => \%FRAMES ] ) {
        my ( $key, $known ) = @$case;
        my $given = $whole{$key} // 'missing';
        die "the $key is $given: it can be @{[ sort keys %$known ]}\n" if !$known->{$given};
    }
    die "the description must be text\n" if exists $whole{description} && !is_text( $whole{description} );
    for my $key ( grep { exists $whole{$_} && ref $whole{$_} ne 'CODE' } qw(data example) ) { die "$key must be code\n" }
    die "it has data, so it needs example: code that gives what its step would prepare, for nobody real\n" if $whole{data} && !$whole{example};
    check( \%whole );

    my %uses = ( ( map { $_ => {} } @$general ), %{ $whole{components} // {} } );
    for my $name ( sort keys %uses ) {
        my $component = $components->{$name} // die "the theme has no platform web component $name\n";
        die "$name takes its options from its class, so the contract cannot hold them\n" if exists $uses{$name}{options};
        $uses{$name} = { %{ $uses{$name} // {} }, options => $component->options // {} };
    }
    $whole{components} = \%uses;
    $whole{values}     = [ uniq 'tenant.name', @{ $whole{values} // [] } ];
    $whole{describe}   = described( \%whole );
    return \%whole;
}

# The errors of a page's text, which is characters, and the page, or undef when there are any.
my sub read_text ( $name, $text, $contract ) {
    my $document = Registry::PageFormat->parse($text);
    my $errors   = check( $contract, $document );
    return ( $errors, @$errors ? undef : { name => $name, document => $document, contract => $contract } );
}

# The characters of a page's file, or death.
my sub characters_of ( $name, $bytes ) {

    # UTF-16 can pass for UTF-8 with a zero byte beside each letter.
    return ( $bytes =~ /\0/ ? undef : decode( 'UTF-8', $bytes ) ) // die "page $name: its file is not saved as UTF-8\n";
}

# Reads a page's file, or dies with its first mistake.
my sub read_page ( $name, $bytes, $contract ) {
    my ( $errors, $page ) = read_text( $name, characters_of( $name, $bytes ), $contract );
    die "page $name, line $errors->[0]{line}: $errors->[0]{message}\n" if !$page;
    return $page;
}

class Registry::Theme {
    field $number    :param :reader;
    field $root      :param :reader;
    field $namespace :param :reader;

    # Each by its name. Nothing that is asked for ever becomes a path.
    field %files;
    field %contracts;
    field %components;
    field %pages;    # { page } or { death }, once read

    ADJUST {
        my $class = "${namespace}::V$number";
        my $try   = sub ( $what, $code ) {
            my $result;
            eval { $result = $code->(); 1 } or die "$class: $what$@";
            return $result;
        };
        $try->( '', sub { my $failure = load_class($class); die ref $failure ? $failure : "it cannot be found\n" if $failure } );

        for my $made ( map { my $of = $_; $try->( 'components: ', sub { component_of($of) } ) } $class->components ) {
            my $name = $made->name;
            my $what = "the platform web component $name: ";
            $try->( $what, sub { die "there are two of this name\n" if $components{$name}; check_component( $made, $self->_component_path($name) ) } );
            $components{$name} = $made;
        }
        my @general = $class->general;
        for my $name (@general) {
            $try->( 'general: ', sub { die "the theme has no platform web component $name\n" if !$components{$name} } );
        }

        my ( $found, @unreachable ) = page_files( $root, $number );
        %files = %$found;
        $try->( '', sub { die "no page can be reached at pages/$unreachable[0]: name it <workflow>/<step>.md, in small letters, digits, hyphens and underscores\n" } )
            if @unreachable;

        my $given = $class->contracts;
        $try->( '', sub { die "contracts must be a hash\n" } ) if ref $given ne 'HASH';
        for my $name ( sort { $a cmp $b } uniq( keys %files, keys %$given ) ) {
            $contracts{$name} = $try->( "page $name: ", sub {
                die "it has no contract\n"                                                            if !exists $given->{$name};
                die "it has a contract and no file\n"                                                 if !$files{$name};
                die "a page cannot be called index, because Registry looks for that as an .ep file\n" if $name =~ m{/index\z};
                return complete( $given->{$name}, \%components, \@general );
            } );
        }
    }

    # version( $number, %where ) -> the theme, one object in a process for the same
    # arguments. %where is root, the folder that holds 1/, 2/ and so on, and
    # namespace, under which its class is V1, V2 and so on.
    sub version ( $class, $number, %where ) {
        my ( $root, $namespace ) = place(%where);
        $number //= '';
        return $loaded{"$root\0$namespace\0$number"} //= do {
            croak "There is no version $number of the theme $namespace" if !any { $_ eq $number } numbers_in($namespace);
            $class->new( number => $number, root => $root, namespace => $namespace );
        };
    }

    # The highest number. It comes from the classes, because a version may have no page yet.
    sub newest ( $class, %where ) {
        my ( undef, $namespace ) = place(%where);
        return max( numbers_in($namespace) ) // croak "The theme $namespace has no version";
    }

    # The number of every version there is, in no order. Loads none of them.
    sub numbers ( $class, %where ) {
        my ( undef, $namespace ) = place(%where);
        return numbers_in($namespace);
    }

    # The name of every page in any version, sorted. Loads no version and reads no page.
    # A version whose pages cannot be read would list none, and free their names for others to take.
    sub shipped_page_names ( $class, %where ) {
        my ( $root, $namespace ) = place(%where);
        for my $pages ( map { $root->child( $_, 'pages' ) } numbers_in($namespace) ) {
            opendir my $folder, $pages or croak "Cannot read the shipped pages in $pages: $!";
        }
        my @numbers = grep {/\A$NUMBER\z/} $root->list( { dir => 1 } )->map('basename')->each;
        return sort { $a cmp $b } uniq( map { keys %{ ( page_files( $root, $_ ) )[0] } } @numbers );
    }

    # What an option of the type record may be a record of.
    sub record_kinds ($class) { return sort keys %RECORDS }

    method _component_path ($name) { return $root->child( $number, 'components', "$name.html.ep" )->to_string }

    method page_names { return [ sort keys %files ] }

    # page($name) -> { name, document, contract }, or undef when there is no such
    # page. Every caller gets the same one, so none may change it.
    method page ($name) {
        my $file = $files{ $name // '' } // return undef;
        my $read = $pages{$name} //= do {
            my $bytes = $file->slurp;
            my $page  = eval { read_page( $name, $bytes, $contracts{$name} ) };
            $page ? { page => $page } : { death => $@ };
        };
        die $read->{death} if !$read->{page};
        return $read->{page};
    }

    # source($name) -> the text of a shipped page, as characters, or undef when there is no such page.
    method source ($name) {
        my $file = $files{ $name // '' } // return undef;
        return characters_of( $name, $file->slurp );
    }

    # read_source( $name, $text ) -> ( \@errors, $page ), for a page's text from elsewhere, as characters. The errors are
    # what Registry::PageFormat::Check gives for this version's contract, and $page is undef when there are any.
    method read_source ( $name, $text ) {
        my $contract = $self->contract($name) // croak "Version $number of the theme $namespace has no page called " . ( $name // 'nothing' );
        return read_text( $name, $text, $contract );
    }

    # page_of( $name, $tree ) -> the page that read_source gave, without a mistake, in another process, of its document's
    # tree. So a long text is not read twice.
    method page_of ( $name, $tree ) {
        my $contract = $self->contract($name) // croak "Version $number of the theme $namespace has no page called " . ( $name // 'nothing' );
        my $document = Registry::PageFormat::Document->new( tree => $tree, mistakes => Registry::PageFormat::Mistakes->new );
        return { name => $name, document => $document, contract => $contract };
    }

    # records_named($page) -> [ { of, slug, line }, ... ]: the options of the page's components that name a record of the
    # tenant, in their order. $page is what page and read_source give. This class asks no database whether they are there.
    sub records_named ( $class, $page ) {
        my $components = $page->{contract}{components};
        my @named;
        for my $component ( $page->{document}->nodes('component') ) {
            my $takes = $components->{ $component->{name} }{options};
            for my $option ( @{ $component->{options} } ) {
                my $of = $takes->{ $option->{name} }{of} // next;
                push @named, { of => $of, slug => $option->{text}, line => $option->{line} };
            }
        }
        return \@named;
    }

    # These two are shared by every caller as well.
    method contract  ($name) { return $contracts{ $name  // '' } }
    method component ($name) { return $components{ $name // '' } }
    method component_file ($name) { return $self->component($name) ? $self->_component_path($name) : undef }
}

1;
