# ABOUTME: Writes the HTML of pages typed in Markdown, and compares it with what they must give, tag by tag.
# ABOUTME: Whatever is typed, or stands in a value, comes out as text: none of it is lost, and none becomes markup.
use 5.42.0;
use utf8;
use Mojo::ByteStream;
use Mojo::DOM;
use Mojo::JSON qw(encode_json);
use Test::More;
use lib qw(t/lib);
use Test::Registry::CpuTime qw(least_cpu_time);
use Test::Registry::PageGenerator qw(page_of_words words_in);
use Registry::PageFormat;
use Registry::PageFormat::Kinds qw(%KINDS);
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
sub html ( $source, $with = {} ) { return render( $source, $with )->{html} =~ s/>\n+/>/gr }

# The source of a form with these lines, and what it gives as a DOM.
sub form_source ( $lines, $id = 'a' ) { return "``` form $id \"Send\"\n$lines\n```\n\n" }
sub form_dom ( $lines, $with = {} ) { return Mojo::DOM->new( render( form_source($lines), $with )->{html} ) }

# What a browser would send for the field of this name as it stands: a list of
# what is ticked for a set of boxes, or else text, or undef for nothing.
sub sent ( $dom, $name ) {
    my @controls = $dom->find(qq([name="$name"]))->each or die "There is no field $name";
    my $tag      = $controls[0]->tag;
    return $controls[0]->text =~ s/\A\n//r if $tag eq 'textarea';
    if ( $tag eq 'select' ) {
        my @options = $controls[0]->find('option')->each;
        return ( ( grep { exists $_->{selected} } @options )[-1] // $options[0] )->{value};
    }
    my $type = $controls[0]{type};
    return $controls[0]{value} if $type !~ /\A(?:checkbox|radio)\z/;
    my @ticked = map { $_->{value} } grep { exists $_->{checked} } @controls;
    return $controls[0]->parent->parent->tag eq 'fieldset' && $type eq 'checkbox' ? \@ticked : $ticked[-1];
}

# The choices of the field x, as people see them, with a * at each one chosen.
sub offered ($dom) {
    return join '|', map { ( $_->tag eq 'option' ? $_->text : $dom->at(qq([for="$_->{id}"]))->text ) . ( exists $_->{selected} || exists $_->{checked} ? '*' : '' ) }
        $dom->find('option, input')->each;
}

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
        [ 'a loose list in a tight one',     "- One\n  - Two\n\n  - Three\n- Four\n", "<ul><li>One\n<ul><li><p>Two</p></li><li><p>Three</p></li></ul></li><li>Four</li></ul>" ],
        [ 'a tight list in a loose one',     "- One\n  - Two\n\n- Three\n",           '<ul><li><p>One</p><ul><li>Two</li></ul></li><li><p>Three</p></li></ul>' ],
        [ 'a quotation in a tight list',     "- > One\n- Two\n",                      '<ul><li><blockquote><p>One</p></blockquote></li><li>Two</li></ul>' ],
        [ 'an item with nothing in it',      "- One\n-\n",                            '<ul><li>One</li><li></li></ul>' ],
        [ 'links',           "[a *b*](/c?d=1&e=2) [f](tel:+1 \"Call\")\n", '<p><a href="/c?d=1&amp;e=2">a <em>b</em></a> <a href="tel:+1" title="Call">f</a></p>' ],
        [ 'photos',          "![a *b*](wheel) ![c](kiln \"Hot\")\n", '<p><img src="/photos/wheel.jpg" alt="a b"> <img src="/photos/kiln.jpg" alt="c" title="Hot"></p>' ],
        [ 'the words of a photo\'s description', "![a `b` {{tenant.name}}\nc\\\nd **e *f***](wheel)\n", '<p><img src="/photos/wheel.jpg" alt="a b Kiln &amp; Co c d e f"></p>' ],
        [ 'titles of 0',     "[a](/b \"0\") ![c](kiln \"0\")\n", '<p><a href="/b" title="0">a</a> <img src="/photos/kiln.jpg" alt="c" title="0"></p>' ],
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

# In a tight list no <p> keeps two paragraphs apart when what is between them shows nothing.
subtest 'words of an item stay apart' => sub {
    my %with = ( values => { none => '' }, component => sub (@) { Mojo::ByteStream->new('') } );
    for my $case (
        [ 'a heading with no words',         "- One\n  #\n  Two\n" ],
        [ 'a heading of a blank value',      "- One\n  ## {{none}}\n  Two\n" ],
        [ 'a component with nothing to show', "- One\n  ``` agreement\n  ```\n  Two\n" ],
        )
    {
        my ( $what, $source ) = @$case;
        is scalar( grep { $_->{tight} } document($source)->nodes('list') ), 1, "$what stands in a tight list";
        like html( $source, \%with ), qr{\A<ul><li>One\n+Two</li></ul>\n*\z}, '... and the words around it do not join';
    }
};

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
            is $page->{html} =~ s/>\n+/>/gr, ( $title_is_shown ? '' : "<h1>$title_html</h1>" ) . $below, '... and the page';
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

subtest 'a heading with no words' => sub {
    my $photo = sub ($name) {"/photos/$name.jpg"};
    my $img   = '<img src="/photos/kiln.jpg" alt="Hot">';
    for my $case (

        # What, the page, its title, and its HTML when no layout prints the title.
        [ 'only a #',                      "#\n",              undef, '' ],
        [ 'a # above another',             "#\n\n# One\n",     undef, '<h2>One</h2>' ],
        [ 'a # further down',              "# One\n\n#\n\nTwo\n", 'One', '<h1>One</h1><p>Two</p>' ],
        [ 'a ### with nothing after it',   "###\n\nOne\n",     undef, '<p>One</p>' ],
        [ 'a value that is empty',         "# {{none}}\n",     undef, '' ],
        [ 'a value of spaces',             "# *{{space}}*\n",  undef, '' ],
        [ 'a value that cannot be seen',   "## {{hidden}}\n",  undef, '' ],
        [ 'a value that is 0',             "# {{zero}}\n",     '0',   '<h1>0</h1>' ],
        [ 'only a photo',                  "# ![Hot](kiln)\n", 'Hot', "<h1>$img</h1>" ],
        [ 'a photo whose description is an empty value', "# ![{{none}}](kiln)\n", undef, '<h1><img src="/photos/kiln.jpg" alt=""></h1>' ],
        )
    {
        my ( $what, $source, $title, $html ) = @$case;
        my %with = ( photo => $photo, values => { none => '', space => " \t ", hidden => "\x{200b}", zero => '0' } );
        my $page = render( $source, \%with );
        is $page->{title}, $title, "$what: the title";
        is $page->{html} =~ s/>\n+/>/gr, $html, '... and the page';

        my ($inside) = $html =~ m{<h1>(.*)</h1>};
        is $page->{title_html}, $inside, '... and the title as HTML, which leaves out no photo';
        is html( $source, { %with, title_is_shown => 1 } ), $html =~ s{<h1>.*</h1>}{}r, '... which is not in the page when the layout prints it';
    }
};

subtest 'every kind of field' => sub {
    my %text   = ( placeholder => 'Hint', maxlength => 9, required => '' );
    my $colors = '[r="Red" b="Blue" "sea green"]';
    my %with   = ( lists => { time_zones => [ { value => 'E', label => 'East' }, { value => 'W', label => 'West' } ] } );
    my @kinds  = (

        # The kind, what follows its id, the element, its attributes, what it stands at, and a current answer.
        [ 'text-input',     '"Name" "Hint" "Was" maxlength=9', 'input', { type => 'text',  %text }, 'Was',       'Is' ],
        [ 'email-input',    '"Name" "Hint" "a@b" maxlength=9', 'input', { type => 'email', %text }, 'a@b',       'c@d' ],
        [ 'tel-input',      '"Name" "Hint" "555" maxlength=9', 'input', { type => 'tel',   %text }, '555',       '556' ],
        [ 'textarea',       '"Name" "Hint" "Was" maxlength=9', 'textarea', \%text,                  'Was',       "Is\nit" ],
        [ 'number-input',   '"Name" "Hint" 5 min=-1 max=7.5 step=0.5', 'input', { type => 'number', placeholder => 'Hint', min => -1, max => '7.5', step => '0.5', required => '' }, 5, '6.5' ],
        [ 'date-input',     '"Name" 2026-05-02 min=2026-05-01 max=2026-05-31', 'input', { type => 'date', min => '2026-05-01', max => '2026-05-31', required => '' }, '2026-05-02', '2026-05-03' ],
        [ 'time-input',     '"Name" 09:30 min=09:00 max=18:00', 'input', { type => 'time', min => '09:00', max => '18:00', required => '' }, '09:30', '10:00' ],
        [ 'datetime-input', '"Name" 2026-05-02T09:30 min=2026-05-01T09:00 max=2026-05-31T09:00', 'input', { type => 'datetime-local', min => '2026-05-01T09:00', max => '2026-05-31T09:00', required => '' }, '2026-05-02T09:30', '2026-05-03T10:00' ],
        [ 'slider',         '1 10 0.5 4 label="Name"',          'input', { type => 'range', min => 1, max => 10, step => '0.5', required => '' }, 4, '4.5' ],
        [ 'checkbox',       '"Name" yes',                       'input', { type => 'checkbox', required => '' }, 1, undef ],
        [ 'file-input',     '"Name"',                           'input', { type => 'file', required => '' }, undef, undef ],
        [ 'select',         qq($colors b label="Name"),         'select', { required => '' }, 'b', 'sea green' ],
        [ 'button-group',   qq($colors b label="Name"),         'fieldset', {}, 'b', 'sea green' ],
        [ 'select-multi',   qq($colors [r b] label="Name"),     'fieldset', {}, [qw(r b)], ['sea green'] ],
    );
    is_deeply [ sort map { $_->[0] } @kinds ], [ sort keys %KINDS ], 'all ' . keys(%KINDS) . ' kinds of the format are tried';
    for my $case (@kinds) {
        my ( $kind, $rest, $tag, $attributes, $default, $answer ) = @$case;
        my $line = "$kind x $rest help=\"Some <help>\" required=yes";
        my $dom  = form_dom($line);
        my $control = $dom->at('form > div.form-group')->children($tag)->first or fail("$kind has no $tag"), next;
        my %has     = %{ $control->attr };
        is $dom->find('div.form-group')->size, 1, "$kind is one group";
        is delete $has{id}, 'a.x', '... with its id';
        is delete $has{'aria-describedby'}, 'a.x.help', '... which names its help';
        is $dom->at('small.form-help[id="a.x.help"]')->text, 'Some <help>', '... that is there';
        is delete $has{name}, $tag eq 'fieldset' ? undef : 'x', '... and its name';
        delete $has{value};
        my %is = map { $_ => $has{$_} // '' } keys %has;
        delete $is{checked};
        is_deeply \%is, $attributes, '... and its limits, and no other attribute';
        is $tag eq 'fieldset' ? $control->at('legend:first-child')->text : $dom->at('label[for="a.x"]')->text, 'Name', '... and its label';
        is_deeply sent( $dom, 'x' ), $default, '... and it stands at its default';
        is_deeply sent( form_dom( $line, { fields => { a => { x => $answer } } } ), 'x' ), $answer, '... or at the answer it has';

        my $bare = form_dom( "$kind x " . ( $kind eq 'slider' ? '1 10 ' : $KINDS{$kind}{needs} ? '[r b] ' : '' ) . 'label="Name"' );
        is $bare->find('[required], [aria-describedby], [aria-invalid], [placeholder], [maxlength], small')->size, 0, '... and one with only a label has nothing else';
    }

    is sent( form_dom('checkbox x "Name"'), 'x' ), undef, 'a checkbox is not ticked at the start';
    for my $answer ( 1, 'on', 'no', '0.0', 0, '', undef ) {
        is sent( form_dom( 'checkbox x "Name"', { fields => { a => { x => $answer } } } ), 'x' ), $answer ? 1 : undef, 'a checkbox with the answer ' . ( $answer // 'undef' );
    }
    for my $answer ( Mojo::JSON::true, Mojo::JSON::false ) {
        is sent( form_dom( 'checkbox x "Name" yes', { fields => { a => { x => $answer } } } ), 'x' ), $answer ? 1 : undef, "... and one stored as yes or no: $answer";
    }

    for my $case ( [ 'select', 'Choose one|East|West*' ], [ 'button-group', 'East|West*' ], [ 'select-multi', 'East|West*' ] ) {
        my ( $kind, $offered ) = @$case;
        is offered( form_dom( qq($kind x \@time_zones W label="Zone"), \%with ) ), $offered, "$kind offers a list of Registry's";
        is offered( form_dom( qq($kind x \@time_zones Mars label="Zone"), \%with ) ), $offered =~ s/\*//r =~ s/one/one*/r, '... and a default that is not in it counts as none';
        is offered( form_dom( qq($kind x \@time_zones label="Zone"), { %with, fields => { a => { x => 'Mars' } } } ) ), 'Mars (current)*|' . $offered =~ s/\*//r, '... but an answer that is not in it is kept';
    }
    my $sets = form_dom(qq(button-group x $colors label="Name"\nselect-multi y $colors label="Name"));
    for my $case ( [ x => 'radio' ], [ y => 'checkbox' ] ) {
        my ( $id, $type ) = @$case;
        is_deeply $sets->at(qq([id="a.$id"]))->find('input')->map( sub { [ @$_{qw(id type name value)}, $sets->at(qq(label[for="$_->{id}"]))->text ] } )->to_array,
            [ [ "a.$id.1", $type, $id, 'r', 'Red' ], [ "a.$id.2", $type, $id, 'b', 'Blue' ], [ "a.$id.3", $type, $id, 'sea green', 'sea green' ] ], "each $type has an id and a label of its own";
    }

    # A browser would put a slider that says nothing in the middle.
    my $slider = 'slider x 3 9 label="Name"';
    is sent( form_dom($slider), 'x' ), 3, 'a slider with nothing to say stands at its min';
    is sent( form_dom( "$slider default=5", { fields => { a => { x => $_ } } } ), 'x' ), 3, '... and so does one with a blank answer' for '', undef;
    is sent( form_dom( 'text-input x "Name" default="Was"', { fields => { a => { x => $_ } } } ), 'x' ), '', 'a blank answer wins over a default' for '', undef;

    my $file = sub ($with) { return form_dom( 'file-input x "Name" help="Help"', $with ) };
    is $file->( {} )->at('form')->{enctype}, 'multipart/form-data', 'a form with a file can send it';
    ok !exists form_dom('text-input x "Name"')->at('form')->{enctype}, '... and no other form says so';
    is $file->( { refused => { b => 1 } } )->find('small')->size, 1, 'a file is not asked for again when another form was refused';
    my $again = $file->( { refused => { a => 1 }, fields => { a => { x => { filename => 'c' } } } } );
    my @told  = split / /, $again->at('input')->{'aria-describedby'};
    is_deeply [ map { $again->at(qq(small.form-help[id="$_"]))->text } @told ], [ 'Help', 'Choose the file again. Your browser did not keep it.' ], '... but is when this one was';
    ok !exists $again->at('input')->{value}, '... and what was sent is not shown';
    is form_dom( 'text-input x "Name"', { refused => { a => 1 } } )->find('small')->size, 0, '... and no other field says so';
};

subtest 'everything is escaped' => sub {
    my $odd   = q(<b>&"'{{x}});
    my %with  = ( values => { x => $odd }, photo => sub ($name) {"/$name?$odd"} );

    # What, the page, the elements it must give, the one to read, and its attribute or nothing for its text.
    # A {{ is a value in ordinary text, and is refused in an address, a title and a form.
    my $typed  = q(<b>&"');
    my @places = (
        [ 'text',                       q(\<b>&"'),                    'p',     $typed ],
        [ 'a value',                    '{{x}}',                       'p',     $odd ],
        [ 'a heading',                  q(# \<b>&"'{{x}}),             'h1',    $typed . $odd ],
        [ 'emphasis',                   q(*\<b>&"'{{x}}*),             'p em',  $typed . $odd ],
        [ 'an item of a list',          q(- \<b>&"'{{x}}),             'ul li', $typed . $odd ],
        [ 'the words of a link',        q([\<b>&"'{{x}}](/a)),         'p a',   $typed . $odd ],
        [ 'the address of a link',      q([a](/a<b>&"')),              'p a',   "/a$typed",  'href' ],
        [ 'the title of a link',        q([a](/a "<b>&\\"'")),         'p a',   $typed,      'title' ],
        [ 'the description of a photo', q(![\<b>&"'{{x}}](kiln)),      'p img', $typed . $odd, 'alt' ],
        [ 'code in a description',      "![`$odd`](kiln)",             'p img', $odd,        'alt' ],
        [ 'the address of a photo',     '![a](kiln)',                  'p img', "/kiln?$odd", 'src' ],
        [ 'the title of a photo',       q(![a](kiln "<b>&\\"'")),      'p img', $typed,      'title' ],
        [ 'a code span',                "`$odd`",                      'p code', $odd ],
        [ 'a code block',               "```\n$odd\n```",              'pre code', "$odd\n" ],
        [ 'an indented code block',     "    $odd",                    'pre code', "$odd\n" ],
        [ 'the button of a form',       qq(``` markdown-ui-widget\n{ "type": "form", "id": "a", "submitLabel": "<b>&\\"'", "fields": [] }\n```), 'form button', $typed ],
        [ 'an error',                   '',                            'ul li', $odd, undef, { errors => { form => [$odd] } } ],
    );
    is scalar @places, 17, 'every place that can hold text';
    for my $place (@places) {
        my ( $what, $source, $elements, $text, $attribute, $more ) = @$place;
        my $dom = Mojo::DOM->new( html( $source, { %with, %{ $more // {} } } ) );
        is $dom->find('*')->map('tag')->join(' '), $elements, "$what makes no element";
        my $holder = $dom->at( $elements =~ s/ / > /gr ) or next;
        is $attribute ? $holder->attr($attribute) : $holder->text, $text, '... and reads back as typed';
        my %may_have = map { $_ => 1 } qw(href src alt title method action type class role);
        is_deeply [ grep { !$may_have{$_} } map { keys %{ $_->attr } } $dom->find('*')->each ], [], '... nor an attribute of its own';
    }

    my $page = render( qq(# \\<b>&"'{{x}}\n), { %with, title_is_shown => 1 } );
    is $page->{title}, $typed . $odd, 'the title is plain text';
    is $page->{title_html}, '&lt;b&gt;&amp;&quot;&#39;&lt;b&gt;&amp;&quot;&#39;{{x}}', '... and is escaped as HTML';
};

subtest 'a value is only text' => sub {
    for my $name (
        q(*A* & <b>"Kiln"</b> {{tenant.name}} [x](javascript:y)),
        "Kiln \N{U+1F3FA} & \N{U+1F469}\N{U+200D}\N{U+1F3A8}", "\N{U+05E1}\N{U+05D8}\N{U+05D5}\N{U+05D3}\N{U+05D9}\N{U+05D5} <\N{U+05D0}>", "Ki\N{U+200B}ln", '0', "  # A\n\n- b `c` &amp; \\< ",
        )
    {
        my $page = render( "# {{tenant.name}}\n\n{{tenant.name}}\n\n[{{ tenant.name }}](/a)\n\n![{{tenant.name}}](kiln)\n",
            { values => { 'tenant.name' => $name }, photo => sub ($photo) {"/$photo"} } );
        my $dom = Mojo::DOM->new( $page->{html} );
        is $dom->find('*')->map('tag')->join(' '), 'h1 p p a p img', 'no element comes from a tenant called ' . $name =~ s/\n/\\n/gr;
        is_deeply [ $dom->at('h1')->text, $dom->at('p')->text, $dom->at('a')->text, $dom->at('img')->attr('alt'), $page->{title} ], [ ($name) x 5 ], '... whose name reads back exactly so';
    }
};

subtest 'what a page was not given' => sub {
    my $dies = sub ( $source, $with, $named, $what ) {
        my $page = eval { render( $source, $with ) };
        like $@, $named, "$what dies, naming it";
        is $page, undef, '... and gives no page';
    };
    for my $place ( 'At {{tenant.name}}.', '# {{tenant.name}}', '![At {{tenant.name}}](kiln)', '[At {{tenant.name}}](/a)', '- *{{tenant.name}}*' ) {
        for my $values ( undef, {}, { 'tenant.nam' => 'Kiln' }, { 'tenant.name' => undef }, { 'tenant.name' => ['Kiln'] }, { 'tenant.name' => Mojo::ByteStream->new('<b>') } ) {
            $dies->( $place, { ( $values ? ( values => $values ) : () ), photo => sub ($name) {"/$name"}, title_is_shown => 1 }, qr/value tenant\.name\b/, "a value that is missing or no text in $place" );
        }
    }
    for my $photo ( undef, sub ($name) { return undef }, sub ($name) { return '' }, sub ($name) { return } ) {
        $dies->( 'A ![b](wheel) c', { photo => $photo }, qr/photo wheel\b/, 'a photo with no address' );
    }
    for my $component ( undef, sub (@) { return undef }, sub (@) { return }, sub (@) { return '<b>Hi</b>' } ) {
        $dies->( "``` program-list\n```\n", { component => $component }, qr/component program-list\b/, 'a component with no HTML' );
    }
    $dies->( 'A', { title_is_showm => 1 }, qr/title_is_showm/, 'a key that nothing reads' );

    my $wrong = Registry::PageFormat->parse('[a](javascript:b) <b>');
    ok !eval { Registry::PageHtml->render($wrong) }, 'nor is a page shown that has mistakes';
    like $@, qr/mistake.*line 1/, '... which says so';

    is html( 'At {{tenant.name}}.', { values => { 'tenant.name' => '' } } ), '<p>At .</p>', 'a value that is there but blank is shown so';
    is html( "``` program-list\n```\n", { component => sub (@) { Mojo::ByteStream->new('') } } ), '', 'and a component may have nothing to show';
};

subtest 'components' => sub {
    my $render = sub ( $source, $with = {} ) {
        my @calls;
        my $html = html( $source, { %$with, component => sub ( $node, $number, $level ) {
            push @calls, "$node->{name} $number $level";
            return Mojo::ByteStream->new("<section>$node->{name}</section>");
        } } );
        return ( \@calls, $html );
    };
    my ( $calls, $html ) = $render->(<<~'END');
        ``` program-list
        ```

        # One

        ``` agreement
        ```

        ### Two

        ``` program-list
        ```
        END
    is_deeply $calls, [ 'program-list 1 2', 'agreement 1 2', 'program-list 2 4' ], 'each is told its number among those of its name, and the level of its heading';
    is $html, '<section>program-list</section><h1>One</h1><section>agreement</section><h3>Two</h3><section>program-list</section>', '... and its HTML stands in its place, as it is';

    my $list = "``` program-list\n```\n\n";
    for my $case (
        [ 'a second #, which is an h2',      "# A\n\n# B\n\n$list",       3 ],
        [ 'the deepest heading',             "###### A\n\n$list",         6 ],
        [ 'a heading of level 5',            "##### A\n\n$list",          6 ],
        [ 'a heading that is not printed',   "## A\n\n####\n\n$list",     3 ],
        [ 'a heading in a quotation',        "> ### A\n\n$list",          4 ],
        [ 'a lower heading after a deep one', "#### A\n\n## B\n\n$list",  3 ],
        [ 'a paragraph',                     "A\n\n$list",                2 ],
        )
    {
        my ( $what, $source, $level ) = @$case;
        is_deeply +( $render->($source) )[0], ["program-list 1 $level"], "after $what the level is $level";
        is_deeply +( $render->( $source, { title_is_shown => 1 } ) )[0], ["program-list 1 $level"], '... also when the layout prints the title';
    }
    is_deeply +( $render->("- ## A\n\n  ``` program-list\n  ```\n") )[0], ['program-list 1 3'], 'one in a list is told the same';
};

subtest 'where the errors stand' => sub {
    my $form   = "``` form %s \"Send\"\ntext-input name \"Name\"\n```\n\n";
    my ( $first, $second ) = map { sprintf $form, $_ } 'a', 'b';
    my $errors = { form => [ 'Name is missing', 'A & <b>' ] };
    my $list   = '<ul class="errors alert alert-error" role="alert"><li>Name is missing</li><li>A &amp; &lt;b&gt;</li></ul>';

    # A page may hold a component, which may hold a form of its own.
    my %with = ( component => sub (@) { Mojo::ByteStream->new('<form></form>') }, values => { none => '' } );
    for my $case (

        # What, the page, and what stands right above and right below the list.
        [ 'the first of two forms',       "# A\n\nB\n\n${first}C\n\n$second", qr{\A<h1>A</h1><p>B</p>\z},     qr{\A<form method} ],
        [ 'a form in a quotation',        "A\n\n> " . $first =~ s/\n(?=.)/\n> /gr, qr{\A<p>A</p><blockquote>\z}, qr{\A<form method} ],
        [ 'a page with only a form',      $first,                             qr{\A\z},                       qr{\A<form method} ],
        [ 'a page that opens with an h1', "# A\n\nB\n\n``` agreement\n```\n", qr{\A<h1>A</h1>\z},             qr{\A<p>B</p><form></form>\z} ],
        [ 'a page with only an h1',       "# A\n",                            qr{\A<h1>A</h1>\z},             qr{\A\z} ],
        [ 'an h1 further down',           "A\n\n# B\n",                       qr{\A\z},                       qr{\A<p>A</p><h1>B</h1>\z} ],
        [ 'a page that opens with an h2', "## A\n\nB\n",                      qr{\A\z},                       qr{\A<h2>A</h2>} ],
        [ 'an h1 with no words',          "# {{none}}\n\nB\n",                qr{\A\z},                       qr{\A<p>B</p>\z} ],
        [ 'no h1',                        "A\n",                              qr{\A\z},                       qr{\A<p>A</p>\z} ],
        [ 'an empty page',                '',                                 qr{\A\z},                       qr{\A\z} ],
        )
    {
        my ( $what, $source, $above, $below ) = @$case;
        my @parts = split /\Q$list\E/, html( $source, { %with, errors => $errors } ), -1;
        is scalar @parts, 2, "$what: the list is there once";
        like $parts[0], $above, '... below what it must be';
        like $parts[1], $below, '... and above what it must be';
        is $parts[0] . $parts[1], html( $source, \%with ), '... and the rest is as it was';
    }
    like html( "# A\n\nB\n", { errors => $errors, title_is_shown => 1 } ), qr{\A\Q$list\E<p>B</p>\z}, 'at the top when the layout prints the title';
    for my $none ( {}, { form => [] }, { form => undef }, { fields => {} }, undef ) {
        is html( "# A\n\n$first", { errors => $none } ), html("# A\n\n$first"), 'no list is printed when there are no errors';
    }
};

# Each word of a page is on it, or in an attribute such as an address.
subtest 'nothing typed is lost' => sub {
    srand 1;
    my ( $compared, $words, @lost ) = ( 0, 0 );
    for ( 1 .. 6_000 ) {
        my $source   = page_of_words();
        my $document = Registry::PageFormat->parse($source);
        next if @{ $document->errors };
        my $page = Registry::PageHtml->render( $document, { photo => sub ($name) {"/photos/$name"} } );
        my $dom  = Mojo::DOM->new( $page->{html} );
        my %is_shown = map { $_ => 1 } words_in( join "\0", $dom->all_text, map { values %{ $_->attr } } $dom->find('*')->each );
        my @typed = words_in($source);
        $words += @typed;
        push @lost, "$_ in $source" for grep { !$is_shown{$_} } @typed;
        last if ++$compared == 3_000;
    }
    is $compared, 3_000, 'pages without a mistake are compared';
    cmp_ok $words, '>', 10_000, "... with $words words in all";
    is_deeply \@lost, [], '... and each word is in the text or an attribute';
};

subtest 'a long page' => sub {
    my ( $full, $soon ) = ( 102_400, 2 );
    my $fill = sub ($text) { return $text x ( $full / length $text ) };
    my %with = (
        values    => { 'tenant.name' => 'Kiln & <Co>' },
        photo     => sub ($name) {"/photos/$name"},
        component => sub ( $node, @ ) { Mojo::ByteStream->new("<p>$node->{name}</p>") },
        errors    => { form => ['Name is missing'] },
    );
    for my $case (
        [ 'links',                   $fill->('[a](/b "c") ') ],
        [ 'emphasis',                $fill->('*a* **b** ') ],
        [ 'emphasis inside others',  $fill->( '*a **b ' x 8 . 'c' . '** *' x 8 . "\n\n" ) ],
        [ '20 levels of lists',      $fill->( '- ' x 20 . "a\n\n" ) ],
        [ '20 levels of lists, once', join( '', map { '  ' x $_ . "- a\n" } 0 .. 19 ) . $fill->( ' ' x 40 . "b\n" ) =~ s/.{900}\z//sr ],
        [ 'one long paragraph',      $fill->('word ') ],
        [ 'one paragraph of lines',  $fill->("a\n") ],
        [ 'characters to escape',    $fill->(q(&"')) ],
        [ 'values',                  $fill->('{{tenant.name}} ') ],
        [ 'values in one heading',   '# ' . substr $fill->('{{tenant.name}} '), 0, 102_384 ],
        [ 'headings',                $fill->("# a\n") ],
        [ 'photos',                  $fill->("![a](b)\n\n") ],
        [ 'emphasis in descriptions', $fill->( '![' . '*a **b ' x 8 . 'c' . '** *' x 8 . "](b)\n\n" ) ],
        [ 'components',              $fill->("``` a\n```\n") ],
        [ 'forms',                   join '', map {"``` form a$_ \"Send\"\ntext-input a \"A\"\n```\n"} 1 .. 2_000 ],
        )
    {
        my ( $what, $source ) = @$case;
        my $length = length $source;
        ok $length > 80_000 && $length <= $full, "$what fill a page";
        my $document = document($source);
        my $page;
        cmp_ok least_cpu_time( $soon, sub { $page = Registry::PageHtml->render( $document, \%with ) } ), '<', $soon, '... which is written in time';
        cmp_ok length $page->{html}, '>', 5_000, '... all of it';
    }
};

# A page is read once, and kept for as long as the process lives.
subtest 'one document, two tenants' => sub {
    my $source = <<~'END';
        # Welcome to {{tenant.name}}

        3. At *{{tenant.name}}*
        4. ![{{tenant.name}}](kiln)

        ``` program-list
        # At {{tenant.name}}
        ```

        ``` form ask "Send"
        text-input name "Name"
        ```
        END
    my $with = sub ( $name, %more ) {
        return {
            values    => { 'tenant.name' => $name },
            photo     => sub ($photo) {"/$name/$photo"},
            component => sub ( $node, $number, $level ) { Mojo::ByteStream->new("<p>$name $number $level</p>") },
            %more,
        };
    };
    my $document = document($source);
    my $before   = encode_json( $document->tree );
    my $errors   = { form => ['The first is wrong'] };
    my $first    = Registry::PageHtml->render( $document, $with->( 'First', errors => $errors, title_is_shown => 1 ) );
    is encode_json( $document->tree ), $before, 'showing a page does not change it';
    is_deeply $errors, { form => ['The first is wrong'] }, '... nor the errors it is given';

    my $second = Registry::PageHtml->render( $document, $with->( 'Second', errors => { form => ['The other is wrong'] } ) );
    is_deeply $second, render( $source, $with->( 'Second', errors => { form => ['The other is wrong'] } ) ), 'the second tenant gets the page as if it were the first to';
    my $third = Registry::PageHtml->render( $document, $with->('Third') );
    is encode_json( $document->tree ), $before, '... and it is still the same';
    like $first->{html}, qr/First.*The first is wrong/s, 'the page of the first tenant is its own';
    for my $page ( $second, $third ) {
        unlike join( ' ', @$page{qw(title title_html html)} ), qr/first/i, 'nothing of the first tenant is in the next page';
    }
    unlike $third->{html}, qr/alert|second/i, '... nor the errors of the one before';
};

done_testing;
