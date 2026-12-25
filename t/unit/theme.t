#!/usr/bin/env perl
# ABOUTME: A theme gives its own pages, contracts and platform web components by name and version, and refuses one with a fault.
# ABOUTME: Holds every shipped page to its contract. The faulty themes are made in a temporary folder.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Mojo::File qw(path tempdir);
use Mojo::Util qw(encode);
use Registry::Theme;

my %PROBE = ( root => 't/fixtures/themes', namespace => 'Test::Registry::Theme' );

# Where the classes of the themes made here are found.
my $classes = tempdir;
push @INC, "$classes";

my sub write_file ( $file, $bytes ) {
    $file->dirname->make_path;
    $file->spew($bytes);
    return $file;
}

# Writes the class of version $number of a theme. %has holds the Perl that each
# method returns, and besides, more Perl for the file.
my sub write_version ( $namespace, $number, %has ) {
    my %returns = ( contracts => '{}', components => '()', general => '()', %has );
    my $besides = delete $returns{besides} // '';
    my $methods = join '', map {"sub $_ { return $returns{$_} }\n"} sort keys %returns;
    write_file( $classes->child( split( /::/, $namespace ), "V$number.pm" ),
        "use 5.42.0;\nuse Object::Pad;\nuse Registry::Theme::Component;\n$besides\npackage ${namespace}::V$number;\n$methods\n1;\n" );
    return;
}

# The Perl of a platform web component's class. %methods holds what each method returns.
my sub component_class ( $class, %methods ) {
    my %returns = ( name => q{'made-note'}, describe => q{'A note.'}, roles => q{'everyone'}, %methods );
    my $methods = join ' ', map {"method $_ { return $returns{$_} }"} grep { defined $returns{$_} } sort keys %returns;
    return "class $class :isa(Registry::Theme::Component) { $methods }\n";
}

# A theme with one version and a name of its own, made of the Perl in %has and
# the files in %$files, by their path in the version's folder.
my $made = 0;
my @kept;    # the folders, which go when nothing holds them
my sub make_theme ( $files, %has ) {
    my $namespace = 'MadeForTest::Theme' . ++$made;
    write_version( $namespace, 1, %has );
    push @kept, my $root = tempdir;
    write_file( $root->child( 1, $_ ), $files->{$_} ) for keys %$files;
    return ( root => "$root", namespace => $namespace );
}

# What a piece of code dies of, or a blank.
my sub death_of ($code) {
    eval { $code->(); 1 } and return '';
    return "$@";
}

my sub warnings_of ($code) {
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    $code->();
    return \@warnings;
}

my $PLAIN     = q[{ title => 'Made', layout => 'app' }];
my %ONE_PAGE  = ( contracts => "{ 'made/page' => $PLAIN }" );
my %PAGE_FILE = ( 'pages/made/page.md' => "# Made\n" );

subtest 'a page is found by its name' => sub {
    my $theme = Registry::Theme->version( 1, %PROBE );
    is $theme->number, 1, 'the version knows its number';
    is_deeply $theme->page_names, [ 'probe/full', 'probe/plain' ], 'the names of its pages, sorted';

    my $page = $theme->page('probe/plain');
    is_deeply [ sort keys %$page ], [qw(contract document name)], 'a page holds these';
    is $page->{name}, 'probe/plain', 'its name';
    is scalar( $page->{document}->nodes('form') ), 1, 'its form is read';
    is $page->{contract}, $theme->contract('probe/plain'), 'its contract is the theme\'s';

    my $plain = $theme->contract('probe/plain');
    is_deeply [ sort @{ $plain->{values} } ], [ 'probe.greeting', 'tenant.name' ], 'the theme adds the name of the tenant';
    is $plain->{frame}, 'contained', 'a frame that is not given is contained';
    is ref $plain->{data}, 'CODE', 'the contract keeps what the theme alone reads';
    my $full = $theme->contract('probe/full');
    is_deeply $full->{components}, { 'probe-note' => { required => 1, options => { says => { required => 1 } } } },
        'a component has the options of its class';

    is $theme->component('probe-note')->name, 'probe-note', 'a component is found by its name';
    is $theme->component_file('probe-note'), path('t/fixtures/themes/1/components/probe-note.html.ep')->to_abs, 'and its file';
    is_deeply $theme->component('probe-note')->data( undef, {}, { tenant => 'riverside' } ), { seen_at => 'riverside' }, 'it gives its data';
    is $theme->component('probe-note')->script, undef, 'a component has no script unless it says so';

    is $theme->page($_), undef, "$_ finds nothing" for '../x', '/etc/x', 'a/../b', '../1/pages/probe/plain', 'probe/../probe/plain', 'probe', 'no/page';

    my %where = make_theme( \%PAGE_FILE, %ONE_PAGE );
    my $made  = Registry::Theme->version( 1, %where );
    my $first = $made->page('made/page');
    path( $where{root}, 1, 'pages/made/page.md' )->spew("# Changed\n");
    is $made->page('made/page'), $first, 'a page is read once';
    is( ( $first->{document}->nodes('text') )[0]{text}, 'Made', 'as it was at the first call' );
};

subtest 'what a theme adds to a contract' => sub {
    my %where = make_theme(
        {   %PAGE_FILE,
            'pages/made/other.md' => "``` made-place\nwhere main-hall\n```\n",
            map { ( "components/made-$_.html.ep" => '' ) } qw(place note),
        },
        contracts  => qq[{ 'made/page' => $PLAIN, 'made/other' => { %{ $PLAIN }, components => { 'made-place' => { required => 1 } } } }],
        components => q{qw(MadeForTest::Added::Place MadeForTest::Added::Note)},
        general    => q{('made-place')},
        besides    => component_class( 'MadeForTest::Added::Place', name => q{'made-place'}, options => q[{ where => { type => 'record', of => 'location' } }] )
            . component_class('MadeForTest::Added::Note'),
    );
    my $theme = Registry::Theme->version( 1, %where );
    my %options = ( options => { where => { type => 'record', of => 'location' } } );
    is_deeply $theme->contract('made/page')->{components},  { 'made-place' => \%options }, 'every page may use a general component, and no other';
    is_deeply $theme->contract('made/other')->{components}, { 'made-place' => { required => 1, %options } }, 'one that a page must have stays required';
    ok $theme->page('made/other'), 'a page with an option that is a record is read';
};

subtest 'a page with a mistake' => sub {
    my %where = make_theme(
        { %PAGE_FILE, 'pages/made/bad.md' => "# Bad\n\nHello {{tenant.nmae}}\n\n{{nobody}}\n" },
        contracts => "{ 'made/page' => $PLAIN, 'made/bad' => $PLAIN }",
    );
    my $theme = Registry::Theme->version( 1, %where );
    my $first = death_of( sub { $theme->page('made/bad') } );
    like $first, qr/\Apage made\/bad, line 3: This page has no value called `\{\{tenant\.nmae\}\}`\. Did you mean `\{\{tenant\.name\}\}`\?\n\z/,
        'it dies with its name, line and first message';
    is death_of( sub { $theme->page('made/bad') } ), $first, 'and the second time too';
    ok $theme->page('made/page'), 'the other page still works';
};

subtest 'versions' => sub {
    is( Registry::Theme->version(1)->number, 1, q{version 1 of Registry's own theme is there} );
    is( Registry::Theme->version( 1, %PROBE ), Registry::Theme->version( 1, %PROBE, root => path('t/fixtures/themes/')->to_abs ), 'one object for the same theme' );

    write_version( 'MadeForTest::Many', $_ ) for 9, 10, 2;
    is( Registry::Theme->newest( namespace => 'MadeForTest::Many' ), 10, '10 is newer than 9' );
    is( Registry::Theme->version( 9, namespace => 'MadeForTest::Many' )->number, 9, 'an older one is still there' );

    for my $number ( 3, 0, -1, '01', '1.0', "9\n", ' 9', 'nine', '', '../9' ) {
        like death_of( sub { Registry::Theme->version( $number, namespace => 'MadeForTest::Many' ) } ), qr/There is no version \Q$number\E of the theme MadeForTest::Many/,
            'no version ' . $number =~ s/\n/\\n/r;
    }
    my $warnings = warnings_of( sub { like death_of( sub { Registry::Theme->version(undef) } ), qr/There is no version/, 'nor undef' } );
    is_deeply $warnings, [], 'which warns of nothing';
    like death_of( sub { Registry::Theme->newest( namespace => 'MadeForTest::None' ) } ), qr/The theme MadeForTest::None has no version/, 'a theme with no version dies';

    for my $ask ( [ 'version', 1 ], ['newest'], ['shipped_page_names'] ) {
        my ( $method, @first ) = @$ask;
        like death_of( sub { Registry::Theme->$method( @first, rot => 't' ) } ), qr/takes root and namespace, not rot/, "$method takes no misspelt key";
        like death_of( sub { Registry::Theme->$method( @first, root => 't/no-such' ) } ), qr/There is no folder .*no-such/, "$method takes no folder that is not there";
    }
};

subtest 'the names of shipped pages' => sub {
    my %where = make_theme( \%PAGE_FILE, %ONE_PAGE );
    write_file( path( $where{root}, @$_ ), "{{bad\n" )
        for [qw(2 pages made page.md)], [qw(10 pages later page.md)], [qw(2 pages made Notes.md)], [qw(old pages made gone.md)], [qw(2 components made x.md)];
    is_deeply [ Registry::Theme->shipped_page_names(%where) ], [ 'later/page', 'made/page' ], 'each name once, sorted, from every version, and none is read';
    is_deeply [ Registry::Theme->shipped_page_names(%PROBE) ], [ 'probe/full', 'probe/plain' ], 'those of the test theme';
    is scalar( grep {/\Aprobe/} Registry::Theme->shipped_page_names ), 0, q{which are not in Registry's own};
};

# Each fault: what it is, what it dies of, the files, and what the version's class returns.
my $NOTE       = 'components/made-note.html.ep';
my $NOTE_CLASS = 0;
my sub with_component (%methods) {
    my $class = 'MadeForTest::Faulty::Note' . ++$NOTE_CLASS;
    return ( components => "('$class')", besides => component_class( $class, %methods ) );
}
my sub contract_with ($more) { return ( contracts => "{ 'made/page' => { title => 'Made', layout => 'app', $more } }" ) }

subtest 'what a theme may not hold' => sub {
    my @faults = (
        [ 'a page with no contract', qr/made\/more\b.*no contract/, { %PAGE_FILE, 'pages/made/more.md' => '' }, %ONE_PAGE ],
        [ 'a contract with no file', qr/made\/page\b.*no file/, {}, %ONE_PAGE ],
        [ 'a page called index', qr/made\/index\b.*index/, { 'pages/made/index.md' => '' }, contracts => "{ 'made/index' => $PLAIN }" ],
        [ 'another ending', qr/made\/details\.markdown/, { %PAGE_FILE, 'pages/made/details.markdown' => '' }, %ONE_PAGE ],
        [ 'a copy an editor left', qr/made\/page\.md~/, { %PAGE_FILE, 'pages/made/page.md~' => '' }, %ONE_PAGE ],
        [ 'an old copy', qr/made\/page\.md\.bak/, { %PAGE_FILE, 'pages/made/page.md.bak' => '' }, %ONE_PAGE ],
        [ 'a capital in a file', qr/made\/Details\.md/, { %PAGE_FILE, 'pages/made/Details.md' => '' }, %ONE_PAGE ],
        [ 'a page in no folder', qr/\bloose\.md/, { %PAGE_FILE, 'pages/loose.md' => '' }, %ONE_PAGE ],
        [ 'a page too deep', qr/made\/too\/deep\.md/, { %PAGE_FILE, 'pages/made/too/deep.md' => '' }, %ONE_PAGE ],
        [ 'contracts that are no hash', qr/contracts/, {}, contracts => '[]' ],
        [ 'a contract that is no hash', qr/made\/page\b.*hash/, \%PAGE_FILE, contracts => q[{ 'made/page' => 'app' }] ],
        [ 'no title', qr/made\/page\b.*title/, \%PAGE_FILE, contracts => q[{ 'made/page' => { layout => 'app' } }] ],
        [ 'a blank title', qr/made\/page\b.*title/, \%PAGE_FILE, contract_with(q{title => ' '}) ],
        [ 'no layout', qr/made\/page\b.*layout/, \%PAGE_FILE, contracts => q[{ 'made/page' => { title => 'Made' } }] ],
        [ 'an unknown layout', qr/made\/page\b.*layout.*wrokflow/, \%PAGE_FILE, contract_with(q{layout => 'wrokflow'}) ],
        [ 'an unknown frame', qr/made\/page\b.*frame.*wide/, \%PAGE_FILE, contract_with(q{frame => 'wide'}) ],
        [ 'a description that is no text', qr/made\/page\b.*description/, \%PAGE_FILE, contract_with(q{description => []}) ],
        [ 'a data that is not code', qr/made\/page\b.*data/, \%PAGE_FILE, contract_with(q{data => {}}) ],
        [ 'an unknown key', qr/made\/page\b.*descripton/, \%PAGE_FILE, contract_with(q{descripton => 'x'}) ],
        [ 'an unknown key further in', qr/made\/page\b.*feilds/, \%PAGE_FILE, contract_with(q[forms => { a => { feilds => {} } }]) ],
        [ 'a component the theme does not have', qr/made\/page\b.*made-nte/, { %PAGE_FILE, $NOTE => '' },
            contract_with(q[components => { 'made-nte' => {} }]), with_component() ],
        [ 'options written in a contract', qr/made\/page\b.*made-note.*options/, { %PAGE_FILE, $NOTE => '' },
            contract_with(q[components => { 'made-note' => { options => {} } }]), with_component() ],
        [ 'a general component the theme does not have', qr/general.*made-nte/, { $NOTE => '' }, general => q{('made-nte')}, with_component() ],
        [ 'a component class that is not there', qr/there is no class MadeForTest::Nowhere/, {}, components => q{('MadeForTest::Nowhere')} ],
        [ 'a class that is no component', qr/Mojo::File\b.*Registry::Theme::Component/, {}, components => q{('Mojo::File')} ],
        [ 'a component without a name', qr/MadeForTest::Faulty::Note\d+.*name/, { $NOTE => '' }, with_component( name => undef ) ],
        [ 'a component no page can name', qr/Made_Note/, { 'components/Made_Note.html.ep' => '' }, with_component( name => q{'Made_Note'} ) ],
        [ 'two components of one name', qr/made-note.*two/, { $NOTE => '' }, with_component(), components => q{('MadeForTest::Twin1', 'MadeForTest::Twin2')},
            besides => component_class('MadeForTest::Twin1') . component_class('MadeForTest::Twin2') ],
        [ 'a component that does not describe itself', qr/made-note.*describe/, { $NOTE => '' }, with_component( describe => undef ) ],
        [ 'an option of an unknown type', qr/made-note.*\bcolour\b/, { $NOTE => '' }, with_component( options => q[{ a => { type => 'colour' } }] ) ],
        [ 'options that are no hash', qr/made-note.*hash/, { $NOTE => '' }, with_component( options => q{['a']} ) ],
        [ 'a record of nothing', qr/made-note.*option a\b.*\bof\b/, { $NOTE => '' }, with_component( options => q[{ a => { type => 'record' } }] ) ],
        [ 'a record of an unknown kind', qr/made-note.*option a\b.*planet/, { $NOTE => '' }, with_component( options => q[{ a => { type => 'record', of => 'planet' } }] ) ],
        [ 'an of on another type', qr/made-note.*option a\b.*\bof\b/, { $NOTE => '' }, with_component( options => q[{ a => { type => 'number', of => 'location' } }] ) ],
        [ 'a component without its file', qr/made-note.*file/, {}, with_component() ],
        [ 'a script elsewhere', qr/made-note.*https:\/\/example\.com/, { $NOTE => '' }, with_component( script => q{'https://example.com/js/x.js'} ) ],
        [ 'a script that climbs out', qr/made-note.*theme\.css/, { $NOTE => '' }, with_component( script => q{'/js/../css/theme.css'} ) ],
        [ 'a script that is not there', qr/made-note.*nav-shete/, { $NOTE => '' }, with_component( script => q{'/js/components/nav-shete.js'} ) ],
        [ 'a script that is a folder', qr/made-note.*\/js\/components/, { $NOTE => '' }, with_component( script => q{'/js/components'} ) ],
    );
    is scalar @faults, 39, 'every fault is tried';
    for my $fault (@faults) {
        my ( $what, $message, $files, @has ) = @$fault;
        my %where = make_theme( $files, @has );
        my $death;
        my $warnings = warnings_of( sub { $death = death_of( sub { Registry::Theme->version( 1, %where ) } ) } );
        like $death, $message, $what;
        like $death, qr/\A\Q$where{namespace}\E::V1: /, 'and the version is named';
        is_deeply $warnings, [], 'and nothing is warned of';
    }

    my %good = make_theme( { %PAGE_FILE, $NOTE => '', 'pages/made/.page.md.swp' => 'x' },
        contract_with(q[components => { 'made-note' => {} }, data => sub { {} }, frame => 'full', description => 'A page.']),
        with_component( script => q{'/js/components/nav-sheet.js'}, options => q[{ a => { type => 'record', of => 'program-type' }, b => undef }] ) );
    is death_of( sub { Registry::Theme->version( 1, %good ) } ), '', 'a theme with none of these is loaded, with an editor\'s hidden file in it';
};

subtest 'a component must say who it is for' => sub {
    my sub load_with ($roles) {
        my %where = make_theme( { $NOTE => '' }, with_component( roles => $roles ) );
        my $death;
        is_deeply warnings_of( sub { $death = death_of( sub { Registry::Theme->version( 1, %where ) } ) } ), [], 'no warning';
        return $death;
    }
    for my $case ( [ 'no roles' => undef ], [ 'an empty list' => '[]' ], [ 'an unknown role' => q{['admin', 'instructor']} ], [ 'an undefined role' => '[undef]' ],
        [ 'a role outside a list' => q{'admin'} ], [ 'everyone inside a list' => q{['everyone']} ], [ 'a hash' => '{ admin => 1 }' ] ) {
        my ( $what, $roles ) = @$case;
        like load_with($roles), qr/made-note.*roles/, "$what: it dies at load";
    }
    is load_with($_), '', "$_ is loaded" for q{'everyone'}, q{['admin', 'staff']}, q{['parent', 'student']};
};

# Every fault in the versions and pages under a folder of themes, as text.
my sub faults_in (%where) {
    my $root = $where{root} // 'themes';
    my @faults;
    for my $number ( path($root)->list( { dir => 1 } )->grep( sub { -d } )->map('basename')->each ) {
        my $theme = eval { Registry::Theme->version( $number, %where ) };
        if ( !$theme ) { push @faults, $@; next }
        for my $name ( @{ $theme->page_names } ) {
            eval { $theme->page($name) } or push @faults, $@;
        }
    }
    return \@faults;
}

subtest 'every shipped page keeps its contract' => sub {
    is_deeply faults_in(), [], q{every page of Registry's own theme does};
    is_deeply faults_in(%PROBE), [], 'and of the test theme';

    push @kept, my $copy = tempdir;
    for my $file ( path( $PROBE{root} )->list_tree->each ) {
        write_file( $copy->child( $file->to_rel( $PROBE{root} ) ), $file->slurp );
    }
    my $broken = $copy->child('1/pages/probe/plain.md');
    $broken->spew( $broken->slurp =~ s/^text-input name.*\n//mr );
    my $faults = faults_in( %PROBE, root => "$copy" );
    is scalar @$faults, 1, 'one broken on purpose is the one found';
    like $faults->[0], qr/\Apage probe\/plain, line 5: .*`name`/, 'and named';

    $copy->child('7')->make_path;
    like faults_in( %PROBE, root => "$copy" )->[1], qr/There is no version 7/, 'a folder with no class is found too';
};

subtest 'a name that only looks like a page' => sub {
    my $theme = Registry::Theme->version( 1, %PROBE );
    my sub almost ($name) {
        my ($letter) = $name =~ /([aeo])/;
        my %looks_like = ( a => "\x{430}", e => "\x{435}", o => "\x{43e}" );
        return ( "$name\n", " $name", "$name ", ucfirst $name, uc $name, "$name.md", "$name/", "/$name", $name =~ s{/}{//}r . '/', "$name\0", "$name\0.md",
            $name =~ s/$letter/$looks_like{$letter}/r, "$name\x{200b}", undef, '', ' ' );
    }
    my %asks = ( page => 'probe/plain', contract => 'probe/plain', component => 'probe-note', component_file => 'probe-note' );
    for my $method ( sort keys %asks ) {
        ok defined $theme->$method( $asks{$method} ), "$method finds $asks{$method}";
        my @found;
        my $warnings = warnings_of( sub { @found = grep { defined $theme->$method($_) } almost( $asks{$method} ) } );
        is_deeply \@found,   [], "$method finds nothing by a name that is almost one";
        is_deeply $warnings, [], 'and warns of nothing';
    }
};

subtest 'two versions do not mix' => sub {
    my %themes;    # by a label
    for my $namespace ( 'MadeForTest::North', 'MadeForTest::South' ) {
        push @kept, my $root = tempdir;
        for my $number ( 1, 2 ) {
            my $label = "$namespace $number";
            my $class = "${namespace}::V${number}::Note";
            write_version( $namespace, $number, components => "('$class')", contracts => "{ 'made/page' => { title => '$label', layout => 'app' } }",
                besides => component_class( $class, describe => "'$label'" ) );
            write_file( $root->child( $number, 'pages/made/page.md' ), "$label\n" );
            write_file( $root->child( $number, $NOTE ),                $label );
            $themes{$label} = [ $number, root => "$root", namespace => $namespace ];
        }
    }

    # The same classes, over the files of another folder.
    push @kept, my $elsewhere = tempdir;
    write_file( $elsewhere->child('1/pages/made/page.md'), "Elsewhere\n" );
    write_file( $elsewhere->child( 1, $NOTE ),             'Elsewhere' );
    $themes{Elsewhere} = [ 1, root => "$elsewhere", namespace => 'MadeForTest::North' ];

    my @labels = sort keys %themes;
    for my $label ( @labels, reverse @labels ) {
        my $theme = Registry::Theme->version( @{ $themes{$label} } );
        my $of    = $label eq 'Elsewhere' ? 'MadeForTest::North 1' : $label;
        is( ( $theme->page('made/page')->{document}->nodes('text') )[0]{text}, $label, "$label gives its own page" );
        is $theme->contract('made/page')->{title}, $of, 'its own contract';
        is $theme->component('made-note')->describe, $of, 'its own component';
        is path( $theme->component_file('made-note') )->slurp, $label, 'and its own file';
    }

    # Other classes, over the same files.
    my $north = Registry::Theme->version( @{ $themes{'MadeForTest::North 1'} } );
    my $south = Registry::Theme->version( @{ $themes{'MadeForTest::North 1'} }, namespace => 'MadeForTest::South' );
    is $_->[0]->contract('made/page')->{title}, $_->[1], "$_->[1] keeps its contract over the same files"
        for [ $south, 'MadeForTest::South 1' ], [ $north, 'MadeForTest::North 1' ];
};

subtest 'a page with accents' => sub {
    my $text  = "# Caf\x{e9} \x{1f3a8}\n\nA ma\x{f1}ana class.\n";
    my %bytes = (
        utf8    => encode( 'UTF-8', $text ),
        windows => encode( 'UTF-8', $text =~ s/\n/\r\n/gr ),
        marked  => encode( 'UTF-8', "\x{feff}$text" ),
        latin   => "# Caf\xe9\n",
        wide    => encode( 'UTF-16LE', "# Cafe\n" ),
    );
    my %where = make_theme( { map { ( "pages/made/$_.md" => $bytes{$_} ) } keys %bytes }, contracts => "{ map { ( \"made/\$_\" => $PLAIN ) } qw(@{[ sort keys %bytes ]}) }" );
    my $theme = Registry::Theme->version( 1, %where );

    my $document = $theme->page('made/utf8')->{document};
    is_deeply [ map { $_->{text} } $document->nodes('text') ], [ "Caf\x{e9} \x{1f3a8}", "A ma\x{f1}ana class." ], 'they read back as characters';
    is_deeply $theme->page("made/$_")->{document}->tree, $document->tree, "the same page: $_" for qw(windows marked);
    for my $name (qw(made/latin made/wide)) {
        like death_of( sub { $theme->page($name) } ), qr/\Apage $name: .*UTF-8/, "$name, in another encoding, dies and is named" for 1, 2;
    }
};

done_testing;
