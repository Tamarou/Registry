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

subtest 'every kind' => sub {
    my @red  = ( choices => [ { value => 'red', label => 'red' }, { value => 'b', label => 'Blue' } ] );
    my %text = ( label => 'A b', placeholder => 'e.g. c', default => 'd e', maxlength => 80 );
    my @text = ( '"A b" "e.g. c" "d e" maxlength=80', 'maxlength=80 default="d e" label="A b" placeholder="e.g. c"' );
    my @kinds = (

        # The kind, what it takes, then the same field in order and as pairs.
        ( map { [ $_, \%text, @text ] } qw(text-input email-input tel-input textarea) ),
        [ 'number-input', { label => 'A', placeholder => '5', default => '1.5', min => '-2', max => '10', step => '0.5' },
            'A 5 1.5 min=-2 max=10 step=0.5', 'label=A placeholder=5 default=1.5 min=-2 max=10 step=0.5' ],
        [ 'date-input', { label => 'A', default => '2026-05-02', min => '2026-05-01', max => '2026-05-31' },
            'A 2026-05-02 min=2026-05-01 max=2026-05-31', 'default=2026-05-02 min=2026-05-01 max=2026-05-31 label=A' ],
        [ 'time-input', { label => 'A', default => '09:30', min => '00:00', max => '23:59' },
            'A 09:30 min=00:00 max=23:59', 'default=09:30 min=00:00 max=23:59 label=A' ],
        [ 'datetime-input', { label => 'A', default => '2026-05-01T09:30', min => '2026-05-01T09:00', max => '2026-06-01T08:00' },
            'A 2026-05-01T09:30 min=2026-05-01T09:00 max=2026-06-01T08:00',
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
        [ 'checkbox', { label => 'A', default => 1 }, 'A yes', 'default=yes label=A' ],
        [ 'checkbox', { label => 'A', default => 0 }, 'A no',  'default=no label=A' ],
        [ 'file-input', { label => 'A' }, 'A', 'label=A' ],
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
    like page_of('text-input x X max_length=80')->errors->[0]{message}, qr/did you mean maxlength/, 'the nearest is suggested';
    like page_of('number-input x X Max=5')->errors->[0]{message},       qr/did you mean max\?/,     '... also for a capital letter';
    like page_of('file-input x X class=big')->errors->[0]{message},     qr/label, help and required/, 'or what it takes, when none is near';
};

done_testing;
