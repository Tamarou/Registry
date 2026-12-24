# ABOUTME: Checking a page against its contract: what it uses and may not, what it lacks, and which mistakes are told once.
# ABOUTME: Each page is written as a person would type it, and read through Registry::PageFormat->parse.
use 5.42.0;
use utf8;
use Test::More;
use Time::HiRes qw(clock);
use Registry::PageFormat;
use Registry::PageFormat::Check;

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
    my $before   = explain $contract;
    check( "``` form a\ntext-input b \"B\"\n```\n\n``` form c\n```\n\n``` program-list\nlimit x\nsort y\n```\n", $contract );
    is explain($contract), $before, 'checking does not change the contract';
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
        [ 'one of nothing',           $page, { components => { a => { options => { b => { type => 'one_of' } } } } }, qr/choices/ ],
        )
    {
        my ( $what, $document, $contract, $says ) = @$case;
        ok !eval { Registry::PageFormat::Check->check( $document, $contract ); 1 }, "$what dies";
        like $@, $says, '... and says which';
        like $@, qr/\Q@{[__FILE__]}\E/, '... and where it was called';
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

    # What stands after a name of one word may be an option, and not the rest of the name.
    my %agreement = ( components => { agreement => { required => 1, options => { text => {} } } } );
    is_deeply codes( "``` agreement main\ntxt Hi\n```\n", \%agreement ), [ '1 component', '2 option' ], 'a word after a listed name is not taken for part of it';
    is_deeply codes( "``` nothing main\n```\n", \%agreement ), [ '1 component', '1 unknown_component', '1 missing_component' ], '... unless no such name is listed';

    my %two = ( components => { 'program-list' => {}, 'payment-form' => { required => 1 } }, forms => { a => {}, b => { required => 1 } } );
    is_deeply codes( "Hi.\n\n``` program-list\nSort:\n```\n\n``` form b\n```\n", \%two ), [ '1 missing_component', '4 component', '4 option' ],
        'a wrong option in one component does not hide that another is missing';
    is_deeply codes( "Hi.\n\n``` payment-form\n```\n\n``` form a \"Go\" extra\n```\n", \%two ), [ '1 missing_form', '6 form' ],
        '... nor a mistake in one form that another is';
    is_deeply codes( "``` form a\ntext-input\n```\n\n``` form b\n```\n", { forms => { a => {}, b => { fields => { x => { required => 1 } } } } } ),
        [ '2 field', '5 missing_field' ], '... nor a field that is lost in one form that another lacks one';
    is_deeply codes( "``` program-list\n- sort\n```\n\n``` program-list\n```\n", { components => { 'program-list' => $contract{components}{'program-list'} } } ),
        [ '2 component', '5 option' ], '... nor an option that cannot be read that another component lacks one';
    is_deeply codes( "``` form\n```\n", \%two ), [ '1 form', '1 missing_component' ], '... nor a lost form that a component is missing';

    is_deeply codes( $form . $component . 'x' x 102_400, \%contract ), ['1 too_long'], 'a page that is too long';
    is_deeply codes( '> ' x 21 . "Hi\n\n``` form a\n```\n\n``` program-list\n```\n", \%contract ), ['1 too_deep'],
        '... or nested too deeply is not told of anything missing, because part of it was not read';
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
        'note Anything: *at* all, "even" 1', 'note Hi {{tenant.name}}', 'limit 5', 'limit "5"', 'limit -0.5', 'full yes', 'full no',
        'sort date', 'location main-hall', 'location 2nd_hall'
        )
    {
        is_deeply check( $page->($line), $with->() ), [], "$line is right";
    }
    for my $case (
        [ 'limit five',              qr/`limit`.*number.*such as 5/ ],
        [ 'limit 1,000',             qr/`limit`.*number/ ],
        [ 'limit .5',                qr/`limit`.*number/ ],
        [ 'limit +5',                qr/`limit`.*number/ ],
        [ "limit 5\x{200b}",         qr/cannot be seen: delete "5"/ ],
        [ "limit \x{665}",           qr/`limit`.*number/ ],
        [ 'full true',               qr/`full`.*yes or no/ ],
        [ 'full Yes',                qr/`full`.*yes or no, in small letters/ ],
        [ 'sort dat',                qr/`sort`.*Did you mean `date`\?/ ],
        [ 'sort Price',              qr/`sort`.*Did you mean `price`\?/ ],
        [ 'sort popularity',         qr/`sort`.*one of `name`, `date`, `price`/ ],
        [ 'location Main Hall',      qr/`location`.*small letters.*as in main-hall/ ],
        [ 'location -main',          qr/`location`.*starting with/ ],
        [ 'limit {{tenant.name}}',   qr/`limit`.*number.*cannot hold a \{\{value\}\}/ ],
        [ 'full {{tenant.name}}',    qr/`full`.*cannot hold a \{\{value\}\}/ ],
        [ 'sort {{tenant.name}}',    qr/`sort`.*cannot hold a \{\{value\}\}/ ],
        [ 'location {{tenant.name}}', qr/`location`.*cannot hold a \{\{value\}\}/ ],
        [ 'locatoin main',           qr/`program-list`.*`locatoin`.*Did you mean `location`\?/ ],
        [ 'colour red',              qr/`program-list`.*`colour`: take it out/ ],
        )
    {
        my ( $line, $says ) = @$case;
        my $shown = $line =~ s/\P{ASCII}/?/gr;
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
    my $before = explain $page;
    is_deeply [ map { $_->{message} } @{ Registry::PageFormat::Check->check( $page, $contract ) } ],
        [ "$known Write it as a block that starts with ` ``` program-list`.", $other ], 'a tag named as a component says how to write it, and another does not';
    is explain($page), $before, 'the page does not change';
    is message( '<program-list>', {} ), $known, 'a component the contract does not list is not offered';
    $_->{message} = '' for @{ Registry::PageFormat::Check->check( $page, $contract ) };
    is explain($page), $before, '... nor when the errors given are changed';
};

subtest 'a page of nothing but mistakes' => sub {
    my $errors = check( "<b>\n\n{{x}}\n\n" x 75, {} );
    is scalar @$errors, 101, '150 mistakes give the first 100 and one more';
    is_deeply [ map { $_->{line} } @$errors[ 0 .. 99 ] ], [ map { 2 * $_ + 1 } 0 .. 99 ], '... in line order, whoever found them';
    is_deeply [ @{ $errors->[100] }{qw(line code)} ], [ 201, 'too_many' ], '... which has the line of the first left out';
    is_deeply [ map { $_->{code} } @{ check( "{{x}}\n\n" x 100, {} ) } ], [ ('unknown_value') x 100 ], 'exactly 100 are all told';
    is scalar @{ check( "{{x}}\n\n" x 101, {} ) }, 101, 'and 101 give one that says there are more';
    is_deeply [ map {"$_->{line} $_->{code}"} ( @{ check( "``` form a\n```\n\n" x 60, { forms => { a => { fields => { map { $_ => { required => 1 } } qw(x y) } } } } ) } )[ 0, 1, 2, 3 ] ],
        [ '1 missing_field', '1 missing_field', '4 form', '4 missing_field' ], 'the document\'s own come first on a line';
};

# What a person typed is cut in a message, and no page takes long, however many
# names it uses and its contract holds.
subtest 'long names and many names' => sub {
    my $long = 'abcdefghij' x 20;
    my %may  = ( components => { list => { options => { map { $_ => { type => $_, choices => ['a'] } } qw(number yes_no one_of record) } } }, forms => { a => {} } );
    for my $page (
        "{{$long}}", "![A]($long)", "``` $long\n```", "``` list\n$long a\n```",
        ( map {"``` list\n$_ $long A\n```"} qw(number one_of record) ),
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
        [ 'options',            "``` b\nsort nmae_numbr_1\n```\n" x 3000 ],
        [ 'forms that are right', "``` form b\n```\n" x 6000 ],
        [ 'an option as long as a page', "``` b\nsort " . 'x' x 100_000 . "\n```\n" ],
        )
    {
        my ( $what, $source ) = @$case;
        my $page  = Registry::PageFormat->parse($source);
        my $start = clock;
        my $errors = Registry::PageFormat::Check->check( $page, \%large );
        my $time   = clock() - $start;
        cmp_ok $time, '<', 2, "a page full of $what is checked in under 2 seconds";
        cmp_ok scalar( map { split //, $_->{message} } @$errors ), '<', 50_000, '... and told in few words';
    }
};

done_testing;
