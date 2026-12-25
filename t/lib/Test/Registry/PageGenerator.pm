# ABOUTME: Makes pages of numbered words and marks of Markdown in any order, for tests that nothing typed is lost.
# ABOUTME: Each word is typed once, unless the page names it in brackets again, so a test can look for it in what it gets.
use 5.42.0;

package Test::Registry::PageGenerator;

use Exporter qw(import);

our @EXPORT_OK = qw(page_of_words words_in);

my @MARKS = (
    (' ') x 6, ("\n") x 3, ("\n\n") x 3, ("\n[") x 4, (']: ') x 4, "\n> ", "\n- ", "\n1. ", "\n  ", "\n    ", "\n> [", "\n\n[", "]:\n",
    '[', ']', '(', ')', '"', '*', '**', '_', '`', '# ', ':', '.', '!', '=', '-', '|', '/', '$', '\\', "\\\n", "  \n", "\n===\n", "\n---\n",
);

# The source of one page. It takes its chances from rand, so a test that calls
# srand first gets the same pages each time.
sub page_of_words () {
    my ( $source, $number ) = ( '', 0 );
    $source .= rand() < 0.4 ? 'w' . $number++ . 'e' : $MARKS[ rand @MARKS ] for 1 .. 5 + rand 40;

    # Half of them name something in brackets that is there in brackets again.
    my ($name) = $source =~ /\[([^\[\]\n]*[^\[\]\s][^\[\]\n]*)\]:/;
    $source .= "\n\n[$name] !" if defined $name && rand() < 0.5;
    return $source;
}

# The words of such a page that stand in this text.
sub words_in ($text) { return $text =~ /w[0-9]+e/g }

1;
