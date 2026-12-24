# ABOUTME: Reading a page's Markdown: ordinary constructs, {{name}} values, refused HTML, the lines errors name, and unclosed blocks.
# ABOUTME: Each page is written as a person would type it, and read through Registry::PageFormat->parse.
use 5.42.0;
use Test::More;
use Registry::PageFormat;

sub parse ($source) { return Registry::PageFormat->parse($source) }

# Every node of the page, in page order.
sub all_nodes ($document) {
    my @todo = $document->tree;
    my @seen;
    while ( my $node = shift @todo ) {
        push @seen, $node;
        unshift @todo, @{ $node->{children} // [] };
    }
    return @seen;
}

subtest 'ordinary Markdown gives only the listed types' => sub {
    is_deeply parse('# Hi *you*')->tree, {
        type     => 'document',
        line     => 1,
        children => [ {
            type     => 'heading',
            line     => 1,
            level    => 1,
            children => [
                { type => 'text', line => 1, text => 'Hi ' },
                { type => 'emph', line => 1, children => [ { type => 'text', line => 1, text => 'you' } ] },
            ],
        } ],
        },
        'a heading';

    my $page = parse(<<~'PAGE');
        Pottery for kids
        ================

        Come **and** play,  
        or *watch* `the wheel`
        with [us](/classes "Our classes").

        > Loved it.

        - clay
        - glaze

        3. wash

        4. dry

        ![Children at the wheel](pottery-wheel "At work")

        ---

        ```
        open 9 to 5
        ```

            indented
        PAGE

    is_deeply $page->errors, [], 'no error';

    my %holds = (
        ( map { $_ => ['children'] } qw(document paragraph block_quote item emph strong) ),
        ( map { $_ => ['text'] } qw(text code code_block) ),
        ( map { $_ => [] } qw(softbreak linebreak thematic_break) ),
        heading => [qw(children level)],
        list    => [qw(children ordered start tight)],
        link    => [qw(children title url)],
        image   => [qw(children photo title)],
    );
    my %seen;
    for my $node ( all_nodes($page) ) {
        $seen{ $node->{type} }++;
        is_deeply [ sort keys %$node ], [ sort qw(type line), @{ $holds{ $node->{type} } // ['a listed type'] } ],
            "what a $node->{type} holds";
        like $node->{line}, qr/\A[1-9][0-9]*\z/, "a $node->{type} has a line";
    }
    is_deeply [ sort keys %seen ], [ sort keys %holds ], 'each type was found, and no other';

    my $only = sub ($type) {
        return [ map { my %node = %$_; delete @node{qw(type children)}; \%node } $page->nodes($type) ];
    };
    is_deeply $only->('list'),
        [ { line => 10, ordered => 0, start => 0, tight => 1 }, { line => 13, ordered => 1, start => 3, tight => 0 } ], 'lists';
    is_deeply $only->('link'),       [ { line => 6, url => '/classes', title => 'Our classes' } ],    'a link';
    is_deeply $only->('image'),      [ { line => 17, photo => 'pottery-wheel', title => 'At work' } ], 'an image';
    is_deeply $only->('code'),       [ { line => 5, text => 'the wheel' } ],                           'a code span';
    is_deeply $only->('linebreak'),  [ { line => 4 } ],                                                'a line break';
    is_deeply $only->('softbreak'),  [ { line => 5 } ],                                                'a wrapped line';
    is_deeply $only->('code_block'), [ { line => 21, text => "open 9 to 5\n" }, { line => 25, text => "indented\n" } ],
        'code blocks';

    for my $wrong ( undef, ['# Hi'] ) {
        ok !eval { parse($wrong); 1 }, 'something other than a string is a mistake in the caller, so it dies';
        like $@, qr/\Aparse needs the page's source as a string at \Q$0\E/, 'and says so where it was called';
    }
};

done_testing;
