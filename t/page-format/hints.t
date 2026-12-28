# ABOUTME: What a page may show otherwise than its writer meant: pasted bullets, rows of a table and indented lines, each once with its lines.
# ABOUTME: And that what somebody wrote on purpose has no hint.
use 5.42.0;
use utf8;
use lib 't/lib';
use Test::More;
use Registry::PageFormat;
use Registry::PageFormat::Hints;
use Test::Registry::CpuTime qw(least_cpu_time);

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my sub hints ($text) {
    my $page = Registry::PageFormat->parse($text);
    is_deeply $page->errors, [], 'the page has no mistake' or return [];
    return [ map { join ' ', $_->{line} . ( $_->{to} ? "-$_->{to}" : '' ), $_->{code} } Registry::PageFormat::Hints->of( $page, $text )->@* ];
}
my sub message ($text) { return Registry::PageFormat::Hints->of( Registry::PageFormat->parse($text), $text )->[0]{message} }

subtest 'pasted text has a hint' => sub {
    for my $case (
        [ "What to bring:\n• clay\n• an apron\n• a snack\n\nBye", '2-4 bullet',        'lines of a list' ],
        [ "·\tBring a smock\n\n·\tOld shoes",                    '1-3 bullet',        'with empty lines between them, as Word writes it' ],
        [ "• a\n\nWords\n\n• b",                                '1 bullet 5 bullet', 'two lists' ],
        [ "o   Old shoes\n\n–\tA hat",                           '1 bullet 3 bullet', 'a letter and a dash' ],
        [ "Mon\t3:30\t\$20\nTue\t4:30\t\$25",                    '1-2 row',           'rows of a table' ],
        [ "Hours\n| Mon | 3:30 |\n| Tue | 4:30 |",               '2-3 row',           'and with lines between' ],
        [ "Hi\n\n    Indented\n\n\tand again\n\nBye",            '3-5 indent',        'indented lines' ],
        [ "> • a\n> • b",                                        '1-2 bullet',        'in a quotation' ],
    ) {
        my ( $text, $hints, $what ) = @$case;
        is join( ' ', hints($text)->@* ), $hints, $what;
    }
    is message("• a\n• b"), 'These lines begin with •. Begin each with - and a space to make a list.', 'the words for several lines';
    is message("• a"), 'This line begins with •. Begin it with - and a space to make a list.', 'and for one';
    is scalar hints( "• a\n\nb\n\n" x 40 )->@*, 10, 'ten at most';
};

subtest 'what is meant has none' => sub {
    is_deeply hints($_), [] for "- a\n- b", "- Mon\t3:30\n- Tue\t4:30", "One\ttab", "Clay • glaze", "or this\n– a dash", "o Tannenbaum", "```\n    code\n• a\n```", "~~~\nMon\t1\nTue\t2\n~~~",
        "``` program-list\n```", "a | b\nc | d", '';
};

subtest 'a long page takes no longer for its length' => sub {
    for my $line ( "• a\n", "a\tb\n", "    a\n\nb\n\n", "• a\n\n", "• a\n\nb\n\n", ">\t" ) {
        my $text = $line x ( 100_000 / length $line );
        my $page = Registry::PageFormat->parse($text);
        cmp_ok least_cpu_time( 0.5, sub { Registry::PageFormat::Hints->of( $page, $text ) } ), '<', 0.5, ( $line =~ s/\n/\\n/gr ) . ' many times';
    }
};

done_testing;
