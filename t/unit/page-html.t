# ABOUTME: Writes the HTML of pages typed in Markdown, and compares it with what they must give, tag by tag.
# ABOUTME: Whatever is typed, or stands in a value, comes out as text: none of it is lost, and none becomes markup.
use 5.42.0;
use utf8;
use Test::More;
use Registry::PageFormat;
use Registry::PageHtml;

binmode $_, ':encoding(UTF-8)'
    for Test::More->builder->output, Test::More->builder->failure_output;

# This page as a document, which must have no mistakes.
sub document ($source) {
    my $document = Registry::PageFormat->parse($source);
    die "This page of a test has a mistake: $_->{message}\n$source" for @{ $document->errors };
    return $document;
}

sub render ( $source, $with = {} ) { return Registry::PageHtml->render( document($source), $with ) }

# The HTML of this page, without the line breaks between its blocks.
sub html ( $source, $with = {} ) { return render( $source, $with )->{html} =~ s/>\n/>/gr }

subtest 'ordinary Markdown' => sub {
    my %with = ( values => { 'tenant.name' => 'Kiln & Co' }, photo => sub ($name) {"/photos/$name.jpg"} );
    my @cases = (
        [ 'paragraphs',      "One\n\nTwo\n",             '<p>One</p><p>Two</p>' ],
        [ 'an empty page',   '',                         '' ],
        [ 'emphasis',        "*a* **b** ***c***\n",      '<p><em>a</em> <strong>b</strong> <em><strong>c</strong></em></p>' ],
        [ 'code',            "Type `a <b>`\n",           '<p>Type <code>a &lt;b&gt;</code></p>' ],
        [ 'a block of text', "```\nMon  3:30\n\n Tue\n```\n", "<pre><code>Mon  3:30\n\n Tue\n</code></pre>" ],
        [ 'an indented block of text', "    Mon\n",      "<pre><code>Mon\n</code></pre>" ],
        [ 'a line',          "One\n\n---\n\nTwo\n",      '<p>One</p><hr><p>Two</p>' ],
        [ 'line breaks',     "One\nTwo\\\nThree  \nFour\n", '<p>One Two<br>Three<br>Four</p>' ],
        [ 'a quotation',     "> One\n>\n> - Two\n",      '<blockquote><p>One</p><ul><li>Two</li></ul></blockquote>' ],
        [ 'a tight list',    "- One\n- Two\n",           '<ul><li>One</li><li>Two</li></ul>' ],
        [ 'a loose list',    "- One\n\n- Two\n",         '<ul><li><p>One</p></li><li><p>Two</p></li></ul>' ],
        [ 'an ordered list', "1. One\n2. Two\n",         '<ol><li>One</li><li>Two</li></ol>' ],
        [ 'one from 3',      "3. One\n4. Two\n",         '<ol start="3"><li>One</li><li>Two</li></ol>' ],
        [ 'one from 0',      "0. One\n1. Two\n",         '<ol start="0"><li>One</li><li>Two</li></ol>' ],
        [ 'a loose list in a tight one',     "- One\n  - Two\n\n  - Three\n- Four\n", '<ul><li>One<ul><li><p>Two</p></li><li><p>Three</p></li></ul></li><li>Four</li></ul>' ],
        [ 'a tight list in a loose one',     "- One\n  - Two\n\n- Three\n",           '<ul><li><p>One</p><ul><li>Two</li></ul></li><li><p>Three</p></li></ul>' ],
        [ 'a quotation in a tight list',     "- > One\n- Two\n",                      '<ul><li><blockquote><p>One</p></blockquote></li><li>Two</li></ul>' ],
        [ 'an item with nothing in it',      "- One\n-\n",                            '<ul><li>One</li><li></li></ul>' ],
        [ 'links',           "[a *b*](/c?d=1&e=2) [f](tel:+1 \"Call\")\n", '<p><a href="/c?d=1&amp;e=2">a <em>b</em></a> <a href="tel:+1" title="Call">f</a></p>' ],
        [ 'photos',          "![a *b*](wheel) ![c](kiln \"Hot\")\n", '<p><img src="/photos/wheel.jpg" alt="a b"> <img src="/photos/kiln.jpg" alt="c" title="Hot"></p>' ],
        [ 'the words of a photo\'s description', "![a `b` {{tenant.name}}\nc\\\nd [e](/f)](wheel)\n", '<p><img src="/photos/wheel.jpg" alt="a b Kiln &amp; Co c d e"></p>' ],
        [ 'a photo in a link', "[![a](wheel)](/b)\n",    '<p><a href="/b"><img src="/photos/wheel.jpg" alt="a"></a></p>' ],
        [ 'a value',         "At {{tenant.name}}.\n",    '<p>At Kiln &amp; Co.</p>' ],
        [ 'headings',        "## One\n\n### Two *a*\n\n#### 3\n\n##### 4\n\n###### 5\n", '<h2>One</h2><h3>Two <em>a</em></h3><h4>3</h4><h5>4</h5><h6>5</h6>' ],
        [ 'a form',          "``` form ask \"Send & go\"\ntext-input name \"Name\"\n```\n", qr{\A<form method="POST" action="">.*<button type="submit">Send &amp; go</button></form>\z}s ],
    );
    my %is_tried;
    for my $case (@cases) {
        my ( $what, $source, $expected ) = @$case;
        my $html = html( $source, \%with );
        ref $expected ? like( $html, $expected, $what ) : is( $html, $expected, $what );
        my $document = document($source);
        $is_tried{$_} ||= $document->nodes($_) for @{ types_of_node() };
    }
    is_deeply [ grep { !$is_tried{$_} } @{ types_of_node() } ], ['component'], 'every type of node is tried but a component, which is tried below';
    isa_ok render('One')->{html}, 'Mojo::ByteStream', 'the HTML';
};

# The types of node that docs/architecture/pages.md lists under "The tree".
sub types_of_node () {
    state $types = do {
        open my $file, '<:encoding(UTF-8)', 'docs/architecture/pages.md' or die "Cannot read the document of the format: $!";
        my ($tree) = join( '', <$file> ) =~ /^### The tree$(.*?)^###/ms;
        [ map { /`(\w+)`/g } $tree =~ /^\| (`.*?) \|/mg ];
    };
    return $types;
}

subtest 'the title of a page' => sub {
    my %with = ( values => { 'tenant.name' => 'Kiln & Co' }, photo => sub ($name) {"/photos/$name.jpg"} );
    for my $case (

        # What, the page, its title, that as HTML, and what is below it.
        [ 'a title',                 "# One\n\nTwo\n",             'One', 'One', '<p>Two</p>' ],
        [ 'a second #',              "# One\n\n# Two\n\n# Three\n", 'One', 'One', '<h2>Two</h2><h2>Three</h2>' ],
        [ 'a value, bold and &',     "# **Hi** & {{tenant.name}}\n", 'Hi & Kiln & Co', '<strong>Hi</strong> &amp; Kiln &amp; Co', '' ],
        [ 'code and a line break',   "`a<b`\nc\\\nd\n===\n",        'a<b c d', '<code>a&lt;b</code> c<br>d', '' ],
        [ 'a link',                  "# See [our *map*](/map?a=1&b=2)\n", 'See our map', 'See <a href="/map?a=1&amp;b=2">our <em>map</em></a>', '' ],
        [ 'a photo',                 "# ![The kiln](kiln) Hot\n",  'The kiln Hot', '<img src="/photos/kiln.jpg" alt="The kiln"> Hot', '' ],
        )
    {
        my ( $what, $source, $title, $title_html, $below ) = @$case;
        for my $title_is_shown ( 0, 1 ) {
            my $page = render( $source, { %with, title_is_shown => $title_is_shown } );
            my $when = $title_is_shown ? 'when the layout prints it' : 'when no layout prints it';
            is $page->{title}, $title, "$what: the title as text, $when";
            is $page->{title_html}, $title_html, '... and as HTML';
            isa_ok $page->{title_html}, 'Mojo::ByteStream', '... which';
            is $page->{html} =~ s/>\n/>/gr, ( $title_is_shown ? '' : "<h1>$title_html</h1>" ) . $below, '... and the page';
        }
    }

    for my $source ( "One\n", "## One\n", "> # One\n", "- # One\n", '' ) {
        my $page = render( $source, { title_is_shown => 1 } );
        is_deeply [ @$page{qw(title title_html)} ], [ undef, undef ], 'no title in: ' . $source =~ s/\n//gr;
    }
    is html( "> # One\n\n- # Two\n\nThree\n\n# Four\n", { title_is_shown => 1 } ),
        '<blockquote><h2>One</h2></blockquote><ul><li><h2>Two</h2></li></ul><p>Three</p>',
        'the title need not come first, and a # in a quotation or list is another heading';
};

done_testing;
