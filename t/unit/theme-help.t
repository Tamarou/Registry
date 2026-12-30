#!/usr/bin/env perl
# ABOUTME: What a page may use, in words and with examples: every one is there, and every example can be put into its page.
# ABOUTME: Goes through the pages of the newest version by their contracts, so a page that is converted later is held to it too.
use 5.42.0;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use List::Util qw(uniq);
use Registry::PageFormat;
use Registry::PageFormat::Check;
use Registry::Theme;
use Registry::Theme::Help;
use Test::Registry::CpuTime qw(least_cpu_time);
use Test::Registry::MadeTheme qw( component_class make_theme );

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $NEWEST     = Registry::Theme->version( Registry::Theme->newest );
my $DETAILS    = 'location-management/location-details';
my $STOREFRONT = 'tenant-storefront/program-listing';
my $FENCE      = '```';

my sub help ( $theme, $name, @records ) { return Registry::Theme::Help->of( $theme, $name, @records ) }
my sub by_name ($entries) { return { map { $_->{name} => $_ } @$entries } }
my sub errors_in ( $theme, $name, $text ) { return [ map { "line $_->{line}: $_->{message}" } ( $theme->read_source( $name, $text ) )[0]->@* ] }

# What a piece of code dies of, or a blank.
my sub death_of ($code) {
    eval { $code->(); 1 } and return '';
    return "$@";
}

# A page of a made theme that has every type of option, a list and a field that its text leaves out, and an optional form.
my %MADE = make_theme(
    {   'pages/made/page.md' => <<~"PAGE",
        # Made

        $FENCE made-all
        count 3
        $FENCE

        $FENCE form made "Send"
        text-input name "Your name"
        select-multi colors \@colors label="Colors"
        $FENCE
        PAGE
        map { ( "components/$_.html.ep" => '' ) } qw(made-all made-plain),
    },
    contracts => q[{
        'made/page' => {
            title      => 'Made',
            layout     => 'app',
            values     => [qw(made.word tenant.name)],
            lists      => [qw(colors sizes colors)],
            forms      => {
                made  => { required => 1, fields => { name => { required => 1 }, colors => {}, 'shoe-size' => {} } },
                extra => { fields => { name => {}, email_address => { required => 1 } } },
            },
            components => { 'made-all' => { required => 1 } },
        },
    }],
    components => q{qw(MadeForTest::Help::All MadeForTest::Help::Plain)},
    general    => q{('made-plain')},
    besides    => component_class(
        'MadeForTest::Help::All',
        name     => q{'made-all'},
        describe => q{'All there is.'},
        options  => q[{
            count  => { type => 'number', required => 1 },
            hall   => { type => 'record', of => 'location' },
            kind   => { type => 'record', of => 'program-type' },
            open   => { type => 'yes_no' },
            order  => { type => 'one_of', choices => [ 'by day', 'by name' ] },
            plain  => undef,
            says   => { type => 'text' },
        }],
    ) . component_class( 'MadeForTest::Help::Plain', name => q{'made-plain'} ),
);
my $made = Registry::Theme->version( 1, %MADE );

# Each page that is tried: its theme and its name.
my @PAGES = ( ( map { [ $NEWEST, $_ ] } @{ $NEWEST->page_names } ), [ $made, 'made/page' ] );

# The lines of a page without line $from and those after it up to $to.
my sub without ( $text, $from, $to = $from ) {
    my @lines = split /\n/, $text, -1;
    splice @lines, $from - 1, $to - $from + 1;
    return join "\n", @lines;
}

# The first and last line of the block that starts on line $from.
my sub block_at ( $text, $from ) {
    my @lines = split /\n/, $text, -1;
    my $to = $from;
    $to++ while $lines[$to] !~ /\A```/;
    return ( $from, $to + 1 );
}

# The words of a node, without marks.
my sub words_in ($node) { return $node->{text} // join '', map { __SUB__->($_) } $node->{children}->@* }

my sub nodes ( $text, $type ) { return Registry::PageFormat->parse($text)->nodes($type) }

# The page with this example in the place of what it is about, or beside it.
my sub with_field ( $text, $help, $form_id, $id, $example ) {
    my ($form) = grep { $_->{id} eq $form_id } nodes( $text, 'form' );
    if ( !$form ) {
        my @needed = map { $_->{example} } grep { $_->{form} eq $form_id && $_->{required} && $_->{name} ne $id } @{ $help->{fields} };
        return join "\n", $text, "$FENCE form $form_id", @needed, $example, "$FENCE\n";
    }
    my ($field) = grep { $_->{id} eq $id } @{ $form->{fields} };
    my @lines = split /\n/, $text, -1;
    my ( $at, $many ) = $field ? ( $field->{line} - 1, 1 ) : ( $form->{line}, 0 );
    splice @lines, $at, $many, $example;
    return join "\n", @lines;
}

my sub with_component ( $text, $name, $example ) {
    my ($there) = grep { $_->{name} eq $name } nodes( $text, 'component' );
    $text = without( $text, block_at( $text, $there->{line} ) ) if $there;
    return "$text\n\n$example\n";
}

# The block with the line of this option added, or in the place of the line that it has.
my sub with_option ( $block, $option ) { return $block =~ s/^\Q$option->{name}\E .*\n//mr =~ s/\n(?=```\z)/\n$option->{example}\n/r }

# What is wrong with the examples of this help, each put into the shipped page.
my sub wrong_examples ( $theme, $name, $help ) {
    my $text = $theme->source($name);
    my @tries = (
        ( map { [ $_, "$text\n\n$_->{example}\n" ] } @{ $help->{values} } ),
        ( map { [ $_, with_field( $text, $help, $_->{form}, $_->{name}, $_->{example} ) ] } @{ $help->{fields} } ),
        ( map { [ $_, with_component( $text, $_->{name}, $_->{example} ) ] } @{ $help->{components} } ),
    );
    for my $component ( @{ $help->{components} } ) {
        push @tries, map { [ $_, with_component( $text, $component->{name}, with_option( $component->{example}, $_ ) ) ] } grep { defined $_->{example} } @{ $component->{options} };
    }
    for my $list ( @{ $help->{lists} } ) {
        my ( $kind, $id ) = split ' ', $list->{example};
        push @tries, [ { %$list, name => "$list->{name}, which is no select line" }, "{{bad" ] if $kind ne 'select';
        my ($field) = grep { $_->{name} eq $id } @{ $help->{fields} };
        push @tries, [ $list, with_field( $text, $help, $field ? $field->{form} : '', $id, $list->{example} ) ];
    }
    return [ map { my ( $of, $page ) = @$_; map { "$of->{name}: $_" } @{ errors_in( $theme, $name, $page ) } } @tries ];
}

subtest 'every page says what it may use' => sub {
    my %of_name;
    for my $page (@PAGES) {
        my ( $theme, $name ) = @$page;
        my $contract = $theme->contract($name);
        my $help     = help( $theme, $name );
        is_deeply [ sort keys %$help ], [qw(components fields lists values)], "$name: the kinds of thing";

        my $forms = $contract->{forms} // {};
        my %may   = (
            values     => [ sort @{ $contract->{values} } ],
            lists      => [ uniq sort { $a cmp $b } @{ $contract->{lists} // [] } ],
            components => [ sort keys %{ $contract->{components} } ],
        );
        is_deeply [ map { $_->{name} } @{ $help->{$_} } ], $may{$_}, "$name: its $_, each once and in order" for sort keys %may;
        my @fields = map { my $form = $_; map { [ $_, $form ] } keys %{ $forms->{$form}{fields} } } keys %$forms;
        is_deeply [ map { [ @$_{qw(name form)} ] } @{ $help->{fields} } ], [ sort { $a->[0] cmp $b->[0] || $a->[1] cmp $b->[1] } @fields ],
            "$name: its fields, each once and in order";

        for my $kind ( sort keys %$help ) {
            for my $entry ( @{ $help->{$kind} } ) {
                my %besides = ( values => 'note', fields => 'form', components => 'options' );
                is_deeply [ sort keys %$entry ], [ sort qw(name describe example required), $besides{$kind} // () ], "$name: what is said of $entry->{name}";
                for my $said ( $entry->{describe}, $entry->{note} // (), map { $_->{describe} } @{ $entry->{options} // [] } ) {
                    like $said, qr/\A\p{Lu}.*[.]\z/, 'in a sentence';
                    unlike $said, qr/\b(?:values?|lists?|fields?|widgets?|studios?)\b/i, 'and in no words of ours';
                }
            }
            for my $entry ( $kind eq 'components' ? @{ $help->{$kind} } : () ) {
                my $takes = $theme->component( $entry->{name} )->options;
                is_deeply [ map { [ @$_{qw(name required)} ] } @{ $entry->{options} } ], [ map { [ $_, $takes->{$_}{required} ? 1 : 0 ] } sort keys %$takes ],
                    "$name: the options of $entry->{name}, each once and in order";
            }
        }
        push $of_name{ $contract->{describe}{page} }->@*, $name if $theme == $NEWEST;
    }
    is_deeply [ grep { @$_ > 1 } values %of_name ], [], 'no two pages have the same name';
    is_deeply [ sort keys %of_name ], [ 'Adding or changing a location', 'Front page: programs', map {"Taking back an offer: $_"} 'before the button', 'done', 'the list' ], 'which is what people call them';

    is by_name( help( $NEWEST, $DETAILS )->{values} )->{'tenant.name'}{describe}, 'The name of your business.', 'the theme describes what it adds';
    is by_name( help( $made, 'made/page' )->{components} )->{'made-all'}{describe}, 'All there is.', 'a component says what its class says';
    is_deeply by_name( help( $made, 'made/page' )->{fields} )->{'shoe-size'},
        { name => 'shoe-size', form => 'made', describe => 'What shoe-size is.', example => 'text-input shoe-size "Shoe size"', required => 0 }, 'one entry, whole';
};

subtest 'every example can be used' => sub {
    is_deeply [ sort { $a cmp $b } map { $_->{type} // 'text' } values %{ $made->component('made-all')->options } ],
        [ sort { $a cmp $b } keys %Registry::PageFormat::Check::OPTION_TYPES, qw(record text) ], 'the made page has every type of option';

    my %HAS = ( location => [ { name => 'East Hall', slug => 'east_hall' } ], 'program-type' => [ { name => 'Camps', slug => 'camps' } ] );
    for my $page (@PAGES) {
        my ( $theme, $name ) = @$page;
        is_deeply wrong_examples( $theme, $name, help( $theme, $name, @$_ ) ), [], "$name, with " . ( @$_ ? 'records' : 'none' ) for [], [ \%HAS ];
    }

    my $all = by_name( help( $made, 'made/page', \%HAS )->{components} )->{'made-all'};
    is $all->{example}, "$FENCE made-all\ncount 5\n$FENCE", 'a component is its block, with the options that it must have';
    is_deeply [ map { $_->{example} } @{ $all->{options} } ],
        [ 'count 5', 'hall east_hall', 'kind camps', 'open yes', 'order by day', 'plain Welcome', 'says Welcome' ], 'and each option is a line to add';
    is_deeply $all->{options}[1], { name => 'hall', describe => 'What hall is.', example => 'hall east_hall', required => 0 }, 'one option, whole';
    is by_name( help( $made, 'made/page' )->{components} )->{'made-plain'}{example}, "$FENCE made-plain\n$FENCE", 'one with no options too';
    is_deeply [ map { $_->{example} } @{ help( $made, 'made/page' )->{values} } ], [ '{{made.word}}', '{{tenant.name}}' ], 'a value is in its braces';

    # Each kind of example, broken on purpose.
    for my $case (
        [ values => '{{made.wrod}}' ], [ lists => 'select colors @colros label="Colors"' ], [ lists => 'text-input name "Name"' ],
        [ fields => 'text-input nmae "Name"' ], [ components => "$FENCE made-all\ncount many\n$FENCE" ], [ components => "$FENCE made-plian\n$FENCE" ],
    ) {
        my ( $kind, $example ) = @$case;
        my $help = help( $made, 'made/page' );
        $help->{$kind}[0]{example} = $example;
        cmp_ok scalar @{ wrong_examples( $made, 'made/page', $help ) }, '>', 0, "a wrong example is found: " . ( $example =~ s/\n/ /gr );
    }
    my $help = help( $made, 'made/page' );
    by_name( by_name( $help->{components} )->{'made-all'}{options} )->{open}{example} = 'open maybe';
    is scalar @{ wrong_examples( $made, 'made/page', $help ) }, 1, 'and so is a wrong line of an option';

    # The note holds: a page refuses in a form what it takes outside.
    my $value = $help->{values}[0];
    like $value->{note}, qr/not inside a form/, 'a value says where it cannot stand';
    is_deeply errors_in( $made, 'made/page', $made->source('made/page') =~ s/Your name/$value->{example}/r ), ['line 8: A form cannot hold a {{value}}: write the words out.'], 'which is so';
};

subtest 'the examples of how to write come out as they say' => sub {
    my $writing = Registry::Theme::Help->writing;
    my %comes = (
        'A paragraph'            => sub ($page) { [ map { words_in($_) } $page->nodes('paragraph') ] },
        'A heading'              => sub ($page) { [ map { [ $_->{level}, words_in($_) ] } $page->nodes('heading') ] },
        'A list'                 => sub ($page) { [ map { words_in($_) } map { $_->{children}->@* } $page->nodes('list') ] },
        'Bold words'             => sub ($page) { [ map { words_in($_) } $page->nodes('strong') ] },
        'A link'                 => sub ($page) { [ map { [ $_->{url}, words_in($_) ] } $page->nodes('link') ] },
        'A link to write to you' => sub ($page) { [ map { [ $_->{url}, words_in($_) ] } $page->nodes('link') ] },
    );
    my %is = (
        'A paragraph'            => [ 'Welcome to our classes!', 'We open in May.' ],
        'A heading'              => [ [ 1, 'Spring classes' ], [ 2, 'What to bring' ] ],
        'A list'                 => [ 'an apron', 'a snack' ],
        'Bold words'             => ['messy'],
        'A link'                 => [ [ 'https://example.com/map', 'See our map' ] ],
        'A link to write to you' => [ [ 'mailto:hello@example.com', 'Write to us' ] ],
    );
    is_deeply [ sort map { $_->{name} } @$writing ], [ sort keys %is ], 'each has a test';
    for my $page (@PAGES) {
        my ( $theme, $name ) = @$page;
        is_deeply errors_in( $theme, $name, $theme->source($name) . "\n\n$_->{example}\n" ), [], "$name can hold: $_->{name}" for @$writing;
    }
    for my $about (@$writing) {
        my $read = Registry::PageFormat->parse( $about->{example} );
        is_deeply $comes{ $about->{name} }->($read), $is{ $about->{name} }, "$about->{name} comes out";
        like $about->{describe}, qr/\A\p{Lu}.*[.]\z/, '... and is said in sentences';
    }

    # What is said besides.
    is scalar( () = nodes( "Welcome!\nWe open in May.", 'paragraph' ) ), 1, 'lines without an empty line between them are one paragraph';
    is scalar( () = nodes( "Go to https://example.com or hello\@example.com or www.example.com", 'link' ) ), 0, 'an address typed alone is no link';
};

subtest 'a field shows the line of the shipped page' => sub {
    my $help   = help( $NEWEST, $DETAILS );
    my $fields = by_name( $help->{fields} );
    is $fields->{time_zone}{example}, 'select time_zone @time_zones label="Time zone" required=yes', 'a select has its list';
    is $fields->{capacity}{example}, 'number-input capacity "Capacity" min=1', 'and a number what it takes';
    is $fields->{country}{example}, 'text-input country "Country"', 'one that the page leaves out gets a line of its own';
    is by_name( $help->{lists} )->{time_zones}{example}, $fields->{time_zone}{example}, 'a list shows the line that has it';

    my $lists = by_name( help( $made, 'made/page' )->{lists} );
    is $lists->{colors}{example}, 'select colors @colors label="Colors"', 'a list that stands in another kind of field is in a select';
    is $lists->{sizes}{example}, 'select shoe-size @sizes label="Shoe size"', 'and one that the page leaves out, in a field that it leaves out too';

    # The line of a field is not always one that can be copied, and stands lower in a page with Windows line ends.
    my $JSON = qq[$FENCE markdown-ui-widget\n{"type":"form","id":"made","fields":[{"type":"text-input","id":"word","label":"Word"}]}\n$FENCE\n];
    my %text = (
        json    => $JSON,
        quoted  => "> $FENCE form made\n> number-input word \"Word\"\n> $FENCE\n",
        listed  => "1. One\n\n   $FENCE form made\n   number-input word \"Word\"\n   $FENCE\n",
        windows => "# Made\r\n\r\n$FENCE form made\r\nnumber-input word \"Word\"\r\n$FENCE\r\n",
    );
    my %where = make_theme( { map { ( "pages/made/$_.md" => $text{$_} ) } keys %text },
        contracts => q[{ map { ( "made/$_" => { title => 'Made', layout => 'app', forms => { made => { fields => { word => {} } } } } ) } qw(json quoted listed windows) }] );
    my $theme = Registry::Theme->version( 1, %where );
    my %shows = map { $_ => help( $theme, "made/$_" )->{fields}[0]{example} } keys %text;
    is_deeply \%shows, { json => 'text-input word "Word"', map { $_ => 'number-input word "Word"' } qw(quoted listed windows) },
        'without the marks of a quote or a list, and a field that has no line of its own gets one';
};

# The lines that program-list can have for a tenant with these records, by option.
my sub option_note ($records) { return ( grep {defined} map { $_->{note} } by_name( help( $NEWEST, $STOREFRONT, $records )->{components} )->{'program-list'}{options}->@* )[0] }
my sub lines_for ($records) { return { map { $_->{name} => $_->{example} } by_name( help( $NEWEST, $STOREFRONT, $records )->{components} )->{'program-list'}{options}->@* } }

# The option of this name as its page reads the line, or undef.
my sub option_in ( $line, $option ) {
    my ( $errors, $page ) = $NEWEST->read_source( $STOREFRONT, "$FENCE program-list\n$line\n$FENCE\n" );
    return "refused: $errors->[0]{message}" if !$page;
    my ($component) = $page->{document}->nodes('component');
    my ($found) = grep { $_->{name} eq $option } @{ $component->{options} };
    return $found ? $found->{text} : undef;
}

subtest 'examples name what the tenant has' => sub {
    is_deeply lines_for( { location => [ { name => q{St. Mary's Hall}, slug => q{st._mary's_hall} }, { name => 'Main', slug => 'main' } ] } ),
        { location => q{location st._mary's_hall}, 'program-type' => undef }, 'the first location, and no program type';
    is_deeply lines_for( { 'program-type' => [ { name => 'After school', slug => 'after school' } ] } ),
        { location => undef, 'program-type' => 'program-type after school' }, 'the first program type, and no location';
    is_deeply lines_for( { location => [ { name => 'A', slug => 'a' } ], 'program-type' => [ { name => 'B', slug => 'b' } ] } ),
        { location => 'location a', 'program-type' => 'program-type b' }, 'both';
    is_deeply lines_for($_), { location => undef, 'program-type' => undef }, 'neither' for {}, { location => [], 'program-type' => [] };

    # The example names one place, whichever comes first, so the others are pointed to when a page can name any.
    my $note_with = sub (@slugs) { return option_note( { location => [ map { { name => 'A', slug => $_ } } @slugs ] } ) };
    is $note_with->(qw( a b )), 'Your other places are listed below.', 'with two places';
    is $note_with->('a'), undef, 'with one';
    is $note_with->(), undef, 'with none';
    is $note_with->( 'a', "b\nc", 'x' x 201 ), undef, 'and with others that no page can name';
    is option_note( { 'program-type' => [ map { { name => $_, slug => $_ } } qw( a b ) ] } ), undef, 'nothing is said of places for kinds of program';
    for my $kind (qw(location program-type)) {
        for my $slug ( q{st._mary's_hall}, 'the big hall' ) {
            is option_in( lines_for( { $kind => [ { name => 'A name', slug => $slug } ] } )->{$kind}, $kind ), $slug, "$kind $slug is read as that one";
        }
    }

    my %where = make_theme(
        { 'pages/made/page.md' => "$FENCE made-place\nhall x\n$FENCE\n", 'components/made-place.html.ep' => '' },
        contracts  => q[{ 'made/page' => { title => 'Made', layout => 'app', components => { 'made-place' => {} } } }],
        components => q{('MadeForTest::Help::Place')},
        besides    => component_class( 'MadeForTest::Help::Place', name => q{'made-place'}, options => q[{ hall => { type => 'record', of => 'location', required => 1 } }] ),
    );
    my $theme = Registry::Theme->version( 1, %where );
    my sub place_for (@slugs) { return help( $theme, 'made/page', { location => [ map { { name => 'A', slug => $_ } } @slugs ] } )->{components}[0]{example} }
    is place_for('east'),    "$FENCE made-place\nhall east\n$FENCE",      'an option that must be there names the first too';
    is place_for(),          "$FENCE made-place\nhall main-hall\n$FENCE", 'and an invented one when there is none';
    is place_for('{{odd}}'), "$FENCE made-place\nhall main-hall\n$FENCE", 'or none that can be written';
    is help( $theme, 'made/page' )->{components}[0]{options}[0]{example}, undef, 'which is no line to add';

    like death_of( sub { help( $NEWEST, $STOREFRONT, { program_type => [] } ) } ), qr/no records of the kind program_type/, 'a misspelt kind is refused';
    like death_of( sub { help( $NEWEST, 'no/page' ) } ), qr/no page called no\/page/, 'and so is a page that is not there';
};

subtest 'a short name that is hard to write can be copied' => sub {
    my @can = (
        'the "big" hall', '"big" hall', '"hall"', 'hall"', '"', 'hall`s', '```', '🎨_hall', '❤️', '“hall”', '‘hall’', ':hall', '= hall', '#1', '\\', '"\\', ' hall ', 'a' x 200,
    );
    my @cannot = ( '{{tenant.name}}', 'hall {{', "two\nlines", "two\r\n$FENCE\nlines", 'a' x 201, '', ' ', "\x{200b}" );
    for my $kind (qw(location program-type)) {
        for my $slug (@can) {
            my $shown = length $slug > 40 ? 'one of ' . length($slug) . ' letters' : $slug;
            is option_in( lines_for( { $kind => [ { name => 'A name', slug => $slug } ] } )->{$kind}, $kind ), $slug, "$kind $shown";
        }
        for my $slug (@cannot) {
            my $shown = substr $slug =~ s/[\r\n]/ /gr, 0, 40;
            my %odd = ( name => 'A name', slug => $slug );
            is lines_for( { $kind => [ \%odd ] } )->{$kind}, undef, "$kind that cannot be written is left out: $shown";
            is option_in( lines_for( { $kind => [ \%odd, { name => 'B', slug => 'next' } ] } )->{$kind}, $kind ), 'next', 'and the next one is used';
        }
    }

    # Whoever opens the editor waits for this, and so does everyone else on the server.
    my @many = map { ( { name => 'A', slug => "{{hall_$_}}" }, { name => 'B', slug => $_ x 300 } ) } 1 .. 5_000;
    my $line;
    cmp_ok least_cpu_time( 0.3, sub { $line = lines_for( { location => [ @many, { name => 'C', slug => 'last' } ] } )->{location} } ), '<', 0.3, 'thousands that cannot be written cost little';
    is option_in( $line, 'location' ), 'last', 'and the one after them is found';
};

# Taking something out is an error exactly when the help says that it is required.
subtest 'what is said to be required is required' => sub {
    my sub differences ( $theme, $name, $help ) {
        my $text  = $theme->source($name);
        my %tries;    # by what is taken out: [ whether it is said to be required, the page without it ]
        for my $entry ( @{ $help->{fields} } ) {
            my ($form)  = grep { $_->{id} eq $entry->{form} } nodes( $text, 'form' );
            my ($field) = grep { $_->{id} eq $entry->{name} } @{ $form ? $form->{fields} : [] };
            $tries{"the field $entry->{name} of $entry->{form}"} = [ $entry->{required}, $field ? without( $text, $field->{line} ) : $text ];
        }

        # Nothing is said of a form itself: it can go exactly when all that is asked in it can.
        for my $form ( nodes( $text, 'form' ) ) {
            my $is_said = grep { $_->{form} eq $form->{id} && $_->{required} } @{ $help->{fields} };
            $tries{"the form $form->{id}"} = [ $is_said, without( $text, block_at( $text, $form->{line} ) ) ];
        }
        for my $entry ( @{ $help->{components} } ) {
            my ($there) = grep { $_->{name} eq $entry->{name} } nodes( $text, 'component' );
            $tries{"the component $entry->{name}"} = [ $entry->{required}, $there ? without( $text, block_at( $text, $there->{line} ) ) : $text ];
        }
        return [ grep { !!$tries{$_}[0] != !!@{ errors_in( $theme, $name, $tries{$_}[1] ) } } sort keys %tries ];
    }
    for my $name ( @{ $NEWEST->page_names } ) {
        is_deeply differences( $NEWEST, $name, help( $NEWEST, $name ) ), [], $name;
    }

    my $help = help( $NEWEST, $DETAILS );
    $_->{required} = !$_->{required} for grep { $_->{name} =~ /\A(?:name|city|country)\z/ } @{ $help->{fields} };
    is_deeply differences( $NEWEST, $DETAILS, $help ), [ map {"the field $_ of location"} qw(city country name) ], 'what is said wrongly is found';
    $help = help( $NEWEST, $STOREFRONT );
    $_->{required} = !$_->{required} for @{ $help->{components} };
    is_deeply differences( $NEWEST, $STOREFRONT, $help ), [ 'the component family-home', 'the component program-list' ], 'of a component too';
};

done_testing;
