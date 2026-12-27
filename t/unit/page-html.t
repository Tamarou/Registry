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
use Test::Registry::PageGenerator qw(form_of_words page_of_words words_in);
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
        is delete $has{'aria-describedby'}, $kind eq 'select-multi' ? 'a.x.help a.x.needs' : 'a.x.help', '... which names its help';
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

subtest 'a required field is marked' => sub {
    for my $kind ( sort keys %KINDS ) {
        my $line = "$kind x " . ( $kind eq 'slider' ? '1 10 ' : $KINDS{$kind}{needs} ? '[r b] ' : '' ) . 'label="Name"';
        for my $case ( [ ' required=yes' => 'form-label required' ], [ ' required=no' => 'form-label' ], [ '' => 'form-label' ] ) {
            my ( $required, $class ) = @$case;
            my $dom   = form_dom( $line . $required );
            my @names = $dom->find('legend, label')->each;
            is $names[0]->text, 'Name', "$kind$required has its name first";
            is $names[0]->attr('class'), $class, "... marked as $class";
            is_deeply [ map { $_->attr('class') } @names[ 1 .. $#names ] ], [ ('form-label') x $#names ], '... and no choice of it is marked as required';

            my $needs = $dom->at('small.form-help[id="a.x.needs"]');
            if ( $kind eq 'select-multi' && $required eq ' required=yes' ) {
                is $needs->text, 'Choose at least one.', '... and it says what no box can say';
                is $dom->at('fieldset')->{'aria-describedby'}, 'a.x.needs', '... for its set';
            }
            else { is $needs, undef, '... and nothing more is said' }
        }
    }
    my $all = form_dom( 'select-multi x [r b] label="Name" help="Both are fine." required=yes', { errors => { fields => { a => { x => 'None was chosen' } } } } );
    is_deeply [ map { $all->at(qq([id="$_"]))->text } split / /, $all->at('fieldset')->{'aria-describedby'} ], [ 'Both are fine.', 'Choose at least one.', 'None was chosen' ],
        'it stands between the help and the error';

    # A box alone stands before its label, so that it can be put at the label's start.
    is form_dom('checkbox x "Name" help="Help"')->at('.form-group')->children->map('tag')->join(' '), 'input label small', 'a checkbox comes before its label';
    is form_dom("$_ x \"Name\"")->at('.form-group')->children->map('tag')->first, 'label', "... and the label of a $_ first" for qw(text-input textarea file-input);
};

subtest 'a field that must be answered is marked whatever its line says' => sub {
    for my $kind ( sort keys %KINDS ) {
        my $line = "$kind x " . ( $kind eq 'slider' ? '1 10 ' : $KINDS{$kind}{needs} ? '[r b] ' : '' ) . 'label="Name"';
        my $as_typed = form_dom("$line required=yes")->to_string;
        is form_dom( $line . $_, { required => { a => { x => 1 } } } )->to_string, $as_typed, "$kind$_ is as with required=yes" for '', ' required=no', ' required=yes';
        is form_dom( $line, { required => $_ } )->to_string, form_dom($line)->to_string, "... and as typed when another is asked for" for {}, { a => { y => 1 } }, { b => { x => 1 } };
    }
    my $document = document( form_source('text-input x "Name"') );
    Registry::PageHtml->render( $document, { form => undef, required => { a => { x => 1 } } } );
    ok !( $document->nodes('form') )[0]{fields}[0]{required}, 'the document, which everyone is shown, does not change';
};

subtest 'where a form goes' => sub {
    my $source = form_source( 'text-input x "X"', 'a' ) . form_source( 'text-input x "X"', 'b' );
    my $form   = sub ($node) { { action => "/run/$node->{id}?c=1&d=2", $node->{id} eq 'a' ? ( hidden => { zeta => 1, Note => 'a "b"', alpha => '' } ) : () } };
    my ( $first, $second ) = Mojo::DOM->new( render( $source, { form => $form } )->{html} )->find('form')->each;
    is_deeply [ @$first{qw(method action)} ], [ 'POST', '/run/a?c=1&d=2' ], 'a form goes where it is told';
    is_deeply $first->find('input')->map( sub { [ @$_{qw(type name value)} ] } )->to_array,
        [ [ hidden => Note => 'a "b"' ], [ hidden => alpha => '' ], [ hidden => zeta => 1 ], [ text => x => '' ] ], '... with its hidden values first, by name';
    is $first->children->last->tag, 'button', '... and its button last';
    is $second->{action}, '/run/b?c=1&d=2', '... and another where that is told';
    is $second->find('input')->map( attr => 'name' )->join, 'x', '... with no hidden value, nor a CSRF field, which a hook adds';
    my $alone = form_dom('text-input x "X"');
    is_deeply [ $alone->at('form')->{action}, $alone->find('input')->size ], [ '', 1 ], 'one that is told nothing goes to its own page, with only its fields';
};

subtest 'what a select starts on' => sub {
    my %default = ( none => '', a => ' default=b' );
    my $no_answer = \'missing';
    my @cases = (

        # Required, default, answer, and the choices with a * at the one it starts on.
        [ yes => none => $no_answer,  'Choose one*|Red|Blue' ],
        [ yes => none => undef,       'Choose one*|Red|Blue' ],
        [ yes => none => '',          'Choose one*|Red|Blue' ],
        [ yes => none => 'r',         'Red*|Blue' ],
        [ yes => none => 'g',         'g (current)*|Red|Blue' ],
        [ yes => a    => $no_answer,  'Red|Blue*' ],
        [ yes => a    => undef,       'Choose one*|Red|Blue' ],
        [ yes => a    => '',          'Choose one*|Red|Blue' ],
        [ yes => a    => 'r',         'Red*|Blue' ],
        [ yes => a    => 'g',         'g (current)*|Red|Blue' ],
        [ no  => none => $no_answer,  'Choose one*|Red|Blue' ],
        [ no  => none => undef,       'Choose one*|Red|Blue' ],
        [ no  => none => '',          'Choose one*|Red|Blue' ],
        [ no  => none => 'r',         'Choose one|Red*|Blue' ],
        [ no  => none => 'g',         'g (current)*|Choose one|Red|Blue' ],
        [ no  => a    => $no_answer,  'Choose one|Red|Blue*' ],
        [ no  => a    => undef,       'Choose one*|Red|Blue' ],
        [ no  => a    => '',          'Choose one*|Red|Blue' ],
        [ no  => a    => 'r',         'Choose one|Red*|Blue' ],
        [ no  => a    => 'g',         'g (current)*|Choose one|Red|Blue' ],

        # What differs only a little is gone too.
        [ yes => none => 'R',         'R (current)*|Red|Blue' ],
        [ yes => none => 'r ',        'r  (current)*|Red|Blue' ],
        [ yes => none => 'Red',       'Red (current)*|Red|Blue' ],
    );
    for my $case (@cases) {
        my ( $required, $default, $answer, $offered ) = @$case;
        my $is_answered = !ref $answer;
        my $dom = form_dom( qq(select x [r="Red" b="Blue"] label="Color" required=$required$default{$default}), $is_answered ? { fields => { a => { x => $answer } } } : {} );
        my $what = "required=$required, $default default, " . ( $is_answered ? 'the answer ' . ( defined $answer ? "'$answer'" : 'undef' ) : 'no answer' );
        is offered($dom), $offered, $what;
        my $sent = !$is_answered ? ( $default eq 'a' ? 'b' : '' ) : $answer // '';
        is sent( $dom, 'x' ), $sent, '... and that is what is sent';
        is $dom->find('option[selected]')->size, 1, '... and one is selected';
        is $dom->find('option[value=""]')->map('text')->join, $offered =~ /Choose one/ ? 'Choose one' : '', '... and the empty choice is only the one it offers';
    }

    my $zone = '@time_zones label="Zone"';
    my %with = ( lists => { time_zones => [] } );
    is offered( form_dom( "select x $zone$_", \%with ) ), 'Choose one*', "a list with nothing in it offers only that$_" for '', ' required=yes', ' default=Mars';
    is offered( form_dom( "$_ x $zone", \%with ) ), '', "... and leaves a $_ with nothing" for qw(button-group select-multi);
    is offered( form_dom( 'select x [1 01] label="N"', { fields => { a => { x => '1.0' } } } ) ), '1.0 (current)*|Choose one|1|01', 'choices are compared as text';
    is offered( form_dom( 'select x ["r " b] label="N"', { fields => { a => { x => 'r' } } } ) ), 'r (current)*|Choose one|r |b', '... every space of them too';
    is offered( form_dom( "button-group x [r b] r label=\"N\"", { fields => { a => { x => $_ } } } ) ), 'r|b', 'a blank answer presses no button' for '', undef;
    is offered( form_dom( "select-multi x [r b] r label=\"N\"", { fields => { a => { x => $_ } } } ) ), 'r|b', '... and ticks no box' for '', undef, [], [''], [undef];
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

    # The same in a form: what, a field with the text in its place, where the text
    # is not from the page what it is given, the element to read, and its attribute.
    my $written = q("<b>&\\"'");
    my @fields  = (
        [ 'a label',              "text-input x $written",                      {}, 'label' ],
        [ 'a legend',             "button-group x [a] label=$written",          {}, 'legend' ],
        [ 'a placeholder',        "text-input x \"X\" $written",                {}, 'input', 'placeholder' ],
        [ 'a default',            "text-input x \"X\" default=$written",        {}, 'input', 'value' ],
        [ 'a default in lines',   "textarea x \"X\" default=$written",          {}, 'textarea' ],
        [ 'help',                 "text-input x \"X\" help=$written",           {}, 'small' ],
        [ 'the value of a choice', "select x [$written] label=\"X\"",     {}, 'option:last-child', 'value' ],
        [ 'the label of a choice', "select x [a=$written] label=\"X\"",         {}, 'option:last-child' ],
        [ 'the value of a button', "button-group x [$written] label=\"X\"", {}, 'input', 'value' ],
        [ 'the label of a button', "button-group x [a=$written] label=\"X\"",   {}, 'label' ],
        [ 'a value of a list',    'select x @l label="X"',  sub ($text) { { lists => { l => [ { value => $text, label => 'A' } ] } } }, 'option:last-child', 'value' ],
        [ 'a label of a list',    'select x @l label="X"',  sub ($text) { { lists => { l => [ { value => 'a', label => $text } ] } } }, 'option:last-child' ],
        [ 'an action',            'text-input x "X"',       sub ($text) { { form => sub ($node) { { action => $text } } } }, 'form', 'action' ],
        [ 'a hidden value',       'text-input x "X"',       sub ($text) { { form => sub ($node) { { action => '/', hidden => { h => $text } } } } }, 'input[type=hidden]', 'value' ],
        [ 'a hidden name',        'text-input x "X"',       sub ($text) { { form => sub ($node) { { action => '/', hidden => { $text => 'h' } } } } }, 'input[type=hidden]', 'name' ],
        [ 'an error of a field',  'text-input x "X"',       sub ($text) { { errors => { fields => { a => { x => $text } } } } }, 'small.error' ],
        ( map { [ "an answer in $_->[0]", $_->[1], sub ($text) { { fields => { a => { x => $text } } } }, @$_[ 2, 3 ] ] }
            [ 'a line', 'text-input x "X"', 'input', 'value' ], [ 'lines', 'textarea x "X"', 'textarea' ], [ 'a number', 'number-input x "X"', 'input', 'value' ],
            [ 'a slider', 'slider x 1 2 label="X"', 'input', 'value' ], [ 'a select', 'select x [a] label="X"', 'option', 'value' ], [ 'a set', 'select-multi x [a] label="X"', 'input', 'value' ] ),
    );
    is scalar @fields, 22, 'every place of a form that can hold text';
    for my $place (@fields) {
        my ( $what, $line, $with, $element, $attribute ) = @$place;
        my $given = ref $with eq 'CODE';
        my $dom   = form_dom( $line, $given ? $with->($odd) : {} );
        my $plain = form_dom( $line =~ s/\Q$written\E/"plain"/r, $given ? $with->('plain') : {} );
        my $elements = sub ($of) { return $of->find('*')->map( sub { join ' ', $_->tag, sort keys %{ $_->attr } } )->to_array };
        is_deeply $elements->($dom), $elements->($plain), "$what makes no element and no attribute";
        my $holder = $dom->at($element) or fail("... there is no $element"), next;
        is $attribute ? $holder->{$attribute} : $holder->text =~ s/\A\n//r, $given ? $odd : $typed, '... and reads back as typed';
    }
    my $current = form_dom( 'select x [a] label="X"', { fields => { a => { x => $odd } } } );
    is $current->at('option')->text, "$odd (current)", 'an answer that is gone reads so among the choices too';

    my $page = render( qq(# \\<b>&"'{{x}}\n), { %with, title_is_shown => 1 } );
    is $page->{title}, $typed . $odd, 'the title is plain text';
    is $page->{title_html}, '&lt;b&gt;&amp;&quot;&#39;&lt;b&gt;&amp;&quot;&#39;{{x}}', '... and is escaped as HTML';
};

# Characters that people type, and those that would end an attribute or element.
subtest 'answers come back as typed' => sub {
    srand 2;
    my @pieces = ( ' ', 'a' .. 'e', 0 .. 3, qw(" ' < > & ` = / \\ ; *), '{{tenant.name}}', '</textarea>', '<!--', '-->', '&amp;', '&#10;', '&lt', ']]>',
        "\t", "\N{U+E9}", "\N{U+0141}", "\N{U+05D0}", "\N{U+200B}", "\N{U+1F3FA}", "\N{U+A0}" );
    my $random = sub (@more) { return join '', map { ( @pieces, @more )[ rand @pieces + @more ] } 1 .. 1 + rand 20 };
    my $document = document( form_source(qq(text-input line "Line" "Hint" "Was"\ntextarea lines "Lines" "Hint" "Was"\nselect one [a b] a label="One"\nselect-multi some [a b] a label="Some")) );
    my ( $compared, %has, @changed ) = (0);
    for ( 1 .. 2_000 ) {
        my %typed = ( line => $random->(), lines => $random->( ("\n") x 6 ), one => $random->(), some => [ $random->(), $random->() ] );
        $typed{lines} = "\n" . $typed{lines} . "\n\n" if rand() < 0.3;
        $typed{some}  = [ $typed{some}[0] ] if $typed{some}[0] eq $typed{some}[1];
        $has{blank_line}++ if $typed{lines} =~ /\A\n/;
        $has{odd}++        if $typed{line} =~ /["'<>&]/;
        my $dom = Mojo::DOM->new( Registry::PageHtml->render( $document, { fields => { a => \%typed } } )->{html} );
        for my $field ( sort keys %typed ) {
            my $sent = sent( $dom, $field );

            # The boxes stand in the order of the page, and answers it does not have before those.
            my ( $got, $expected ) = map { ref ? join( "\0", sort @$_ ) : $_ } $sent, $typed{$field};
            $compared++;
            push @changed, "$field: $expected became $got" if $got ne $expected;
        }
    }
    is $compared, 8_000, '2,000 answers are read back from each of four fields';
    cmp_ok $has{$_}, '>', 300, "... many with $_" for qw(blank_line odd);
    is_deeply \@changed, [], '... and each is as it was typed';

    is form_dom( 'textarea x "X"', { fields => { a => { x => "\n\na\n" } } } )->at('textarea')->content, "\n\n\na\n", 'a browser drops the first of these line breaks, which is not of the answer';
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

    # What a form was not given. Each says what is wrong, and where.
    my $zones = form_source('select x @time_zones label="X"');
    $dies->( $zones, { ( $_ ? ( lists => $_ ) : () ) }, qr/list time_zones\b/, 'a list that is not there' )
        for undef, {}, { time_zone => [] }, { time_zones => undef }, { time_zones => 'E' };
    $dies->( $zones, { lists => { time_zones => [$_] } }, qr/choices of a\.x\b/, 'a choice of a list with no value or label' )
        for { value => 'E' }, { label => 'East' }, { value => 'E', label => ['East'] };
    my $field = form_source('text-input x "X"');
    $dies->( $field, { fields => $_ }, qr/answers of the form \w+ as a hash/, 'answers that are not kept by form' ) for { x => 'Typed' }, { a => undef };
    $dies->( $field, { errors => { fields => { x => 'Wrong' } } }, qr/errors of the form x as a hash/, 'errors that are not kept by form' );
    $dies->( $field, { errors => { field => { a => { x => 'Wrong' } } } }, qr/key field of the errors/, 'a misspelt key of the errors' );
    $dies->( $field, { errors => { fields => { a => { x => ['Wrong'] } } } }, qr/error of a\.x\b/, 'an error that is no text' );
    $dies->( $field, { fields => { a => { x => { y => 1 } } } }, qr/answer of a\.x\b/, 'an answer that is no text' );
    for my $case ( [ {}, qr/address of the form a\b/ ], [ undef, qr/form a\b/ ], [ { action => '/', hiden => {} }, qr/key hiden\b.*form a\b/ ], [ { action => '/', hidden => { h => undef } }, qr/hidden value h of the form a\b/ ] ) {
        my ( $to, $named ) = @$case;
        $dies->( $field, { form => sub ($node) { return $to } }, $named, 'a form that is not told where it goes' );
    }

    is html( 'At {{tenant.name}}.', { values => { 'tenant.name' => '' } } ), '<p>At .</p>', 'a value that is there but blank is shown so';
    is html( "``` program-list\n```\n", { component => sub (@) { Mojo::ByteStream->new('') } } ), '', 'and a component may have nothing to show';
};

subtest 'components' => sub {
    my $render = sub ( $source, $with = {} ) {
        my ( @calls, @has_title );
        my $html = html( $source, { %$with, component => sub ( $node, $number, $level, $has_title ) {
            push @calls, "$node->{name} $number $level";
            push @has_title, $has_title ? 1 : 0;
            return Mojo::ByteStream->new("<section>$node->{name}</section>");
        } } );
        return ( \@calls, $html, \@has_title );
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

    # Whether the page has a main heading, which a component may otherwise give it.
    for my $case (
        [ 'a title above',                     "# A\n\n$list",                   1 ],
        [ 'a title further down',              "$list# A\n",                     1 ],
        [ 'a title that is only a photo',      "# ![{{made.blank}}](kiln)\n\n$list",           1 ],
        [ 'no heading',                        "A\n\n$list",                     0 ],
        [ 'a lower heading',                   "## A\n\n$list",                  0 ],
        [ 'a # in a quotation, which is an h2', "> # A\n\n$list",                0 ],
        [ 'a title that shows nothing',        "# {{made.blank}}\n\n$list",      0 ],
        )
    {
        my ( $what, $source, $has_title ) = @$case;
        my %with = ( photo => sub ($photo) {"/$photo"}, values => { 'made.blank' => '' } );
        is_deeply +( $render->( $source, \%with ) )[2], [$has_title], "$what: " . ( $has_title ? 'the page has a main heading' : 'the page has none' );
        is_deeply +( $render->( $source, { %with, title_is_shown => 1 } ) )[2], [1], '... and with a layout that prints one it has';
    }
};

subtest 'a form with errors' => sub {
    my $source = form_source( qq(text-input name "Name" help="In full"\nbutton-group swim [yes no] label="Swim?"\ntext-input city "City"), 'a' )
        . form_source( qq(text-input name "Name" help="In full"\ntext-input b-c "C"), 'b' ) . form_source( 'text-input c "C"', 'a-b' ) . form_source( 'text-input b-c "C"', 'a-c' );
    my %with = (
        fields => { a => { name => 'Ann' }, b => { name => 'Bob' } },
        errors => {
            form   => [ 'Too short', 'No town' ],
            fields => { a => { name => 'Too short', swim => '0', town => 'No town' }, b => { name => 'Too long' }, z => { name => 'No form' } },
        },
    );
    my $dom = Mojo::DOM->new( render( $source, \%with )->{html} );
    for my $case ( [ a => 'Ann', 'Too short' ], [ b => 'Bob', 'Too long' ] ) {
        my ( $form, $answer, $error ) = @$case;
        my $name = $dom->at(qq([id="$form.name"]));
        is $name->{value}, $answer, "form $form has its own answer";
        is $name->{'aria-invalid'}, 'true', '... which is marked as wrong';
        is $name->{'aria-describedby'}, "$form.name.help $form.name.error", '... and names its help and its error';
        is $dom->at(qq(small.form-help[id="$form.name.help"]))->text, 'In full', '... the one there';
        is $dom->at(qq(small.error[id="$form.name.error"]))->text, $error, '... and so the other';
        is $name->parent->find('small')->size, 2, '... both beside the field';
    }
    my $swim = $dom->at('fieldset');
    is_deeply [ @$swim{qw(id aria-describedby aria-invalid)} ], [ 'a.swim', 'a.swim.error', 'true' ], 'a set of choices is marked as one';
    is $dom->at('small[id="a.swim.error"]')->text, '0', '... and 0 is an error too';
    is $dom->find('[aria-invalid]')->size, 3, 'nothing else is marked';
    is $dom->find('small.error')->size, 3, '... and no other field has an error';
    is $dom->find('.alert > li')->map('text')->join('|'), 'Too short|No town', 'an error for a field that is not there is only in the list';
    unlike $dom, qr/No form/, '... and nothing is added to the list';

    my %seen;
    $seen{$_}++ for $dom->find('[id]')->map( attr => 'id' )->each;
    is_deeply [ grep { $seen{$_} > 1 } sort keys %seen ], [], 'no id is there twice';
    is scalar keys %seen, 14, '... of all there are';
    is_deeply [ grep { !$seen{$_} } $dom->find('label')->map( attr => 'for' )->each ], [], '... and each label is that of a control';
    for my $none ( undef, '' ) {
        is form_dom( 'text-input x "X"', { errors => { fields => { a => { x => $none } } } } )->find('small, [aria-invalid], [aria-describedby]')->size, 0, 'an error that says nothing is none';
    }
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
    for ( 1 .. 12_000 ) {
        my $source   = page_of_words() . "\n\n" . form_of_words();
        my $document = Registry::PageFormat->parse($source);
        next if @{ $document->errors } || !grep { @{ $_->{fields} } } $document->nodes('form');
        my $page = Registry::PageHtml->render( $document, { photo => sub ($name) {"/photos/$name"} } );
        my $dom  = Mojo::DOM->new( $page->{html} );
        my %is_shown = map { $_ => 1 } words_in( join "\0", $dom->all_text, grep { defined } map { values %{ $_->attr } } $dom->find('*')->each );
        my @typed = words_in($source);
        $words += @typed;
        push @lost, "$_ in $source" for grep { !$is_shown{$_} } @typed;
        last if ++$compared == 3_000;
    }
    is $compared, 3_000, 'pages with a form and without a mistake are compared';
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
        lists     => { time_zones => [ map { { value => "Zone/$_", label => "Zone & $_" } } 1 .. 600 ] },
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

    # The fields of one form, and as many answers as there are choices.
    my $written = '[' . join( ' ', 1 .. 200 ) . ']';
    my @answers = map {"Gone $_"} 1 .. 200;
    for my $case (
        [ '100 selects of 200 choices',      "select x%d $written label=\"X\"",       20_000 ],
        [ '100 sets of 200 boxes',           "select-multi x%d $written label=\"X\"", 40_000 ],
        [ '100 selects of one list of 600',  'select x%d @time_zones label="X"',      60_000 ],
        )
    {
        my ( $what, $line, $choices ) = @$case;
        my $document = document( form_source( join "\n", map { sprintf $line, $_ } 1 .. 100 ) );
        my $page;
        my $render = sub { $page = Registry::PageHtml->render( $document, { %with, fields => { a => { map { ( "x$_" => \@answers ) } 1 .. 100 } } } ) };
        cmp_ok least_cpu_time( $soon, $render ), '<', $soon, "$what are written in time";
        cmp_ok scalar( () = $page->{html} =~ /<(?:option|input) /g ), '>=', $choices, '... all of them';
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
            component => sub ( $node, $number, $level, @ ) { Mojo::ByteStream->new("<p>$name $number $level</p>") },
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

# As above, but what differs is who fills in the form.
subtest 'one form, two people' => sub {
    my $document = document( form_source(<<~'END') );
        text-input name "Name" default="Was"
        textarea notes "Notes"
        number-input age "Age" default=5
        select zone @time_zones W label="Zone"
        select-multi days [mon tue] mon label="Days"
        button-group swim [yes no] label="Swim?"
        slider joy 1 10 label="Joy"
        checkbox ok "OK"
        file-input paper "Paper"
        END
    my %with = ( lists => { time_zones => [ { value => 'E', label => 'East' }, { value => 'W', label => 'West' } ] } );
    my %first = (
        %with,
        fields  => { a => { name => 'First', notes => 'First', age => 77, zone => 'First', days => [ 'tue', 'First' ], swim => 'First', joy => 7, ok => 1 } },
        errors  => { form => ['First is wrong'], fields => { a => { map { $_ => 'First is wrong' } qw(name notes age zone days swim joy ok paper) } } },
        refused => { a => 1 },
        form    => sub ($node) { { action => '/first', hidden => { note => 'First' } } },
    );
    my $kept   = sub { return encode_json( [ $document->tree, map { $_->{lists}, $_->{fields}, $_->{errors}, $_->{refused} } \%first, \%with ] ) };
    my $before = $kept->();
    my $fresh  = Registry::PageHtml->render( $document, \%with );
    my $first  = Registry::PageHtml->render( $document, \%first );
    is scalar( () = $first->{html} =~ /First is wrong/g ), 10, 'the first person sees every error';
    is $kept->(), $before, 'showing it changes neither the page nor what it was given';

    my $second = Registry::PageHtml->render( $document, \%with );
    is_deeply $second, $fresh, 'the next person sees the page as if there had been no other';
    unlike $second->{html}, qr/first|current|again|invalid|77/i, '... with nothing of the first';
    is $kept->(), $before, '... and it is still the same';

    # Asking whether a form has an answer must not make a place for one.
    my %empty = ( %with, fields => {}, errors => { fields => {} }, refused => {} );
    Registry::PageHtml->render( $document, \%empty );
    is_deeply [ @empty{qw(fields errors refused)} ], [ {}, { fields => {} }, {} ], 'nothing is added to what it was given';
};

subtest 'an answer of another shape' => sub {
    my @warnings;
    local $SIG{__WARN__} = sub ($warning) { push @warnings, $warning };
    my $sent_of = sub ( $line, $answer ) {
        my $dom = form_dom( $line, { fields => { a => { x => $answer } } } );
        unlike $dom, qr/ARRAY\(|HASH\(/, "$line: no reference is shown";
        return $dom;
    };
    my $set = 'select-multi x [r b] r label="X"';
    is_deeply sent( $sent_of->( $set, 'b' ), 'x' ), ['b'], 'one box that was ticked comes as text';
    is_deeply sent( $sent_of->( $set, 'g' ), 'x' ), ['g'], '... also when it is gone';
    is_deeply sent( $sent_of->( $set, [ 'b', '', undef, 'g', 'b', 'g' ] ), 'x' ), [ 'g', 'b' ], 'blanks are no boxes, and one that is there twice is one';

    my @kinds = ( 'text-input x "X"', 'email-input x "X"', 'tel-input x "X"', 'textarea x "X"', 'number-input x "X"', 'date-input x "X"', 'time-input x "X"',
        'datetime-input x "X"', 'slider x 1 9 label="X"', 'select x [2 3] label="X"', 'button-group x [2 3] label="X"' );
    for my $line (@kinds) {
        is sent( $sent_of->( $line, [ 2, 3 ] ), 'x' ), 3, '... and what was sent twice shows the last';
        is sent( $sent_of->( $line, [ 2, 4 ] ), 'x' ), 4, '... whatever it is';
        my $blank = $line =~ /slider/ ? 1 : $line =~ /button/ ? undef : '';
        is sent( $sent_of->( $line, $_ ), 'x' ), $blank, '... also when that is blank' for [ 2, '' ], [ 2, undef ], [];
    }
    is sent( $sent_of->( 'checkbox x "X"', [ 0, 1 ] ), 'x' ), 1, 'a checkbox with a hidden 0 before it is ticked';
    is sent( $sent_of->( 'checkbox x "X"', [ 1, 0 ] ), 'x' ), undef, '... by its last answer';
    is $sent_of->( 'file-input x "X"', [ {}, {} ] )->find('[value]')->size, 0, 'a file has no answer to show';
    is_deeply \@warnings, [], 'nothing warns';
};

subtest 'zero is an answer' => sub {
    for my $line ( 'text-input x "X" default="5"', 'textarea x "X" default="5"', 'number-input x "X" default=5', 'slider x -9 9 1 5 label="X"', 'select x [0 5] 5 label="X"', 'button-group x [0 5] 5 label="X"' ) {
        is sent( form_dom( $line, { fields => { a => { x => $_ } } } ), 'x' ), '0', "$line: 0 is shown" for 0, '0', [0];
        is sent( form_dom( $line =~ s/5(?!\])/0/r ), 'x' ), '0', '... and is a default';
    }
    my $set = 'select-multi x [0 5] 5 label="X"';
    is_deeply sent( form_dom( $set, { fields => { a => { x => $_ } } } ), 'x' ), ['0'], "$set: 0 is ticked" for 0, '0', [0];
    is sent( form_dom( 'select x [5] label="X"', { fields => { a => { x => 0 } } } ), 'x' ), '0', 'a 0 that is gone is kept';
    is_deeply sent( form_dom( 'select-multi x [5] label="X"', { fields => { a => { x => [ 0, 5 ] } } } ), 'x' ), [ 0, 5 ], '... also in a set';

    my $all = form_dom('number-input x "0" "0" min=0 max=0 help="0"');
    is_deeply [ @{ $all->at('input') }{qw(placeholder min max)}, $all->at('label')->text, $all->at('small')->text ], [ (0) x 5 ], 'every part of a field may be 0';
    my $to = form_dom( 'text-input x "X"', { form => sub ($node) { { action => '0', hidden => { 0 => 0 } } } } );
    is_deeply [ $to->at('form')->{action}, @{ $to->at('input') }{qw(name value)} ], [ (0) x 3 ], '... and so may where it goes';
};

subtest 'a required set of boxes can be sent' => sub {
    my $required = sub ($line) { return form_dom("$line required=yes")->find('input')->map( sub { exists $_->{required} ? 1 : 0 } )->join };
    is $required->('select-multi x [r b] label="X"'), '00', 'no box of a set must be ticked';
    ok !exists form_dom('select-multi x [r b] label="X" required=yes')->at('fieldset')->{required}, '... nor does the set say so, which HTML does not have';
    is $required->('button-group x [r b] label="X"'), '11', 'one of the radio buttons must be pressed';
    is $required->('checkbox x "X"'), '1', '... and a checkbox alone ticked';
    is form_dom('button-group x [r b] label="X" required=no')->find('[required]')->size, 0, '... only where the page asks for it';
};

done_testing;
