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

done_testing;
