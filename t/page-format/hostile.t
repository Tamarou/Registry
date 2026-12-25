# ABOUTME: Attacks the page format: scripts in every place, huge pages, damaged ones, odd characters, and pages of nothing but mistakes.
# ABOUTME: Whatever is typed, reading a page gives safe data or an error on a line of the page, in little time and few words.
use 5.42.0;
use utf8;
use List::Util qw(any min uniq);
use Time::HiRes qw(clock);
use Test::More;
use lib qw(t/lib);
use Test::Registry::CpuTime qw(cpu_time least_cpu_time slowness);
use Registry::PageFormat;
use Registry::PageFormat::Check;
use Registry::PageFormat::Form;

binmode $_, ':encoding(UTF-8)'
    for Test::More->builder->output, Test::More->builder->failure_output;

# As many characters as a page may have.
my $FULL = 102_400;

# The CPU seconds that reading and checking a page may take.
my $SOON = 2;

# What a tree may hold, and the errors a page may get.
my %IS_TYPE = map { $_ => 1 } qw(
    document paragraph heading block_quote list item emph strong link image
    text code code_block value softbreak linebreak thematic_break form component
);
my %IS_CODE = map { $_ => 1 } qw(
    too_long too_deep html link image list value unclosed form field component unsupported
    unknown_value unknown_list unknown_photo unknown_form missing_form unknown_field missing_field
    unknown_component missing_component option too_many
);

my %CONTRACT = (
    values     => [qw(tenant.name program.name)],
    lists      => ['time_zones'],
    photos     => ['pottery-wheel'],
    forms      => { location => { required => 1, fields => { name => { required => 1 }, time_zone => {}, street_address => {}, capacity => {} } }, all => { fields => { map { $_ => {} } 'a' .. 'n' } } },
    components => {
        'program-list' => { options => { location => { type => 'record' }, text => {}, limit => { type => 'number' }, sort => { type => 'one_of', choices => [qw(name date)] } } },
        'agreement'    => { required => 1 },
    },
);

# The start of a text, as the name of a test can show it.
sub shown ($text) { return substr( $text, 0, 50 ) =~ s/\n/\\n/gr =~ s/([^ -~])/sprintf '<%x>', ord $1/ger }

# The errors of this page once it is read and checked, and the page.
sub read_page ( $source, $contract = \%CONTRACT ) {
    my $page = Registry::PageFormat->parse($source);
    return ( Registry::PageFormat::Check->check( $page, $contract ), $page );
}

# Every string that the tree holds, wherever it stands.
sub texts_in ($thing) {
    return map { texts_in($_) } ref $thing eq 'HASH' ? values %$thing : @$thing if ref $thing;
    return $thing // ();
}

# What is unsafe in this page's tree, or nothing.
sub unsafe_in ($page) {
    my @todo = $page->tree;
    while ( my $node = shift @todo ) {
        return "a node of type $node->{type}" if !$IS_TYPE{ $node->{type} };
        push @todo, @{ $node->{children} // [] }, @{ $node->{heading} // [] }, map { @{ $_->{parts} } } @{ $node->{options} // [] };
        return "a photo at $node->{photo}" if $node->{type} eq 'image' && $node->{photo} !~ /\A[a-z0-9-]+\z/;
        next if $node->{type} ne 'link';

        # What is left once a scheme that may be used is off must have none, and lead to this site.
        no warnings qw(surrogate non_unicode);
        my ( $scheme, $rest ) = $node->{url} =~ /\A((?:https?|mailto|tel):)?(.*)\z/si;
        return "a link to $node->{url}" if !defined $scheme && $rest =~ m{\A[^/?#]*:|\A[/\\][/\\]|\A\z}s || $rest =~ /[\s\\\p{Cc}]/;
    }
    return;
}

# What is wrong with these errors of a page of so many lines, or nothing.
sub wrong_in ( $errors, $lines ) {
    for my $error (@$errors) {
        my ( $line, $to, $code, $message ) = @$error{qw(line to code message)};
        return 'no line' if ( $line // '' ) !~ /\A[1-9][0-9]*\z/;
        return "line $line of $lines" if $line > $lines;
        return "to $to from $line of $lines" if exists $error->{to} && ( $to // '' ) !~ /\A[0-9]+\z/ || defined $to && ( $to <= $line || $to > $lines );
        return 'the code ' . ( $code // 'undef' ) if !$IS_CODE{ $code // '' };
        return "the message of $code" if ( $message // '' ) !~ /\S.*\S/ || ref $message;
    }
    return;
}

sub lines_of ($source) { return 1 + ( $source =~ s/\r\n?/\n/gr =~ s/\n\z//r ) =~ tr/\n// }

# This text over and over, to fill a page with what stands before and after it.
sub fill ( $text, $before = '', $after = '' ) {
    return $before . $text x ( ( $FULL - length "$before$after" ) / length $text ) . $after;
}

# Reads and checks a page, and says whether that was soon enough and told in few words.
sub soon_ok ( $what, $source ) {
    cmp_ok length $source, '<=', $FULL, "$what fits in a page" if length $source > $FULL;
    my $errors;
    cmp_ok least_cpu_time( $SOON, sub { ($errors) = read_page($source) } ), '<', $SOON, "a page of $what is read in time";
    cmp_ok length( join '', map { $_->{message} } @$errors ), '<', 50_000, '... and told in few words';
    is wrong_in( $errors, lines_of($source) ), undef, '... each with a line of the page';
    return $errors;
}

# The tests of time are only worth something if what is slow fails them.
subtest 'a slow page is not taken for a quick one' => sub {
    my $tries = 0;
    my $work  = sub { $tries++; my $until = clock() + 0.5; 1 while clock() < $until };
    cmp_ok least_cpu_time( 0.05, $work ), '>=', 0.05, 'the best time of what is slow each time is over its limit';
    is $tries, 3, '... after three tries';

    my $is_later;
    cmp_ok least_cpu_time( 0.05, sub { $work->() if !$is_later++ } ), '<', 0.05, 'what was slow only once is not';
    cmp_ok slowness(), '>=', 1, 'no machine is called quicker than usual';
    no warnings 'redefine';
    local *Test::Registry::CpuTime::slowness = sub {3};
    cmp_ok least_cpu_time( 0.2, $work ), '<', 0.2, 'on a machine three times slower, half a second is a sixth of one';
    local *Test::Registry::CpuTime::slowness = sub {2};
    cmp_ok least_cpu_time( 0.2, $work ), '>=', 0.2, '... and on one twice as slow it is still too long';
    cmp_ok cpu_time( sub { select undef, undef, undef, 0.2 } ), '<', 0.1, 'and time spent waiting is not counted';
};

subtest 'attacks' => sub {
    my @attacks = (
        '<script>alert(1)</script>',
        '<SCRIPT SRC=//evil.example/x.js>',
        '<img src=x onerror=alert(1)>',
        '<svg/onload=alert(1)>',
        '<iframe srcdoc="<script>alert(1)</script>">',
        '<style>body{display:none}</style>',
        '<!-- <b> -->',
        '"><b onclick="alert(1)">x</b>',
        "' onfocus='alert(1)",
        'javascript:alert(1)',
        '<javascript:alert(1)>',
        '[x](javascript:alert(1))',
        '[x](JaVaScRiPt:alert(1))',
        '![x](javascript:alert(1))',
        '[x](data:text/html,<script>alert(1)</script>)',
        '[x](//evil.example)',
        '<%= 1 %>',
        '<% system "id"; %>',
        '%= app->secrets',
        '<%== $c->param("x") %>',
        '{{<script>alert(1)</script>}}',
    );

    # Each place, and how a person who knows the place would write this there.
    my $in_quotes = sub ($attack) { return $attack =~ s/(["\\])/\\$1/gr };
    my %places = (
        'a paragraph'          => sub ($attack) { return "Hi $attack there" },
        'a heading'            => sub ($attack) { return "# Hi $attack" },
        'link text'            => sub ($attack) { return "[Hi $attack](/x)" },
        'a link address'       => sub ($attack) { return "[Hi]($attack)" },
        'an image description' => sub ($attack) { return "![Hi $attack](pottery-wheel)" },
        'a form\'s button'     => sub ($attack) { return "``` form location \"$attack\"\ntext-input name \"Name\"\n```" },
        'a label'              => sub ($attack) { return "``` form location\ntext-input name \"@{[ $in_quotes->($attack) ]}\"\n```" },
        'a choice'             => sub ($attack) { return "``` form location\nselect name [a=\"@{[ $in_quotes->($attack) ]}\"] label=\"X\"\n```" },
        'a JSON string'        => sub ($attack) {
            return qq(``` markdown-ui-widget\n{ "type": "form", "id": "location", "fields": [ { "type": "text-input", "id": "name", "label": "@{[ $in_quotes->($attack) ]}" } ] }\n```);
        },
        'a component heading' => sub ($attack) { return "``` program-list\n# $attack\n```" },
        'an option'           => sub ($attack) { return "``` program-list\ntext $attack\n```" },
    );

    # Nothing is missing, so that every error is for the attack.
    my %contract = ( %CONTRACT, forms => { location => { fields => { name => {} } } }, components => { 'program-list' => { options => { text => {} } } } );
    my ( %is_tried, %is_kept, %is_refused );
    for my $place ( sort keys %places ) {
        my @bad;
        for my $attack (@attacks) {
            my ( $errors, $page ) = read_page( $places{$place}->($attack), \%contract );
            my $unsafe  = unsafe_in($page);

            # < and > around the whole of an address are not part of it.
            my $written = $place eq 'a link address' ? $attack =~ s/\A<(.*)>\z/$1/r : $attack;
            my $is_text = any { index( $_, $written ) >= 0 } texts_in( $page->tree );
            push @bad, "$attack: " . ( $unsafe // 'neither an error nor the text as written' ) if defined $unsafe || !@$errors && !$is_text;
            $is_tried{$place}++;
            ( @$errors ? \%is_refused : \%is_kept )->{$place}++;
        }
        is_deeply \@bad, [], "each attack in $place is an error or plain text";
    }
    is_deeply [ values %is_tried ], [ ( scalar @attacks ) x 11 ], 'no place was left out, and no attack in one';

    # Where text is only text, an attack is kept, and where Markdown is read, HTML is refused.
    cmp_ok $is_kept{$_} // 0,    '>=', 15, "most are kept in $_"    for 'a label', 'a choice', 'a JSON string', 'a component heading', 'an option';
    cmp_ok $is_refused{$_} // 0, '>=', 14, "most are refused in $_" for 'a paragraph', 'a heading', 'link text', 'an image description', 'a link address';

    # Blocks that do not nest as they should. Each hides a mistake, or is one.
    for my $case (
        [ "``` form location\n``` program-list\n<script>\n```\n",                 'unclosed' ],
        [ "``` program-list\n``` form location\n```\n<script>\n```\n",            'unclosed' ],
        [ "> ``` form location\n<script>alert(1)</script>\n> ```\n",              'html' ],
        [ "- ``` program-list\n<img src=x onerror=alert(1)>\n",                   'html' ],
        [ "~~~ form location\n```\n<script>\n```\n",                              'unclosed' ],
        [ "``````\n```\n``````\n<script>\n",                                      'html' ],
        [ "``` form location\n</form><script>\n```\n",                            'field' ],
        [ "[a](JaVaScRiPt&colon;alert(1))",                                       'link' ],
        [ "[a](/x \"\n\n<script>\n\n\")",                                         'html' ],
        [ "[![a](javascript:x)](javascript:y)",                                   'link' ],
        [ "*a [b*](javascript:x) <b>*",                                           'link' ],
        )
    {
        my ( $source, $code ) = @$case;
        my ( $errors, $page ) = read_page($source);
        is unsafe_in($page), undef, shown($source) . ' gives nothing unsafe';
        ok +( any { $_->{code} eq $code } @$errors ), "... and an error: $code" or diag explain $errors;
    }
};

subtest 'huge pages' => sub {
    for my $piece (
        '[', '![', '*a_ ', '>', '[a](b', '<!--', '`', '{{',
        ']', '**', '_a ', '<', '<a ', '<?', '&', '\\', '](', '[a]: ', '> - ', '- ', '#', '&#x', '`a``b', "a\n", "\\\n", "\x{2019}*",
        )
    {
        soon_ok( shown($piece), substr $piece x $FULL, 0, $FULL );
    }
    soon_ok( 'emphasis inside emphasis', '*a ' x 25_000 . '*' x 25_000 );

    # These took CommonMark from 2 to 45 seconds, and are refused before it reads them.
    for my $case (
        [ 'lists on one line and blank lines',           '* - ' x 12_800 . "\n" x 51_000 ],
        [ 'numbers on one line and blank lines',         '1. ' x 17_000 . "\n" x 51_000 ],
        [ 'quotes on one line and emphasis',             '> ' x 25_600 . 'a*' x 25_600 ],
        [ 'lists over several lines and blank lines',    join( '', map { ' ' x ( 400 * $_ ) . '* - ' x 100 . "\n" } 0 .. 14 ) . "\n" x 50_000 ],
        [ 'photos left open and links with no words',    '![' x 20_000 . '[]()' x 15_600 ],
        [ 'photos left open and links',                  '![' x 25_600 . '[a](b)' x 8_500 ],
        )
    {
        my $errors = soon_ok(@$case);
        is scalar @$errors, 1, '... and is one error';
        is $errors->[0]{code}, 'too_deep', '... for its depth';
    }

    # One address that is almost one of email, so that a pattern may try it many ways.
    soon_ok( "an address of a\@ and many $_", '[x](a@' . substr( $_ x $FULL, 0, $FULL - 10 ) . '@)' ) for '.', 'b.', 'b';

    # Reading definitions asks CommonMark again, which must not make its slowest pages slow.
    my $used = "[a]\n\n[a]: /b\n\n";
    soon_ok( 'as many lists as are read, blank lines and a definition', $used . '* - ' x 100 . "\n" x 101_900 );
    soon_ok( "as many $_ left open as are read and a definition", $used . $_ x 5_000 . '[]()' x 9_000 ) for '![', '<![';
    soon_ok( 'links to one definition', fill( "[a]\n", '', "\n[a]: /b\n" ) );

    # The most that is not refused, and the slowest that a search of many shapes found.
    soon_ok( 'as many lists as are read and blank lines', '* - ' x 100 . "\n" x 102_000 );
    soon_ok( 'as many photos left open as are read',      '![' x 5_000 . '[]()' x 9_900 );
    soon_ok( shown($_), substr $_ x $FULL, 0, $FULL ) for "_\n", "<\n", "(\n", "*\n";
    soon_ok( 'lines that grow', substr join( '', map { "_\n" x $_ . '*a_ ' } 1 .. 320 ), 0, $FULL );
    soon_ok( 'one line of a form', fill( $_, "``` form all\ntext-input x ", "\n```\n" ) ) for 'a ', '"a" ', 'a="b" ', '[a ', '"', '\\"';
    soon_ok( 'long lines in a form', "``` form all\n" . "text-input x \"@{[ 'a' x 9_900 ]}\"\n" x 10 . "```\n" );
    soon_ok( 'JSON lists in each other', fill( '[',      "``` markdown-ui-widget\n", "\n```\n" ) );
    soon_ok( 'JSON objects in each other', fill( '{"a":', "``` markdown-ui-widget\n", "\n```\n" ) );
    soon_ok( 'JSON closed at every depth', "``` markdown-ui-widget\n" . '[' x 51_000 . ']' x 51_000 . "\n```\n" );
    soon_ok( 'JSON as deep as it may be', "``` markdown-ui-widget\n" . ( '{"type":"form","id":"all","a":' . '[' x 500 . ']' x 500 . '}' ) . "\n```\n" );
};

# Reading a line of a form has to take time that grows with its length, not with
# its square, and its messages must not grow at all. Each piece is typed over and
# over to fill the line, after each start. A line of 10,000 characters tells the
# two apart: four times as long as another, it takes four times or sixteen.
subtest 'long lines' => sub {
    my @keys   = qw(label help required placeholder default choices min max step maxlength);
    my @named  = map { ( $_, "$_:", "($_)", "[$_]", ucfirst, "$_=", "$_=1", qq($_="a") ) } @keys;
    my @pieces = (
        'min:', 'help:', 'Label',
        '"a"', '"a\\', '[a', '[a b]', '@a', 'a,', 'a', '1', '1,', "'a", '{{', '{{a}}', '\\"', "\x{200b}", "a\x{200b}", 'a=1', "\x{2019}",
    );
    my $time_of = sub ( $start, $piece, $length, $limit = undef ) {
        my $line = "$start " . $piece x ( $length / length $piece );
        my $errors;
        my $read = sub { ( undef, $errors ) = Registry::PageFormat::Form->read( name => 'form', rest => $line, text => $line, line => 2 ) };
        my $time = $limit ? least_cpu_time( $limit, $read ) : cpu_time($read);
        return ( $time, length join '', map { $_->{message} } @$errors );
    };

    my ( $tried, $slowest, @slow, @big ) = ( 0, 0 );
    START: for my $start ( 'text-input x "X"', 'number-input x "X"', 'select x', "select x [min max] label=\"\x{2019}\"", 'slider x', 'a' ) {
        for my $piece ( map { ( "$_ ", $_ ) } @pieces, $start =~ /number/ ? @named : () ) {
            my $shown = shown("$start $piece");
            my ( $time, $size ) = $time_of->( $start, $piece, 10_000 );
            push @big, $shown if $size > 3_000;
            $tried++;

            # A square of less than this is still soon enough for a full page. What
            # seems slow is timed again, in case something else ran beside it.
            next if $time < 0.015 || $time < 9 * ( $time_of->( $start, $piece, 2_500 ) )[0];
            my $times = $time > 0.5 ? 3 : 5;
            my ( $long, $short ) = map { my $length = $_; min map { ( $time_of->( $start, $piece, $length ) )[0] } 1 .. $times } 10_000, 2_500;
            push @slow, "$shown: $long, and $short for a quarter" if $long > 0.015 && $long > 9 * $short;
            last START if @slow == 2;
        }
    }
    is_deeply \@slow, [], 'none takes time that grows with the square of its length' or return;    # a full line would take minutes
    is $tried, 6 * 40 + 160, '... of every piece after every start';
    is_deeply \@big,  [], '... nor has long messages';

    # The same as long as a page may be, once for each piece.
    ( @slow, @big ) = ();
    for my $piece ( map { ( "$_ ", $_ ) } @pieces, 'min', 'min=', 'min="a"', '(min)', '[min]' ) {
        my ( $time, $size ) = $time_of->( 'number-input x "X"', $piece, 100_000, $SOON );
        $slowest = $time if $time > $slowest;
        push @slow, shown($piece) . ": $time" if $time > $SOON;
        push @big,  shown($piece) if $size > 3_000;
    }
    is_deeply [ \@slow, \@big ], [ [], [] ], sprintf 'a line as long as a page is read in time and told in few words: the slowest took %.2f s', $slowest;
};

subtest 'damaged pages' => sub {
    my @good = (
        <<~'PAGE',
        # Spring classes at {{tenant.name}}

        Wear clothes that can get messy!

        ``` program-list
        # Open for registration
        location main-studio
        ```

        ``` agreement
        ```

        ``` form location
        text-input name "Name"
        ```
        PAGE
        <<~'PAGE',
        ## Add a location

        ``` form location "Continue"
        text-input name "Name" required=yes
        select time_zone @time_zones label="Time zone" required=yes
        text-input street_address "Street"
        number-input capacity "Capacity" min=1
        ```

        ``` agreement
        # Between {{tenant.name}} and you
        ```
        PAGE
        <<~'PAGE',
        > Come and *play*, or **stay** at `home`:
        > [our classes](/classes "All of them") and <https://a.example>.

        1. clay
        2. glaze {{program.name}}
           - and fire\
             twice

        ![A potter's *wheel*](pottery-wheel "Our wheel")

        Underlined `code
        that wraps` {{tenant.name}}
        ===

            indented code

        * * *

        ~~~ agreement
        ~~~

        ``` program-list
        text "Say \"hi\" to {{tenant.name}}"
        limit 5
        sort date
        ```

        ``` form location
        text-input name "Name"
        ```

        [ref]: /about "About"
        See [ref].
        PAGE
        <<~'PAGE',
        ``` form all "Send"
        text-input a "A" "e.g. Ann" "Ann" maxlength=80 help="Your name"
        email-input b "B" "a@b.example"
        tel-input c "C"
        textarea d "D"
        number-input e "E" "5" 5 min=1 max=10 step=0.5
        date-input f "F" 2026-05-02 min=2026-05-01
        time-input g "G" 09:30
        datetime-input h "H" 2026-05-01T09:30
        select i [red b="Dark blue"] b label="I"
        select-multi j [red blue] [red blue] label="J"
        button-group k [x y] x label="K"
        slider l 0 10 2 4 label="L"
        checkbox m "M" yes
        file-input n "N" required=no
        ```

        ``` form location
        text-input name "Name"
        ```

        ``` agreement
        ```
        PAGE
        <<~'PAGE',
        Fill this in:

        ``` markdown-ui-widget
        { "type": "form", "id": "location", "submitLabel": "Save", "fields": [
          { "type": "text-input", "id": "name", "label": "Name \u00e9", "required": true },
          { "type": "select", "id": "time_zone", "label": "Zone", "choices": "@time_zones" },
          { "type": "number-input", "id": "capacity", "label": "Capacity", "min": 1, "max": 1e3 }
        ] }
        ```

        ``` agreement
        ```
        PAGE
    );
    is_deeply [ read_page($_) ]->[0], [], 'a good page has no error: ' . shown($_) for @good;

    # Every kind of field is in them, and what else a page may hold.
    my @pages = map { Registry::PageFormat->parse($_) } @good;
    is scalar( uniq map { $_->{kind} } map { @{ $_->{fields} } } map { $_->nodes('form') } @pages ), 14, 'the good pages have every kind of field';
    is_deeply [ grep { my $type = $_; !any { $_->nodes($type) } @pages } sort keys %IS_TYPE ], [], '... and every type of node';

    my @warnings;
    local $SIG{__WARN__} = sub ($warning) { push @warnings, $warning };
    my ( $changed, $told, @bad ) = ( 0, 0 );
    for my $seed ( 1 .. 3_000 ) {
        srand $seed;
        my $good   = $good[ rand @good ];
        my $source = $good;
        for ( 1 .. 1 + rand 4 ) {
            my ( $from, $many ) = ( int rand length $source, 1 + int rand 40 );
            my $piece = substr $source, $from, $many;
            my $how   = int rand 3;
            substr $source, $from, $many, '' if $how != 1;                                   # cut, or taken out to be put elsewhere
            substr $source, rand( 1 + length $source ), 0, $piece if $how != 0;              # swapped with what stands there, or doubled
        }
        my ( $errors, $page ) = eval { read_page($source) };
        my $wrong = $@ ? "it died: $@" : @warnings ? "it warned: @warnings" : wrong_in( $page->errors, lines_of($source) ) // wrong_in( $errors, lines_of($source) ) // unsafe_in($page);
        @warnings = ();
        push @bad, "seed $seed, $wrong\n$source" if defined $wrong;
        $changed++ if $source ne $good;
        $told++ if $source ne $good && @{ $errors // [] };
        last if @bad == 3;
    }
    is_deeply \@bad, [], 'no damaged page dies, warns, holds what is unsafe or has an error off the page';
    cmp_ok $told, '>=', 1_000, "$changed of 3,000 differ from the good page, and $told of these give an error";
};

# What an author typed has to be on the page or on a line with an error. Each word
# here is typed once, so it can be looked for, and the line it stands on is known.
subtest 'no word vanishes' => sub {
    my @marks = (
        (' ') x 6, ("\n") x 3, ("\n\n") x 3, ("\n[") x 4, (']: ') x 4, "\n> ", "\n- ", "\n1. ", "\n  ", "\n    ", "\n> [", "\n\n[", "]:\n",
        '[', ']', '(', ')', '"', '*', '**', '_', '`', '# ', ':', '.', '!', '=', '-', '|', '/', '$', '\\', "\\\n", "  \n", "\n===\n", "\n---\n",
    );
    srand 1;
    my ( @lost, @wrong, $checked, $found );
    for ( 1 .. 6_000 ) {
        my ( $source, $number ) = ( '', 0 );
        $source .= rand() < 0.4 ? 'w' . $number++ . 'e' : $marks[ rand @marks ] for 1 .. 5 + rand 40;

        # Half of them name something in brackets that is there in brackets again.
        my ($name) = $source =~ /\[([^\[\]\n]*[^\[\]\s][^\[\]\n]*)\]:/;
        $source .= "\n\n[$name] !" if defined $name && rand() < 0.5;
        my $page   = Registry::PageFormat->parse($source);
        my $errors = $page->errors;
        my $shown  = join "\0", texts_in( $page->tree );
        my @lines  = split /\n/, $source;

        # One that no link uses has none of its words on the page.
        my %of_definition = map { $_->{line} => 1 } grep { $_->{message} =~ /\A(?:A line that starts|This line is not shown|Links to )/ } @$errors;
        $found += keys %of_definition;
        for my $line ( keys %of_definition ) {
            push @wrong, shown($source) if any { index( $shown, $_ ) >= 0 && 1 == ( () = $source =~ /$_/g ) } $lines[ $line - 1 ] =~ /w[0-9]+e/g;
        }

        # What else is refused is left out with all its lines, of which only the first has the error.
        next if @$errors != keys %of_definition;
        $checked++;
        my $is_told;    # whether a definition with an error may still run on
        for my $at ( keys @lines ) {
            $is_told = $of_definition{ $at + 1 } || $is_told && $lines[$at] =~ /[^ >]/;
            next if $is_told;
            push @lost, "$_ in " . shown($source) for grep { index( $shown, $_ ) < 0 } $lines[$at] =~ /w[0-9]+e/g;
        }
    }
    cmp_ok $checked, '>', 4_000, 'many pages of ordinary words and marks are read';
    cmp_ok $found,   '>', 300,   '... with many definitions that no link uses';
    is_deeply \@lost,  [], '... and every word is on the page or has an error';
    is_deeply \@wrong, [], '... nor is an error given for a line that is shown';
};

subtest 'characters nobody types' => sub {
    my %characters = (
        'NUL'                       => "\0",
        'escape'                    => "\e",
        'a line separator'          => "\x{2028}",
        'a right-to-left override'  => "\x{202e}",
        'U+FFFE'                    => "\x{fffe}",
        'half of a surrogate pair'  => do { no warnings 'surrogate'; chr 0xd83d },
        'the other half'            => do { no warnings 'surrogate'; chr 0xde00 },
        'a character past the last' => do { no warnings 'non_unicode'; chr 0x110000 },
    );
    my %places = (
        'text'               => "Hi %s there\n\n# %s\n",
        'a value'            => "Hi {{%s}} {{tenant%s.name}} {{ %s tenant.name}}",
        'a link\'s address'  => "[a](/a%sb) [b](%s) [c](java%sscript:x) [e](%s:x) [d](<%s//evil.example>)",
        'a photo'            => "![a%s](wheel%s) ![%s](pottery-wheel)",
        'a name'             => "``` program%s-list\n```\n\n``` %s\n```\n\n``` form %s\n```\n",
        'a form\'s label'    => "``` form all \"%s\"\ntext-input x \"A %s\"\ntext-input %s \"A\"\n%s\nselect y [a%s=\"%s\"] label=\"B\" %s=1\n```\n",
        'a JSON string'      => "``` markdown-ui-widget\n{ \"type\": \"form\", \"id\": \"all\", \"%s\": 1, \"fields\": [ { \"type\": \"text-input\", \"id\": \"x\", \"label\": \"A %s\" } ] }\n```\n",
        'JSON'               => "``` markdown-ui-widget\n{ \"type\": %s\"form\", \"id\": \"all\" }\n```\n",
        'a component\'s option' => "``` program-list\n# A %s\ntext a %s b\nsort %s\nlimit \"%s\"%s\n%s a\n```\n",
        'a fence'            => "```%s form all\n```%s\n\n%s``` agreement\n```\n",
    );
    is scalar( grep { $places{$_} } 'text', 'a value', q(a link's address), q(a form's label), 'a JSON string', q(a component's option) ), 6, 'every place';

    my @warnings;
    local $SIG{__WARN__} = sub ($warning) { push @warnings, $warning };
    for my $name ( sort keys %characters ) {
        for my $place ( sort keys %places ) {
            my $source = $places{$place} =~ s/%s/$characters{$name}/gr;
            my ( $errors, $page ) = eval { read_page($source) };
            is_deeply [ $@, @warnings ], [''], "$name in $place neither dies nor warns";
            @warnings = ();
            next if !$page;
            is unsafe_in($page), undef, '... and gives nothing unsafe';
            is wrong_in( $errors, lines_of($source) ), undef, '... and errors with a line of the page';
        }
    }
};

subtest 'thousands of small things' => sub {
    my $numbered = sub ( $format, $before = '', $after = '' ) {
        my ( $page, $number ) = ( $before, 0 );
        while (1) {
            my $next = sprintf $format, ( ++$number ) x ( () = $format =~ /%d/g );
            return $page . $after if length "$page$next$after" > $FULL;
            $page .= $next;
        }
    };
    for my $case (
        [ 'wrong values',                      fill('{{X}} ') ],
        [ 'wrong values in paragraphs',        fill("{{X}}\n\n") ],
        [ 'unknown values',                    $numbered->("{{tenant.n%d}}\n") ],
        [ 'unknown photos',                    $numbered->("![a](potery-wheel-%d)\n") ],
        [ 'HTML tags',                         fill('<b>') ],
        [ 'HTML tags that differ',             $numbered->("<b%d>\n\n") ],
        [ 'link definitions',                  fill("[a]: /b\n") ],
        [ 'link definitions that differ',      $numbered->("[a%d]: /b\n") ],
        [ 'link definitions, all used',        $numbered->("[a%d]\n\n[a%d]: /b\n\n") ],
        [ 'link definitions in quotes',        fill("> [a]: /b\n") ],
        [ 'link definitions with no link, in lists', fill( '- ' x 99 . "[a]: /b\n\n" ) ],
        [ 'link definitions shown in a block', fill( "[a]: /b\n", "```\n", "```\n" ) ],
        [ 'items with a wrong number',         fill( "3. a\n", "1. a\n" ) ],
        [ 'lists with a wrong number',         fill("1. a\n3. a\n\nb\n\n") ],
        [ 'link definitions with no address, all used', $numbered->("[a%d]\n\n[a%d]: b\n\n") ],
        [ 'links with no words',               fill('[](/x)') ],
        [ 'empty forms',                       fill("``` form all\n```\n") ],
        [ 'empty forms with unknown ids',      $numbered->("``` form locatoin%d\n```\n") ],
        [ 'forms with no id',                  fill("``` form\n```\n") ],
        [ 'forms of unknown fields',           fill( "``` form location\n" . "text-input nmae \"N\"\n" x 90 . "```\n" ) ],
        [ 'forms of words',                    fill( "``` form all\n" . "a\n" x 100 . "```\n" ) ],
        [ 'components with unknown options',   $numbered->("``` program-list\nlocatoin%d x\n```\n") ],
        [ 'unknown components',                $numbered->("``` program-lst%d\n```\n") ],
        [ 'unknown options in one component',  $numbered->( "sotr%d x\n", "``` program-list\n", "```\n" ) ],
        [ 'blocks not closed before the next', fill("``` program-list\n``` form all\n```\n") ],
        [ 'blocks never closed',               fill("> ``` form all\n\n") ],
        [ 'fields in JSON',                    fill( '{},', "``` markdown-ui-widget\n{\"type\":\"form\",\"id\":\"all\",\"fields\":[", "{}]}\n```\n" ) ],
        [ 'unknown keys in JSON',              $numbered->( '"k%d":1,', "``` markdown-ui-widget\n{", "\"type\":\"form\",\"id\":\"all\"}\n```\n" ) ],
        [ 'choices',                           $numbered->( 'c%d ', "``` form all\nselect x [", "] label=\"X\"\n```\n" ) ],
        [ 'one unknown value of 100,000 letters',       '{{' . 'a' x 100_000 . '}}' ],
        [ 'one unknown photo of 100,000 letters',       '![a](' . 'a' x 100_000 . ')' ],
        [ 'one unknown component of 100,000 letters',   '``` ' . 'a' x 100_000 . "\n```\n" ],
        [ 'one unknown option of 100,000 letters',      "``` program-list\n" . 'a' x 100_000 . " x\n```\n" ],
        [ 'one unknown kind of field of 100,000 letters', "``` form all\n" . 'a' x 100_000 . " x\n```\n" ],
        )
    {
        my ( $what, $source ) = @$case;
        cmp_ok length $source, '>', 99_000, "$what fill a page";
        my $errors = soon_ok( $what, $source );
        if ( $what =~ /differ, all used|definitions, all used|a block/ ) {
            is_deeply [ grep { $_->{code} !~ /^missing/ } @$errors ], [], '... and are right';
            next;
        }
        ok +( grep { $_->{code} !~ /^missing/ } @$errors ), '... and are not accepted without a word';
        unlike $_->{message}, qr/a{61}/, '... nor quoted in full' for $what =~ /letters/ ? @$errors : ();
    }
};

subtest 'too many errors' => sub {
    my %all = ( forms => { a => {} }, components => { 'program-list' => {} } );
    for my $case (

        # What the page holds, the page, how many mistakes, and the line of the 101st.
        [ 'a form',          "``` form a\n" . "a\n" x 50_000 . "```\n",         101,    101 ],
        [ 'many forms',      join( '', map { "``` form a\n" . "a\n" x 100 . "```\n" } 1 .. 476 ),  476 * 101 - 1, 103 ],
        [ 'a component',     "``` program-list\n" . "-\n" x 50_000 . "```\n",   50_000, 102 ],
        [ 'ordinary text',   '[' . '<b>' x 34_100 . '](/x)',                    34_100, 1 ],
        [ 'wrong values',    "{{\n" x 34_100,                                   34_100, 101 ],
        [ 'unknown values',  "{{x}}\n" x 17_000,                                17_000, 101 ],
        [ 'all of them',     "{{x}}\n" x 100 . "``` form a\n" . "a\n" x 100 . "```\n\n``` program-list\n" . "-\n" x 40_000 . "```\n", 40_200, 102 ],
        )
    {
        my ( $what, $source, $many, $line ) = @$case;
        my ( $errors, $page ) = read_page( $source, \%all );
        is scalar @$errors, 101, "$what with $many mistakes gives 101 errors";
        is_deeply [ grep { $errors->[$_]{code} eq 'too_many' } keys @$errors ], [100], '... of which the last says that there are more';
        is_deeply [ @{ $errors->[100] }{'line'}, $errors->[100]{message} =~ /has ([0-9]+) more mistake/ ], [ $line, $many - 100 ], '... from which line, and how many';
        cmp_ok length( join '', map { $_->{message} } @$errors ), '<', 50_000, '... in few words';
        cmp_ok scalar @{ $page->errors }, '<=', 101, '... and the page keeps to the limit itself';
    }
    for my $page ( "<b>\n\n" x 100, "``` program-list\n" . "-\n" x 100 . "```\n", "{{x}}\n\n" x 100, "``` form a\n" . "a\n" x 100 . "```\n", "<b>\n\n{{x}}\n\n" x 50 ) {
        my ($errors) = read_page( $page, \%all );
        is_deeply [ scalar @$errors, grep { $_->{code} eq 'too_many' } @$errors ], [100], 'exactly 100 are all told: ' . shown($page);
    }
};

done_testing;
