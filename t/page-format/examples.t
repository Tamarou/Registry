# ABOUTME: Every example of a page in the design and in docs/architecture/pages.md, read and checked as the document says.
# ABOUTME: Examples are taken from the documents themselves, so that neither can drift away from the code.
use 5.42.0;
use utf8;
use CommonMark qw(:event);
use Mojo::File qw(curfile);
use Test::More;
use Registry::PageFormat;
use Registry::PageFormat::Check;
use Registry::Theme;

binmode $_, ':encoding(UTF-8)'
    for Test::More->builder->output, Test::More->builder->failure_output;

my $DOCS     = curfile->dirname->dirname->sibling('docs');
my $DESIGN   = $DOCS->child('superpowers/specs/2026-12-23-markdown-pages-design.md');
my $DOCUMENT = $DOCS->child('architecture/pages.md');

# The options of each platform web component that ships with the newest version, as a class gives them, by its name.
my $NEWEST = Registry::Theme->version( Registry::Theme->newest );
my %SHIPS  = map { $_->name => $_->options } map { $_->new } ( $NEWEST->namespace . '::V' . $NEWEST->number )->components;

# Such options as a contract holds them, which is without what a record is a record of and the sentence for people.
sub checked ($options) {
    return { map { my $about = $options->{$_}; $_ => { %$about{ grep { !/\A(?:of|describe)\z/ } keys %$about } } } keys %$options };
}

# What the examples may use. The component example-list is invented, and program-list is the real one.
my %CONTRACT = (
    values => ['tenant.name'],
    lists  => [ 'time_zones', 'locations' ],
    photos => ['pottery-wheel'],
    forms  => {
        location => { fields => { name => { required => 1 }, time_zone => {}, street_address => {}, capacity => {} } },
        contact  => { fields => { map { $_ => {} } qw(name email phone message) } },
        camp     => {
            fields => {
                map { $_ => {} }
                    qw(child email phone notes birthday pickup visit age size swim days place excitement photos_ok form_file)
            },
        },
    },
    components => {
        'program-list' => { options => checked( $SHIPS{'program-list'} ) },
        'example-list' => {
            options => {
                limit => { type => 'number' },
                sort  => { type => 'one_of', choices => [qw(date name)] },
                note  => { type => 'text' },
            },
        },
    },
);

# For a mistake that a page makes by what it lacks, the contract must ask for it.
my %CONTRACT_FOR = (
    missing_form      => { %CONTRACT, forms      => { contact        => { %{ $CONTRACT{forms}{contact} },             required => 1 } } },
    missing_component => { %CONTRACT, components => { 'program-list' => { %{ $CONTRACT{components}{'program-list'} }, required => 1 } } },
);

# Every code there is, and those whose examples would be too long for a document.
my @CODES = qw(
    too_long too_deep html link image list value unclosed form field component unsupported unknown_value unknown_list unknown_photo
    unknown_form missing_form unknown_field missing_field unknown_component missing_component option too_many too_many_components
);
my @TOO_LONG_TO_SHOW = qw(too_long too_deep too_many too_many_components);

# The words of a block, with its code between backticks, as a message has them.
sub words_of ($block) {
    my $words = '';
    my $walk  = $block->iterator;
    while ( my ( $event, $part ) = $walk->next ) {
        my $type = $part->get_type_string;
        $words .= $type eq 'text' ? $part->get_literal : $type eq 'code' ? '`' . $part->get_literal . '`' : $type eq 'softbreak' ? ' ' : '';
    }
    return $words;
}

# The blocks marked markdown in this file: { source, line, section }, with the code
# that the mark above one gives, and the message quoted above the mark.
sub examples_in ($file) {
    my $walk = CommonMark->parse_document( $file->slurp('UTF-8') )->iterator;
    my ( @examples, $section, $mark );
    while ( my ( $event, $block ) = $walk->next ) {
        next if $event != EVENT_ENTER;
        my $type = $block->get_type_string;
        $section = words_of($block) if $type eq 'heading';
        $mark    = $block           if $type eq 'html_block';
        next if $type ne 'code_block' || $block->get_fence_info eq 'perl';

        # Any other block must say that it is an example, or a slip in its mark would skip it unseen.
        is $block->get_fence_info, 'markdown', "the block on line @{[ $block->get_start_line ]} of @{[ $file->basename ]} is marked as an example"
            if $file eq $DOCUMENT;
        next if $block->get_fence_info ne 'markdown';

        my %example = ( source => $block->get_literal, line => $block->get_start_line, section => $section );
        if ( $mark && $mark->get_start_line == $example{line} - 1 ) {
            ( $example{code} ) = $mark->get_literal =~ /\A<!-- error: (\w+) -->\n?\z/;
            my $quote = $mark->previous;
            $example{message} = words_of($quote) if $quote && $quote->get_type_string eq 'block_quote';
        }
        push @examples, \%example;
    }
    return @examples;
}

sub errors_of ($example) {
    my $contract = $CONTRACT_FOR{ $example->{code} // '' } // \%CONTRACT;
    return Registry::PageFormat::Check->check( Registry::PageFormat->parse( $example->{source} ), $contract );
}

subtest 'the design' => sub {
    my @pages = grep { $_->{section} eq 'What a page looks like' } examples_in($DESIGN);
    is scalar @pages, 2, 'both pages are found';
    is_deeply errors_of($_), [], "the page on line $_->{line} has no error" for @pages;
};

subtest 'the document' => sub {
    my @examples = examples_in($DOCUMENT);
    my $marks    = () = $DOCUMENT->slurp('UTF-8') =~ /^<!--/gm;
    is scalar( grep { defined $_->{code} } @examples ), $marks, 'every mark can be read, and stands right above an example';

    for my $example (@examples) {
        my $where = "the example on line $example->{line}";
        my @found = @{ errors_of($example) };
        if ( !defined $example->{code} ) {
            is_deeply \@found, [], "$where has no error";
            next;
        }
        is_deeply [ map { $_->{code} } @found ], [ $example->{code} ], "$where gives one error, $example->{code}";
        is $found[0]{message}, $example->{message}, '... with the message quoted above it';
    }
};

# Their examples would be too long for the document, so its table has only how each message starts.
subtest 'when there is too much' => sub {
    my @rows  = $DOCUMENT->slurp('UTF-8') =~ /^\| `(.+?)` \| .+ \| `(too_\w+)` \|$/gm;
    my @pages = ( 'a' x 102_401, '> ' x 21 . 'a', '![a](b) [c](d) ' x 5_200, "{{A}}\n" x 120, "``` program-list\n```\n" x 21 );
    is scalar @rows, 2 * @pages, 'the table has a row for each';
    while ( my ( $start, $code ) = splice @rows, 0, 2 ) {
        my $error = errors_of( { source => shift @pages } )->[-1];
        is $error->{code}, $code, "$code is the last error";
        is substr( $error->{message}, 0, length $start ), $start, '... and its message starts as the table says';
    }
};

# The rows of the table under "The ones there are": the options that each names, by the component.
subtest 'the components that ship' => sub {
    my ($part) = $DOCUMENT->slurp('UTF-8') =~ /^#### The ones there are\n(.*?)^#/ms;
    my @rows   = ( $part // '' ) =~ /^\| `([^`]+)` \|.*\| ([^|]*) \|$/gm;
    my %table;
    while ( my ( $name, $options ) = splice @rows, 0, 2 ) {
        ok !$table{$name}, "$name has one row";
        $table{$name} = [ sort $options =~ /`([^`]+)`/g ];
    }
    is_deeply \%table, { map { $_ => [ sort keys $SHIPS{$_}->%* ] } keys %SHIPS }, 'the table has each of them, with its options, and no other';
};

subtest 'every code' => sub {
    my @examples = examples_in($DOCUMENT);
    cmp_ok scalar( grep { !defined $_->{code} } @examples ), '>=', 5, 'there are examples that pass';

    my %is_shown = map { $_ => 1 } @TOO_LONG_TO_SHOW, map { $_->{code} // () } @examples;
    is_deeply [ sort keys %is_shown ], [ sort @CODES ], 'the examples show every code, but for those that are too long';
};

done_testing;
