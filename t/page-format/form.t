# ABOUTME: Reading the form blocks of a page: each kind of field, what it takes, and what each mistake is told.
# ABOUTME: Each page is written as a person would type it, and read through Registry::PageFormat->parse.
use 5.42.0;
use utf8;
use Test::More;
use lib qw(t/lib);
use Test::Registry::CpuTime qw(least_cpu_time);
use Registry::PageFormat;
use Registry::PageFormat::Form;

binmode $_, ':encoding(UTF-8)'
    for Test::More->builder->output, Test::More->builder->failure_output;

sub parse ($source) { return Registry::PageFormat->parse($source) }

# A page that holds one form, with these lines in it. The first is on line 2 of the page.
sub page_of (@lines) { return parse( join "\n", '``` form a "Go"', @lines, '```', '' ) }

sub fields_of ($page) { return ( $page->nodes('form') )[0]{fields} }

sub errors_of ($page) { return [ map {"$_->{line} $_->{code}"} @{ $page->errors } ] }

subtest 'the location form' => sub {
    my $page = parse(<<~'PAGE');
        ## Add a location

        ``` form location "Continue"
        text-input name "Name" required=yes
        select time_zone @time_zones label="Time zone" required=yes
        text-input street_address "Street"
        number-input capacity "Capacity" min=1
        ```

        Thank you.
        PAGE

    is_deeply $page->errors, [], 'no error';
    is_deeply [ $page->nodes('form') ], [ {
        type   => 'form',
        line   => 3,
        id     => 'location',
        submit => 'Continue',
        fields => [
            { line => 4, kind => 'text-input',   id => 'name',           label => 'Name',      required => 1 },
            { line => 5, kind => 'select',       id => 'time_zone',      label => 'Time zone', required => 1, list => 'time_zones' },
            { line => 6, kind => 'text-input',   id => 'street_address', label => 'Street' },
            { line => 7, kind => 'number-input', id => 'capacity',       label => 'Capacity',  min => 1 },
        ],
    } ], 'the form, and each field with its own line';
    is_deeply [ map { $_->{type} } @{ $page->tree->{children} } ], [qw(heading form paragraph)], 'and it stands where it was written';
    is_deeply [ $page->nodes('code_block') ], [], '... in place of the block';
};

subtest 'every kind' => sub {
    my @red  = ( choices => [ { value => 'red', label => 'red' }, { value => 'b', label => 'Blue' } ] );
    my %text = ( label => 'A b', placeholder => 'e.g. c', default => 'd e', maxlength => 80 );
    my @text = ( '"A b" "e.g. c" "d e" maxlength=80', 'maxlength=80 default="d e" label="A b" placeholder="e.g. c"' );
    my @kinds = (

        # The kind, what it takes, then the same field in order and as pairs.
        ( map { [ $_, \%text, @text ] } qw(text-input email-input tel-input textarea) ),
        [ 'number-input', { label => 'A', placeholder => '5', default => '1.5', min => '-2', max => '10', step => '0.5' },
            '"A" "5" 1.5 min=-2 max=10 step=0.5', 'label=A placeholder=5 default=1.5 min=-2 max=10 step=0.5' ],
        [ 'date-input', { label => 'A', default => '2026-05-02', min => '2026-05-01', max => '2026-05-31' },
            '"A" 2026-05-02 min=2026-05-01 max=2026-05-31', 'default=2026-05-02 min=2026-05-01 max=2026-05-31 label=A' ],
        [ 'time-input', { label => 'A', default => '09:30', min => '00:00', max => '23:59' },
            '"A" 09:30 min=00:00 max=23:59', 'default=09:30 min=00:00 max=23:59 label=A' ],
        [ 'datetime-input', { label => 'A', default => '2026-05-01T09:30', min => '2026-05-01T09:00', max => '2026-06-01T08:00' },
            '"A" 2026-05-01T09:30 min=2026-05-01T09:00 max=2026-06-01T08:00',
            'default=2026-05-01T09:30 min=2026-05-01T09:00 max=2026-06-01T08:00 label=A' ],
        ( map { [ $_, { label => 'A', @red, default => 'b' }, '[red b=Blue] b label=A', 'choices=[red b=Blue] default=b label=A' ] }
                qw(select button-group) ),
        ( map { [ $_, { label => 'A', list => 'zones', default => 'x' }, '@zones x label=A', 'choices=@zones default=x label=A' ] }
                qw(select button-group) ),
        [ 'select-multi', { label => 'A', @red, default => [ 'red', 'b' ] },
            '[red b=Blue] [red b] label=A', 'choices=[red b=Blue] default=[red b] label=A' ],
        [ 'select-multi', { label => 'A', list => 'zones', default => ['x'] },
            '@zones x label=A', 'choices=@zones default=x label=A' ],
        [ 'slider', { label => 'A', min => 0, max => 10, step => 2, default => 4 },
            '0 10 2 4 label=A', 'min=0 max=10 step=2 default=4 label=A' ],
        [ 'slider', { label => 'A', min => 0, max => 10, step => 1 }, '0 10 label=A', 'min=0 max=10 label=A' ],
        [ 'checkbox', { label => 'A', default => 1 }, '"A" yes', 'default=yes label=A' ],
        [ 'checkbox', { label => 'A', default => 0 }, '"A" no',  'default=no label=A' ],
        [ 'file-input', { label => 'A' }, '"A"', 'label=A' ],
    );
    my %takes;
    for my $case (@kinds) {
        my ( $kind, $values, @written ) = @$case;
        $takes{$kind}{ $_ eq 'list' ? 'choices' : $_ } = 1 for qw(help required), keys %$values;
        for my $written (@written) {
            my $line = "$kind x $written";
            my $page = page_of( $line, "$line help=\"Say why\" required=no" =~ s/ x / y /r );
            is_deeply $page->errors, [], "$line has no error";
            is_deeply fields_of($page), [
                { line => 2, kind => $kind, id => 'x', %$values },
                { line => 3, kind => $kind, id => 'y', %$values, help => 'Say why', required => 0 },
                ],
                '... and gives its data';
        }
    }
    is scalar keys %takes, 14, 'every kind there is';

    my %start = (
        ( map { $_ => "$_ x label=A" } keys %takes ),
        ( map { $_ => "$_ x [a b] label=A" } qw(select select-multi button-group) ),
        slider => 'slider x 0 10 label=A',
    );
    for my $kind ( sort keys %takes ) {
        for my $key ( qw(label placeholder default choices min max step maxlength), 'max_length', 'Max', 'class' ) {
            next if $takes{$kind}{$key};
            my $page = page_of("$start{$kind} $key=5");
            is_deeply errors_of($page), ['2 field'], "$kind does not take $key";
            like $page->errors->[0]{message}, qr/\b\Q$kind\E\b.*\b$key\b/, '... and the message names both';
            is_deeply fields_of($page), fields_of( page_of( $start{$kind} ) ), '... and the rest of the field is kept';
        }
    }
    like page_of('text-input x "X" max_length=80')->errors->[0]{message}, qr/did you mean maxlength/, 'the nearest is suggested';
    like page_of('number-input x "X" Max=5')->errors->[0]{message},       qr/did you mean max\?/,     '... also for a capital letter';
    like page_of('file-input x "X" class=big')->errors->[0]{message},     qr/label, help and required/, 'or what it takes, when none is near';
};

subtest 'mistakes in a field' => sub {
    my $many = join ' ', 1 .. 201;
    for my $case (

        # The line, what its message says, and what is still known of the field, when that is more than its label X.
        [ 'txt-input x "X"',                             qr/"txt-input".*did you mean text-input\?/, {} ],
        [ 'dropdown x "X"',                              qr/"dropdown".*text-input/, {} ],
        [ 'slider x 0 10 20 label="X"',                  qr/step.*larger/, { label => 'X', min => 0, max => 10, step => 20 } ],
        [ 'slider x 0 0.5 label="X"',                    qr/step.*larger.*1 when left out/, { label => 'X', min => 0, max => 0.5, step => 1 } ],
        [ 'number-input x "X" min=1 max=3 step=2.5',     qr/step.*larger/, { label => 'X', min => 1, max => 3, step => 2.5 } ],
        [ 'text-input x "X" "" "Hello" maxlength=4',     qr/default.*maxlength/, { label => 'X', placeholder => '', default => 'Hello', maxlength => 4 } ],
        [ 'text-input x',                                qr/label="\.\.\."/, {} ],
        [ 'select x [a b]',                              qr/label="\.\.\."/, { choices => [ map { { value => $_, label => $_ } } qw(a b) ] } ],
        [ 'text-input x ""',                             qr/label="\.\.\."/, {} ],
        [ "text-input x \" \x{a0}\x{200b}\"",            qr/label="\.\.\."/, {} ],
        [ 'text-input x lable="X"',                      qr/did you mean label\?/, {} ],
        [ 'text-input x @names',                         qr/label.*text/, {} ],
        [ 'text-input x "X" [a b]',                      qr/placeholder.*text/ ],

        [ 'text-input x "X" required=maybe',             qr/required.*yes or no/ ],
        [ 'text-input x "X" required=Yes',               qr/required.*yes or no/ ],
        [ 'text-input x "X" required=[yes]',             qr/required.*yes or no/ ],
        [ 'checkbox x "X" on',                           qr/default.*yes or no/ ],

        ( map { [ "number-input x \"X\" min=$_", qr/min.*number/ ] }
                'x', '1e999', 'inf', 'nan', '0x10', '1.', '.5', '+1', '1,000', '""', "\x{663}", '[1]' ),
        [ 'number-input x "X" step=0',                   qr/step.*above 0/ ],
        [ 'number-input x "X" step=0.0',                 qr/step.*above 0/ ],
        [ 'number-input x "X" step=-1',                  qr/step.*above 0/ ],
        [ 'text-input x "X" maxlength=0',                qr/maxlength.*whole number above 0/ ],
        [ 'text-input x "X" maxlength=1.5',              qr/maxlength.*whole number above 0/ ],
        [ 'text-input x "X" maxlength=-5',               qr/maxlength.*whole number above 0/ ],

        [ 'number-input x "X" min=10 max=9',             qr/min.*max/, { label => 'X', min => 10, max => 9 } ],
        [ 'number-input x "X" min=10 max=9 default=50',  qr/min.*max/, { label => 'X', min => 10, max => 9, default => 50 } ],
        [ 'date-input x "X" min=2026-10-01 max=2026-09-30', qr/min.*max/, { label => 'X', min => '2026-10-01', max => '2026-09-30' } ],
        [ 'number-input x "X" max=9 default=10',         qr/default.*max/, { label => 'X', max => 9, default => 10 } ],
        [ 'number-input x "X" min=9 default=-10',        qr/default.*min/, { label => 'X', min => 9, default => -10 } ],
        [ 'time-input x "X" 08:59 min=09:00',            qr/default.*min/, { label => 'X', min => '09:00', default => '08:59' } ],
        [ 'slider x 1 10 1 11 label="X"',                qr/default.*max/, { label => 'X', min => 1, max => 10, step => 1, default => 11 } ],
        [ 'slider x 1 label="X"',                        qr/max=/, { label => 'X', min => 1, step => 1 } ],
        [ 'slider x max=5 label="X"',                    qr/min=/, { label => 'X', max => 5, step => 1 } ],

        ( map { [ "date-input x \"X\" $_", qr/default.*2026-05-01/ ] }
                qw(2026-02-30 2026-02-29 1900-02-29 2100-02-29 2026-04-31 2026-00-10 2026-01-00 2026-13-01 0000-01-01 2026-5-1 01/05/2026 2026-05-01T09:30) ),
        ( map { [ "time-input x \"X\" $_", qr/default.*09:30/ ] } qw(25:00 24:00 09:60 9:30 09:30:00 9am) ),
        ( map { [ "datetime-input x \"X\" $_", qr/default.*2026-05-01T09:30/ ] } '2026-02-30T09:30', '2026-05-01T24:00', '2026-05-01', '"2026-05-01 09:30"' ),

        [ 'select x label="X"',                          qr/choices.*\[red blue\]/ ],
        [ 'select x [] label="X"',                       qr/choices.*\[red blue\]/ ],
        [ 'select x red label="X"',                      qr/choices.*\[red blue\]/ ],
        [ 'select x [a b a a] label="X"',                qr/"a".*twice/ ],
        [ 'select x [a="A" b="B" a="C"] label="X"',      qr/"a".*twice/ ],
        [ 'select x [a=""] label="X"',                   qr/choice.*words/ ],
        [ 'select x [a ""] label="X"',                   qr/choice.*words/ ],
        [ "select x [$many] label=\"X\"",                qr/200 choices/ ],
        [ 'select x [a="Apple" b] Apple label="X"',      qr/"Apple" is not one of the choices/,
            { label => 'X', default => 'Apple', choices => [ { value => 'a', label => 'Apple' }, { value => 'b', label => 'b' } ] } ],
        [ 'select x @zones [a] label="X"',               qr/default.*one of the choices/, { label => 'X', list => 'zones' } ],
        [ 'select-multi x [a] [a c d] label="X"',        qr/"c" is not one of the choices/,
            { label => 'X', default => [qw(a c d)], choices => [ { value => 'a', label => 'a' } ] } ],
        [ 'select-multi x @zones @zones label="X"',      qr/default.*choices/, { label => 'X', list => 'zones' } ],
        [ 'select-multi x @zones [a="A"] label="X"',     qr/default.*choices/, { label => 'X', list => 'zones' } ],

        [ 'text-input x "X" label="Y"',                  qr/label.*twice/ ],
        [ 'text-input x label="X" label="Y"',            qr/label.*twice/ ],
        [ 'text-input x required=yes "X"',               qr/label="X"/, { label => 'X', required => 1 } ],
        [ 'text-input x label="X" "Y"',                  qr/placeholder="Y"/, { label => 'X', placeholder => 'Y' } ],
        [ 'select x label="X" [a]',                      qr/choices=\[a\]/, { label => 'X', choices => [ { value => 'a', label => 'a' } ] } ],
        [ 'text-input x label=X marks the spot',         qr/quotes.*label="X marks the spot"/ ],
        [ 'file-input x "X" "Y" "Z"',                    qr/"Y"/ ],
        [ 'text-input x "X" "" "" more',                 qr/no place for "more"/, { label => 'X', placeholder => '', default => '' } ],

        [ 'text-input x "{{tenant.name}}"',              qr/\{\{value\}\}/, {} ],
        [ 'text-input x {{ tenant.name }}',              qr/\{\{value\}\}/, {} ],
        [ 'text-input x label={{ tenant.name }}',        qr/\{\{value\}\}/, {} ],
        [ 'text-input x "X" help="At {{a}}, {{b}}"',     qr/\{\{value\}\}/, {} ],
        [ 'number-input x "X" min={{a}}',                qr/\{\{value\}\}/, {} ],
        [ 'select x [a="{{b}}"] label="X"',              qr/\{\{value\}\}/, {} ],
        [ 'select x [{{a}}] label="X"',                  qr/\{\{value\}\}/, {} ],
        [ 'text-input x "X" class={{a}}',                qr/\{\{value\}\}/, {} ],

        [ 'text-input x “X”',                            qr/straight quotes/, {} ],
        [ 'text-input x "X',                             qr/closing straight quote/, {} ],
        [ "text-input x label='Time zone'",              qr/double quotes/, {} ],
        [ "text-input x label='Name'",                   qr/double quotes/, {} ],
        [ "text-input x 'Name'",                         qr/double quotes/, {} ],
        [ "select x ['red one' blue] label=\"X\"",       qr/double quotes/, {} ],
        [ "select x [r='Red one'] label=\"X\"",          qr/double quotes/, {} ],
        [ "text-input x label='a = b'",                  qr/double quotes/, {} ],
        [ "text-input x label='say \"hi\" now'",         qr/double quotes/, {} ],

        # Characters nobody can see
        [ "text-\x{200b}input x \"X\"",                  qr/cannot be seen.*"text-input"/, {} ],
        [ "number-input x \"X\" min=5\x{feff}",          qr/cannot be seen.*"5"/ ],
        [ "checkbox x \"X\" yes\x{200b}",                qr/cannot be seen.*"yes"/ ],
        [ "select x [a b] b\x{200b} label=\"X\"",        qr/cannot be seen.*"b"/, { label => 'X', default => "b\x{200b}", choices => [ map { { value => $_, label => $_ } } qw(a b) ] } ],
        [ "text-input x la\x{200b}bel=\"X\"",            qr/cannot be seen/, {} ],
        [ "text-input x label=\"X\"\x{200b}",            qr/cannot be seen/, {} ],
        [ "select x \@zo\x{2060}nes label=\"X\"",        qr/cannot be seen/, {} ],
        )
    {
        my ( $line, $message, $known ) = @$case;
        my ($kind) = split ' ', $line;
        my $page = page_of( 'text-input first "First"', $line );
        $line = substr( $line, 0, 60 ) =~ s/(\P{ASCII})/sprintf '<%x>', ord $1/ger;
        is_deeply errors_of($page), ['3 field'], "$line is one error";
        like $page->errors->[0]{message}, $message, '... that says what to do';
        ok !exists $page->errors->[0]{lost}, '... and the field is not lost';
        is_deeply fields_of($page)->[1], { line => 3, kind => $kind, id => 'x', %{ $known // { label => 'X', $kind eq 'slider' ? ( step => 1 ) : () } } },
            '... with what is known of it';
    }

    # A field whose id cannot be told
    for my $case (
        [ 'text-input',                         qr/id after its kind/ ],
        [ 'text-input "Name"',                  qr/id after its kind/ ],
        [ 'text-input "Full name" "e.g. Ann"',  qr/id after its kind/ ],
        [ 'text-input label="Name"',            qr/id after its kind/ ],
        [ 'select [a b] label="X"',             qr/id after its kind/ ],
        [ 'text-input 1st "X"',                 qr/id after its kind/ ],
        [ 'text-input na.me "X"',               qr/id after its kind/ ],
        [ 'text-input name, "X"',               qr/id after its kind/ ],
        [ "text-input na\x{ef}ve \"X\"",        qr/id after its kind/ ],
        [ 'text-input ' . 'x' x 65 . ' "X"',    qr/id after its kind/ ],
        [ "text-input na\x{200b}me \"X\"",      qr/cannot be seen.*"name"/ ],
        [ "text-input \x{feff}name \"X\"",      qr/cannot be seen.*"name"/ ],
        [ 'text-input {{id}} "X"',              qr/\{\{value\}\}/ ],
        [ 'text-input “Name”',                  qr/straight quotes/ ],
        [ "text-input 'Name'",                  qr/double quotes/ ],
        )
    {
        my ( $line, $message ) = @$case;
        my $page = page_of( 'text-input first "First"', $line );
        $line = substr( $line, 0, 60 ) =~ s/(\P{ASCII})/sprintf '<%x>', ord $1/ger;
        is_deeply errors_of($page), ['3 field'], "$line is one error";
        like $page->errors->[0]{message}, $message, '... that says what to do';
        is_deeply [ @{ $page->errors->[0] }{qw(lost form)} ], [qw(field a)], '... and that a field of this form is lost';
        is_deeply [ map { $_->{id} } @{ fields_of($page) } ], ['first'], '... which is not in the form';
    }
    is_deeply errors_of( page_of( 'text-input ' . 'x' x 64 . ' "X"' ) ), [], 'an id may have 64 characters';

    my $twice = page_of( 'text-input x "X"', 'number-input x "Y"' );
    is_deeply errors_of($twice), ['3 field'], 'an id used twice is one error, on the second';
    like $twice->errors->[0]{message}, qr/"x"/, '... that names it';
    is_deeply [ map { $_->{kind} } @{ fields_of($twice) } ], ['text-input'], '... which is left out';

    is_deeply errors_of( page_of('text-input x "X" min=1 required=maybe default="{ {"') ), [ '2 field', '2 field' ], 'two mistakes are two errors';
};

subtest 'text in a place needs quotes' => sub {
    for my $case (

        # The line, what its message shows, and what it must not say.
        [ 'text-input First Name',                          'text-input First "Name"' ],
        [ 'text-input email Email address',                 'text-input email "Email address"' ],
        [ 'text-input email Email address required=yes',    '"Email address"' ],
        [ 'text-input x "X" e.g. Ann',                      '"e.g. Ann"' ],
        [ 'text-input n "Name" // note',                    '"// note"' ],
        [ 'textarea x "X" "" Hello there',                  '"Hello there"' ],
        [ 'text-input full name "Full name"',               'full_name' ],
        [ 'text-input full name label="Full name"',         'full_name' ],
        [ 'select size [a b] Label "Size"',                 'label="Size"' ],
        [ 'select size [a b] required label="Size"',        'required=yes' ],
        [ 'select-multi s [min max] min max label="S"',     '[min max]' ],
        [ 'select s label="S" choices=[min max] min',       'default="min"' ],
        [ 'select shirt size [a b] label="Size"',           'shirt_size' ],

        # The name of a key
        [ 'text-input email label: "Email"',                'label="Email"' ],
        [ 'text-input email label "Email"',                 'label="Email"' ],
        [ 'text-input email label Email address',           'label="Email address"' ],
        [ 'text-input n "Name" maxlength 80',               'maxlength=80' ],
        [ 'text-input n "Name" maxlength:80',               'maxlength=80' ],
        [ 'text-input x "X" required',                      'required=yes' ],
        [ 'text-input x "X" required:',                     'required=yes' ],
        [ 'text-input x "X" Required',                      'required=yes' ],
        [ 'text-input x "X" required yes',                  'required=yes' ],
        [ 'text-input x required "X"',                      'required=yes' ],
        [ 'text-input x "X" "" "" required',                'required=yes' ],
        [ 'text-input x "X" min 5',                         'does not take min' ],
        [ 'checkbox c "C" required',                        'required=yes' ],
        [ 'file-input c "C" required',                      'required=yes' ],
        [ 'select s @sizes required label="S"',             'required=yes' ],
        [ 'select s [a b] required label="S"',              'required=yes' ],
        [ 'select s choices [a b] label="S"',               'choices=[a b]' ],
        [ 'number-input a "A" min=1 max 10',                'max=10' ],

        # Values of another key
        [ 'number-input age "Age" 1 100',                   'min=1 max=100' ],
        [ 'number-input age "Age" 5',                       'min=5 or max=5 or default=5' ],
        [ 'number-input age "Age" min=1 100',               'max=100 or default=100' ],
        [ 'slider n label="N" 1 10',                        'min=1 max=10' ],
        [ 'date-input d "D" 2026-01-01 2026-12-31',         'max=2026-12-31' ],
        [ 'checkbox c label="C" yes',                       'default=yes' ],

        # A label first, or last, where the kind has no place for one
        [ 'select size "Size" [small large]',               'label="Size"' ],
        [ 'select size Size [small large]',                 'label="Size"' ],
        [ 'select size [red blue] "Size"',                  'label="Size"' ],
        [ 'select size [red blue] Shirt size',              'label="Shirt size"' ],
        [ 'select size @sizes "Size"',                      'label="Size"' ],
        [ 'select-multi size "Size" @sizes',                'label="Size"' ],
        [ 'slider n "How many" 1 10',                       'label="How many"' ],
        [ 'slider n 1 10 "How many"',                       'label="How many"' ],
        [ 'slider n min=1 max=10 "How many"',               'label="How many"' ],
        [ 'select s @cities New York label="S"',            '"New York"' ],
        [ 'select s @cities default=New York label="S"',    'default="New York"' ],

        # Only what is true
        [ 'slider n How many 1 10',                         'label="How many"' ],
        [ 'slider y 1e3 5 label="Y"',                       'Write 1e3 as 1000: a number is written out' ],
        [ 'slider y 0 1.5E+3 label="Y"',                    'Write 1.5E+3 as 1500: a number is written out' ],
        [ 'number-input y "Y" 1e3',                         'Write 1e3 as 1000: a number is written out' ],
        [ 'slider y 1e15 5 label="Y"',                      'no more than 15 digits' ],
        [ 'slider how many 1 10 label="N"',                 'how_many' ],
        [ 'number-input age Age 1 100',                     'number-input age "Age"' ],
        [ 'number-input age "Age" min=1, max=100',          'no comma after "1"' ],
        [ 'select-multi d [mon tue] mon tue label="D"',     'write [mon tue]' ],
        [ 'select s label="S" small large',                 'choices of this field must be a list' ],
        [ 'select s choices small large label="S"',         'choices=[small large]' ],
        [ 'select s [a b] [a] label="S"',                   'with no brackets' ],
        [ 'text-input x Name="Your name"',                  'does not take Name' ],
        [ 'text-input x "X" *',                             'or take it out' ],
        [ 'text-input x "X" (required)',                    'required=yes' ],
        [ 'text-input x "X" optional',                      'if it is the placeholder' ],
        )
    {
        my ( $line, $shows ) = @$case;
        my $page = page_of($line);
        is_deeply errors_of($page), ['2 field'], "$line is one error";
        like $page->errors->[0]{message}, qr/\Q$shows\E/, "... that shows $shows";
        is scalar @{ fields_of($page) }, 1, '... and the field is kept';
    }
    is_deeply errors_of( page_of('number-input a "A" min 1 max 10') ), ['2 field'], 'of two keys with no =, the first is told';

    for my $line ( 'dropdown', 'Email address:', '- (note)' ) {
        my $page = page_of($line);
        is_deeply errors_of($page), ['2 field'], "$line is one error";
        like $page->errors->[0]{message}, qr/no kind of field/, '... for the kind';
        is $page->errors->[0]{lost}, 'field', '... and a field is lost';
    }
};

# Lines filled with one piece over and over are in hostile.t.
subtest 'long lines' => sub {
    # Words that differ, so that each is a mistake of its own
    my ( undef, $errors ) = Registry::PageFormat::Form->read(
        name => 'form', rest => 'a', line => 2, text => 'text-input x "X" ' . join ' ', map {"key$_=1"} 1 .. 9_000 );
    cmp_ok scalar @$errors, '<=', 10, 'thousands of unknown keys on a line give a few messages';

    for my $line ( 'min: 5', 'a b', 'text-input x Your name', 'text-input x "X" min:' ) {
        my $page;
        cmp_ok least_cpu_time( 5, sub { $page = page_of( ($line) x 5_000 ) } ), '<', 5, "5,000 lines of $line are read in time";
        cmp_ok length( join '', map { $_->{message} } @{ $page->errors } ), '<', 50_000, '... with messages of a few words each';
    }
};

# What was typed is cut in a message, which would otherwise be as long as it.
subtest 'long words' => sub {
    my $long = 'abcdefghij' x 20;
    my $cut  = substr( $long, 0, 60 ) . "\x{2026}";
    for my $line (
        "$long x", "text-input x $long", "text-input x \"X\" \"\" \"\" \"$long\"", "text-input x \"X\" $long=1",
        "text-input x label=$long $long", "text-input x label $long", "text-input x help=1 \"X\" $long", "text-input x placeholder: $long",
        "select x $long [a]", "select x [$long $long] label=\"X\"", "select x [a] $long label=\"X\"", "select x label=\"X\" [$long]", "select x label=\"X\" \@$long",
        "select-multi x [a] $long b label=\"X\"", "number-input x \"X\" min=${long}\x{200b}", 'number-input x "X" ' . '1' x 200,
        'number-input x "X" min=' . '1' x 200 . ',', "text-input $long\x{200b} \"X\"", "text-input $long Name",
        )
    {
        my @messages = map { $_->{message} } @{ page_of($line)->errors };
        ok @messages > 0, substr( $line, 0, 40 ) =~ s/\P{ASCII}/?/gr . ' is an error';
        unlike "@messages", qr/([a-j1]){61}/, '... that quotes 60 characters at most';
    }
    like page_of("$long x")->errors->[0]{message}, qr/"\Q$cut\E"/, 'what is cut ends in three dots';
    for my $opening ( "a $long", "$long\x{200b}", "a $long \"Go\"", 'x' x 40 . ' ' . 'x' x 23 . ' "Go"', 'x' x 64 . ' Go' ) {
        unlike parse("``` form $opening\n```\n")->errors->[0]{message}, qr/[a-jx]{61}/, 'and so in the opening line';
    }
    my $id = 'x' x 64;
    unlike page_of( (qq(text-input $id "X")) x 2 )->errors->[0]{message}, qr/x{61}/, '... in a repeated field id';
    unlike parse("``` form $id\n```\n" x 2)->errors->[0]{message},        qr/x{61}/, '... and in a repeated form id';
};

subtest 'what is no mistake' => sub {
    for my $line (
        q(text-input x "Parent's name"),
        q(text-input x "'90s music" help="Say 'rock' or 'pop'"),
        qq(text-input x "Family \x{1f468}\x{200d}\x{1f469}\x{200d}\x{1f467}"),
        'select x [a="Same" b="Same"] label="X"',
        'number-input x "X" "" 5',
        'slider x 0.1 0.3 0.2 label="X"',
        'slider x "0" "10" label="X"',
        "text-input x \"X\" \"\" \"caf\x{e9}\" maxlength=4",
        'select x @zones "required" label="X"',
        'select x [min max] "min" label="X"',
        'select x [min max] min label="X"',
        'select x [Label b] Label label="X"',
        'select-multi x [min max] max label="X"',
        'text-input x "required" "label: here"',
        ( map {qq(date-input x "X" $_)} qw(2024-02-29 2000-02-29) ),
        'text-input x "{ not a value }"',
        )
    {
        is_deeply errors_of( page_of($line) ), [], $line =~ s/(\P{ASCII})/sprintf '<%x>', ord $1/ger;
    }
};

subtest 'one bad line' => sub {
    my $page = parse(<<~'PAGE');
        ``` form signup
        text-input name "Name"
        email-input email "Email

        select size [small large] medium label="Size"
        ```

        And {{Tenant}}.
        PAGE
    is_deeply errors_of($page), [ '3 field', '5 field', '8 value' ], 'the mistakes around it are still found, in line order';
    is_deeply [ map {"$_->{line} $_->{id}"} @{ fields_of($page) } ], [ '2 name', '3 email', '5 size' ], 'and all three fields are in the form';

    $page = page_of( 'text-input email "Email', 'email-input email "Email"', 'text-input 9 "X"', 'text-input email "Email' );
    is_deeply errors_of($page), [ '2 field', '3 field', '4 field', '5 field' ], 'a line that cannot be read still uses its id';
    is_deeply [ map { $_->{line} } @{ fields_of($page) } ], [2], '... and another with that id is left out';
};

subtest 'another block before this one is closed' => sub {
    for my $next ( '``` program-list', '``` form b "Go"', '~~~ program-list', '   ```` program-list', '     ``` program-list', '```.' ) {
        my $page = parse("Hi\n\n``` form a\ntext-input x \"X\"\n\n$next\nlocation main\n9 nine\n```\n\n{{Bad}}\n");
        is_deeply errors_of($page), [ '6 unclosed', '11 value' ], "$next is one error, and nothing after it in the block is";
        my $error = $page->errors->[0];
        like $error->{message}, qr/`form` that starts on line 3 is not closed/, '... that names the block above and its line';
        is $error->{lost}, 'form', '... and says that a form may be lost';
        is_deeply [ map { $_->{id} } @{ fields_of($page) } ], ['x'], '... while the form has the fields above it';
    }
    is_deeply errors_of( parse("``` form a\ntext-input 9 \"X\"\n``` form b\n```\n") ), [ '2 field', '3 unclosed' ], 'a mistake above it is still told';
    like parse("``` form a\n" . "text-input\n" x 101 . "``` form b\n```\n")->errors->[-1]{message}, qr/ 2 more /, '... and it is found after 100 fields too';
    is_deeply errors_of( page_of('text-input x "X" "" "``` form b ~~~"') ), [], 'a fence later in a line is text';
    is_deeply errors_of( page_of('text-input x "``"') ), [], '... and so are two marks';
    for my $form ( "form a\ntext-input x \"X\"", '{ "type": "form", "id": "a", "fields": [] }' ) {
        my $page = parse("```markdown-ui-widget\n$form\n\n```markdown-ui-widget\n$form\n```\n");
        is_deeply [ map { $_->{code} } @{ $page->errors } ], ['unclosed'], "the same in Markdown UI's block";
        is scalar $page->nodes('form'), 1, '... which gives its form';
    }
};

subtest 'JSON in a block for the short form' => sub {
    for my $json ( '{ "type": "form", "id": "a", "fields": [] }', "\n  {\n  \"id\": \"a\"\n}", '[{ "type": "text-input" }]' ) {
        for my $opening ( 'form a "Go"', 'form' ) {
            my $page = parse("Hi\n\n``` $opening\n$json\n```\n");
            is_deeply errors_of($page), ['3 form'], "one error, on the opening line, for $opening and $json";
            like $page->errors->[0]{message}, qr/``` markdown-ui-widget, with nothing after it/, '... that says which block takes JSON';
            is $page->errors->[0]{lost}, 'form', '... and that a form is lost';
        }
    }
    for my $json ( "\x{feff}{ \"id\": \"a\" }", "\x{200b}\n [\x{200b}{ \"id\": \"a\" }]" ) {
        like parse("``` form a\n$json\n```\n")->errors->[0]{message}, qr/``` markdown-ui-widget, with nothing after it/,
            'so does it after a character that cannot be seen';
    }
    is_deeply parse( "Hi\n\n``` form a\n{ \"type\": \"$_\" }\n```\n" )->errors,
        [ { line => 3, code => 'unsupported', message => 'Registry does not support charts, quizzes or questions.' } ],
        "$_ in JSON is refused at once, not told to move" for qw(quiz chart-line);
    is_deeply errors_of( parse("``` markdown-ui-widget\n{ \"type\": \"form\", \"id\": \"a\", \"fields\": [] }\n```\n") ), [], 'and in that block it is right';
    is_deeply errors_of( page_of($_) ), ['2 field'], "$_ is no JSON" for '{{tenant.name}}', '[red blue]';
};

subtest 'the opening line' => sub {
    for my $case (
        [ 'form location "Continue"',      'location', 'Continue' ],
        [ 'form location "Save & go"',     'location', 'Save & go' ],
        [ 'form location',                 'location', 'Continue' ],
        [ 'form location ""',              'location', 'Continue' ],
        [ 'form location " "',             'location', 'Continue' ],
        [ "form\x{a0}location\t\"Save\" ", 'location', 'Save' ],
        [ qq(form location "Parent's OK"), 'location', q(Parent's OK) ],
        )
    {
        my ( $opening, $id, $submit ) = @$case;
        for my $fence ( "``` $opening", "```$opening", "~~~~ $opening" ) {
            my ($marks) = $fence =~ /\A([`~]+)/;
            my $page = parse("$fence\ntext-input x \"X\"\n$marks\n");
            is_deeply $page->errors, [], "$fence has no error" =~ s/\x{a0}/<a0>/r;
            my ($form) = $page->nodes('form');
            is_deeply [ @$form{qw(line id submit)} ], [ 1, $id, $submit ], '... and gives its id and button';
        }
    }

    for my $case (

        # The opening line, what its message says, and the id when it can be told.
        [ 'form',                               qr/id.*form location "Continue"/ ],
        [ 'form "Continue"',                    qr/id.*form location "Continue"/ ],
        [ 'form "Save and go"',                 qr/id.*form location "Continue"/ ],
        [ 'form 1st "Go"',                      qr/id.*form location "Continue"/ ],
        [ 'form my.form "Go"',                  qr/id.*form location "Continue"/ ],
        [ "form my\x{200b}form \"Go\"",         qr/cannot be seen.*"myform"/ ],
        [ 'form a "Go" now',                    qr/only the words of its button/, 'a' ],
        [ 'form a Save',                        qr/form a "Save"/, 'a' ],
        [ 'form a Save changes',                qr/form a "Save changes"/, 'a' ],
        [ 'form Contact us',                    qr/form Contact "us"/, 'Contact' ],
        [ 'form contact us "Send"',             qr/contact_us/, 'contact' ],
        [ 'form "contact" "Send"',              qr/id.*no quotes/ ],
        [ 'form id="contact" "Send"',           qr/id.*no quotes/ ],
        [ 'form "Send" contact',                qr/id.*no quotes/ ],
        [ 'form a "Go" required=yes',           qr/only the words of its button/, 'a' ],
        [ 'form a submit="Go"',                 qr/only the words of its button/, 'a' ],
        [ 'form a Save "changes" now',          qr/a_Save/, 'a' ],
        [ 'form a submit: "Go"',                qr/only the words of its button/, 'a' ],
        [ 'form a [Go]',                        qr/only the words of its button/, 'a' ],
        [ 'form a "Join {{tenant.name}}"',      qr/\{\{value\}\}/, 'a' ],
        [ 'form a "Go" {{b}}',                  qr/\{\{value\}\}/, 'a' ],
        [ 'form {{a}} "Go"',                    qr/\{\{value\}\}/ ],
        [ 'form a "Say \"hi\""',                qr/button text cannot hold quotation marks/, 'a' ],
        [ 'form a "Say \"hi\" to us"',          qr/button text cannot hold quotation marks/, 'a' ],
        [ 'form a "Say &quot;hi&quot;"',        qr/button text cannot hold quotation marks/, 'a' ],
        [ 'form a "A 5\" pipe"',                qr/button text cannot hold quotation marks/, 'a' ],
        [ 'form a "Say \" hi \" to us"',        qr/button text cannot hold quotation marks/, 'a' ],
        [ 'form “Go”',                          qr/straight quotes/ ],
        [ 'form a “Go”',                        qr/straight quotes/, 'a' ],
        [ "form a 'Go now'",                    qr/double quotes/, 'a' ],
        [ 'form a "Go',                         qr/closing straight quote/, 'a' ],
        [ 'form a, "Go"',                       qr/id.*form location "Continue"/ ],
        )
    {
        my ( $opening, $message, $id ) = @$case;
        my $page = parse("Hi\n\n``` $opening\ntext-input x \"X\"\ntext-input 9 \"X\"\n```\n\nBye\n");
        $opening =~ s/(\P{ASCII})/sprintf '<%x>', ord $1/ge;
        is_deeply errors_of($page), [ '3 form', '5 field' ], "$opening is one error, and its fields are still checked";
        like $page->errors->[0]{message}, $message, '... that says what to do';
        is $page->errors->[0]{lost}, ( defined $id ? undef : 'form' ), '... and whether the form is lost';
        is exists $page->errors->[1]{form}, defined $id, '... and a field lost in it names the form only when it has an id';
        is_deeply [ map { $_->{id} } $page->nodes('form') ], [ $id // () ], '... which is in the page only with an id';
        is_deeply [ $page->nodes('code_block') ], [], '... and never as a code block';
    }

    my $page = parse("``` form a\n```\n\n> ``` form a \"Go\"\n> ```\n\n``` form b\n```\n");
    is_deeply errors_of($page), ['4 form'], 'an id already used on the page is one error, on the second form';
    like $page->errors->[0]{message}, qr/"a"/, '... that names it';
    is_deeply errors_of( parse("``` form a 'Go'\n```\n\n``` form a\n```\n") ), [ '1 form', '4 form' ], 'also when the first has a mistake';
};

subtest 'how many' => sub {
    for my $empty ( [], [''], [ '', "  \t", "\x{a0}", "\x{200b}", '' ] ) {
        my $page = page_of(@$empty);
        is_deeply $page->errors, [], 'a form with no fields and ' . @$empty . ' blank lines is accepted';
        is_deeply fields_of($page), [], '... and has none';
    }

    my @lines = map { ( qq(text-input f$_ "Field $_"), '' ) } 1 .. 101;
    my $page = page_of( @lines[ 0 .. 199 ] );
    is_deeply $page->errors, [], '100 fields are accepted';
    is_deeply [ map { $_->{line} } @{ fields_of($page) } ], [ map { $_ * 2 } 1 .. 100 ], '... each on its line, blank ones between them';

    $page = page_of(@lines);
    is_deeply errors_of($page), ['1 form'], '101 are one error, on the opening line';
    is $page->errors->[0]{message}, 'A form can hold 100 fields at most, so the rest of these are not read: take some out.', '... that says how many there may be';
    like $page->errors->[0]{message}, qr/not read/, '... and what happens to the rest';
    is_deeply [ @{ $page->errors->[0] }{qw(lost form)} ], [qw(field a)], '... and that a field of this form is lost, but not the form';
    is scalar @{ fields_of($page) }, 100, '... which has the first 100';
    is_deeply errors_of( page_of( @lines[ 0 .. 199 ], ('a') x 40_000 ) ), ['1 form'], 'nothing more is said of the lines after them';
    my $json = '{ "type": "form", "id": "a", "fields": [' . join( ', ', map {qq({ "type": "text-input", "id": "f$_", "label": "F" })} 1 .. 100 ) . ', 5, 5] }';
    $page = parse("```markdown-ui-widget\n$json\n```\n");
    is_deeply errors_of($page), ['1 form'], '... nor in JSON';
    is scalar @{ fields_of($page) }, 100, '... which has the first 100 too';

    my $list = join ' ', 1 .. 200;
    $page = page_of(qq(select x [$list] label="X"));
    is_deeply $page->errors, [], '200 choices are accepted';
    is scalar @{ fields_of($page)->[0]{choices} }, 200, '... and kept';
    is_deeply errors_of( page_of(qq(select x [$list 201] 300 label="X")) ), ['2 field'], '201 are one error';
};

done_testing;
