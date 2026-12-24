# ABOUTME: Checking a page against its contract: what it uses and may not, what it lacks, and which mistakes are told once.
# ABOUTME: Each page is written as a person would type it, and read through Registry::PageFormat->parse.
use 5.42.0;
use utf8;
use Test::More;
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

done_testing;
