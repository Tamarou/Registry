# ABOUTME: Reading the platform web component blocks of a page: the name, the heading, the options, and what each mistake is told.
# ABOUTME: Each page is written as a person would type it, and read through Registry::PageFormat->parse.
use 5.42.0;
use utf8;
use Test::More;
use lib qw(t/lib);
use Test::Registry::CpuTime qw(least_cpu_time);
use Registry::PageFormat;

binmode $_, ':encoding(UTF-8)'
    for Test::More->builder->output, Test::More->builder->failure_output;

sub parse ($source) { return Registry::PageFormat->parse($source) }

# A page that holds one component, with these lines in it. The first is on line 2 of the page.
sub page_of (@lines) { return parse( join "\n", '``` program-list', @lines, '```', '' ) }

sub component_of ($page) { return ( $page->nodes('component') )[0] }

sub errors_of ($page) { return [ map {"$_->{line} $_->{code}"} @{ $page->errors } ] }

subtest 'the program list' => sub {
    my $page = parse(<<~'PAGE');
        Welcome.

        ``` program-list
        # Open for registration
        location main-studio
        ```

        Thank you.
        PAGE

    is_deeply $page->errors, [], 'no error';
    is_deeply [ $page->nodes('component') ], [ {
        type    => 'component',
        line    => 3,
        name    => 'program-list',
        heading => [ { type => 'text', line => 4, text => 'Open for registration' } ],
        options => [ {
            line  => 5,
            name  => 'location',
            text  => 'main-studio',
            parts => [ { type => 'text', line => 5, text => 'main-studio' } ],
        } ],
    } ], 'its heading and its option, each with its own line';
    is_deeply [ map { $_->{type} } @{ $page->tree->{children} } ], [qw(paragraph component paragraph)], 'and it stands where it was written';

    $page = parse("``` program-list\n```\n");
    is_deeply $page->errors, [], 'a name is enough';
    is_deeply component_of($page), { type => 'component', line => 1, name => 'program-list', heading => undef, options => [] },
        '... and gives no heading and no options';

    $page = parse("```\nlocation main-studio\n```\n");
    is_deeply [ map { $_->{type} } @{ $page->tree->{children} } ], ['code_block'], 'a block with no name stays text';
    is_deeply $page->errors, [], '... with no error';

    $page = parse( "``` program-list\nlocation main-studio\n```\n\n" x 2 );
    is_deeply [ map { $_->{line} } $page->nodes('component') ], [ 1, 5 ], 'one component may be on a page twice';
    is_deeply $page->errors, [], '... with the same option in each';
};

subtest 'what an option may hold' => sub {
    my $page = page_of(
        '# *Hi* & "you" # [x](y)', '', 'location   main  studio ', '   ', "text\t\x{a0}Say \"hi\" to 'them' # 1 \x{2014} a=b, c: <b>d</b>\x{a0}",
        '  note a [b] \"c\"',
    );
    is component_of($page)->{heading}[0]{text}, '*Hi* & "you" # [x](y)', 'a heading is plain text';
    is_deeply [ map {"$_->{line} $_->{name} $_->{text}"} @{ component_of($page)->{options} } ], [
        '4 location main  studio',
        qq(6 text Say "hi" to 'them' # 1 \x{2014} a=b, c: <b>d</b>),
        '7 note a [b] \"c\"',
    ], 'a value keeps all but the spaces around it';
    is_deeply errors_of($page), [], '... and blank lines are no mistake';

    is_deeply component_of( page_of( 'sort name', '# Late' ) )->{heading}, [ { type => 'text', line => 3, text => 'Late' } ],
        'the heading may follow an option';
    is_deeply errors_of( parse("- ``` program-list\r\n  # Open\r\n\r\n  location main\r\n  ```\r\n") ), [], 'a block may stand in a list';
};

subtest 'values' => sub {
    my $page = parse(<<~'PAGE');
        {{a.one}}

        ``` program-list
        text Hi {{tenant.name}}, and {{ b.two }}!
        # Classes at {{tenant.name}}
        note {{c}}
        ```

        {{d.four}}
        PAGE
    is_deeply $page->errors, [], 'no error';
    is_deeply component_of($page)->{heading}, [
        { type => 'text',  line => 5, text => 'Classes at ' },
        { type => 'value', line => 5, name => 'tenant.name' },
    ], 'a value in the heading';
    is_deeply component_of($page)->{options}[0], {
        line  => 4,
        name  => 'text',
        text  => 'Hi {{tenant.name}}, and {{ b.two }}!',
        parts => [
            { type => 'text',  line => 4, text => 'Hi ' },
            { type => 'value', line => 4, name => 'tenant.name' },
            { type => 'text',  line => 4, text => ', and ' },
            { type => 'value', line => 4, name => 'b.two' },
            { type => 'text',  line => 4, text => '!' },
        ],
    }, 'and in an option, whose text is kept as typed';
    is_deeply [ map {"$_->{line} $_->{name}"} $page->nodes('value') ],
        [ '1 a.one', '4 tenant.name', '4 b.two', '5 tenant.name', '6 c', '9 d.four' ], 'each is found where it stands on the page';

    $page = page_of( '# At {{Tenant}}', 'text Hi {{Tenant}}', 'sort name' );
    is_deeply errors_of($page), [ '2 value', '3 value' ], 'a wrong name is one error, on its line';
    is component_of($page)->{heading}[0]{text}, 'At {{Tenant}}', '... and stays in the heading as typed';
    is_deeply [ map { $_->{text} } @{ component_of($page)->{options} } ], [ 'Hi {{Tenant}}', 'name' ], '... and in the option';
};

# Each line gives an option called text with no error, and this value.
subtest 'signs and quotes that belong to a value' => sub {
    for my $case (
        [ 'text :)',                    ':)' ],
        [ 'text :smile:',               ':smile:' ],
        [ 'text === Hi ===',            '=== Hi ===' ],
        [ 'text :main-studio',          ':main-studio' ],
        [ 'text a = b: c',              'a = b: c' ],
        [ 'text "main-studio"',         'main-studio' ],
        [ 'text "= x"',                 '= x' ],
        [ 'text ": x"',                 ': x' ],
        [ 'text "  a  b "',             '  a  b ' ],
        [ 'text "\"Hi\""',              '"Hi"' ],
        [ 'text "a\\\\b"',              'a\\b' ],
        [ 'text "Hi" and "Bye"',        '"Hi" and "Bye"' ],
        [ 'text ""Hi""',                '""Hi""' ],
        [ 'text a \"b\"',               'a \"b\"' ],
        [ 'text "Hi" she said',         '"Hi" she said' ],
        [ 'text 5" pipe',               '5" pipe' ],
        [ 'text a pipe of 5"',          'a pipe of 5"' ],
        [ 'text main-studio"',          'main-studio"' ],
        [ "text \x{201c}Hi\x{201d} and \x{201c}Bye\x{201d}", "\x{201c}Hi\x{201d} and \x{201c}Bye\x{201d}" ],
        [ "text \"\x{201c}Hi\x{201d}\"", "\x{201c}Hi\x{201d}" ],
        [ "text \x{2019}90s music",     "\x{2019}90s music" ],
        [ "text \x{2018}90s music",     "\x{2018}90s music" ],
        [ "text \x{201c}Hi\x{201d} she said", "\x{201c}Hi\x{201d} she said" ],
        [ "text \x{201c}Hi\" she said", "\x{201c}Hi\" she said" ],
        [ 'text C:\\',                  'C:\\' ],
        [ 'text "C:\\\\"',              'C:\\' ],
        )
    {
        my ( $line, $value ) = @$case;
        my $shown = $line =~ s/\P{ASCII}/?/gr;
        my $page  = page_of($line);
        is_deeply errors_of($page), [], "$shown is no mistake";
        is component_of($page)->{options}[0]{text}, $value, '... and gives its value';
    }
    is_deeply component_of( page_of('text "Hi {{a}}"') )->{options}[0]{parts},
        [ { type => 'text', line => 2, text => 'Hi ' }, { type => 'value', line => 2, name => 'a' } ], 'a value may stand in quotes';
    is component_of( page_of('# "Hi"') )->{heading}[0]{text}, '"Hi"', 'a heading keeps its quotes';
};

# The whole of what is offered, so that a person who copies it gets no error.
subtest 'what a message offers' => sub {
    my $message = sub ($line) {
        my $page = page_of($line);
        is_deeply errors_of($page), ['2 component'], ( $line =~ s/\P{ASCII}/?/gr ) . ' is one error';
        return $page->errors->[0]{message};
    };
    like $message->('location: main-studio'), qr/in quotes if the : is part of it/, '... that says how to keep a colon';
    like $message->('location = main-studio'), qr/in quotes if the = is part of it/, '... or an equals sign';
    like $message->('emoji=:smile:'),          qr/write emoji :smile:, or put the value in quotes if the = is part/, '... with only the first of two signs that differ taken out';
    is component_of( page_of('emoji=:smile:') )->{options}[0]{text}, ':smile:', '... and out of the value';
    is component_of( page_of('emoji::=x') )->{options}[0]{text},     '=x',      '... which may be one sign typed twice';
    like $message->('separator ='),            qr/in quotes if the = is part of it/, '... or one with nothing after it';
    like $message->('location="main-studio"'), qr/write location "main-studio",/,    '... with the quotes as typed';
    unlike $message->('max_days 5'),           qr/in quotes/, '... that says nothing of a sign when there is none';

    for my $heading ( 'Open for registration', 'Welcome' ) {
        like $message->($heading), qr/\Q# $heading\E if /, '... that offers the heading';
    }
    like $message->('Open for registration'), qr/write open for registration if /i, '... and the option';
    unlike $message->('Max_days 5'), qr/# Max/, '... that offers no heading when more than capitals is wrong';
    unlike $message->('https://example.com/x'), qr{https //}, '... that does not take an address apart';

    # A component has one heading, before the line or after it.
    for my $line ( 'Open for registration', 'Welcome', '- sort day', "2nd\x{200b}" ) {
        for my $page ( page_of( '# Open', $line ), page_of( $line, '# Open' ) ) {
            my $shown = $line =~ s/\P{ASCII}/?/gr;
            is scalar @{ $page->errors }, 1, "$shown beside a heading is one error";
            unlike $page->errors->[0]{message}, qr/heading|# /, '... that offers no second heading';
        }
    }
    like page_of( '# Open', 'Open for registration' )->errors->[0]{message}, qr/write open for registration\./, '... but the option';
    like page_of( '#Open', 'Welcome' )->errors->[1]{message},                qr/# Welcome if /, 'a heading typed wrongly is not one yet';

    for my $quoted ( "\x{201c}main-studio\x{201d}", "\x{201d}main-studio\x{201d}", "\x{201c}main-studio\"", "\"main-studio\x{201d}", "\x{2018}main-studio\x{2019}" ) {
        my $curly = $message->("location $quoted");
        like $curly, qr/straight quotes.*location "main-studio", or none/, '... that offers straight quotes, or none';
        like $curly, qr/show them.*inside straight quotes/, '... and says how to show curly ones';
        is component_of( page_of("location $quoted") )->{options}[0]{text}, 'main-studio', '... while the option is read';
    }
    like $message->("location: \x{201c}main-studio\x{201d}"), qr/write location "main-studio",/, '... whose offer has no curly quotes';
    like $message->("text \x{2018}Say \"hi\"\x{2019}"), qr/text "Say \\"hi\\"",/, '... whose offer marks the quotes inside';

    for my $case (
        [ 'text "Hi',         'Hi',         'text "Hi"' ],
        [ 'text "Hi you',     'Hi you',     'text "Hi you"' ],
        [ 'text "Say \"hi\"', 'Say "hi"',   'text "Say \"hi\""' ],
        [ 'text "a\\',        'a\\',        'text "a\\\\"' ],
        [ 'text "C:\"',      'C:"',        'text "C:\""' ],
        [ "text \x{201c}Hi you",   'Hi you',   'text "Hi you"' ],
        [ "text \x{201d}Hi",       'Hi',       'text "Hi"' ],
        [ "text \x{201e}a\\",      'a\\',      'text "a\\\\"' ],
        [ "text \"Say \x{201c}hi\x{201d}", "Say \x{201c}hi\x{201d}", "text \"Say \x{201c}hi\x{201d}\"" ],
        )
    {
        my ( $line, $value, $offer ) = @$case;
        like $message->($line), qr/never closed.*as in \Q$offer\E,/, '... that offers the closed form';
        is component_of( page_of($line) )->{options}[0]{text}, $value, '... while the option is read';
        is_deeply errors_of( page_of($offer) ), [], '... and what is offered is no mistake';
        is component_of( page_of($offer) )->{options}[0]{text}, $value, '... with the same value';
    }
    like $message->("text \x{201c}"), qr/value after "text"/, '... that asks for a value when there is only a curly quote';

    for my $written ( "\"Hi\"\x{200b}", "\x{feff}\"Hi\"", "\"Hi\" \x{200b}", "\x{201c}Hi\x{201d}\x{200b}", "\x{200b}\"Hi" ) {
        like $message->("text $written"), qr/cannot be seen.*as in text "Hi"\./, '... that says what keeps the quotes in the value';
        is component_of( page_of("text $written") )->{options}[0]{text}, 'Hi', '... while the option is read without them';
    }
    is_deeply errors_of( page_of("text \"Hi\" \x{263a}\x{fe0f}") ), [], 'a hidden character away from the quotes is no mistake';
    like $message->('location: "main'), qr/write location "main",/, '... that offers it closed when a sign is wrong too';
    like $message->('text "'),          qr/value after "text"/,     '... that asks for a value when there is only a quote';

    for my $name ( 'program list', 'Program list' ) {
        like parse("``` $name\n```\n")->errors->[0]{message}, qr/no spaces.*as in program-list/, "$name is told that a name has no spaces";
    }
};

subtest 'mistakes' => sub {
    my $name_it = qr/small letters, digits and hyphens/;
    for my $case (

        # Line 4 of the page, what its message must say, and the option that is read from it, if any.
        [ '# Again',                     qr/one heading/ ],
        [ '# Again {{Tenant}}',          qr/one heading/ ],
        [ '#Again',                      qr/one heading/ ],
        [ '## Again',                    qr/one heading/ ],
        [ '#',                           qr/one heading/ ],
        [ "# \x{200b}",                  qr/one heading/ ],
        [ 'sort day',                    qr/"sort" is here twice/ ],
        [ 'sort {{Tenant}}',             qr/"sort" is here twice/ ],
        [ 'location',                    qr/after "location"/,                    'location ' ],
        [ "location \x{200b}",           qr/after "location"/,                    'location ' ],
        [ 'location:',                   qr/after "location"/,                    'location ' ],
        [ 'location=',                   qr/after "location"/,                    'location ' ],
        [ 'location: main-studio',       qr/write location main-studio, or/,        'location main-studio' ],
        [ 'location=main-studio',        qr/write location main-studio, or/,        'location main-studio' ],
        [ 'location = main-studio',      qr/write location main-studio, or/,        'location main-studio' ],
        [ 'Location main-studio',        qr/write location main-studio/i,         'location main-studio' ],
        [ 'max_days 5',                  qr/write max-days 5\./,                 'max-days 5' ],
        [ "loca\x{ad}tion main-studio",  qr/cannot be seen: delete "location"/,   'location main-studio' ],
        [ '- location main-studio',      $name_it ],
        [ '"location" main-studio',      $name_it ],
        [ '2nd main-studio',             $name_it ],
        [ 'https://example.com/x',       $name_it ],
        [ "2nd\x{200b} main-studio",     qr/cannot be seen: delete "2nd"/ ],
        [ "\x{200b}# Again",             qr/cannot be seen: delete "#"/ ],
        [ 'location =',                  qr/after "location"/,                    'location ' ],
        [ 'location ""',                 qr/after "location"/,                    'location ' ],
        [ 'location " "',                qr/after "location"/,                    'location ' ],
        [ "location \x{201c}\x{201d}",   qr/after "location"/,                    'location ' ],
        [ '= main-studio',               $name_it ],
        [ "caf\x{e9} main-studio",       $name_it ],
        [ '{{tenant.name}} main-studio', $name_it ],
        )
    {
        my ( $line, $message, $read ) = @$case;
        my $shown = $line =~ s/\P{ASCII}/?/gr;
        my $page  = page_of( '# Open', 'sort name', $line );
        is_deeply errors_of($page), ['4 component'], "$shown is one error, on its line";
        like $page->errors->[0]{message}, $message, '... that says what to do';
        ok !exists $page->errors->[0]{lost}, '... and does not lose the block';
        is_deeply [ sort map {"$_->{name} $_->{text}"} @{ component_of($page)->{options} } ], [ $read // (), 'sort name' ],
            '... while the options are read';
        is component_of($page)->{heading}[0]{text}, 'Open', '... and the heading';
    }
    {
        my $warnings = 0;
        local $SIG{__WARN__} = sub { $warnings++ };
        my $page = page_of( chr(0xd83d) . ' main-studio' );
        is_deeply [ @{ errors_of($page) }, $warnings ], [ '2 component', 0 ], 'half of a character, as a name, is one error and no warning';
    }
    is_deeply component_of( page_of('location') )->{options}, [ { line => 2, name => 'location', text => '', parts => [] } ],
        'an option with no value stays, and is empty';
    for my $line ( '#Again', '## Again', '#', "# \x{200b}" ) {
        my $page = page_of( 'sort name', $line );
        is_deeply errors_of($page), ['3 component'], $line =~ s/\P{ASCII}/?/gr . ' is one error where there is no heading';
        like $page->errors->[0]{message}, qr/"# Open for registration"/, '... that says how to write one';
    }
    is component_of( page_of( '#Open', '# Late' ) )->{heading}[0]{text}, 'Late', 'a heading typed wrongly is not the first of two';

    for my $rest ( '# Open', 'location main', '"Open"', '{{a}}' ) {
        my $page = parse("Hi\n\n``` program-list $rest\nsort name\n```\n");
        is_deeply errors_of($page), ['3 component'], "$rest after the name is one error, on the opening line";
        like $page->errors->[0]{message}, qr/below/, '... that says where it goes';
        ok !exists $page->errors->[0]{lost}, '... and does not lose the block';
        is component_of($page)->{options}[0]{text}, 'name', '... whose options are read';
    }

    # What follows a name of one word may be the rest of it. A name with a hyphen is whole.
    for my $case (
        [ 'program list',               'program-list' ],
        [ 'big program list 2',         'big-program-list-2' ],
        [ 'program "list"',             'program' ],
        [ 'program List',               'program' ],
        [ 'program # Open',             'program' ],
        [ 'program-list location main', 'program-list' ],
        )
    {
        my ( $opening, $name ) = @$case;
        my $page = parse("``` $opening\nsort name\n```\n");
        is_deeply errors_of($page), ['1 component'], "$opening is one error";
        is component_of($page)->{name}, $name, "... and is kept as $name";
    }

    for my $name ( qw(Program-list program_list program- 1list program--list -list program-list: Form {{a}}), "program\x{200b}-list", 'Program list' ) {
        my $page  = parse("Hi\n\n``` $name\n#Open\nlocation\n```\n\n{{Tenant}}\n");
        my $shown = $name =~ s/\P{ASCII}/?/gr;
        is_deeply errors_of($page), [ '3 component', '8 value' ], "a block named $shown is one error, on its opening line";
        is $page->errors->[0]{lost}, 'component', '... that says a component is lost';
        is_deeply [ map { $page->nodes($_) } qw(component code_block) ], [], '... and gives no component';
    }
    like parse("``` program_list\n```\n")->errors->[0]{message},         qr/as in program-list/,               'the message shows such a name';
    like parse("``` program\x{200b}-list\n```\n")->errors->[0]{message}, qr/cannot be seen: delete "program-list"/, '... or what is hidden in it';
};

subtest 'another block before this one is closed' => sub {
    for my $next ( '``` form b "Go"', '``` program-list', '~~~ form b' ) {
        my $page = parse("Hi\n\n``` program-list\nlocation main\n\n$next\ntext-input x \"X\"\n9 nine\n# A\n# B\n```\n");
        is_deeply errors_of($page), ['6 unclosed'], "$next is one error, and nothing after it in the block is";
        my $error = $page->errors->[0];
        like $error->{message}, qr/`program-list` that starts on line 3 is not closed/, '... that names the block above and its line';
        is $error->{lost}, 'component', '... and says that a component may be lost';
        is_deeply [ map { $_->{name} } @{ component_of($page)->{options} } ], ['location'], '... while the component has the options above it';
        is component_of($page)->{heading}, undef, '... and nothing below';
    }
    is_deeply errors_of( page_of( 'text "``` x"', 'note a ``` b', 'sort ~~~' ) ), [], 'a fence later in a line is text';
};

# What was typed is cut in a message, and the time to read a page grows with
# its length, not with its square.
subtest 'long lines and many lines' => sub {
    my $long = 'abcdefghij' x 20;
    for my $line ( "sort a\nsort $long\n$long a\n$long a", "$long=a", "$long: $long", "Sort $long", $long, "$long\x{200b} a", "text {{$long A}}", "$long \x{201c}$long\x{201d}", "text \"$long", ucfirst($long), ucfirst("$long $long"), "# {{$long A}}" ) {
        my @messages = map { $_->{message} } @{ page_of($line)->errors };
        ok @messages > 0, substr( $line, 0, 20 ) =~ s/\n/, /gr . ' is an error';
        unlike "@messages", qr/[a-j]{61}/, '... that quotes 60 characters at most';
    }
    my $many = page_of( ('-') x 51_000 )->errors;
    is_deeply [ map {"$_->{line} $_->{code}"} @$many ], [ ( map {"$_ component"} 2 .. 101 ), '102 too_many' ], 'of 51,000 mistakes the first 100 are told';
    like $many->[-1]{message}, qr/ 50900 more mistakes /, '... and the others are counted';

    unlike parse("``` $long $long\n```\n")->errors->[0]{message}, qr/[a-j]{61}/, 'and so on the opening line';
    unlike parse("``` $long\x{200b}\n```\n")->errors->[0]{message}, qr/[a-j]{61}/, '... and for its name';

    my $slowest = 0;
    my $read_in_time = sub ( $what, $source ) {
        my $page;
        my $time = least_cpu_time( 3, sub { $page = parse( substr $source, 0, 102_390 ); $page->nodes('value') } );
        $slowest = $time if $time > $slowest;
        cmp_ok $time, '<', 3, "$what is read in time";
        my $size = length join '', map { $_->{message} } @{ $page->errors };
        cmp_ok $size, '<', 50_000, '... with short messages';
    };
    for my $piece ( ' ', "\x{2019} ", 'a', 'a ', '#', '# ', '=', ':', 'a:', '"', '\\"', '\\', "\x{201c}", "\x{2018}", '_', '{{', '{{a}}', '{{A}}', "\x{200b}", "\x{200b} " ) {
        my $shown = $piece =~ s/\P{ASCII}/?/gr;
        my $fill  = $piece x ( 100_000 / length $piece );
        $read_in_time->( "a line of '$shown'",     "``` a\n${fill}x\n```\n" );
        $read_in_time->( "a value of '$shown'",    "``` a\ntext x${fill}x\n```\n" );
        $read_in_time->( "a quoted '$shown'",      qq(``` a\ntext "$fill"\n```\n) );
        $read_in_time->( "an open '$shown'",       "``` a\ntext \"$fill\n```\n" );
        $read_in_time->( "a curly '$shown'",       "``` a\ntext \x{201c}$fill\x{201d}\n```\n" );
        $read_in_time->( "a sign and '$shown'",    "``` a\ntext =$fill\n```\n" );
        $read_in_time->( "a heading of '$shown'",  "``` a\n# x${fill}x\n```\n" );
        $read_in_time->( "a name of '$shown'",     "``` a$fill\n```\n" );
        $read_in_time->( "what follows as '$shown'", "``` a x$fill\n```\n" );
    }
    $read_in_time->( 'many options', "``` a\n" . join( '', map {"o$_ {{a}}\n"} 1 .. 7_000 ) . "```\n" );
    $read_in_time->( "many lines of '$_'", "``` a\n" . "$_\n" x ( 100_000 / ( 1 + length ) ) . "```\n" ) for 'a', 'a b', '#', '# a', 'A:b', '{{a}}', '';
    $read_in_time->( 'many components', "``` a\n# {{a}}\n```\n" x 5_900 );
    note sprintf 'the slowest took %.2f s', $slowest;
};

done_testing;
