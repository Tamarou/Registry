# ABOUTME: Reading the form blocks of a page: each kind of field, what it takes, and what each mistake is told.
# ABOUTME: Each page is written as a person would type it, and read through Registry::PageFormat->parse.
use 5.42.0;
use utf8;
use Test::More;
use Registry::PageFormat;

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

done_testing;
