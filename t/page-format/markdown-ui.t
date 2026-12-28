# ABOUTME: Reading blocks named markdown-ui-widget: Markdown UI's own examples, forms in JSON, and what is refused.
# ABOUTME: Their examples are in markdown-ui/spec-0.4.md, each in its own fence under the number of its section.
use 5.42.0;
use utf8;
use Mojo::File qw(path);
use Test::More;
use lib qw(t/lib);
use Test::Registry::CpuTime qw(least_cpu_time);
use Registry::PageFormat;

binmode $_, ':encoding(UTF-8)'
    for Test::More->builder->output, Test::More->builder->failure_output;

sub parse ($source) { return Registry::PageFormat->parse($source) }

# A page that holds only a block with this text, which starts on line 2 of the page.
sub block ($text) { return parse("```markdown-ui-widget\n$text\n```\n") }

# A page with a form in JSON that has these fields.
sub json_form (@fields) { return block( '{ "type": "form", "id": "a", "fields": [' . join( ', ', @fields ) . '] }' ) }

sub errors_of ($page) { return [ map {"$_->{line} $_->{code}"} @{ $page->errors } ] }

sub form_of ($page) { return ( $page->nodes('form') )[0] }

# One error on this line, with a message that a person can use.
sub one_error_ok ( $page, $error, $message, $name ) {
    is_deeply errors_of($page), [$error], "$name is one error";
    my $told = $page->errors->[0]{message} // '';
    like $told, $message, '... that says what to do';
    unlike $told, qr{ at |(?<!\w)/\w|offset|HASH|ARRAY|XS|widget|parser|token|node|yes or no|straight|\bin=|=\d}, '... and nothing else';
    return;
}

# The examples, by section, each as { is_json, text }.
my %examples;
{
    my ( $section, $open );
    for my $line ( split /\n/, path(__FILE__)->sibling( 'markdown-ui', 'spec-0.4.md' )->slurp('UTF-8') ) {
        if ( $line =~ /\A```(.*)/ ) {
            $open = $open ? undef : { is_json => $1 eq 'json', text => '' };
            push @{ $examples{$section} }, $open if $open;
        }
        elsif ($open) { $open->{text} .= "$line\n" }
        elsif ( $line =~ /\A## ([0-9.]+)/ ) { $section = $1 }
    }
}

# The fields that stand alone, in the order of the file, as [ section, is_json, text ].
my @lone = (
    ( map { [ '3.4', 0, $_ ] } split /\n/, ( split /\n\n/, $examples{'3.4'}[1]{text} )[0] ),
    ( map { my $section = $_; map { [ $section, $_->{is_json}, $_->{text} =~ s/\n\z//r ] } @{ $examples{$section} } } map {"5.$_"} 1 .. 5 ),
);

sub choices (@words) { return ( choices => [ map { { value => $_, label => $_ } } @words ] ) }

subtest 'their form examples' => sub {
    my @cities = ( 'US East 1', 'US West 2', 'EU West 1' );
    my @envs   = ( id => 'env', choices(qw(Development Staging Production)), default => 'Development' );
    my @wanted = (
        { kind => 'text-input',   id => 'username', label => 'Username', placeholder => 'Enter username', default => 'john' },
        { kind => 'button-group', @envs },
        { kind => 'select',       id => 'region', choices( @cities[ 0, 1 ] ), default => 'US East 1' },
        { kind => 'select-multi', id => 'services', choices( 'Docker', 'Redis Cache', 'PostgreSQL DB' ), default => ['Docker'] },
        { kind => 'slider',       id => 'cpu', min => 1, max => 32, step => 1, default => 4 },

        ( { kind => 'text-input', id => 'username', label => 'Username', placeholder => 'Enter username', default => '' } ) x 2,
        { kind => 'button-group', @envs, label => 'Environment' },
        { kind => 'button-group', @envs },
        { kind => 'select', id => 'region', label => 'AWS Region', choices(@cities), default => 'US East 1' },
        { kind => 'select', id => 'region', choices(@cities), default => 'US East 1' },
        { kind => 'select-multi', id => 'services', label => 'Services', choices( 'Redis', 'PostgreSQL DB', 'Nginx' ), default => ['Redis'] },
        { kind => 'select-multi', id => 'services', choices( 'Redis', 'PostgreSQL DB', 'Nginx' ), default => ['Redis'] },
        { kind => 'slider', id => 'cpu', label => 'CPU Cores', min => 1, max => 32, step => 1, default => 4 },
        { kind => 'slider', id => 'cpu', min => 1, max => 32, step => 1, default => 4 },
    );
    is scalar @lone, scalar @wanted, 'every field that stands alone in the file is tried';
    for my $at ( keys @lone ) {
        my ( $section, $is_json, $text ) = @{ $lone[$at] };
        my $line = $is_json ? 1 : 3;
        my $page = $is_json ? json_form($text) : block("form x\n$text");
        my $name = "$section $wanted[$at]{kind}" . ( $is_json ? ' in JSON' : '' );
        is_deeply form_of($page)->{fields}, [ { line => $line, %{ $wanted[$at] } } ], "$name gives its data";
        is_deeply errors_of($page), [ defined $wanted[$at]{label} ? () : "$line field" ], '... and an error only when it has no label';
        like $_->{message}, qr/needs a label/, '... which says so' for @{ $page->errors };
    }

    my $page = block( ( split /\n\n/, $examples{'3.4'}[1]{text} )[1] );
    is_deeply form_of($page), {
        type => 'form', line => 2, id => 'server-config', submit => 'Deploy',
        fields => [
            { line => 3, kind => 'text-input', id => 'name', label => 'Server Name' },
            { line => 4, kind => 'select', id => 'env', choices(qw(Development Production)), default => 'Development' },
            { line => 5, kind => 'slider', id => 'replicas', min => 1, max => 10, step => 1, default => 3 },
        ],
    }, 'the form of 3.4';
    is_deeply errors_of($page), [ '4 field', '5 field' ], '... with two labels missing';

    is scalar @{ $examples{'5.6'} }, 1, '5.6 has one form';
    $page = block( $examples{'5.6'}[0]{text} );
    is_deeply form_of($page), {
        type => 'form', line => 1, id => 'server-config', submit => 'Deploy',
        fields => [
            { line => 1, kind => 'select', id => 'env', choices(qw(dev prod)) },
            { line => 1, kind => 'slider', id => 'replicas', min => 1, max => 10, step => 1, default => 3 },
        ],
    }, '... and it is read';
    is_deeply errors_of($page), [ '1 field', '1 field' ], '... with two labels missing';
    like $page->errors->[0]{message}, qr/"env".*"label": "\.\.\."/, '... each error naming its field, and how JSON writes a label';
    like $page->errors->[1]{message}, qr/"replicas"/, '... as they are all on one line';
};

sub without_lines ($form) {
    return { %$form, line => 0, fields => [ map { { %$_, line => 0 } } @{ $form->{fields} } ] };
}

subtest 'both ways give the same' => sub {
    my %pairs = (
        'form' => [ qq(form contact "Send it"\n\n  text-input a "A"\n  file-input b "B"),
            '{ "type": "form", "id": "contact", "submitLabel": "Send it", "fields": [
                { "type": "text-input", "id": "a", "label": "A" }, { "type": "file-input", "id": "b", "label": "B" } ] }' ],
        'text-input' => [ 'text-input a "Your name" "e.g. Ann" "Bo" maxlength=80 required=no',
            '{ "type": "text-input", "id": "a", "label": "Your name", "placeholder": "e.g. Ann", "default": "Bo", "maxlength": 80, "required": false }' ],
        'button-group' => [ 'button-group a [s=Small l=Large] l label="Size"',
            '{ "type": "button-group", "id": "a", "label": "Size", "default": "l",
               "choices": [ { "value": "s", "label": "Small" }, { "value": "l", "label": "Large" } ] }' ],
        'select' => [ 'select a @time_zones "Europe/Paris" label="Zone" required=yes',
            '{ "type": "select", "id": "a", "label": "Zone", "choices": "@time_zones", "default": "Europe/Paris", "required": true }' ],
        'select-multi' => [ 'select-multi a [red "dark blue"] red label="Colours"',
            '{ "type": "select-multi", "id": "a", "label": "Colours", "choices": ["red", "dark blue"], "default": "red" }' ],
        'slider' => [ 'slider a 0 1.0 0.25 0.50 label="How much" help="Guess"',
            '{ "type": "slider", "id": "a", "label": "How much", "min": 0, "max": "1.0", "step": 0.25, "default": 0.50, "help": "Guess" }' ],
    );
    for my $kind ( sort keys %pairs ) {
        my ( $short, $json ) = @{ $pairs{$kind} };
        my @pages = $kind eq 'form' ? ( block($short), block($json) ) : ( block("form a\n$short"), json_form($json) );
        is_deeply [ map { @{ errors_of($_) } } @pages ], [], "$kind has no error either way";
        is_deeply without_lines( form_of( $pages[1] ) ), without_lines( form_of( $pages[0] ) ), '... and gives the same data';
    }
    is_deeply form_of( block( $pairs{form}[0] ) ), form_of( parse("\n```form contact \"Send it\"\n\n  text-input a \"A\"\n  file-input b \"B\"\n```\n") ),
        'and so does a form block, line for line';
    is_deeply form_of( block("\n  form contact\ntext-input a \"A\"") ),
        { type => 'form', line => 3, id => 'contact', submit => 'Continue', fields => [ { line => 4, kind => 'text-input', id => 'a', label => 'A' } ] },
        'blank lines before the form are no mistake, and its line is where it stands';
    is_deeply form_of( block('{ "type": "form", "id": "a" }') ),
        { type => 'form', line => 1, id => 'a', submit => 'Continue', fields => [] }, 'a form in JSON needs no button text and no fields';

    # The rules are the same too.
    for my $case (
        [ 'slider a 5 1 label="A"',          '{ "type": "slider", "id": "a", "label": "A", "min": 5, "max": 1 }' ],
        [ 'number-input a "A" min=x',        '{ "type": "number-input", "id": "a", "label": "A", "min": "x" }' ],
        [ 'select a [b b] label="A"',        '{ "type": "select", "id": "a", "label": "A", "choices": ["b", "b"] }' ],
        [ 'select a [b c] d label="A"',      '{ "type": "select", "id": "a", "label": "A", "choices": ["b", "c"], "default": "d" }' ],
        [ 'date-input a "A" 2026-02-30',     '{ "type": "date-input", "id": "a", "label": "A", "default": "2026-02-30" }' ],
        [ 'slider a label="A"',              '{ "type": "slider", "id": "a", "label": "A" }' ],
        [ 'txt-input a "A"',                 '{ "type": "txt-input", "id": "a", "label": "A" }' ],
        [ qq(text-input a "A"\ntext-input a "A"), '{ "type": "text-input", "id": "a", "label": "A" }, { "type": "text-input", "id": "a", "label": "A" }' ],
        )
    {
        my ( $short, $json ) = map { [ map { $_->{code} } @{ $_->errors } ] } block("form a\n$case->[0]"), json_form( $case->[1] );
        ok @$json > 0, "$case->[0] is an error in JSON" =~ s/\n/, /r;
        is_deeply $json, $short, '... as in the short form';
    }
    is_deeply errors_of( block( '{ "type": "form", "id": "a", "fields": [' . join( ',', map {qq({"type":"text-input","id":"f$_","label":"F"})} 1 .. 101 ) . '] }' ) ),
        ['1 form'], '101 fields are one error';

    is_deeply errors_of( block('form "Go"') ), ['2 form'], 'a first line with no id is one error, on its line';
    is_deeply errors_of( parse("```form a\n```\n\n```markdown-ui-widget\n\nform a\n```\n") ), ['6 form'], 'an id used twice is an error on the line of the second form';
};

subtest 'a field outside a form' => sub {
    for my $case (@lone) {
        my ( $section, $is_json, $text ) = @$case;
        my $page = block($text);
        one_error_ok( $page, '1 form', $is_json ? qr/in a form.*"fields"/ : qr/in a form.*form contact "Send"/, "$section, " . substr $text, 0, 30 );
        is $page->errors->[0]{lost}, 'form', '... and the page has no form from it';
        is_deeply $page->tree->{children}, [], '... nor anything else';
    }
    is_deeply errors_of( block("\n\nslider cpu 1 32 1 4") ), ['1 form'], 'the line is the opening one, wherever the field stands';
};

my $REFUSED = 'Registry does not support charts, quizzes or questions.';

subtest 'charts, quizzes and questions' => sub {
    my %how_many = ( '3.4' => 3, '5.7' => 2, map { $_ => 1 } qw(5.8 5.9 5.10 5.11 5.12 5.13) );
    my %tried;
    for my $section ( sort keys %how_many ) {
        my @found = grep { $_->{text} !~ /\A(?:text-input)/ } @{ $examples{$section} // [] };
        is scalar @found, $how_many{$section}, "$section has its examples";
        for my $text ( map { $section eq '5.12' ? split /\n/, $_->{text} : $_->{text} } @found ) {
            my ($kind) = $text =~ /([a-z]+(?:-[a-z]+)+|quiz)/;
            $tried{$kind}++;
            my $page = block($text);
            is_deeply $page->errors, [ { line => 1, code => 'unsupported', message => $REFUSED } ], "$section $kind is refused";
            is_deeply $page->tree->{children}, [], '... and not in the page';
        }
    }
    is_deeply [ sort keys %tried ],
        [qw(chart-bar chart-line chart-pie chart-scatter multiple-choice-question quiz short-answer-question)], 'each kind was tried';
    is $tried{'short-answer-question'}, 3, '... and both lines of 5.12';

    for my $kind ( sort keys %tried ) {
        for my $page (
            block("form a\n$kind y \"open"), parse("``` form a\n\n$kind y {{b}}\n```\n"),
            json_form(qq({ "type": "$kind", "id": "y", "title": "{{b}}" }))
            )
        {
            is_deeply [ map { [ @$_{qw(code message)} ] } @{ $page->errors } ], [ [ 'unsupported', $REFUSED ] ], "$kind in a form is refused in the same words";
        }
        is_deeply errors_of( block(qq({ "type": "$kind" })) ), ['1 unsupported'], '... and alone in JSON';
    }
};

subtest 'broken JSON' => sub {
    one_error_ok( parse(qq(Hi\n\n```markdown-ui-widget\n{\n"type": "form",\n"id": }\n```\n)), '6 form', qr/this line/, 'a missing value on line 6' );
    one_error_ok( parse(qq(Hi\n\n```markdown-ui-widget\n{\n"submitLabel": "ééé 日本",\n"id": }\n```\n)), '6 form', qr/this line/, '... also after é' );
    one_error_ok( parse(qq(Hi\n\n> ```markdown-ui-widget\n> {\n> "id": }\n> ```\n)), '5 form', qr/this line/, '... and in a quote' );
    my $deep = ('{"a":') x 1000;
    for my $case (
        [ qq({ "type": "form",\n"id": "a", }),                        '3 form', qr/comma/ ],
        [ qq({ "type": "form", "id": "a",\n"fields": [\n],\n}),       '5 form', qr/comma/ ],
        [ qq({\n"type": "form",\n"id": "a",\n"id": "b" }),            '5 form', qr/already used/ ],
        [ qq({\n"type": "form",\n"id": "a"),                          '4 form', qr/bracket/ ],
        [ qq({\n"type": "form",\n"id": "a"\n\n),                      '4 form', qr/bracket/ ],
        [ qq({\n"type": "form",\n"id": "a\n}),                        '4 form', qr/closing quotation mark/ ],
        [ qq({\n“type”: "form" }),                                    '3 form', qr/curly/ ],
        [ qq({\n'type': "form" }),                                    '3 form', qr/double quotes/ ],
        [ qq({\n\x{a0}"type": "form" }),                              '3 form', qr/looks like a space/ ],
        [ qq(\x{200b}{ "type": "form" }),                             '2 form', qr/cannot be seen/ ],
        [ qq({ "type": "form",\n"id": "\\ud800" }),                   '3 form', qr/\\u/ ],
        [ qq({ "type": "form" }\n{ "type": "form" }),                 '3 form', qr/after the end/ ],
        [ '[1, 2',                                                    '2 form', qr/bracket/ ],
        [ '{{tenant.name}}',                                          '2 form', qr/quotation mark/ ],
        [ '{ "type": "form", "id": "a", "fields": ' . '[' x 1000,     '2 form', qr/inside each other/ ],
        [ '{"a":' x 1000 . '1' . '}' x 1000,                          '2 form', qr/inside each other/ ],
        )
    {
        my ( $text, $error, $message ) = @$case;
        my $page = block($text);
        one_error_ok( $page, $error, $message, substr( $text, 0, 40 ) =~ s/(\P{ASCII})/sprintf '<%x>', ord $1/ger =~ s/\n/ /gr );
        is $page->errors->[0]{lost}, 'form', '... and the form is lost';
    }

    # JSON that can be read, and is no form
    for my $case (
        [ '[]',                                                   qr/one form/ ],
        [ '[{ "type": "form", "id": "a" }]',                      qr/one form/ ],
        [ '{}',                                                   qr/"type": "form"/ ],
        [ '{ "id": "a", "fields": [] }',                          qr/"type": "form"/ ],
        [ '{ "type": null }',                                     qr/"type": "form"/ ],
        [ '{ "type": ["form"] }',                                 qr/"type": "form"/ ],
        [ '{ "type": "from", "id": "a" }',                        qr/"type": "form"/ ],
        [ '{ "type": "form", "id": "a", "fields": "x" }',         qr/fields.*list/ ],
        [ '{ "type": "form", "id": "a", "fields": null }',        qr/fields.*list/ ],
        [ '{ "type": "form", "id": "a", "fields": {} }',          qr/fields.*list/ ],
        [ '{ "type": "form", "fields": [] }',                     qr/"id": "location"/ ],
        [ '{ "type": "form", "id": null }',                       qr/"id": "location"/ ],
        [ '{ "type": "form", "id": ["a"] }',                      qr/"id": "location"/ ],
        [ '{ "type": "form", "id": 5 }',                          qr/"id": "location"/ ],
        [ '{ "type": "form", "id": "my form" }',                  qr/"id": "location"/ ],
        [ '{ "type": "form", "id": "{{a}}" }',                    qr/\{\{value\}\}/ ],
        [ '{ "type": "form", "id": "a\u200b" }',                  qr/cannot be seen/ ],
        )
    {
        my ( $text, $message ) = @$case;
        my $page = block($text);
        one_error_ok( $page, '1 form', $message, $text );
        is $page->errors->[0]{lost}, 'form', '... and the form is lost';
        is_deeply $page->tree->{children}, [], '... and not in the page';
    }

    # What is no JSON and no form either
    for my $text ( '', "\n\n", 'hello there', "\x{200b}", '"form"', 'null', 'Form a "Go"', "\x{200b}form a" ) {
        my $page = block($text);
        one_error_ok( $page, '1 form', qr/form location "Continue"|cannot be seen/, $text =~ s/(\P{ASCII}|\n)/sprintf '<%x>', ord $1/ger || 'no text' );
        is $page->errors->[0]{lost}, 'form', '... and the form is lost';
    }
    one_error_ok( parse("```markdown-ui-widget\n```\n"),                          '1 form', qr/form location "Continue"/, 'an empty block' );
    one_error_ok( parse("```markdown-ui-widget form a \"Go\"\nform a\n```\n"),    '1 form', qr/below/,                    'text after the name' );
};

subtest 'our keys in JSON' => sub {
    my $page = json_form(
        '{ "type": "text-input", "id": "b", "label": "B", "help": "Say it", "required": true, "maxlength": 80 }',
        '{ "type": "select", "id": "c", "label": "C", "choices": [ "x", { "value": "y", "label": "Why" } ], "required": false }',
        '{ "type": "select", "id": "d", "label": "D", "choices": "@time_zones" }',
        '{ "type": "checkbox", "id": "e", "label": "E", "default": true }',
        '{ "type": "checkbox", "id": "f", "label": "F", "default": false }',
        '{ "type": "number-input", "id": "g", "label": "G", "min": -1.5, "max": 1e3, "step": 0.00001, "default": "7" }',
        '{ "type": "select-multi", "id": "h", "label": "H", "choices": ["x", "y"], "default": ["x", "y"] }',
        '{ "type": "textarea", "id": "i", "label": "Say \"hi\"", "default": "One\nTwo" }',
    );
    is_deeply $page->errors, [], 'no error';
    is_deeply form_of($page)->{fields}, [
        { line => 1, kind => 'text-input', id => 'b', label => 'B', help => 'Say it', required => 1, maxlength => 80 },
        { line => 1, kind => 'select', id => 'c', label => 'C', choices => [ { value => 'x', label => 'x' }, { value => 'y', label => 'Why' } ], required => 0 },
        { line => 1, kind => 'select', id => 'd', label => 'D', list => 'time_zones' },
        { line => 1, kind => 'checkbox', id => 'e', label => 'E', default => 1 },
        { line => 1, kind => 'checkbox', id => 'f', label => 'F', default => 0 },
        { line => 1, kind => 'number-input', id => 'g', label => 'G', min => '-1.5', max => '1000', step => '0.00001', default => '7' },
        { line => 1, kind => 'select-multi', id => 'h', label => 'H', choices( 'x', 'y' ), default => [ 'x', 'y' ] },
        { line => 1, kind => 'textarea', id => 'i', label => 'Say "hi"', default => "One\nTwo" },
    ], 'each key gives its data';

    my $choice = qr/needs choices.*"choices": \["red", "blue"\]/;
    my $quoted = qr/Each choice must be text in double quotes/i;
    for my $case (

        # The kind, its keys besides type and id, and what the message says
        [ 'text-input',   '"label": "X", "max_length": 5',            qr/max_length.*did you mean maxlength\?/ ],
        [ 'text-input',   '"label": "X", "class": "big"',             qr/class.*it takes type, id, label/ ],
        [ 'text-input',   '"label": "X", "": 1',                      qr/key here has no name/ ],
        [ 'text-input',   '"label": "X", " \u200b": 1',               qr/key here has no name/ ],
        [ 'text-input',   '"name": "X"',                              qr/does not take name/ ],
        [ 'number-input', '"label": "X", "min": 1e999',               qr/min.*a number/ ],
        [ 'number-input', '"label": "X", "min": 123456789012345678.5', qr/min.*no more than 15 digits/ ],
        [ 'number-input', '"label": "X", "step": 1e-30',              qr/step.*above 0 of no more than 15 digits/ ],
        [ 'number-input', '"label": "X", "min": "1e3"',               qr/min.*a number/ ],
        [ 'number-input', '"label": "X", "min": "1,"',                qr/min.*a number/ ],
        [ 'number-input', '"label": "X", "min": true',                qr/min.*a number/ ],
        [ 'text-input',   '"label": "X", "maxlength": 1.5',           qr/maxlength.*whole number/ ],
        [ 'text-input',   '"label": "X", "required": "maybe"',        qr/required.*true or false/ ],
        [ 'text-input',   '"label": "X", "required": "yes"',          qr/required.*true or false/ ],
        [ 'text-input',   '"label": "X", "required": "true"',         qr/required.*true or false, with no quotes/ ],
        [ 'text-input',   '"label": "X", "required": 1',              qr/required.*true or false/ ],
        [ 'text-input',   '"label": "X", "required": null',           qr/required.*true or false/ ],
        [ 'checkbox',     '"label": "X", "default": "yes"',           qr/default.*true or false/ ],
        [ 'text-input',   '"label": 5',                               qr/label.*text in double quotes/ ],
        [ 'text-input',   '"label": 100000000000000000000',           qr/label.*text in double quotes/ ],
        [ 'text-input',   '"label": null',                            qr/label.*text in double quotes/ ],
        [ 'text-input',   '"label": true',                            qr/label.*text in double quotes/ ],
        [ 'text-input',   '"label": { "a": "b" }',                    qr/label.*text in double quotes/ ],
        [ 'text-input',   '"label": ["X"]',                           qr/label.*text in double quotes/ ],
        [ 'text-input',   '"label": ""',                              qr/"label": "\.\.\."/ ],
        [ 'text-input',   '"label": "X", "default": 5',               qr/default.*text in double quotes/ ],
        [ 'date-input',   '"label": "X", "default": 20260501',        qr/default.*"2026-05-01"/ ],
        [ 'slider',       '"label": "X", "min": 1',                   qr/"max": 10/ ],
        [ 'slider',       '"label": "X", "max": 1',                   qr/"min": 1/ ],
        [ 'select',       '"label": "X"',                             $choice ],
        [ 'select',       '"label": "X", "choices": []',              $choice ],
        [ 'select',       '"label": "X", "choices": "red"',           $choice ],
        [ 'select',       '"label": "X", "choices": "@Time Zones"',   qr/small letters/ ],
        [ 'select',       '"label": "X", "choices": { "a": "b" }',    $choice ],
        [ 'select',       '"label": "X", "choices": [1, 2]',          $quoted ],
        [ 'select',       '"label": "X", "choices": ["a", null]',     $quoted ],
        [ 'select',       '"label": "X", "choices": ["a", ["b"]]',    $quoted ],
        [ 'select',       '"label": "X", "choices": [{ "value": "a", "label": "b", "id": "c" }]', $quoted ],
        [ 'select',       '"label": "X", "choices": [{ "value": "a", "label": 5 }]', $quoted ],
        [ 'select',       '"label": "X", "choices": [{ "value": "a" }]', qr/words to show and a value/ ],
        [ 'select',       '"label": "X", "choices": ["a", "b"], "default": "c"', qr/"c" is not one of the choices/ ],
        [ 'select',       '"label": "X", "choices": ["1", "2"], "default": 1',   qr/default.*double quotes/ ],
        [ 'select',       '"label": "X", "choices": ["a", "b"], "default": ["a"]', qr/default.*double quotes/ ],
        [ 'select-multi', '"label": "X", "choices": ["a", "b"], "default": [1]', qr/default.*\["red", "blue"\]/ ],
        [ 'text-input',   '"label": "{{a.b}}"',                       qr/\{\{value\}\}/ ],
        [ 'text-input',   '"label": "\u007b\u007ba.b}}"',             qr/\{\{value\}\}/ ],
        [ 'text-input',   '"label": "X", "help": "{{a.b}}"',          qr/\{\{value\}\}/ ],
        [ 'select',       '"label": "X", "choices": ["{{a}}"]',       qr/\{\{value\}\}/ ],
        [ 'select',       '"label": "X", "choices": [{ "value": "a", "label": "{{a}}" }]', qr/\{\{value\}\}/ ],
        [ 'select',       '"label": "X", "choices": "@zones", "default": "{{a}}"', qr/\{\{value\}\}/ ],
        [ 'text-input',   '"label": "a\u0000b"',                      qr/\\u0000/ ],
        [ 'text-input',   '"label": "X", "la\u200bbel": "Y"',         qr/cannot be seen.*"label"/ ],
        )
    {
        my ( $kind, $keys, $message ) = @$case;
        my $page = json_form(qq({ "type": "$kind", "id": "x", $keys }));
        one_error_ok( $page, '1 field', $message, "$kind $keys" );
        like $page->errors->[0]{message}, qr/\AIn the field "x": ["a-z]/, '... and names its field';
        is_deeply [ map { $_->{id} } @{ form_of($page)->{fields} } ], ['x'], '... which is still in the form';
    }

    for my $case (
        [ 'null',                                              qr/In field 2 .*\{ \}/ ],
        [ '"text-input"',                                      qr/In field 2 .*\{ \}/ ],
        [ '[]',                                                qr/In field 2 .*\{ \}/ ],
        [ '{ "type": "text-input", "label": "X" }',            qr/In field 2 .*"id": "name"/ ],
        [ '{ "type": "text-input", "id": 5, "label": "X" }',   qr/In field 2 .*"id": "name"/ ],
        [ '{ "type": "text-input", "id": "{{a}}", "label": "X" }', qr/In field 2 .*\{\{value\}\}/ ],
        [ '{ "label": "X" }',                                  qr/In field 2 .*"type": "text-input"/ ],
        )
    {
        my ( $field, $message ) = @$case;
        my $page = json_form( '{ "type": "file-input", "id": "f", "label": "F" }', $field );
        one_error_ok( $page, '1 field', $message, $field );
        is_deeply [ @{ $page->errors->[0] }{qw(lost form)} ], [ 'field', 'a' ], '... and says which form lost a field';
        is scalar @{ form_of($page)->{fields} }, 1, '... and the other is kept';
    }
    for my $type ( '["text-input"]', 'null', '5', '"dropdown"', '"form"', '"{{a}}"' ) {
        one_error_ok( json_form(qq({ "type": $type, "id": "x", "label": "X" })), '1 field', qr/"text-input"|one of .*text-input|\{\{value\}\}/, "a field of type $type" );
    }

    for my $case (
        [ '"submit": "Go"',                 qr/A form does not take submit: .*submitLabel/ ],
        [ '"": "Go"',                       qr/key here has no name/ ],
        [ '"submitlabel": "Go"',            qr/did you mean submitLabel\?/ ],
        [ '"submitLabel": 5',               qr/submitLabel.*text in double quotes/ ],
        [ '"submitLabel": null',            qr/submitLabel.*text in double quotes/ ],
        [ '"submitLabel": "Join {{a.b}}"',  qr/\{\{value\}\}/ ],
        [ '"submitLabel": "a\u0000"',       qr/\\u0000/ ],
        )
    {
        my ( $key, $message ) = @$case;
        my $page = block(qq({ "type": "form", "id": "a", $key }));
        one_error_ok( $page, '1 form', $message, "a form with $key" );
        ok !exists $page->errors->[0]{lost}, '... and the form is kept';
        is form_of($page)->{id}, 'a', '... in the page';
    }
};

# The JSON module repeats some of the page in what it says of a mistake.
subtest 'words of the page in broken JSON' => sub {
    my $plain = qr/\AThis JSON cannot be read: /;
    for my $words ( 'Duplicate keys', 'maximum nesting', 'invalid character', 'surrogate', 'hex', 'escape', 'garbage', 'at character offset 0' ) {
        for my $case (
            [ qq({\n"label": 'Fire $words' }), qr/\AUse double quotes.*single quotes/ ],
            [ qq({\n"choices": ["red" "$words"] }),  $plain ],
            [ qq({\n"a": 1 "$words": 2 }),           $plain ],
            [ qq({\n"a": $words }),                  $plain ],
            )
        {
            one_error_ok( block( $case->[0] ), '3 form', $case->[1], $case->[0] =~ s/\n/ /r );
        }
    }
    for my $character ( "\x{200b}", "\x{a0}", "'", "\x{2019}", "\x{201c}" ) {
        my $name = sprintf 'U+%04X', ord $character;
        one_error_ok( block(qq({\n"a": x$character$character })),           '3 form', $plain, "$name after what cannot be read" );
        one_error_ok( block(qq({\n"a": ["$character" "$character"] })),     '3 form', $plain, "$name in the text around it" );
    }
};

subtest 'numbers' => sub {
    for my $case (

        # The number, and whether it can be a number, a step and a length
        [ '5', 1, 1, 1 ], [ '1.0', 1, 1, 0 ], [ '0.50', 1, 1, 0 ], [ '-1.5', 1, 0, 0 ], [ '0.00001', 1, 1, 0 ], [ '0', 1, 0, 0 ],
        [ '123456789012345', 1, 1, 1 ], [ '12345678.1234567', 1, 1, 0 ], [ '-123456789012345', 1, 0, 0 ],
        ( map { [ $_, 0, 0, 0 ] } '123456789.123456789', '0.1234567890123456', '1234567890123456', '12345678901234567', '123456789012345678',
            '1234567890123456789', '12345678901234567890', '100000000000000000000', '-1234567890123456', '1.0000000000000001' ),
        )
    {
        my ( $number, @is_good ) = @$case;
        for my $key (qw(max step maxlength)) {
            my $is_good = shift @is_good;
            my $kind    = $key eq 'maxlength' ? 'text-input' : 'number-input';
            my $start   = qq({ "type": "$kind", "id": "a", "label": "A", "$key":);
            my @pages   = ( block(qq(form a\n$kind a "A" $key=$number)), json_form("$start $number }"), json_form(qq($start "$number" })) );
            is_deeply [ map { $_->{fields}[0]{$key} } map { form_of($_) } @pages ], [ ( $is_good ? $number : undef ) x 3 ],
                "$key $number " . ( $is_good ? 'is kept as written' : 'is refused' ) . ' in the short form, in JSON and in a string there';
            is_deeply [ map { scalar @{ $_->errors } } @pages ], [ ( $is_good ? 0 : 1 ) x 3 ], '... with as many errors';
            next if $number !~ /[0-9.]{17}/;
            like $_->errors->[0]{message}, qr/no more than 15 digits/, '... that say how long it may be' for @pages;
        }
    }
    for my $case ( [ '1e3', '1000' ], [ '1E+3', '1000' ], [ '1.5e1', '15' ], [ '-2.50e0', '-2.5' ], [ '1e-5', '0.00001' ], [ '12.5e-1', '1.25' ], [ '0e5', '0' ], [ '1e14', '1' . '0' x 14 ] ) {
        my $page = json_form(qq({ "type": "number-input", "id": "a", "label": "A", "max": $case->[0] }));
        is_deeply errors_of($page), [], "$case->[0] is a number";
        is form_of($page)->{fields}[0]{max}, $case->[1], "... that is kept as $case->[1]";
    }
    for my $number ( '1e15', '1e-15', '1e999', '1e-999', '1e' . '9' x 80_000, '1.2345678901234567e3' ) {
        my $page = json_form(qq({ "type": "number-input", "id": "a", "label": "A", "max": $number }));
        one_error_ok( $page, '1 field', qr/max.*no more than 15 digits/, substr $number, 0, 20 );
    }
    for my $line ( 'slider a 1234567890123456 5 label="A"', 'slider a 1 1234567890123456 label="A"', 'number-input a "A" "" 1234567890123456',
        'number-input a "A" 1234567890123456', 'number-input a "A" -0.1234567890123456', 'number-input a 1234567890123456 label="A"', 'number-input a min=1 label="A" 1234567890123456' )
    {
        my $page = block("form a\n$line");
        is_deeply errors_of($page), ['3 field'], "$line is one error";
        like $page->errors->[0]{message}, qr/no more than 15 digits/, '... that says how long a number may be';
    }
    unlike block(qq(form a\nnumber-input a "A" 1234567890123456 min=1 max=5 default=2))->errors->[0]{message}, qr/default=/, '... and names no key that is used';

    # A number with an e, in quotes or in the short form
    for my $case ( [ '1e3', '1000' ], [ '-1.5E+2', '-150' ], [ '5e-1', '0.5' ] ) {
        my ( $number, $out ) = @$case;
        for my $page ( json_form(qq({ "type": "number-input", "id": "a", "label": "A", "default": "$number" })), block(qq(form a\nnumber-input a "A" default=$number)) ) {
            is scalar @{ $page->errors }, 1, "$number is one error";
            like $page->errors->[0]{message}, qr/the default of this field as \Q$out\E: a number is written out/, '... that shows it written out';
            unlike $page->errors->[0]{message}, qr/15 digits/, '... and says nothing of how long it may be';
        }
    }
    for my $number ( '1e15', '1e999' ) {
        like json_form(qq({ "type": "number-input", "id": "a", "label": "A", "default": "$number" }))->errors->[0]{message}, qr/no more than 15 digits/,
            "$number would be too long written out";
    }
    my $page = json_form(q({ "type": "text-input", "id": "a", "label": "1 \"2\" 3.5e1", "default": "\\\\", "maxlength": 7 }));
    is_deeply form_of($page)->{fields}, [ { line => 1, kind => 'text-input', id => 'a', label => '1 "2" 3.5e1', default => '\\', maxlength => 7 } ],
        'digits in text are left alone';
};

subtest 'line breaks in JSON' => sub {
    for my $break ( '\n', '\r', '\r\n', '\u000a' ) {
        for my $case (
            [ 'text-input',   qq("label": "A${break}b"),                                  'label' ],
            [ 'text-input',   qq("label": "A", "placeholder": "a${break}b"),              'placeholder' ],
            [ 'textarea',     qq("label": "A", "placeholder": "a${break}b"),              'placeholder' ],
            [ 'textarea',     qq("label": "A${break}"),                                   'label' ],
            [ 'text-input',   qq("label": "A", "default": "a${break}b"),                  'default' ],
            [ 'select',       qq("label": "A", "choices": "\@z", "default": "a${break}b"), 'default' ],
            [ 'select-multi', qq("label": "A", "choices": "\@z", "default": ["a${break}b"]), 'default' ],
            [ 'select',       qq("label": "A", "choices": ["a${break}b"]),                'choice' ],
            [ 'select',       qq("label": "A", "choices": [{ "value": "a", "label": "a${break}b" }]), 'choice' ],
            [ 'select',       qq("label": "A", "choices": [{ "value": "a${break}b", "label": "a" }]), 'choice' ],
            )
        {
            my ( $kind, $keys, $what ) = @$case;
            one_error_ok( json_form(qq({ "type": "$kind", "id": "x", $keys })), '1 field', qr/$what.*one line/i, "$kind $keys" );
        }
        my $page = block(qq({ "type": "form", "id": "a", "submitLabel": "Go${break}now" }));
        one_error_ok( $page, '1 form', qr/button.*one line/, "a button with $break" );
        is form_of($page)->{id}, 'a', '... in a form that is kept';
        is_deeply errors_of( json_form(qq({ "type": "textarea", "id": "x", "label": "A", "default": "a${break}b" })) ), [], 'the default of a textarea may hold one';
    }
};

subtest 'long JSON' => sub {
    my $start = '{ "type": "form", "id": "a", "fields": [';
    my $x     = '"type": "text-input", "id": "x"';
    my %texts = (
        'unknown keys of a field' => qq($start { $x, "label": "X", ) . join( ', ', map {qq("k$_": 1)} 1 .. 8_000 ) . '} ] }',
        'unknown keys of a form'  => '{ "type": "form", "id": "a", ' . join( ', ', map {qq("k$_": 1)} 1 .. 8_000 ) . '}',
        'a long key'              => qq($start { $x, "label": "X", ") . 'k' x 90_000 . '": 1 } ] }',
        'a long type'             => qq($start { "id": "x", "type": ") . 'k' x 90_000 . '" } ] }',
        'a long type of block'    => '{ "type": "' . 'k' x 90_000 . '" }',
        'a long id'               => '{ "type": "form", "id": "' . 'k' x 90_000 . '" }',
        'a long number'           => qq($start { "type": "slider", "id": "x", "label": "X", "min": 1, "max": ) . '9' x 90_000 . ', "default": 0 } ] }',
        'numbers'                 => qq($start { $x, "label": "X", "max": [) . join( ',', (12) x 30_000 ) . '] } ] }',
        'escapes in text'         => qq($start { $x, "label": "{{) . '\\\\' x 24_000 . '" } ] }',
        'choices'                 => qq($start { "type": "select", "id": "x", "label": "X", "choices": [) . join( ', ', map {qq("$_")} 1 .. 9_000 ) . '] } ] }',
        'an open quotation mark'  => '{ "' . 'a' x 90_000,
        'many brackets'           => '[' x 90_000,
        'blank lines'             => "\n" x 90_000,
        'spaces, then a brace'    => ' ' x 90_000 . '{',
        'words'                   => 'a ' x 45_000,
    );
    for my $name ( sort keys %texts ) {
        my $page;
        cmp_ok least_cpu_time( 2, sub { $page = block( $texts{$name} ) } ), '<', 2, "$name take no longer than they should";
        ok @{ $page->errors } > 0, '... and are an error';
        cmp_ok length( join '', map { $_->{message} } @{ $page->errors } ), '<', 3_000, '... told in a few words';
    }

    for my $field ( '1', '{}', '{ "type": "a", "id": "b" }' ) {
        my $many = int 100_000 / ( 1 + length $field );
        my $errors;
        cmp_ok least_cpu_time( 5, sub { $errors = block( $start . join( ',', ($field) x $many ) . '] }' )->errors } ), '<', 5, "$many fields of $field are read in time";
        cmp_ok length( join '', map { $_->{message} } @$errors ), '<', $many * 500, '... with messages of a few words each';
    }
};

done_testing;
