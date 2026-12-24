# ABOUTME: Reading the platform web component blocks of a page: the name, the heading, the options, and what each mistake is told.
# ABOUTME: Each page is written as a person would type it, and read through Registry::PageFormat->parse.
use 5.42.0;
use utf8;
use Test::More;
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

done_testing;
