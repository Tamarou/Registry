# ABOUTME: Reading a page's Markdown: ordinary constructs, {{name}} values, what is refused, the limits, and the lines errors name.
# ABOUTME: Each page is written as a person would type it, and read through Registry::PageFormat->parse.
use 5.42.0;
use List::Util qw(min);
use Test::More;
use lib qw(t/lib);
use Test::Registry::CpuTime qw(cpu_time);
use Registry::PageFormat;
use Registry::PageFormat::Values;

sub parse ($source) { return Registry::PageFormat->parse($source) }

# The page's mistakes, each as "line code", or "line-to code" when only a range is known.
sub shown ($source) { return $source =~ s/\n/\\n/gr }

sub errors ($source) {
    return [ map { join( '-', $_->{line}, $_->{to} // () ) . " $_->{code}" } @{ parse($source)->errors } ];
}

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

subtest 'values' => sub {
    is_deeply parse('Hello {{ tenant.name }}!')->tree->{children}[0]{children}, [
        { type => 'text',  line => 1, text => 'Hello ' },
        { type => 'value', line => 1, name => 'tenant.name' },
        { type => 'text',  line => 1, text => '!' },
        ],
        'a value between two pieces of text';

    for my $case (
        [ 'link text',              '[Visit {{tenant.name}}](/)',               'link' ],
        [ 'a heading',              '# {{tenant.name}}',                        'heading' ],
        [ 'an image description',   '![The wheel at {{tenant.name}}](wheel)',   'image' ],
        [ 'emphasis',               'Welcome to *{{tenant.name}}*',             'emph' ],
        )
    {
        my ( $where, $source, $type ) = @$case;
        my $page = parse($source);
        my ($holder) = $page->nodes($type);
        is_deeply $holder->{children}[-1], { type => 'value', line => 1, name => 'tenant.name' }, "a value in $where";
        is_deeply $page->errors, [], '... with no error';
    }
    is_deeply [ map { $_->{name} } parse('{{a}}{{b_2.c}}')->nodes('value') ], [ 'a', 'b_2.c' ], 'two values side by side';
    is_deeply [ map { $_->{name} } parse('{{ a_b_c.d_e }}')->nodes('value') ], ['a_b_c.d_e'],
        'underscores, which CommonMark may cut text at';

    for my $code ( '`{{tenant.name}}`', "```\n{{tenant.name}}\n```" ) {
        my $page = parse($code);
        is_deeply [ map { $_->{text} =~ s/\n\z//r } $page->nodes('code'), $page->nodes('code_block') ], ['{{tenant.name}}'],
            'code stays code';
        is_deeply [ $page->nodes('value'), @{ $page->errors } ], [], '... with no value and no error';
    }

    for my $wrong ( '{{}}', '{{Tenant}}', '{{a..b}}', '{{<%= 1 %>}}', '{{ a b }}', 'Hi {{tenant.name', '{{tenant.name}' ) {
        my $page = parse("Fine\n\n$wrong");
        is_deeply errors("Fine\n\n$wrong"), ['3 value'], "$wrong is one error, on its line";
        is join( '', map { $_->{text} } $page->nodes('text') ), "Fine$wrong", '... and stays as typed';
        is_deeply [ $page->nodes('value') ], [], '... with no value';
    }
    my $page = parse('{{a and {{b}}');
    is_deeply [ map { $_->{name} } $page->nodes('value') ], ['b'], 'one that is never closed does not hide the next';
    is scalar @{ $page->errors }, 1, '... and is one error';

    my $long = 'Abcdefghij' x 20;
    for my $where ( 'Hi %s', '# %s', '[%s](/)' ) {
        my ($error) = @{ parse( sprintf $where, "{{$long}}" )->errors };
        like $error->{message}, qr/\A\{\{\Q@{[ substr $long, 0, 58 ]}\E\x{2026} is not/, sprintf 'a long name is cut in the message, in ' . $where, 'text';
    }

    # Four times the text takes four times as long when the time grows with the
    # length, and sixteen when it grows with its square. The accent makes Perl
    # count characters and not bytes.
    my $time = sub ($times) {
        my $text = "\x{2019}" . '{{' x $times;
        return min map { cpu_time( sub { Registry::PageFormat::Values->read( $text, 1 ) } ) } 1 .. 3;
    };
    cmp_ok $time->(100_000), '<', 8 * $time->(25_000), 'the time to read a text grows with its length, not with its square';

    is_deeply errors(qq{Fine\n\n[us](/classes "At {{tenant.name}}")}),   ['3 value'], 'a link title cannot hold a value';
    is_deeply errors(qq{Fine\n\n![us](wheel "{{a}} and {{b}}")}), ['3 value'], 'nor can the title of an image';
};

subtest 'raw HTML is refused' => sub {
    for my $case (
        [ '<b>x</b>',            'b' ],
        [ 'a <B class="c">x',    'b' ],
        [ '</b>',                'b' ],
        [ 'a </b> c',            'b' ],
        [ '<script>',            'script' ],
        [ "<div\nid=x>\ny",      'div' ],
        [ '<program-list>',      'program-list' ],
        [ '![a <i>photo</i>](wheel)', 'i' ],
        [ '<!-- x -->',          undef ],
        [ 'a <!-- x --> b',      undef ],
        [ '<?php',               undef ],
        [ '<!DOCTYPE html>',     undef ],
        [ '<![CDATA[x]]>',       undef ],
        )
    {
        my ( $html, $tag ) = @$case;
        my $page = parse("Fine\n\n$html\n");
        is_deeply [ map { [ @$_{qw(line code tag)} ] } @{ $page->errors } ], [ [ 3, 'html', $tag ] ], "$html is one error";
        is exists $page->errors->[0]{tag}, defined $tag, '... with a tag only when it is an element';
        is_deeply [ grep { ( $_->{text} // '' ) =~ /[<>]/ || $_->{type} =~ /html/ } all_nodes($page) ], [], '... and is not in the tree';
    }

    is_deeply errors("<b>a</b> <b>c</b>"), [ '1 html', '1 html' ], 'each opening tag is an error';
    is_deeply errors("<div>\n<p>\n\nHi\n\n</p>\n</div>\n"), [ '1 html', '6 html' ],
        'closing tags on their own lines, of which one was not reported yet';
    is_deeply errors("<div>\n\n<div>\n\nHi\n\n</div>\n</div>\n"), [ '1 html', '3 html' ], 'and when all were reported';
    is_deeply errors("<div>\n\nHi\n\n</div><script>x</script>\n"), [ '1 html', '5 html' ],
        'a closing tag does not hide the HTML after it';
    is_deeply errors("<div>\n\nHi\n\n</div>\nlost words\n"), [ '1 html', '5 html' ], 'nor words that are left out with it';

    for my $code ( '`<b>x</b>`', "```\n<b>x</b>\n```" ) {
        my $page = parse($code);
        is_deeply [ map { $_->{text} =~ s/\n\z//r } $page->nodes('code'), $page->nodes('code_block') ], ['<b>x</b>'],
            'HTML in code is text';
        is_deeply $page->errors, [], '... and no error';
    }
};

subtest 'links' => sub {
    # Each way to write a link with this address. Only an address with a scheme
    # can stand between < and > on its own. A definition that a link uses must
    # give one that starts like an address, and has the error when it does not.
    my $is_clear = qr{\A(?:[/?#]|https?:|mailto:|tel:)}i;
    my $ways = sub ($address) {
        return (
            [ "[x](<$address>)",              'x' ],
            [ "[x][r]\n\n[r]: <$address>",    'x', $address =~ $is_clear ? 3 : 5 ],
            $address =~ /\A[a-z]+:/i ? [ "<$address>", $address ] : (),
        );
    };

    for my $address (
        '/classes', 'classes', '#top', '?page=2', 'https://a.example', 'http://a.example', 'mailto:a@b.example', 'tel:+15550100',
        'HTTPS://a.example', 'classes/a:b', '?at=10:30', '#a:b',
        '/www.a.example', 'wwwa', 'www', 'classes/www.a', 'https://www.a.example', 'example.com',
        )
    {
        for my $way ( grep { ( $_->[2] // 3 ) == 3 } $ways->($address) ) {
            my ( $source, $words ) = @$way;
            my $page = parse($source);
            is_deeply $page->errors, [], "$source has no error";
            is_deeply [ $page->nodes('link') ],
                [ { type => 'link', line => 1, url => $address, title => '', children => [ { type => 'text', line => 1, text => $words } ] } ],
                '... and is a link';
        }
    }

    for my $address (
        'javascript:x', 'JaVaScRiPt:x', 'java&#115;cript:x', 'data:text/html,x', 'vbscript:x', 'file:///x',
        '//evil.example', '/\evil.example', '', '{{tenant.url}}', '/classes/{{a}}',
        'java&#9;script:x', 'java&#10;script:x', '&#1;javascript:x', '&#32;javascript:x', '&#1;//evil.example', '&#x1f;//evil.example', '/a b', "/a\x{a0}b", '/a\\\\b', ':x',
        '&#x200b;www.a.example', 'ww&#xad;w.a.example', '/a&#x2060;b', '&#xfeff;/a',
        'www.a.example', 'WWW.a.example/b', 'www.a.example:8080', 'www.',
        )
    {
        for my $way ( $ways->($address) ) {
            my ( $source, $words, $line ) = ( @$way, 3 );
            my $page = parse("Fine\n\n$source");
            is_deeply errors("Fine\n\n$source"), ["$line link"], "$source is one error, on its line";
            is_deeply [ $page->nodes('link') ], [], '... and no link';
            is join( '', map { $_->{text} } $page->nodes('text') ), "Fine$words", '... but its words are kept';
        }
    }

    my $text = parse('<java&#115;cript:x>');
    is_deeply [ $text->nodes('link'), @{ $text->errors } ], [], 'one that is only text on its own is no link and no error';

    is_deeply parse('a [b *c*](javascript:x) [d](/e) f')->tree->{children}[0]{children}, [
        { type => 'text', line => 1, text => 'a ' },
        { type => 'text', line => 1, text => 'b ' },
        { type => 'emph', line => 1, children => [ { type => 'text', line => 1, text => 'c' } ] },
        { type => 'text', line => 1, text => ' ' },
        { type => 'link', line => 1, url => '/e', title => '', children => [ { type => 'text', line => 1, text => 'd' } ] },
        { type => 'text', line => 1, text => ' f' },
        ],
        'the words of a refused link stay where they were';

    is_deeply errors("a\n[b\n{{Bad}} <b>](javascript:x)"), [ '2 link', '3 value', '3 html' ],
        'mistakes in its words are reported too, and it is on the line where it starts';
    is_deeply errors("a `x\ny` [b](javascript:x)"), ['1-2 link'], 'only a range is known after a code span that wraps';
};

subtest 'an address with nothing in it' => sub {
    for my $case (
        ( map { [ $_, 'https:', 'https://www.example.com' ] } 'https:', 'https:/', 'https://', 'HTTPS://', 'https://?a=1', 'https:///', 'https:#a' ),
        [ 'http://', 'http:',   'http://www.example.com' ],
        [ 'mailto:', 'mailto:', 'mailto:office@example.com' ],
        [ 'tel:',    'tel:',    'tel:+15550100' ],
        )
    {
        my ( $address, $scheme, $example ) = @$case;
        is_deeply errors("[x]($address)"), ['1 link'], "$address is one error";
        like parse("[x]($address)")->errors->[0]{message}, qr/missing after \Q$scheme\E, .* as in \Q$example\E\.\z/, '... that says what is missing';
    }
    is_deeply errors("[x]($_)"), [], "$_ is an address" for 'https://a', 'mailto:?subject=Hi', 'tel:1';
};

subtest 'half of a character in an address' => sub {
    my $warnings = 0;
    local $SIG{__WARN__} = sub { $warnings++ };
    is_deeply [ @{ errors( '[x](' . chr(0xd83d) x 3 . ':x)' ) }, $warnings ], [ '1 link', 0 ], 'is one error and no warning';
};

subtest 'a link with no words' => sub {
    for my $source ( '[](/x)', '[ ](/x)', "[\x{a0}](/x)", "[\x{200b}](/x)", '[**&nbsp;**](/x)', "[][r]\n\n[r]: /x", '[` `](/x)' ) {
        my $page  = parse("Fine\n\na $source");
        my $shown = $source =~ s/\P{ASCII}/?/gr;
        is_deeply errors("Fine\n\na $source"), ['3 link'], "$shown is one error, on its line";
        like $page->errors->[0]{message}, qr/no words/, '... that says why';
        is_deeply [ $page->nodes('link') ], [], '... and no link';
    }
    for my $source ( '[a](/x)', '[*a*](/x)', '[`a`](/x)', '[{{tenant.name}}](/x)', '[![A wheel](wheel)](/x)' ) {
        my $page = parse($source);
        is_deeply $page->errors, [], "$source is no error";
        is scalar $page->nodes('link'), 1, '... and is a link';
    }
    is_deeply errors('[![](wheel)](/x)'), ['1 image'], 'a photo in it that has no description is told of once, as a photo';
    is_deeply errors('[<b></b>](/x)'), ['1 html'], '... and HTML in it as HTML';
    is_deeply errors('[](javascript:x)'), ['1 link'], '... and an address that is wrong too as that';
};

subtest 'an address of another site with no https://' => sub {
    like parse('[map](www.a.example/b)')->errors->[0]{message}, qr{as in https://www\.a\.example/b\.}, 'the message shows it written out';
    unlike parse( '[map](www.' . 'a' x 200 . ')' )->errors->[0]{message}, qr/a{60}/, '... and cuts a long one';

    for my $address ( 'office@a.example', 'the.office+news@A.example', 'office@a.example?subject=Hi' ) {
        my $page = parse("Hi\n\n[mail us]($address)\n");
        is_deeply [ map {"$_->{line} $_->{code}"} @{ $page->errors } ], ['3 link'], "$address needs mailto:";
        like $page->errors->[0]{message}, qr/as in mailto:\Q$address\E\./, '... and the message shows it written out';
        is_deeply parse("[mail us](mailto:$address)\n")->errors, [], '... which is right';
    }
    is_deeply parse("[a]($_)\n")->errors, [], "$_ is an address of this site" for '/a@b.example', 'a/b@c.example', '?to=a@b.example', '#a@b.example';
    is_deeply parse("<office\@a.example>\n")->errors, [], 'an email address in < > is right as it is';
    like parse("[mail us]: office\@a.example\n\n[mail us]\n")->errors->[0]{message}, qr/, or with mailto: for an email address\.\z/, 'a definition is told of mailto: too';
};

subtest 'an address with a space' => sub {
    for my $source (
        '![Kids](my photo)', '[x](/my page)', '[Home]({{ tenant.url }})', '\[x\](y)',
        '[a *b*](/my page)', '[x](/my *page*)', '# [x](/my page)', '![a [x](/my page)](wheel)',
        )
    {
        my $page = parse("Fine\n\n$source");
        is_deeply errors("Fine\n\n$source"), ['3 link'], "$source is one error, on its line";
        like $page->errors->[0]{message}, qr/address cannot hold a space/, '... that says why';
        is_deeply [ $page->nodes('link') ], [], '... and is no link';
    }
    is_deeply errors("a\nb [x](/my page)\nc"), ['2 link'], 'the line is right inside a paragraph';
    is_deeply errors("a [x](/my page)\nb [y](/my page)"), [ '1 link', '2 link' ], 'each line has its own error';

    for my $source ( '`[x](/my page)`', "```\n[x](/my page)\n```", '    [x](/my page)', '\[x\] (y)', '[x] (y)' ) {
        is_deeply errors($source), [], "$source is no error";
    }
};

subtest 'a line that Markdown would take for the address of a link' => sub {
    my $apart   = 'with a blank line between such lines';
    my $why     = 'A line that starts with words in brackets and a colon is not shown: it only gives an address to links, and no link uses this one.';
    my $message = sub ($line) { return "$why Write it as $line, or put \\ before the [ to show the brackets too, $apart." };

    my $page = parse("Prices\n\n[Adults]: \$40\n[Children]: \$25\n");
    is_deeply $page->errors,
        [
        { line => 3, code => 'link', message => $message->('Adults: $40') },
        { line => 4, code => 'link', message => $message->('Children: $25') },
        ],
        'each line that would vanish is an error that shows how to write it';
    is_deeply errors('[Wednesday]: closed'), ['1 link'], '... and so is one alone on a page';

    for my $case (
        [ "Prices\n\nAdults: \$40\n\nChildren: \$25",    'Adults: $40Children: $25',     'without the brackets' ],
        [ "Prices\n\n\\[Adults]: \$40\n\\[Children]: \$25", '[Adults]: $40[Children]: $25', 'with a backslash' ],
        )
    {
        my ( $source, $words, $how ) = @$case;
        my $fixed = parse($source);
        is_deeply $fixed->errors, [], "written $how there is no error";
        is join( '', map { $_->{text} } $fixed->nodes('text') ), "Prices$words", '... and every word is shown';
    }

    for my $case (
        [ '[- a]: b',               'words that would start a list' ],
        [ '[1. a]: b',              'words that would be numbered' ],
        [ '[```]: b',               'marks that would open a block' ],
        [ "[Our\nprices]: b",       'words over two lines' ],
        )
    {
        my ( $source, $what ) = @$case;
        is_deeply [ map { "$_->{line} $_->{message}" } @{ parse($source)->errors } ],
            ["1 $why Put \\ before the [ to show it as it is typed, $apart."], "$what are not to be written without their brackets";
        is_deeply errors("\\$source"), [], '... and the backslash puts them right';
    }
    is parse( '[a]: ' . 'b' x 80 )->errors->[0]{message}, $message->( 'a: ' . 'b' x 57 . "\x{2026}" ), 'a long line is quoted in part';

    # Lines with an error, wherever the definition stands.
    for my $case (
        [ '> [a]: /x',                                  [1],      'in a quote' ],
        [ "- b\n- [a]: /x",                             [2],      'in a list' ],
        [ "1. b\n\n   > - [a]: /x",                     [3],      'in a list in a quote in a list' ],
        [ "[a]:\n/x\n'b\nc'\n[d]: e",                   [ 1, 5 ], 'over several lines' ],
        [ "> [b\n> c]:\n> /x",                          [1],      'its name over two lines, in a quote' ],
        [ "[a]:\n    > ",                               [1],      'with a mark for its address' ],
        [ "[a]: /x\nText",                              [1],      'right above a paragraph' ],
        [ "[a]: /x\nText\n===",                         [1],      'right above a heading' ],
        [ "[a]: /x\n===",                               [1],      'right above a line of marks' ],
        [ "[a]: <>\n\n   [\\]]: <b c>",                 [ 1, 3 ], 'with no address, and with a space in it' ],
        [ "[@{[ 'a' x 995 ]}]: /x",                     [1],      'with as long a name as it may have' ],
        [ "[a]: /x\n\n``` form",                        [1],      'above a block that is never closed' ],
        [ "[a]: /x\r\n\r\n[b]: /y",                     [ 1, 3 ], 'with the line ends of Windows' ],
        [ "[a]: /x\n[a]: /x",                           [ 1, 2 ], 'twice' ],
        [ "[x][a]\n\n[a]: /x\n[ A ]: /y",               [4],      'the second of a name that a link uses' ],
        [ "[x](/x)\n\n[a]: /x",                         [3],      'with the address of a link that does not use it' ],
        [ "[x][a]\n\n[a]: /x\n[b]: /y",                 [4],      'beside one that is used' ],
        )
    {
        my ( $source, $lines, $where ) = @$case;
        is_deeply [ map { $_->{line} } grep { $_->{code} eq 'link' } @{ parse($source)->errors } ], $lines, $where;
    }
    is parse("[x][Map]\n\n[map]: /x\n[map]: /y")->errors->[0]{message},
        'Links to "map" use the address on line 3, so this line is not shown. Take it out, or write it as map: /y to show it.',
        'the second says which one is used';

    # What is no definition, or is used.
    for my $source (
        "```\n[a]: b\n```", "    [a]: b", "Text\n[a]: b", '[a]: b c d', '[ ]: b', '[a] : b', '[]: b', "[a]:", '\\[a]: b', "[@{[ 'a' x 1_001 ]}]: /x",
        "[x][a]\n\n[a]: /x", "[a]\n\n[ A ]: /x 'b'", "[a]: /x\n\n> - [a][]", "![x][a]\n\n[a]: vase", "[a]: /x '\n[b]: /y'\n\n[a]", "[\x{df}]\n\n[SS]: /x",
        "[x\n[a]: /x \"b\"](/c)",
        )
    {
        is_deeply [ map { $_->{message} } @{ parse($source)->errors } ], [], 'no error: ' . substr shown($source), 0, 50;
    }
    is_deeply errors("[x][a]\n\n[a]: //b"), ['1 link'], 'the rest of the address of one that is used is checked where the link is';

    # The marks this is found with, typed on the page.
    is_deeply errors("q0x1x\n\n[a]: b\n\n[c]: d"), [ '3 link', '5 link' ], 'letters like those of a mark hide nothing';
    is_deeply errors("$_\n\n[a]: b"), ['3 link'], "... nor do they written as $_" for 'q&#48;x0x', '&#113;0x0x', '[x](/y "q0x&#x30;x")';
    is_deeply errors( "[a]\n" x 20_000 . "[b]\n\n[a]: /x\n[b]: /y" ), [], 'one used after more links than CommonMark would make is still used';
    for my $name ( "\x{4e2d}" x 332, 'ab ' x 331 . 'ab', 'a ' x 497 . 'a', "a\n" . 'b' x 990 ) {
        is_deeply errors("[$name]: x"), ['1 link'], 'a name as long as it may be: ' . substr( shown($name), 0, 9 ) =~ s/[^ -~]/?/gr;
    }
    is_deeply errors("``` program-list\n[a]: b\n```"), ['2 component'], 'a line of a platform web component is only that';
    is_deeply errors("[a]\n" x 9_000 . "[b]\n\n[a]: /x\n[b]: /y"), [], 'one used after very many links is still used';
};

# [Kids] elsewhere on the page uses the definition, and still $12.50 is not shown.
subtest 'a definition that is used and gives no address' => sub {
    my $message = sub ($line) {
        return "This line is not shown: it only gives an address to the words in brackets where they stand on this page, and this is no address."
            . " Write it as $line to show it, with a blank line between such lines, or start the address with / for a page of this site, or with https:// for another.";
    };
    for my $case (
        [ "[Kids]: \$12.50\n\n[Kids] pay less",            1, 'Kids: $12.50',         'Kids pay less' ],
        [ "[Wednesday]: closed\n\nOn [Wednesday] we rest.", 1, 'Wednesday: closed',    'On Wednesday we rest.' ],
        [ "[See][map] [here][map]\n\n[map]: javascript:b", 3, 'map: javascript:b',    'See here' ],
        [ "[a](/b) [map]\n\n[map]: www.example.com",       3, 'map: www.example.com', 'a map' ],
        [ "[Kids](closed today)\n\n[Kids]: <a&amp;\"b>",   3, 'Kids: <a&amp;"b>',     'Kids(closed today)' ],
        [ "[a] ![b][a]\n\n[a]: vase",                      3, 'a: vase',              'a b' ],
        [ "[a] ![b][a]\n\n[a]: \$5",                       3, 'a: $5',                'a b' ],
        )
    {
        my ( $source, $line, $shown, $words ) = @$case;
        my $page = parse($source);
        is_deeply $page->errors, [ { line => $line, code => 'link', message => $message->($shown) } ], 'one error, on its own line: ' . shown($source);
        is join( '', map { $_->{text} } $page->nodes('text') ), $words, '... and the words that use it are kept';

        # What the message says to do.
        my ($name) = $shown =~ /\A(\w+)/;
        is_deeply errors( $source =~ s{(\[$name\]: )(<?)}{$1$2/}r =~ s/!\[b\]\[a\]//r ), [], '... with a / before the address there is none';
        is_deeply errors( $source =~ s/\[$name\]: .*/Fine/r =~ s/\]\(closed/] (closed/r ), [], '... nor without the line';
    }
    is parse("[- a]: b\n\n[- a]")->errors->[0]{message} =~ s/.*no address\. //r,
        'Put \ before the [ to show it, with a blank line between such lines, or start the address with / for a page of this site, or with https:// for another.',
        'words that would start a list are to keep their brackets';
    is_deeply parse("![b][a]\n\n[a]: /vase.png")->errors,
        [ {
            line    => 3,
            code    => 'link',
            message => 'This line is not shown: it only gives an address to the words in brackets where they stand on this page, and this is no name of a photo.'
                . ' Write it as a: /vase.png to show it, with a blank line between such lines, or write the name of one of your photos in small letters, digits and single hyphens.',
            no_photos => 'This line is not shown: it only gives an address to the words in brackets where they stand on this page, and this is no name of a photo.'
                . ' Write it as a: /vase.png to show it, with a blank line between such lines, or take this line and the photo out.',
        } ],
        'one that only photos use has to be the name of a photo';
    is_deeply errors("[Kids]: \$1\n[Kids]: \$2\n\n[Kids]"), [ '1 link', '2 link' ], 'both of a name are wrong when the first is';

    is_deeply errors("[x][a] [a]\n\n[a]: $_"), [], "$_ is an address" for '/x', '#x', '?x', 'https://a.example', 'HTTP://a.example', 'mailto:a@b.example', 'tel:+1555', '</a b>' =~ s/ //r;
    is_deeply errors("![x][a]\n\n[a]: vase"), [], 'and vase the name of a photo';
};

subtest 'a numbered list that would show other numbers' => sub {
    my $message = sub ( $shown, $typed, $line ) {
        return "This line would show the number $shown and not $typed, because a list counts up from its first number."
            . " Write $shown if that is meant, or show the numbers as typed: put a \\ after the number in every line of the list, as in $line, and a blank line between them.";
    };
    is_deeply parse("Dates\n\n12. June\n19. June\n26. June\n")->errors,
        [ { line => 4, code => 'list', message => $message->( 13, 19, '19\. June' ) } ], 'one error for a list, on its first wrong item';

    is parse("12. June\n12. July")->errors->[0]{message}, $message->( 13, 12, '12\. July' ), 'the same number again is one too';

    like parse("1. a\n2. b\n\n1. c\n2. d")->errors->[0]{message},
        qr/ Write 3 if that is meant, put a line of text with a blank line above it here if a new list starts, or show the numbers as typed: /, 'a second list right below is told how to be one';
    is_deeply errors("1. a\n2. b\n\nText\n1. c\n2. d"), [], '... and that is right';

    # The advice, followed on that line alone, and on all of them.
    my $shown = sub ($source) {
        my $page = parse($source);
        is_deeply $page->errors, [], 'no error: ' . shown($source);
        return [ map { join '', map { $_->{text} // ' ' } @{ $_->{children} } } $page->nodes('paragraph') ];
    };
    is_deeply $shown->("12\\. June\n\n19\\. June\n\n26\\. June"), [ '12. June', '19. June', '26. June' ], 'on every line, each is shown as typed';
    is_deeply $shown->("12\\. June\n19\\. June"), ['12. June 19. June'], '... but without blank lines they run together';
    is_deeply $shown->("12. June\n19\\. June"), ['June 19. June'], '... and on one line alone it runs on from the item above';
    is_deeply errors("12. June\n19\\. June\n26. June"), ['3 list'], '... and the next is then an error';
    is_deeply $shown->("12. June\n13. June"), [ 'June', 'June' ], 'with the number that would show, the list is right';

    for my $case (
        [ "1. a\n2. b\n4. c\n7. d",         [3],      'a number left out' ],
        [ "3. a\n2. b",                     [2],      'numbers that go down' ],
        [ "1. a\n1. b\n2. c",               [2],      'the first number twice' ],
        [ "1. a\n1. b\n3. c",               [2],      '... or all but the last' ],
        [ "2. a\n2. b\n2. c",               [2],      'the same number each time, when it is not 0 or 1' ],
        [ "> 3) a\n> 5) b",                 [2],      'in a quote, with )' ],
        [ "- 1. a\n  4. b\n- 1. c\n  2. d", [2],      'in a list' ],
        [ "1. - 5. a\n     7. b\n3. c",     [ 2, 3 ], 'a list in another, each with its own error' ],
        [ "1. a\n\n   more\n\n\n 5. b",     [6],      'with blank lines and paragraphs between' ],
        [ "1.\n3. a",                       [2],      'after an item with nothing in it' ],
        [ "1. a\n03. b",                    [2],      'with a zero before it' ],
        [ "[a]: /x\n\n1. a\n4. [b][a]",     [4],      'below the address of a link' ],
        )
    {
        my ( $source, $lines, $what ) = @$case;
        is_deeply errors($source), [ map {"$_ list"} @$lines ], $what;
    }
    is_deeply errors($_), [], 'no error: ' . shown($_)
        for "1. a\n1. b\n1. c", "0. a\n0. b", "1. a\n2. b\n3. c", "0. a\n1. b", "7) a\n8) b", "12. June", "08. a\n09. b\n10. c", "01. a\n02. b", "01. a\n1. b",
        "1. a\n\nText\n\n3. b", "1. a\n3) b", "- a\n- b", "1. a\n   3. b", "```\n1. a\n3. b\n```", "1. a\n2. b\n\n   1. c\n   2. d\n3. e";
    is parse("01. a")->tree->{children}[0]{start}, 1, 'a zero before a number is not shown, and is no error';
    is parse( "1. a\n3. " . 'b' x 80 )->errors->[0]{message}, $message->( 2, 3, '3\. ' . 'b' x 56 . "\x{2026}" ), 'a long line is quoted in part';
};

subtest 'photos' => sub {
    is_deeply [ parse('![Children at the wheel](pottery-wheel)')->nodes('image') ], [ {
        type => 'image', line => 1, photo => 'pottery-wheel', title => '',
        children => [ { type => 'text', line => 1, text => 'Children at the wheel' } ],
    } ], 'a photo is known by its name';

    for my $described ( '![{{a}}](wheel)', '![`x`](wheel)', '![*Kids*](wheel)', '![Kids](2)', '![Kids](a-2-b)', "![Kids][r]\n\n[r]: wheel" ) {
        my $page = parse($described);
        is_deeply [ $page->errors, scalar $page->nodes('image') ], [ [], 1 ], "$described is a photo";
    }

    for my $wrong (
        '![](pottery-wheel)', '![ ](wheel)', '![&nbsp;](wheel)', '![Kids](https://a.example/x.png)', '![Kids](<Pottery Wheel>)',
        '![Kids](Wheel)', '![Kids](/wheel)', '![Kids](wheel.png)', '![Kids](a--b)', '![Kids](-a)', '![Kids](a-)', '![Kids](a_b)',
        '![Kids](caf&eacute;)', '![Kids](a&#10;)', '![Kids]()', '![Kids](javascript:x)', '![Kids]({{a}})', '![](Wheel)',
        )
    {
        my $page = parse("Fine\n\na $wrong");
        is_deeply errors("Fine\n\na $wrong"), ['3 image'], "$wrong is one error, on its line";
        is join( '', map { $_->{text} } $page->nodes('text') ) , 'Finea ', '... and is left out, with its description';
    }

    is_deeply errors("Fine\n\na ![Kids][r]\n\n[r]: Wheel"), ['5 link'], 'a wrong name in a definition is an error there';

    my $page = parse('![Kids {{Bad}}](wheel)');
    is_deeply errors('![Kids {{Bad}}](wheel)'), ['1 value'], 'a mistake in a description is an error';
    is scalar $page->nodes('image'), 1, '... and the photo stays';
    is_deeply errors('![Kids {{Bad}} <b> [x](javascript:y)](Wheel)'), [ '1 value', '1 html', '1 image', '1 image' ],
        'mistakes in the description of a refused photo are reported too';
    is_deeply errors("![\x{200b}](wheel)"), ['1 image'], 'nor is a character that cannot be seen';
    is_deeply errors('![<b>](wheel)'), [ '1 html', '1 image' ], 'HTML is no description';
    is_deeply errors("a\n![b\n{{Bad}}](Wheel)"), [ '2 image', '3 value' ], 'a refused photo is on the line where it starts';

    $page = parse('![a ![b](Wheel) c](kiln) [![d](oven)](javascript:x)');
    is_deeply [ map { $_->{code} } @{ $page->errors } ], [ 'image', 'link' ], 'a refused photo in a photo, and a photo in a refused link';
    is_deeply [ map { $_->{photo} } $page->nodes('image') ], [ 'kiln', 'oven' ], '... leave the photos that are right';

    # What the description would lose is refused, once for each, on the line where it starts.
    my $only_words = sub ($what) { return "The description of a photo holds only words: take this $what out of it, and put it before or after the photo." };
    for my $link ( '[b](/c "T")', '[b][x]', '[x][]', '[x]', '<https://a.example>', '<a@b.example>', '[](/c)', '[b](javascript:c)', '*a [b](/c)*' ) {
        my $source = "Fine\n![a\n$link](kiln) [y][x]\n\n[x]: /c";
        my $page   = parse($source);
        is_deeply $page->errors, [ { line => 3, code => 'image', message => $only_words->('link') } ], "$link in a description is one error";
        is_deeply [ map { $_->{url} } $page->nodes('link') ], ['/c'], '... and only the link outside it is left';
    }
    for my $photo ( '![b](wheel "T")', '![b][x]', '![](wheel)', '![b](/wheel.png)', '![b ![c](d) [e](/f)](wheel)' ) {
        my $page = parse("Fine\n![a\n$photo](kiln) ![y][x]\n\n[x]: oven");
        is_deeply $page->errors, [ { line => 3, code => 'image', message => $only_words->('photo') } ], "$photo in a description is one error, whatever it holds";
        is_deeply [ map { $_->{photo} } $page->nodes('image') ], [ 'kiln', 'oven' ], '... and only the photos outside it are left';
    }
    is_deeply errors('![a [b](/c) ![d](e)](kiln)'), [ '1 image', '1 image' ], 'each of two has its error';
    is_deeply errors('[![a [b](/c)](kiln)](/d)'), [ '1 image', '1 link' ], '... also in a photo that was to be a link, which Markdown reads as text';
    is_deeply errors('![a **b *c* `d`** {{e}}](kiln)'), [], 'bold, italics, code and values are words';
    is_deeply errors('![a \[b\] [c] (d)](kiln)'),       [], '... and so are brackets that make no link';
    is_deeply errors('[![a](kiln) b](/c)'),             [], 'a photo in a link stays right';
};

subtest 'limits' => sub {
    my $empty = { type => 'document', line => 1, children => [] };

    # The accent is one character and two bytes.
    for my $letter ( 'a', "\x{e9}" ) {
        is_deeply errors( $letter x 102_400 ), [], 'a page of 102,400 characters is read';
        my $page = parse( $letter x 102_401 );
        is_deeply [ map { "$_->{line} $_->{code}" } @{ $page->errors } ], ['1 too_long'], 'one more is one error';
        is $page->errors->[0]{message}, 'This page is too long to read: shorten it to 102,400 characters or fewer.', '... that an admin can put right';
        is_deeply $page->tree, $empty, '... and nothing is read';
    }
    is_deeply errors( "<b>\n\n" x 30_000 ), ['1 too_long'], 'a page that is too long has no other error';
    is_deeply errors( "\x{feff}" . "a\r\n" x 51_200 ), [], 'a line break counts once, however it is stored, and a byte-order mark does not';

    is_deeply errors( '>' x 20 . ' a' ), [], '20 quotes in each other are read';
    is_deeply errors( '>' x 21 . ' a' ), ['1 too_deep'], '21 are one error';
    is_deeply errors( join '', map { '  ' x $_ . "- a\n" } 0 .. 19 ), [], '20 lists in each other are read, whose items are no levels';
    is_deeply errors( join '', map { '  ' x $_ . "- a\n" } 0 .. 20 ), ['21 too_deep'], '21 are one error, where the last one opens';

    my $photos = sub ($levels) { return '![' x $levels . 'a' . '](b)' x $levels };
    is_deeply errors( $photos->(20) ), ['1 image'], '20 photos in the description of each other are one error, for the first that is in another';
    is_deeply errors( $photos->(21) ), [ '1 too_deep', '1 image' ], '21 are one level too many too, and the 20th is not said to lack a description';
    for my $inside ( '*a*', '**a**', '[a](/b)', '![a](b)' ) {
        is_deeply errors( '> ' x 19 . $inside ), [], "$inside on the 20th level is read";
        is_deeply errors( '> ' x 20 . $inside ), ['1 too_deep'], '... and is an error on the 21st';
    }
    is_deeply errors( '> ' x 20 . "# a\n" . '> ' x 20 . "\n" . '> ' x 20 . '`b`' ), [], 'headings, paragraphs and code are no levels';

    # Whatever is left out, the rest of the page has to stay in its place.
    my $deep = '> ' x 20;
    for my $left_out (
        "> a <b> {{B}} [x](y z) [x](javascript:y) ![](Z)", "> # a\n$deep> - b\n$deep>   - *c*\n$deep>\n$deep>   > d",
        "> ```\n$deep> a\n$deep> ```\n$deep> ---\n$deep>     b", "> ``` form",
        "- a\n$deep- b\n$deep\n$deep  c", '1. *a* [b](/c)', '>', '-',
        )
    {
        my $before = "$deep$left_out\n\n";
        my $after  = "after *{{b}}* [c](/d)\n\n> e";
        my $page   = parse( $before . $after );
        is_deeply [ map { $_->{code} } @{ $page->errors } ], ['too_deep'], 'one error, and none for what it holds';

        my ( $quote, @rest ) = @{ $page->tree->{children} };
        is_deeply \@rest, parse( "\n" x ( $before =~ tr/\n// ) . $after )->tree->{children}, '... and the page after it is whole';
        my $levels = 0;
        while ($quote) {
            $levels++ if $quote->{type} eq 'block_quote';
            $quote = $quote->{children}[0];
        }
        is $levels, 20, '... and nothing deeper is there';
    }

    my $source = "a\n*b\nc* {{d}}\n{{E}}" =~ s/^/$deep/mgr;
    is_deeply errors($source), [ '2 too_deep', '4 value' ], 'lines are still counted where words on one line too many are left out';
    is_deeply [ map { "$_->{line} " . ( $_->{text} // $_->{name} ) } map { parse($source)->nodes($_) } qw(text value) ],
        [ '1 a', '3  ', '4 {{E}}', '3 d' ], '... and only they are';
    is_deeply errors("x\n\n$deep> a\n\n<b>\n\n$deep> a"), [ '3 too_deep', '5 html' ], 'two places too deep are one error, at the first';
};

subtest 'a page that would take too long to read' => sub {
    for my $row ( '> ' x 201, '>' x 201, '* - ' x 101, '1. ' x 201, '- > ' x 101, ' ' x 400 . '- a', "\t" x 100 . '+ a', '> ' x 100 . ' ' x 201 . '- a', '* ' x 200 . '- a' ) {
        my $page = parse("Hi {{Bad}}\n\n$row a\n\n<b>\n");
        is_deeply [ map {"$_->{line} $_->{code}"} @{ $page->errors } ], ['3 too_deep'], substr( $row, 0, 8 ) =~ s/\t/ /gr . '... is one error, on its line';
        is_deeply $page->tree->{children}, [], '... and the page is not read';
    }
    for my $row ( '> ' x 200, '* - ' x 100, '1. ' x 200 ) {
        is_deeply errors("$row a\n\n<b>\n"), [ '1 too_deep', '3 html' ], 'a page with ' . substr( $row, 0, 4 ) . '... 200 deep is read';
    }
    for my $row ( '* ' x 5_000, '-' x 5_000, '- ' x 5_000 . '-', '> ' . '* ' x 5_000, '1. ' . '- ' x 5_000, ' ' x 5_000 . 'a', '-' x 5_000 . 'a', '1' x 5_000, 'a ' . '> ' x 5_000 ) {
        is_deeply errors("Hi\n\n$row\n"), [], substr( $row, 0, 8 ) . '... is not deep';
    }

    my $crowd = '![' x 8_000 . '[]()' x 8_000;
    my $page  = parse("Hi\n\nYou\n$crowd\n");
    is_deeply [ map {"$_->{line} $_->{code}"} @{ $page->errors } ], ['3 too_deep'], 'photos never closed before thousands of links are one error, where their paragraph starts';
    like $page->errors->[0]{message}, qr/blank line/, '... that says what to do';
    is_deeply errors($_), [], 'many right links or photos are read'
        for '[a](/b) ' x 12_800, '[a](b)' x 14_000, '![a](b)' x 5_000, "![a](b)\n\n" x 11_000, "[![a](b)](/c)\n" x 4_000;
};

subtest 'more mistakes than are told' => sub {
    is_deeply errors( "{{A}}\n\n" x 100 ), [ map { 2 * $_ + 1 . ' value' } 0 .. 99 ], '100 are all told';
    is_deeply errors( "{{A}}\n\n" x 101 ), [ ( map { 2 * $_ + 1 . ' value' } 0 .. 99 ), '201 too_many' ], 'one more is told of on its line';
    my $last = sub ($source) { return parse($source)->errors->[-1]{message} };
    like $last->( "{{A}}\n\n" x 101 ), qr/ has 1 more mistake than the 100 /,      '... as one';
    like $last->( "{{A}}\n\n" x 950 ), qr/ has 850 more mistakes than the 100 /, '... and many are counted';

    # A refused link is found after what is in it, and stands before it.
    my $source = "[a\n{{A}}](javascript:x)\n" x 1_000;
    is_deeply errors($source), [ ( map { ( 2 * $_ + 1 . ' link', 2 * $_ + 2 . ' value' ) } 0 .. 49 ), '101 too_many' ], 'the first in line order are told, not the first found';
    is_deeply errors( "`a\nb` " . '{{A}} ' x 101 ), [ ('1-2 value') x 100, '1-2 too_many' ], 'the last has a range too when its line is not known';
};

subtest 'errors name their line' => sub {
    is_deeply errors(<<~'PAGE'), [ '3 value', '9 html', '14 value' ], 'on lines 3, 9 and 14, in a quote, a list and text';
        # Pottery

        > See {{Tenant}}

        Come and play.

        - clay
        - glaze
          and <b>fire</b>

        Bring:

        an apron
        and {{lunch}
        PAGE

    for my $case (
        [ "[a]: /x\n[b]: /y\ntext <b>",             '1 link', '2 link', '3 html', 'after two link addresses' ],
        [ "[a]: /x\n[b]: /y\n'c\nd'\ntext <b>",    '1 link', '2 link', '3-5 html', 'after two link addresses, the last over several lines' ],
        [ "[a]: /x\n[a] <b>\ntext <i>",            '2 html', '3 html', 'after a link address that is used' ],
        [ "a `x\ny` <b>",                           '1-2 html', 'after a code span broken over two lines' ],
        [ "[l](/a\n\"t\") <b>",                     '1-2 html', 'after a link with its title on the next line' ],
        [ "a\\\nb <b>",                             '2 html',   'after a line that ends in a backslash' ],
        [ "a  \nb <b>",                             '2 html',   'after a line that ends in two spaces' ],
        [ "Hi <b>\n===",                            '1 html',   'in an underlined heading' ],
        [ "Hi\nyou <b>\n---",                       '2 html',   'in an underlined heading of two lines' ],
        [ "[a]: /x\nHi <b>\n===",                   '1 link', '2 html', 'in an underlined heading after a link address' ],
        [ "Hi <b>\n===\n\n\nCome",                 '1 html',   'in an underlined heading with blank lines after it' ],
        [ "[a]: /x\nHi <b>\n===\n\n\nCome",       '1 link', '2 html', 'the same, after a link address' ],
        [ "Hi <b>\n===\nCome",                    '1 html',   'in an underlined heading with text right after it' ],
        [ "[a]: /x\nHi <b>\n===\nCome",           '1 link', '2 html', 'the same, after a link address' ],
        [ "Hi <b>\n===\n[a]: /x",                    '1 html', '3 link', 'in an underlined heading with a link address right after it' ],
        [ "Hi <b>\n---\n---",                     '1 html',   'in an underlined heading with a line right after it' ],
        [ "Hi <b>\n---\n \n- a",                  '1 html',   'in an underlined heading before a list' ],
        [ "a [l\nm](/a \"{{b}}\")",                 '1 value',  'in the title of a link whose text wraps' ],
        [ "a [l\nm {{B}}](/a)",                     '2 value',  'in the text of a link that wraps' ],
        [ "a `x\ny` {{B}}\n\nb {{C}}",              '1-2 value', '4 value', 'and the paragraph after it is counted afresh' ],
        )
    {
        my ( $source, @lines ) = @$case;
        my $where = pop @lines;
        is_deeply errors($source),        \@lines, $where;
        is_deeply errors( "Fine\n\n" . $source =~ s/^/> /mgr ), [ map { s/(\d+)/$1 + 2/ger } @lines ],
            "$where, in a quote further down";
    }
};

subtest 'nodes name their line' => sub {
    my $where = sub ( $source, @types ) {
        my $page = parse($source);
        return [ map { my $type = $_; map { join '-', $type, $_->{line}, $_->{to} // () } $page->nodes($type) } @types ];
    };
    is_deeply $where->( "Fine\n\na `x\ny` {{b}} *c*\nd\n\n{{e}}", qw(paragraph text code value emph softbreak) ),
        [
        qw(paragraph-1 paragraph-3 paragraph-7), 'text-1', ('text-3-5') x 5,
        'code-3-5', 'value-3-5', 'value-7', 'emph-3-5', 'softbreak-3-5',
        ],
        'after a code span that wraps, each has the range of its paragraph, and the paragraph its own line';
    is_deeply $where->( "a\n{{b}}", 'value' ), ['value-2'], 'and only its line when that is known';
    is_deeply $where->( "[a]: /x\n{{b}}\n===", qw(heading value) ), [ 'heading-2', 'value-2' ],
        'in a heading below a link address, each has the line it stands on';
};

subtest 'a block with no name that is not closed before the next' => sub {
    for my $case (
        [ "```\ncode\n\n``` form a \"Go\"\nx\n```\n\n{{Bad}}\n",        '4 unclosed form',      '8 value' ],
        [ "```\ncode\n   ````form a\nx\n````\n",                       '3 unclosed form' ],
        [ "~~~\ncode\n~~~ program-list `\nx\n~~~\n",                   '3 unclosed component' ],
        [ "> - ```\n>   code\n>   ``` program-list\n>   ```\n",         '3 unclosed component' ],
        [ "```\none\n``` a\n``` b\n```\n",                             '3 unclosed component' ],
        )
    {
        my ( $source, @found ) = @$case;
        my $page = parse($source);
        is_deeply [ map { join ' ', @$_{qw(line code)}, $_->{lost} // () } @{ $page->errors } ], \@found, shown($source) . ' is one error, on the line of the next';
        like $page->errors->[0]{message}, qr/\AThe block that starts on line 1 is not closed above this line/, '... that names the line of the one above';
        unlike join( '', map { $_->{text} } $page->nodes('code_block') ), qr/form|list|x/, '... which holds only what is above it';
    }
    for my $source (
        "````\n``` form a\n```\n````\n", "~~~\n``` form a\n```\n~~~\n", "```\n~~~ form a\n~~~\n```\n", "~~~~\n~~~ a\n~~~\n~~~~\n",
        "```\n    ``` form a\n```\n", "```\n``` `a`\n```\n", "```\n`` form a\n```\n", "```\na ``` form a\n```\n", "    ```\n    ``` form a\n    ```\n",
        )
    {
        is_deeply errors($source), [], shown($source) . ' is a block that shows another';
    }
};

subtest 'a block that is never closed' => sub {
    my $open = parse("One\n\nTwo\n``` form signup\n<b>\n{{\n\nThree\n");
    is_deeply [ map { "$_->{line} $_->{code} $_->{lost}" } @{ $open->errors } ], ['4 unclosed form'],
        'one error, where it opened, and none for what follows';
    is_deeply [ map { $_->{text} } all_nodes($open) ], [ undef, undef, 'One', undef, 'Two' ], 'what follows is not read';

    for my $case ( [ 'form', 'form' ], [ 'markdown-ui-widget', 'form' ], [ 'program-list', 'component' ], [ '', undef ] ) {
        my ( $name, $lost ) = @$case;
        my $error = parse("```$name\nx\n")->errors->[0];
        is $error->{lost}, $lost, "what is lost with a block named '$name'";
        is exists $error->{lost}, defined $lost, '... if anything';
    }

    for my $case (
        [ "```\nx",                         '1 unclosed',           'at the end of the page' ],
        [ "```",                            '1 unclosed',           'on the page\'s last line' ],
        [ "```\n\n\n",                      '1 unclosed',           'and followed by blank lines' ],
        [ "````\nx\n```\n",                 '1 unclosed',           'closed with too few marks' ],
        [ "~~~\nx\n```\n",                  '1 unclosed',           'closed with other marks' ],
        [ "```\n    ```\nx\n",              '1 unclosed',           'closed with marks indented too far to count' ],
        [ "``` form a\n``` form a\n",       '1 unclosed',           'followed by its own opening line again' ],
        [ "> ``` form x\n> a\n\nafter <i>", '1 unclosed', '4 html', 'cut off by the end of its quote' ],
        [ "> ```\n> a\nafter <i>",          '1 unclosed', '3 html', 'cut off by the line after its quote' ],
        [ "- ``` form x\n  a\n\nafter <i>", '1 unclosed', '4 html', 'cut off by the end of its list item' ],
        [ "- ```\n  a\n- after <i>",        '1 unclosed', '3 html', 'cut off by the next list item' ],
        [ "- a\n\n  > ```\n  > a\n\nb <i>", '3 unclosed', '6 html', 'cut off by the end of a quote in a list' ],
        )
    {
        my ( $source, @found ) = @$case;
        my $how = pop @found;
        is_deeply errors($source), \@found, "a block $how";
        is_deeply [ parse($source)->nodes('code_block') ], [], '... is not in the tree';
    }

    for my $case (
        [ "```\nx\n```",                      "x\n",             'closed on the last line, with no newline after it' ],
        [ "```\n```\n",                       '',                'empty' ],
        [ "```\n\n\n```\n",                   "\n\n",            'of blank lines' ],
        [ "~~~\nx\n~~~\n",                    "x\n",             'fenced with tildes' ],
        [ "```\nx\n`````  \n",                "x\n",             'closed with more marks than it needs' ],
        [ "- a\n\n  > ```\n  > x\n  > ```\n", "x\n",             'closed inside a quote inside a list' ],
        [ "> - ```\n>   x\n>   ```\n\nafter", "x\n",             'closed inside a list inside a quote' ],
        [ "    x\n\n\n\n",                    "x\n",             'indented, then three blank lines' ],
        [ "    x\n\n\n    y\n\nafter",        "x\n\n\ny\n",      'indented, with blank lines between its lines' ],
        [ "    ```\n",                        "```\n",           'indented, whose text is three backticks' ],
        [ "\tx  \n\n",                        "x  \n",           'indented with a tab' ],
        [ "> \x{e9}\n>\n>     \x{e9}\n>\n>\n", "\x{e9}\n",       'indented in a quote' ],
        [ "1.      x\n\n\n\n",                " x\n",            'indented in a list, with a space more' ],
        [ "\x{feff}    x\n\n\n\n",            "x\n",             'indented, after a byte-order mark' ],
        [ "    x\0y\n\n\n\n",                 "x\x{fffd}y\n",    'indented, holding a character no page can hold' ],
        )
    {
        my ( $source, $text, $how ) = @$case;
        my $page = parse($source);
        is_deeply $page->errors, [], "a block $how has no error";
        is_deeply [ map { $_->{text} } $page->nodes('code_block') ], [$text], '... and keeps its text';
    }
};

subtest 'pasted text' => sub {
    for my $case ( [ 'a vertical tab', "\x0b" ], [ 'a form feed', "\x0c" ] ) {
        my ( $what, $mark ) = @$case;
        my $source = "```$mark\n```$mark\n\nafter <b>\n\n{{\n";
        is_deeply errors($source), [ '4 html', '6 value' ], "$what after a block's marks does not hide the rest of the page";
        is_deeply errors( $source =~ s/^/> /mgr ), [ '4 html', '6 value' ], '... nor in a quote';
        is_deeply errors("```$mark\nx\n"), ['1 unclosed'], '... and a block never closed is still an error';
        is_deeply [ map { $_->{text} } parse("Come${mark}and play")->nodes('text') ], ['Come and play'], '... and it is a space in text';
    }

    my $source = <<~"PAGE";
        # Caf\x{e9} {{tenant.name}}

        \x{201c}Come\x{201d}\x{a0}and\tplay,
        it\x{2019}s <b>fun</b>

        ```
        open\t9 to 5
        ```

            by the door



        {{Tenant}}
        PAGE
    my $page = parse($source);
    is_deeply errors($source), [ '4 html', '14 value' ], 'the page has two mistakes';

    for my $case (
        [ 'Windows line endings',             $source =~ s/\n/\r\n/gr ],
        [ 'a byte-order mark',                "\x{feff}$source" ],
        [ 'both',                             "\x{feff}" . $source =~ s/\n/\r\n/gr ],
        )
    {
        my ( $what, $pasted ) = @$case;
        is_deeply parse($pasted)->tree,   $page->tree,   "$what: the same tree";
        is_deeply parse($pasted)->errors, $page->errors, "$what: the same mistakes";
    }

    is_deeply [ map { $_->{text} } $page->nodes('text') ],
        [ "Caf\x{e9} ", "\x{201c}Come\x{201d}\x{a0}and\tplay,", "it\x{2019}s ", 'fun', '{{Tenant}}' ],
        'accents, curly quotes, a non-breaking space and a tab are kept';
    is_deeply [ map { $_->{text} } $page->nodes('code_block') ], [ "open\t9 to 5\n", "by the door\n" ], 'and so is a tab in a block';
    is_deeply [ map { $_->{name} } parse("{{\x{a0}tenant.name }}")->nodes('value') ], ['tenant.name'],
        'a non-breaking space just inside the braces is a space';

    for my $empty ( '', "\n \n", "\x{feff}" ) {
        is_deeply parse($empty)->tree, { type => 'document', line => 1, children => [] }, 'an empty page is an empty tree';
        is_deeply parse($empty)->errors, [], '... with no error';
    }
};

done_testing;
