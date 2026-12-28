# ABOUTME: Checking a page against its contract: what it uses and may not, what it lacks, and which mistakes are told once.
# ABOUTME: Each page is written as a person would type it, and read through Registry::PageFormat->parse.
use 5.42.0;
use utf8;
use Test::More;
use lib qw(t/lib);
use Test::Registry::CpuTime qw(least_cpu_time);
use Registry::PageFormat;
use Registry::PageFormat::Check;
use Registry::PageFormat::Kinds qw(cut);
use Registry::PageFormat::Mistakes;

binmode $_, ':encoding(UTF-8)'
    for Test::More->builder->output, Test::More->builder->failure_output;

my %CONTRACT = (
    values     => ['tenant.name'],
    lists      => ['time_zones'],
    photos     => ['pottery-wheel'],
    forms      => { location => { required => 1, fields => { name => { required => 1 }, city => {}, zone => {} } }, contact => {} },
    components => {
        'program-list' => { options => { location => { type => 'record', required => 1 }, limit => { type => 'number' } } },
        'payment-form' => { required => 1 },
        'agreement'    => {},
    },
);

sub check ( $source, $contract = \%CONTRACT ) {
    return Registry::PageFormat::Check->check( Registry::PageFormat->parse($source), $contract );
}

sub codes ( $source, @contract ) { return [ map {"$_->{line} $_->{code}"} @{ check( $source, @contract ) } ] }

# These as text, which shows any change to what is in them. In place of a list, explain gives 1.
sub written (@things) { return join '', explain @things }

# The one message about this page.
sub message ( $source, @contract ) {
    my @errors = @{ check( $source, @contract ) };
    is scalar @errors, 1, 'one error' or diag explain \@errors;
    return $errors[0]{message};
}

my $GOOD = <<~'PAGE';
    # Welcome to {{tenant.name}}

    ![A potter's wheel](pottery-wheel)

    ``` form location "Save"
    text-input name "Name" required=yes
    select zone @time_zones label="Time zone"
    ```

    ``` program-list
    # Classes at {{tenant.name}}
    location main-hall
    ```

    ``` payment-form
    ```
    PAGE

subtest 'a page that keeps its contract' => sub {
    is_deeply check($GOOD), [], 'a page that uses one of each gives no error, though it leaves out what is optional';
    is_deeply check( '',      {} ), [], 'an empty page under an empty contract';
    is_deeply check( "Hi.\n", {} ), [], '... or one of plain words';
    is_deeply check( $GOOD . $GOOD =~ s/.*?(?=``` program-list)//sr ), [], 'a platform web component may be on a page twice';

    my $contract = { forms => { a => {} }, components => { 'program-list' => { options => { limit => { type => 'number' } } } } };
    my $before   = written($contract);
    check( "``` form a\ntext-input b \"B\"\n```\n\n``` form c\n```\n\n``` program-list\nlimit x\nsort y\n```\n", $contract );
    is written($contract), $before, 'checking does not change the contract';
};

# These are faults in the code that calls check, not in a page.
subtest 'a call that is wrong' => sub {
    my $page = Registry::PageFormat->parse('Hi');
    for my $case (
        [ 'no document',              undef, {},                                                                qr/document/ ],
        [ 'a source, not a document', 'Hi',  {},                                                                qr/document/ ],
        [ 'no contract',              $page, undef,                                                             qr/contract/ ],
        [ 'a part misspelt',          $page, { form => {} },                                                    qr/form\b/ ],
        [ 'values not in a list',     $page, { values => 'tenant.name' },                                       qr/values/ ],
        [ 'forms in a list',          $page, { forms => ['location'] },                                         qr/forms/ ],
        [ 'required misspelt',        $page, { components => { 'payment-form' => { requierd => 1 } } },         qr/requierd/ ],
        [ '... in a field',           $page, { forms => { a => { fields => { b => { requierd => 1 } } } } },    qr/requierd/ ],
        [ 'no such type',             $page, { components => { a => { options => { b => { type => 'date' } } } } },   qr/date/ ],
        [ 'choices for a number',     $page, { components => { a => { options => { b => { type => 'number', choices => ['1'] } } } } }, qr/choices/ ],
        [ 'choices with no type',     $page, { components => { a => { options => { b => { choices => ['1'] } } } } }, qr/choices/ ],
        [ 'one of nothing',           $page, { components => { a => { options => { b => { type => 'one_of' } } } } }, qr/choices/ ],

        # Of many wrong things the first by name is told, and by its name.
        [ 'options of no type',       $page, { components => { c => { options => { map { $_ => { type => 'date' } } 'a' .. 'k' } } } }, qr/The option a of c .* the type date/ ],
        [ 'options one of nothing',   $page, { components => { c => { options => { map { $_ => { type => 'one_of' } } 'a' .. 'k' } } } }, qr/The option a of c .*choices/ ],
        [ 'options with choices',     $page, { components => { c => { options => { map { $_ => { choices => [1] } } 'a' .. 'k' } } } }, qr/The option a of c .*choices/ ],
        [ 'choices in no list',       $page, { components => { c => { options => { map { $_ => { type => 'one_of', choices => 'd' } } 'a' .. 'k' } } } }, qr/choices of the option a of c / ],
        [ 'options misspelt',         $page, { components => { c => { options => { map { $_ => { tpye => 'text' } } 'a' .. 'k' } } } }, qr/The option a of c .*tpye/ ],
        [ 'fields misspelt',          $page, { forms => { c => { fields => { map { $_ => { type => 'text' } } 'a' .. 'k' } } } },       qr/The field a of c .*type/ ],
        [ 'components in no hash',    $page, { components => { map { $_ => [] } 'a' .. 'k' } },                 qr/a in the components of the contract must be a hash/ ],

        # A name that no page can use. The message gives its kind, the name, and what one may hold.
        [ 'a value named so',         $page, { values => ['tenantName'] },                                      qr/value "tenantName".*dots/ ],
        [ 'a list named so',          $page, { lists => ['time-zones'] },                                       qr/list "time-zones".*underscores/ ],
        [ '... with its @',           $page, { lists => ['@time_zones'] },                                      qr/list "\@time_zones".*underscores/ ],
        [ 'a photo named so',         $page, { photos => ['pottery_wheel'] },                                   qr/photo "pottery_wheel".*hyphens/ ],
        [ 'a form named so',          $page, { forms => { 'my form' => {} } },                                  qr/form "my form".*64/ ],
        [ 'a field named so',         $page, { forms => { a => { fields => { 'rooms[1]' => {} } } } },          qr/field "rooms\[1\]".*64/ ],
        [ 'a component named so',     $page, { components => { program_list => {} } },                          qr/platform web component "program_list".*hyphens/ ],
        [ '... as a form is',         $page, { components => { form => {} } },                                  qr/platform web component "form".*markdown-ui-widget/ ],
        [ 'an option named so',       $page, { components => { a => { options => { max_items => {} } } } },     qr/option "max_items".*hyphens/ ],
        )
    {
        my ( $what, $document, $contract, $says ) = @$case;
        ok !eval { Registry::PageFormat::Check->check( $document, $contract ); 1 }, "$what dies";
        like $@, $says, '... and says which';
        like $@, qr/\Q@{[__FILE__]}\E/, '... and where it was called';
    }
};

# The contract and the page must agree on what a name is. A name can be used when a
# page that uses it has no error and holds that name, whatever a contract says.
subtest 'a contract takes the names that a page can use, and no others' => sub {
    my %kinds = (
        value     => [ sub ($name) { return "{{$name}}" },                                  sub ($page) { return $page->nodes('value') },  'name',  sub ($name) { return { values => [$name] } } ],
        list      => [ sub ($name) { return qq(``` form a\nselect b \@$name label="B"\n```) }, sub ($page) { return map { @{ $_->{fields} } } $page->nodes('form') }, 'list', sub ($name) { return { lists => [$name] } } ],
        photo     => [ sub ($name) { return "![Clay]($name)" },                             sub ($page) { return $page->nodes('image') },  'photo', sub ($name) { return { photos => [$name] } } ],
        form      => [ sub ($name) { return "``` form $name\n```" },                        sub ($page) { return $page->nodes('form') },   'id',    sub ($name) { return { forms => { $name => {} } } } ],
        field     => [ sub ($name) { return qq(``` form a\ntext-input $name "B"\n```) },    sub ($page) { return map { @{ $_->{fields} } } $page->nodes('form') }, 'id', sub ($name) { return { forms => { a => { fields => { $name => {} } } } } } ],
        component => [ sub ($name) { return "``` $name\n```" },                             sub ($page) { return $page->nodes('component') }, 'name', sub ($name) { return { components => { $name => {} } } } ],
        option    => [ sub ($name) { return "``` a\n$name b\n```" },                        sub ($page) { return map { @{ $_->{options} } } $page->nodes('component') }, 'name', sub ($name) { return { components => { a => { options => { $name => {} } } } } } ],
    );

    # Every name of three characters or fewer from these, and some that are longer.
    my @names = ('');
    my @longer = @names;
    for ( 1 .. 3 ) {
        @longer = map { my $start = $_; map { $start . $_ } 'a', 'B', '1', '-', '_', '.', ' ', '"', "\x{e9}" } @longer;
        push @names, @longer;
    }
    push @names, qw(form forms markdown-ui-widget label time_zones time-zones @time_zones tenant.first_name a.b.c rooms[1] {{a}} a--b), "a\n", "\na", "a\x{200b}",
        map { 'a' x $_ } 63 .. 65;

    my $page = Registry::PageFormat->parse('Hi');
    for my $kind ( sort keys %kinds ) {
        my ( $page_with, $things, $key, $contract_with ) = @{ $kinds{$kind} };
        my ( %many, @differ );
        for my $name (@names) {
            my $document = Registry::PageFormat->parse( $page_with->($name) );
            my $can_use  = !@{ $document->errors } && 1 == grep { ( $_->{$key} // '' ) eq $name } $things->($document);
            my $is_taken = eval { Registry::PageFormat::Check->check( $page, $contract_with->($name) ); 1 };
            $many{ $can_use ? 'used' : 'not used' }++;
            push @differ, $name if !$can_use != !$is_taken;
        }
        is_deeply \@differ, [], "$kind: a contract and a page take the same names";
        ok $many{used} && $many{'not used'}, '... and there are names of both sorts';
    }
};

subtest 'names the contract does not list' => sub {
    my %none = ( %CONTRACT, forms => { location => $CONTRACT{forms}{location} }, components => { 'program-list' => {}, agreement => {} } );
    for my $case (

        # A page, the error with its line, what its message must name, and what it must suggest.
        [ "Hi.\n\nAt {{tenant.nam}}.",            '3 unknown_value',     '{{tenant.nam}}', '{{tenant.name}}' ],
        [ "Hi.\n\nAt {{parent.email}}.",          '3 unknown_value',     '{{parent.email}}' ],
        [ "``` agreement\n# {{tenant.nme}}\n```", '2 unknown_value',     '{{tenant.nme}}', '{{tenant.name}}' ],
        [ "Hi.\n![Clay](potery-wheel)",           '2 unknown_photo',     'potery-wheel',   'pottery-wheel' ],
        [ "Hi.\n![Clay](kiln)",                   '2 unknown_photo',     'kiln' ],
        [ "Hi.\n\n``` programs-list\n```",        '3 unknown_component', 'programs-list',  'program-list' ],
        [ "Hi.\n\n``` map\n```",                  '3 unknown_component', 'map' ],
        [ "``` forms\n```",                       '1 unknown_component', 'forms',          'form' ],
        )
    {
        my ( $page, $error, $name, $near ) = @$case;
        my %contract = ( %none, forms => {} );
        is_deeply codes( $page, \%contract ), [$error], "$name is an error on its line";
        my $message = message( $page, \%contract );
        like $message, qr/\Q`$name`\E/, '... that names it';
        defined $near ? like $message, qr/Did you mean `\Q$near\E`\?\z/, "... and suggests $near" : unlike $message, qr/Did you mean/, '... and suggests nothing';
    }

    # In a form that holds the name it must have.
    my $form = sub (@lines) { return join "\n", '``` form location', 'text-input name "Name"', @lines, '```', '' };
    for my $case (
        [ 'text-input citty "City"',            '3 unknown_field', 'citty',       'city' ],
        [ 'text-input age "Age"',               '3 unknown_field', 'age' ],
        [ 'select zone @time_zone label="A"',   '3 unknown_list',  '@time_zone',  '@time_zones' ],
        [ 'select zone @countries label="A"',   '3 unknown_list',  '@countries' ],
        )
    {
        my ( $line, $error, $name, $near ) = @$case;
        is_deeply codes( $form->($line) ), [ '1 missing_component', $error ], "$name is an error on its line";
        my $message = message( $form->($line), \%none );
        like $message, qr/\Q`$name`\E/, '... that names it';
        defined $near ? like $message, qr/Did you mean `\Q$near\E`\?\z/, "... and suggests $near" : unlike $message, qr/Did you mean/, '... and suggests nothing';
    }
    is message( $form->('text-input citty "City"'), \%none ),
        'This step does not read `citty`, so the answer would be lost. Did you mean `city`?', 'the answer to a field that is not read would be lost';
    unlike message( $form->( 'text-input city "City"', 'text-input citty "City"' ), \%none ), qr/Did you mean/,
        'a name that the form already has is not suggested, because it would be there twice';

    my $json = <<~'PAGE';
        ``` markdown-ui-widget
        { "type": "form", "id": "location", "fields": [
          { "type": "text-input", "id": "name", "label": "Name" },
          { "type": "text-input", "id": "citty", "label": "City" } ] }
        ```
        PAGE
    like message( $json, \%none ), qr/`citty`.*`city`/, 'the same in JSON';

    my %forms = ( forms => { location => {}, contact => {} } );
    is_deeply codes( "Hi.\n\n``` form contct\ntext-input a \"A\"\nselect b \@nope label=\"B\"\ntext-input c \"C\"\n```\n", \%forms ), ['3 unknown_form'],
        'an unknown form is one error, whatever it holds';
    like message( "``` form contct\n```\n", \%forms ), qr/`contct`.*Did you mean `contact`\?/, '... that names it and the one meant';
    unlike message( "``` form survey\n```\n", \%forms ), qr/Did you mean/, '... or suggests nothing';
    is_deeply codes("``` form contact\n```\n\n``` form contct\n```\n\n" . $GOOD), ['4 unknown_form'], 'a form beside the one it is like';
    unlike message( "``` form contact\n```\n\n``` form contct\n```\n", \%forms ), qr/Did you mean/, '... is not told to take its id';

    is_deeply codes( "``` nope-list\n# At {{x.y}}\nlocation {{x.z}}\n```\n", {} ), [ '1 unknown_component', '2 unknown_value', '3 unknown_value' ],
        'the options of an unknown component are no errors, but the values in it are';

    is_deeply codes( $GOOD, {} ),
        [ '1 unknown_value', '3 unknown_photo', '5 unknown_form', '10 unknown_component', '11 unknown_value', '15 unknown_component' ],
        'an empty contract allows nothing';

    my ($ranged) = grep { $_->{code} eq 'unknown_value' } @{ check( "Hi {{x}}\nthere\n===\n\n[a]: /b\nHi {{y}} `a\nb`\n", {} ) };
    is $ranged->{line}, 1, 'a value has its line';
    my ($node) = Registry::PageFormat->parse("Hi `a\nb` {{x}}\n")->nodes('value');
    ok $node->{to}, 'when only a range is known';
    my ($error) = @{ check( "Hi `a\nb` {{x}}\n", {} ) };
    is_deeply [ @$error{qw(line to)} ], [ @$node{qw(line to)} ], '... the error has the same one';
};

subtest 'what is missing' => sub {
    my %forms = ( forms => { a => { fields => { x => { required => 1 }, y => {} } }, b => { fields => { x => {} } } } );
    my $two = "Hi.\n\n``` form a\ntext-input y \"Y\"\n```\n\n``` form b\ntext-input x \"X\"\n```\n";
    is_deeply codes( "Hi.\n\n``` form a\ntext-input y \"Y\"\n```\n", \%forms ), ['3 missing_field'], 'a required field left out is an error on the line of its form';
    is_deeply codes( $two, \%forms ), ['3 missing_field'], '... also when it is in another form';
    like message( $two, \%forms ), qr/`a`.*`x`/, '... that names both';
    is_deeply codes( "Hi.\n", \%forms ), [], '... and no error when its form is not there';

    my %all = ( forms => { a => { required => 1 } }, components => { 'payment-form' => { required => 1 }, agreement => {} } );
    is_deeply codes( "Hi.\n\nThere.\n", \%all ), [ '1 missing_form', '1 missing_component' ], 'a required form with no fields, and a required component';
    is_deeply codes( '',                \%all ), [ '1 missing_form', '1 missing_component' ], '... also on an empty page';
    my ( $form, $component ) = map { $_->{message} } @{ check( 'Hi', \%all ) };
    like $form,      qr/` ``` form a`/,       '... with how to write the form';
    like $component, qr/` ``` payment-form`/, '... and the component';
    is_deeply codes( "``` form a\n```\n\n``` payment-form\n```\n", \%all ), [], '... and as they say is right';
};

subtest 'one mistake, one error' => sub {
    my %contract = (
        forms      => { a => { required => 1, fields => { x => { required => 1 } } } },
        components => { 'program-list' => { required => 1, options => { location => { type => 'record', required => 1 } } } },
    );
    my $form      = "``` form a\ntext-input x \"X\"\n```\n\n";
    my $component = "``` program-list\nlocation main-hall\n```\n\n";
    is_deeply codes( $form . $component, \%contract ), [], 'nothing is missing';

    for my $case (
        [ 'a required field with a bad key',     $component . "``` form a\ntext-input x \"X\" size=3\n```\n",      ['6 field'] ],
        [ '... whose quote is not closed',       $component . "``` form a\ntext-input x \"X\n```\n",               ['6 field'] ],
        [ '... whose id cannot be told',         $component . "``` form a\ntext-input \"X\"\n```\n",               ['6 field'] ],
        [ '... of a kind there is not',          $component . "``` form a\ntxt-input x \"X\"\n```\n",              ['6 field'] ],
        [ 'a required form with no id',          $component . "``` form\ntext-input x \"X\"\n```\n",               ['5 form'] ],
        [ '... whose id cannot be one',          $component . "``` form {{a}}\n```\n",                             ['5 form'] ],
        [ '... in JSON that cannot be read',     $component . "``` markdown-ui-widget\n{ \"id\": \"a\"\n```\n",    undef ],
        [ '... never closed',                    $component . "``` form a\ntext-input x \"X\"\n",                  ['5 unclosed'] ],
        [ 'a required component never closed',   $form . "``` program-list\nlocation main-hall\n",                 ['5 unclosed'] ],
        [ '... whose name has a capital',        $form . "``` Program-list\nlocation main-hall\n```\n",            ['5 component'] ],
        [ '... whose name has a space',          $form . "``` program list\nlocation main-hall\n```\n",            ['5 component'] ],
        [ '... with an option beside its name',  $form . "``` program-list location main-hall\n```\n",             ['5 component'] ],
        [ '... with an option that has no value', $form . "``` program-list\nlocation\n```\n",                     ['6 component'] ],
        [ '... with a colon after an option',    $form . "``` program-list\nlocation: Main Hall\n```\n",           ['6 component'] ],
        [ '... with an option in curly quotes',  $form . "``` program-list\nlocation “main hall”\n```\n",          ['6 component'] ],
        [ '... with an option that cannot be read', $form . "``` program-list\n- location main-hall\n```\n",       ['6 component'] ],
        [ '... with a wrong value in an option', $form . "``` program-list\nlocation {{Main}}\n```\n",             ['6 value'] ],
        )
    {
        my ( $what, $page, $errors ) = @$case;
        my $own = [ map {"$_->{line} $_->{code}"} @{ Registry::PageFormat->parse($page)->errors } ];
        is_deeply $own, $errors, "$what is an error of the page" if $errors;
        is_deeply codes( $page, \%contract ), $own, "$what is told once";
    }

    for my $line ( 'Open for registration', 'Locaton main-hall', 'colour: red', 'colour {{Red}}' ) {
        my @own = $line =~ /Locaton/ ? () : ('1 option');
        is_deeply codes( "``` program-list\n$line\n```\n", { components => { 'program-list' => $contract{components}{'program-list'} } } ),
            [ @own, $line =~ /\{/ ? '2 value' : '2 component' ], "$line is told once, whether or not there is such an option";
    }

    # A block that swallows the next one: what it lacks may be further down in it.
    my $open_form      = "``` form a\ntext-input x \"X\"\n";
    my $open_component = "``` program-list\nlocation main-hall\n";
    is_deeply codes( "$open_form\n$component", \%contract ), ['4 unclosed'], 'a form not closed before a component is told once';
    is_deeply codes( "$open_component\n$form", \%contract ), ['4 unclosed'], '... and a component not closed before a form';
    is_deeply codes( "``` form a\n\n$component", \%contract ), ['3 unclosed'], '... also when a field';
    is_deeply codes( "``` program-list\n\n$form", \%contract ), ['3 unclosed'], '... or an option may be missing';
    is_deeply codes( "``` form a\n```\n\n``` program-list\n\n$form", \%contract ), [ '1 missing_field', '6 unclosed' ], '... but not in another block';

    is_deeply codes( "```\ncode\n\n$form$component", \%contract ), ['4 unclosed'], '... nor what a block with no name may hold';

    # What stands after a name of one word may be an option, and not the rest of the name.
    my %agreement = ( components => { agreement => { required => 1, options => { text => {} } } } );
    is_deeply codes( "``` agreement main\ntxt Hi\n```\n", \%agreement ), [ '1 component', '2 option' ], 'a word after a listed name is not taken for part of it';
    is_deeply codes( "``` nothing main\n```\n", \%agreement ), [ '1 component', '1 unknown_component', '1 missing_component' ], '... unless no such name is listed';

    my %two = ( components => { 'program-list' => {}, 'payment-form' => { required => 1 } }, forms => { a => {}, b => { required => 1 } } );
    is_deeply codes( "Hi.\n\n``` program-list\nSort:\n```\n\n``` form b\n```\n", \%two ), [ '1 missing_component', '4 component' ],
        'a wrong option in one component does not hide that another is missing';
    is_deeply codes( "Hi.\n\n``` payment-form\n```\n\n``` form a \"Go\" extra\n```\n", \%two ), [ '1 missing_form', '6 form' ],
        '... nor a mistake in one form that another is';
    is_deeply codes( "``` form a\ntext-input\n```\n\n``` form b\n```\n", { forms => { a => {}, b => { fields => { x => { required => 1 } } } } } ),
        [ '2 field', '5 missing_field' ], '... nor a field that is lost in one form that another lacks one';
    is_deeply codes( "``` program-list\n- sort\n```\n\n``` program-list\n```\n", { components => { 'program-list' => $contract{components}{'program-list'} } } ),
        [ '2 component', '5 option' ], '... nor an option that cannot be read that another component lacks one';
    is_deeply codes( "``` program-list\nsort: day\n```\n", { components => { 'program-list' => { options => { sort => {}, location => { required => 1 } } } } } ),
        [ '1 option', '2 component' ], '... nor a mistake in one option that another is missing';
    is_deeply codes( "``` program-list\n```\n\n``` program-list\n- sort\n```\n", { components => { 'program-list' => $contract{components}{'program-list'} } } ),
        [ '1 option', '5 component' ], '... nor an option that cannot be read that an earlier component lacks one';
    is_deeply codes( join( "\n", '``` form a', ( map {"text-input f$_ \"F\""} 1 .. 100 ), 'text-input x "X"', '```', '' ),
        { forms => { a => { fields => { ( map { +"f$_" => {} } 1 .. 100 ), x => { required => 1 } } } } } ), ['1 form'],
        'a field past the 100th was not read, so it is not missing';
    is_deeply codes( "``` form\n```\n", \%two ), ['1 form'], 'a lost form may hold what follows it, so no component is missing either';
    is_deeply codes( "``` program-list\n\n``` form b\n", \%two ), ['1 unclosed'], 'nor a form when a component is never closed';
    is_deeply codes( "``` Payment-form\n```\n", \%two ), ['1 component'], '... or has a name that cannot be read';
    is_deeply codes( "```` form b\n\n``` payment-form\n```\n", \%two ), ['1 unclosed'], '... as when it is never closed';

    is_deeply codes( $form . $component . 'x' x 102_400, \%contract ), ['1 too_long'], 'a page that is too long';
    is_deeply codes( '> ' x 21 . "Hi\n\n``` form a\n```\n\n``` program-list\n```\n", \%contract ), ['1 too_deep'],
        '... or nested too deeply is not told of anything missing, because part of it was not read';
};

subtest 'a kind of field there is not' => sub {
    my %contract = ( forms => { a => { fields => { name => { required => 1 }, city => {} } } } );
    for my $line ( 'text input name "Name"', 'chart-line sales', 'Please fill this in' ) {
        my $page = "``` form a\n$line\n```\n";
        my @own  = map {"$_->{line} $_->{code}"} @{ Registry::PageFormat->parse($page)->errors };
        is scalar @own, 1, "$line is one error of the page";
        is_deeply codes( $page, \%contract ), \@own, '... and is told once, because its id is a guess';
    }
    is_deeply codes( "``` form a\ntext input name \"Name\"\ntext-input age \"Age\"\n```\n", \%contract ), [ '2 field', '3 unknown_field' ],
        'it does not hide a field that is not read';
    is_deeply codes( "``` form a\ntext input name \"Name\"\n```\n\n``` form b\n```\n", { forms => { %{ $contract{forms} }, b => $contract{forms}{a} } } ),
        [ '2 field', '5 missing_field' ], '... nor that another form lacks one';
};

# Each of these breaks two rules with one slip.
subtest 'a name typed wrongly is not also missing' => sub {
    my %needs    = ( required => 1 );
    my %contract = (
        forms      => { location => { %needs, fields => { phone1 => {}, phone2 => {%needs} } } },
        components => { 'program-list' => { %needs, options => { location => {%needs}, sort => {} } } },
    );
    my $form      = "``` form location\ntext-input phone2 \"P\"\n```\n\n";
    my $component = "``` program-list\nlocation main\n```\n\n";
    is_deeply codes( $form . $component, \%contract ), [], 'nothing is wrong';
    for my $case (
        [ 'a field',     'phone2',       'phonee2',       '2 unknown_field' ],
        [ 'an option',   "\nlocation ",  "\nlocaton ",    '6 option' ],
        [ 'a form',      'form location', 'form locaton', '1 unknown_form' ],
        [ 'a component', 'program-list', 'programs-list', '5 unknown_component' ],
        )
    {
        my ( $what, $right, $wrong, $error ) = @$case;
        my $page = $form . $component =~ s/\Q$right\E/$wrong/r;
        $page = $form =~ s/\Q$right\E/$wrong/r . $component if $page eq $form . $component;
        is_deeply codes( $page, \%contract ), [$error], "$what is one error";
        my ($near) = message( $page, \%contract ) =~ /Did you mean `(.*)`\?/;
        is_deeply codes( $page =~ s/\Q@{[ trim($wrong) =~ s{^form }{}r ]}\E/$near/r, \%contract ), [], '... and what it suggests is right';
    }

    my $two = sub (@ids) { return join( "\n", '``` form location', ( map {"text-input $_ \"P\""} @ids ), '```', '' ) . "\n$component" };
    like message( $two->(qw(phone1 phone)), \%contract ), qr/Did you mean `phone2`\?/, 'the name suggested is one that is not there yet';
    is_deeply codes( $two->(qw(phone2 phone)), \%contract ), ['3 unknown_field'], '... though it need not be required';
    is_deeply codes( $two->(qw(age)), \%contract ), [ '1 missing_field', '2 unknown_field' ], 'a name that is like none leaves the one that is missing';
    is_deeply codes( "``` form a\ntext-input phone \"P\"\n```\n\n``` form b\n```\n", { forms => { map { $_ => $contract{forms}{location} } qw(a b) } } ),
        [ '2 unknown_field', '5 missing_field' ], '... nor one that another form lacks';

    # Of names as near as each other, the one meant is the one that is missing.
    for my $case (
        [ 'a field',              "``` form location\ntext-input phone \"P\"\n```\n\n$component",                                  '2 unknown_field',     'phone2' ],
        [ 'an option',            "``` a\nlimitz 5\n```\n",   { components => { a => { options => { limita => {}, limitb => {%needs} } } } }, '2 option',            'limitb' ],
        [ 'a form',               "``` form areaz\n```\n",     { forms => { areaa => {}, areab => {%needs} } },                 '1 unknown_form',      'areab' ],
        [ 'a component',          "``` areaz\n```\n",          { components => { areaa => {}, areab => {%needs} } },            '1 unknown_component', 'areab' ],
        [ '... unless it is there', "``` areaz\n```\n\n``` areab\n```\n", { components => { areaa => {}, areab => {%needs} } }, '1 unknown_component', 'areaa' ],
        )
    {
        my ( $what, $page, $may, $error, $near ) = ref $case->[2] ? @$case : ( @$case[ 0, 1 ], \%contract, @$case[ 2, 3 ] );
        is_deeply codes( $page, $may ), [$error], "$what like two names is one error";
        like message( $page, $may ), qr/Did you mean `$near`\?/, "... and suggests $near";
    }

    # The name of a list is no field, though it may be spelt as one.
    my %same = ( lists => ['city'], forms => { a => { fields => { city => {%needs}, zone => {} } } } );
    is_deeply codes( "``` form a\nselect zone \@citty label=\"Z\"\n```\n", \%same ), [ '1 missing_field', '2 unknown_list' ],
        'the name of a list typed wrongly does not hide a field that is missing';
};

subtest 'the name suggested' => sub {
    for my $values ( [qw(cite city cits)], [qw(cits city cite)] ) {
        like message( '{{citx}}', { values => $values } ), qr/`\{\{cite\}\}`\?/, 'a tie gives the same name, in whatever order the contract holds them';
    }
    unlike message( '{{q}}', { values => ['x'] } ), qr/Did you mean/, 'a name is not suggested when every letter would change';
};

subtest 'options' => sub {
    my %options = (
        note     => { type => 'text' },
        limit    => { type => 'number' },
        full     => { type => 'yes_no' },
        sort     => { type => 'one_of', choices => [qw(name date price)] },
        location => { type => 'record' },
    );
    my $page = sub (@lines) { return join "\n", 'Hi.', '', '``` program-list', @lines, '```', '' };
    my $with = sub (%more) { return { values => ['tenant.name'], components => { 'program-list' => { options => { %options, %more } } } } };

    for my $line (
        'note Anything: *at* all, "even" 1', 'note Hi {{tenant.name}}', 'limit 5', 'limit "5"', 'limit -0.5', 'limit 1234567890.12345', 'full yes', 'full no',
        'sort date', 'location main-hall', 'location 2nd_hall', 'location Main Hall', 'location -main', "location st._mary's_hall",
        "location caf\x{e9}", 'location the_"big"_hall', "location main\x{200b}-hall", 'location x', 'location ' . 'x' x 200, 'location ' . "\x{e9}" x 200,
        )
    {
        is_deeply check( $page->($line), $with->() ), [], cut($line) =~ s/\P{ASCII}/?/gr . ' is right';
    }
    for my $case (
        [ 'limit five',              qr/`limit`.*number.*such as 5/ ],
        [ 'limit 1,000',             qr/`limit`.*number/ ],
        [ 'limit 1234567890.123456', qr/`limit`.*no more than 15 digits/ ],
        [ 'limit .5',                qr/`limit`.*number/ ],
        [ 'limit +5',                qr/`limit`.*number/ ],
        [ "limit 5\x{200b}",         qr/cannot be seen: delete "5"/ ],
        [ "limit \x{665}",           qr/`limit`.*number/ ],
        [ 'full true',               qr/`full`.*yes or no/ ],
        [ 'full Yes',                qr/`full`.*yes or no, in small letters/ ],
        [ 'sort dat',                qr/`sort`.*Did you mean `date`\?/ ],
        [ 'sort Price',              qr/`sort`.*Did you mean `price`\?/ ],
        [ 'sort popularity',         qr/`sort`.*one of `name`, `date`, `price`/ ],
        [ 'location ' . 'x' x 201,   qr/`location`.*the short name of a record, of no more than 200 characters, as in main-hall\.\z/ ],
        [ "location main\x{2028}hall", qr/`location`.*the short name of a record/ ],
        [ 'location ' . "\x{200b}" . 'x' x 200, qr/cannot be seen: delete "x{60}\x{2026}" and type it again/ ],
        [ 'limit {{tenant.name}}',   qr/`limit`.*number.*cannot hold a \{\{value\}\}/ ],
        [ 'full {{tenant.name}}',    qr/`full`.*cannot hold a \{\{value\}\}/ ],
        [ 'sort {{tenant.name}}',    qr/`sort`.*cannot hold a \{\{value\}\}/ ],
        [ 'location {{tenant.name}}', qr/`location`.*cannot hold a \{\{value\}\}/ ],
        [ 'locatoin main',           qr/`program-list`.*`locatoin`.*Did you mean `location`\?/ ],
        [ 'colour red',              qr/`program-list`.*`colour`: take it out/ ],
        )
    {
        my ( $line, $says ) = @$case;
        my $shown = cut($line) =~ s/\P{ASCII}/?/gr;
        is_deeply codes( $page->($line), $with->() ), ['4 option'], "$shown is one error, on its line";
        like message( $page->($line), $with->() ), $says, '... that says what to do';
    }
    unlike message( $page->( 'location main', 'locatoin main' ), $with->() ), qr/Did you mean/, 'an option that is there is not suggested';

    for my $case (
        [ { type => 'record' },                              'main-hall' ],
        [ { type => 'number' },                              '5' ],
        [ { type => 'yes_no' },                              'yes' ],
        [ { type => 'text' },                                'Welcome' ],
        [ {},                                                'Welcome' ],
        [ { type => 'one_of', choices => [qw(week month)] }, 'week' ],
        )
    {
        my ( $option, $value ) = @$case;
        my $needs = $with->( needed => { %$option, required => 1 } );
        is_deeply codes( $page->('limit 5'), $needs ), ['3 option'], 'a required option left out is an error on the line of its component';
        like message( $page->('limit 5'), $needs ), qr/`program-list`.*`needed`.*`needed \Q$value\E`/, '... that shows how to write it';
        is_deeply check( $page->("needed $value"), $needs ), [], '... and what it shows is right';
    }

    my $many = $with->( sort => { type => 'one_of', choices => [ map {"choice-$_"} 1 .. 2000 ] } );
    cmp_ok length message( $page->('sort popularity'), $many ), '<', 400, 'a message does not list 2,000 choices';
};

subtest 'HTML for a known component' => sub {
    my $page     = Registry::PageFormat->parse("<Program-list>\n\n<b>Hi</b>\n");
    my $contract = { components => { 'program-list' => {} } };
    my ( $known, $other ) = map { $_->{message} } @{ $page->errors };
    my $before = written( $page->tree, $page->errors );
    like $before, qr/program-list/, 'the page is there to compare';
    is_deeply [ map { $_->{message} } @{ Registry::PageFormat::Check->check( $page, $contract ) } ],
        [ "$known Write it as a block that starts with ` ``` program-list`.", $other ], 'a tag named as a component says how to write it, and another does not';
    is written( $page->tree, $page->errors ), $before, 'the page does not change';
    is message( '<program-list>', {} ), $known, 'a component the contract does not list is not offered';
    %$_ = () for @{ Registry::PageFormat::Check->check( $page, $contract ) };
    is written( $page->tree, $page->errors ), $before, '... nor when the errors given are changed';
};

subtest 'a page of nothing but mistakes' => sub {
    my $errors = check( "<b>\n\n{{x}}\n\n" x 75, {} );
    is scalar @$errors, 101, '150 mistakes give the first 100 and one more';
    is_deeply [ map { $_->{line} } @$errors[ 0 .. 99 ] ], [ map { 2 * $_ + 1 } 0 .. 99 ], '... in line order, whoever found them';
    is_deeply [ @{ $errors->[100] }{qw(line code)} ], [ 201, 'too_many' ], '... which has the line of the first left out';
    is_deeply [ map { $_->{code} } @{ check( "{{x}}\n\n" x 100, {} ) } ], [ ('unknown_value') x 100 ], 'exactly 100 are all told';
    is scalar @{ check( "{{x}}\n\n" x 101, {} ) }, 101, 'and 101 give one that says there are more';

    my $more = sub ( $source, $contract ) {
        my $errors = check( $source, $contract );
        is_deeply [ grep { $errors->[$_]{code} eq 'too_many' } keys @$errors ], [100], 'only the last says that there are more';
        return $errors->[-1]{message} =~ /has ([0-9]+) more/ ? $1 : undef;
    };
    is $more->( "<b>\n\n{{x}}\n\n" x 75, {} ), 50, '... and how many, whoever found them';
    is $more->( "<b>\n\n{{x}}\n\n" x 1_000, {} ), 1_900, '... also when the page alone has too many';
    is $more->( "{{x}}\n\n" x 500 . "<b>\n\n" x 300, {} ), 700, '... which stand after those told';

    my %needs = map { +"n$_" => { required => 1 } } 1 .. 3_000;
    is $more->( join( '', map {"``` form f$_\ntext-input n1 \"A\"\ntext-input nn2 \"A\"\ntext-input q \"A\"\n```\n"} 1 .. 4 ), { forms => { map { +"f$_" => { fields => \%needs } } 1 .. 4 } } ),
        4 * ( 2_998 + 2 ) - 100, '... with the names that are missing, but not one typed wrongly';

    # What is left out still counts for what is missing.
    my $many = "<b>\n\n" x 300;
    my %all  = ( forms => { a => { required => 1, fields => { x => { required => 1 } } } }, components => { b => { required => 1, options => { c => { required => 1 } } } } );
    my $form = "``` form a\ntext-input x \"X\"\n```\n";
    for my $case (
        [ 'a form never closed',                "``` form a\n" ],
        [ 'an option on a line with a mistake', "$form``` b\nc 1\nOpen up\n```\n" ],
        [ 'an option that cannot be read',      "$form``` b\n- c\n```\n" ],
        [ 'a field that cannot be read',        "``` form a\ntext-input\n```\n``` b\nc 1\n```\n" ],
        )
    {
        my ( $what, $end ) = @$case;
        my $errors = check( $many . $end, \%all );
        is_deeply [ $errors->[0]{code}, $errors->[-1]{message} =~ /([0-9]+) more/ ], [ 'html', 201 ], "$what past the 100th mistake is one more, and nothing is missing";
    }
    is_deeply [ map {"$_->{line} $_->{code}"} ( @{ check( "``` form a\n```\n\n" x 60, { forms => { a => { fields => { map { $_ => { required => 1 } } qw(x y) } } } } ) } )[ 0, 1, 2, 3 ] ],
        [ '1 missing_field', '1 missing_field', '4 form', '4 missing_field' ], 'the document\'s own come first on a line';
};

subtest 'advice about photos fits what the page may use' => sub {
    my $not_yet = 'Photos cannot be used yet: leave them out.';
    my $holds   = 'the name of one of your photos in small letters, digits and single hyphens.';
    my $write = 'This line is not shown: it only gives an address to the words in brackets where they stand on this page, and this is no name of a photo.'
        . ' Write it as a: /vase.png to show it, with a blank line between such lines, or';
    for my $case (
        [
            '![Kids](kiln)',
            $not_yet,
            'There is no photo called `kiln`: use the name of one of your photos, or take it out.',
        ],
        [
            '![](kiln)',
            $not_yet,
            "Write a photo as ![What it shows](photo-name): it needs a description, and $holds",
        ],
        [ "![b][a]\n\n[a]: /vase.png", $not_yet, "$write write $holds" ],
        [
            '![Kids](/kiln.jpg)', $not_yet, "Write a photo as ![What it shows](photo-name): it needs a description, and $holds",
        ],
        [
            '![a [b](/c)](pottery-wheel)', $not_yet, 'The description of a photo holds only words: take this link out of it, and put it before or after the photo.',
        ],
        [
            '![Kids](my kiln.jpg)', $not_yet,
            'This would show as it is typed, because an address cannot hold a space, a bracket or a quotation mark: correct the address, or put a space between ] and ( when no link is meant.',
        ],
        [ '<img src="kiln.jpg">', $not_yet, 'A page cannot hold HTML: take it out, and write what you need in Markdown.' ],
        )
    {
        my ( $page, $without, $with ) = @$case;
        is_deeply [ map { $_->{message} } @{ check( $page, {} ) } ], [$without], "$page, where no photo can be";
        is_deeply [ map { $_->{message} } @{ check( $page, { photos => [] } ) } ], [$without], '... also when the list is empty';
        is_deeply [ map { $_->{message} } @{ check( $page, { photos => ['pottery-wheel'] } ) } ], [$with], '... and where there are some';
        is_deeply [ map { sort keys %$_ } @{ check( $page, {} ) } ], [grep { $_ ne 'tag' || $page =~ /</ } qw( code line message tag )], '... with nothing else in the error';
    }
};

subtest 'the same words are told once for a line' => sub {
    my sub told ($page) { return [ map {"$_->{line} $_->{message}"} @{ check( $page, { components => { 'program-list' => {} } } ) } ] }
    my $html  = 'A page cannot hold HTML: take it out, and write what you need in Markdown.';
    my $photo = 'Photos cannot be used yet: leave them out.';
    is_deeply told('<b>Sale!</b> <center>Now</center>'), ["1 $html"], 'two tags';
    is_deeply told("Buy <b>it</b>\n<i>now</i>"), [ "1 $html", "2 $html" ], '... but each line';
    is_deeply told('<b>a</b> <program-list>'), [ "1 $html", "1 $html Write it as a block that starts with ` ``` program-list`." ], '... and other words';
    is_deeply told($_), ["1 $photo"], "photos: $_" for '![a](b) ![](c.jpg) <img src="d">', '![a **b** c](my d.jpg)', '![**a** *b*](my d.jpg)';
    unlike told('![a **b**] and [c](d e)')->[0], qr/Photos/, 'and a link after one that is none';
};

subtest 'a block whose end lost a mark' => sub {
    my %may = ( components => { 'program-list' => {}, 'family-home' => {} }, forms => { a => { fields => { x => { required => 1 } } } } );
    my sub told ($page) { return [ map {"$_->{line} $_->{code}: $_->{message}"} @{ check( $page, \%may ) } ] }
    my sub short ( $line, $name, $from ) {
        return "$line unclosed: The block `$name` that starts on line $from has no end, because this line has too few marks: write as many as the block starts with, such as ```.";
    }
    is_deeply told("``` family-home\n``\n\n``` program-list\n```\n"), [ short( 2, 'family-home', 1 ) ], 'before the next block, it is the one mistake';
    is_deeply told("``` family-home\n```\n\n``` program-list\n`\n\nWords\n"), [ short( 5, 'program-list', 4 ) ], 'and in the last block';
    is_deeply told("``` form a\ntext-input x \"X\"\n``\n\n``` program-list\n```\n"), [ short( 3, 'form', 1 ) ], 'and in a form';
    is_deeply told("~~~ family-home\n~\n\n~~~ program-list\n~~~\n"), [ short( 2, 'family-home', 1 ) ], 'with the other marks';
    is_deeply [ map {/\A(\d+ \w+)/} @{ told("``` family-home\n\n``` program-list\n```\n") } ], ['3 unclosed'], 'one that is lost whole is told as before';
};

# Each platform web component costs time at every visit. A page may use a block of any name for that.
subtest 'twenty platform web components at most' => sub {
    my %may   = ( components => { 'program-list' => {} }, forms => { map { +"f$_" => {} } 1 .. 21 } );
    my $list  = "``` program-list\n```\n";
    my $words = sub ($many) { return "A page may hold 20 ready-made parts (platform web components), and this one has $many: take some out." };
    is_deeply codes( $list x 20, \%may ), [], 'twenty are right';
    is_deeply codes( $list x 21, \%may ), ['41 too_many_components'], 'twenty-one are an error, on the line of the last';
    is message( $list x 21, \%may ), $words->(21), '... which says how many there are';
    is_deeply codes( "Hi.\n\n" . $list x 19 . "> - ``` program-list\n>   ```\n\n$list$list", \%may ), ['44 too_many_components'], '... wherever they stand';
    is_deeply codes( $list x 30, \%may ), ['41 too_many_components'], 'more give one error too, on the line of the 21st';

    is_deeply codes( "``` nope\n```\n" x 21, \%may ), [ ( map { ( 2 * $_ + 1 ) . ' unknown_component' } 0 .. 19 ), '41 too_many_components', '41 unknown_component' ],
        'names that are not known count, and are told as before';
    is_deeply codes( join( '', map {"``` form f$_\n```\n"} 1 .. 21 ) . $list x 20, \%may ), [], 'forms do not count';

    my $errors;
    my $page = Registry::PageFormat->parse( $list x 2_300 );
    my $time = least_cpu_time( 2, sub { $errors = Registry::PageFormat::Check->check( $page, \%may ) } );
    is_deeply [ map { @$_{qw(line message)} } @$errors ], [ 41, $words->(2300) ], 'a page of 2,300 is refused, in one message';
    cmp_ok $time, '<', 2, '... in under 2 seconds';
};

# An admin may not know what a platform web component is.
subtest 'a ready-made part is called so' => sub {
    my %may = ( components => { 'program-list' => { required => 1, options => { needed => { required => 1 } } } } );
    my %page = (
        'its name'                => "``` Program-list\n```\n",
        'its opening line'        => "``` program list\nneeded a\n```\n",
        'a second heading'        => "``` program-list\n# One\n# Two\nneeded a\n```\n",
        'one not known'           => "``` map\n```\n",
        'an option not known'     => "``` program-list\nneeded a\ncolour red\n```\n",
        'an option that it needs' => "``` program-list\n```\n",
        'one that is missing'     => "Hi.\n",
        'too many'                => "``` program-list\nneeded a\n```\n" x 21,
    );
    for my $what ( sort keys %page ) {
        my ($message) = map { $_->{message} } @{ check( $page{$what}, \%may ) };
        like $message, qr/ready-made parts? \(platform web components?\)/, "$what: it is called so";
        unlike $message =~ s/ready-made parts? \(platform web components?\)//gr, qr/component/, '... and nothing else';
    }
};

subtest 'an error can quote its line' => sub {
    my $quotes = sub ( $text, @errors ) { return [ map { $_->{quote} } @{ Registry::PageFormat::Mistakes->with_quotes( \@errors, $text ) } ] };
    my $text   = join "\n", "  # Hi\t", '', " \x{200b} ", 'b' x 61, '<script>alert("1")</script> & {{x}}', '   ', 'last';

    is_deeply $quotes->( $text, map { +{ line => $_ } } 1, 4, 5, 7 ), [ '# Hi', 'b' x 60 . "\x{2026}", '<script>alert("1")</script> & {{x}}', 'last' ],
        'its line, with no blanks at its ends, cut when it is long, and as it was typed';
    my @none = ( { line => 2 }, { line => 3 }, { line => 6 }, { line => 99 }, {}, { line => 2, to => 3 }, { line => 8, to => 9 } );
    is_deeply [ map { exists $_->{quote} ? 1 : 0 } @{ Registry::PageFormat::Mistakes->with_quotes( \@none, $text ) } ], [ (0) x @none ], 'a blank line, one there is not, and no line give none';
    is_deeply $quotes->( $text, { line => 2, to => 5 }, { line => 6, to => 7 }, { line => 1, to => 4 } ), [ 'b' x 60 . "\x{2026}", 'last', '# Hi' ], 'of several lines the first that has words';
    is_deeply $quotes->( "a\r\n\r\nb\r\n", { line => 3 } ), ['b'], 'lines may end as a browser sends them';
    is_deeply $quotes->( '', { line => 1 } ), [undef], 'an empty text has nothing to quote';

    my $errors = [ { line => 1, code => 'html', message => 'No' }, { code => 'other' } ];
    my $before = written($errors);
    my $given  = Registry::PageFormat::Mistakes->with_quotes( $errors, $text );
    is_deeply $given, [ { line => 1, code => 'html', message => 'No', quote => '# Hi' }, { code => 'other' } ], 'the rest of an error stays';
    is written($errors), $before, '... and those given do not change';

    my $source = "Hi.\n\n  <b>Bold</b>\n";
    is_deeply [ map { $_->{quote} } @{ Registry::PageFormat::Mistakes->with_quotes( check($source, {}), $source ) } ], ['<b>Bold</b>'], 'as check tells them';

    my $long = "\n" x 100_000;
    cmp_ok least_cpu_time( 2, sub { $quotes->( $long, map { +{ line => $_, to => 100_000 } } 1 .. 101 ) } ), '<', 1, 'a hundred errors over many blank lines take little time';
};

# What a person typed is cut in a message, and no page takes long, however many
# names it uses and its contract holds.
subtest 'long names and many names' => sub {
    my $long = 'abcdefghij' x 20;
    my %may  = ( components => { list => { options => { ( map { $_ => { type => $_ } } qw(number record) ), 'one-of' => { type => 'one_of', choices => ['a'] } } } }, forms => { a => {} } );
    for my $page (
        "{{$long}}", "![A]($long)", "``` $long\n```", "``` list\n$long a\n```",
        ( map {"``` list\n$_ $long A\n```"} qw(number one-of record) ),
        "``` list\nnumber $long\x{200b}\n```",
        "``` form a\nselect b \@$long label=\"B\"\n```", '``` form ' . 'abcdefgh' x 8 . "\n```", "``` form a\ntext-input " . 'abcdefgh' x 8 . " \"B\"\n```",
        )
    {
        my @errors = @{ check( $page, \%may ) };
        ok @errors > 0, substr( $page, 0, 20 ) =~ s/\n/, /gr =~ s/\P{ASCII}/?/gr . ' is an error';
        unlike $_->{message}, qr/[a-j]{61}/, '... that quotes 60 characters at most' for @errors;
    }

    my @names = map { sprintf 'name_number_%04d', $_ } 1 .. 5000;
    my %needs = map { $_ => { required => 1 } } @names;
    my %large = (
        values     => \@names,
        lists      => \@names,
        photos     => [ map {tr/_/-/r} @names ],
        forms      => { a => { fields => \%needs }, b => { fields => { map { $_ => {} } @names } }, map { $_ => {} } @names },
        components => {
            a => { options => { map { tr/_/-/r => { required => 1 } } @names } },
            b => { options => { sort => { type => 'one_of', choices => \@names } } },
            map { tr/_/-/r => {} } @names,
        },
    );
    for my $case (
        [ 'values',             join ' ',  map {"{{nmae_numbr_$_}}"} 1 .. 4900 ],
        [ 'photos',             join "\n", map {"![A](nmae-numbr-$_)"} 1 .. 4000 ],
        [ 'forms',              join "\n", map {"``` form nmae_numbr_$_\n```"} 1 .. 3000 ],
        [ 'components',         join "\n", map {"``` nmae-numbr-$_\n```"} 1 .. 3000 ],
        [ 'forms that lack fields',       "``` form a\n```\n" x 6000 ],
        [ 'components that lack options', "``` a\n```\n" x 9000 ],
        [ 'fields',             join "\n", map { ( "``` form b$_", ( map {"select nmae_numbr_$_ \@nmae_numbr_$_ label=\"A\""} 1 .. 90 ), '```' ) } ( ('') x 20 ) ],
        [ 'fields of one form',     join "\n", '``` form a', ( map {"text-input nmae_numbr_$_ \"A\""} 1 .. 3000 ), '```' ],
        [ 'options of one component', join "\n", '``` a', ( map {"nmae-numbr-$_ x"} 1 .. 5000 ), '```' ],
        [ 'options',            "``` b\nsort nmae_numbr_1\n```\n" x 3000 ],
        [ 'forms that are right', "``` form b\n```\n" x 6000 ],
        [ 'an option as long as a page', "``` b\nsort " . 'x' x 100_000 . "\n```\n" ],
        )
    {
        my ( $what, $source ) = @$case;
        my $page  = Registry::PageFormat->parse($source);
        my $errors;
        my $time = least_cpu_time( 2, sub { $errors = Registry::PageFormat::Check->check( $page, \%large ) } );
        cmp_ok $time, '<', 2, "a page full of $what is checked in under 2 seconds";
        cmp_ok scalar( map { split //, $_->{message} } @$errors ), '<', 50_000, '... and told in few words';
    }
};

done_testing;
