# ABOUTME: Makes pages of numbered words and marks of Markdown in any order, and forms of such words, for tests that nothing typed is lost.
# ABOUTME: Each word is typed once, unless the page names it in brackets again, so a test can look for it in what it gets.
use 5.42.0;

package Test::Registry::PageGenerator;

use Exporter qw(import);

our @EXPORT_OK = qw(form_of_words page_of_words words_in);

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

# The source of a form of one to six fields of any kind, with the same kind of
# words in every part that a person writes. They are numbered from 1000, so that
# such a form can stand below such a page.
sub form_of_words () {
    my $number = 1000;
    my $word   = sub () { return 'w' . $number++ . 'e' };
    my $words  = sub () { return '"' . join( ' ', map { $word->() . ( '', '', ' &', ' <b>', q( \"), q('), ' *')[ rand 7 ] } 1 .. 1 + rand 3 ) . '"' };
    my $some   = sub ( $key, $value ) { return rand() < 0.5 ? " $key=" . $value->() : '' };
    my $field  = sub () {
        my $kind = qw(text-input email-input tel-input textarea number-input date-input time-input datetime-input slider checkbox file-input select button-group select-multi)[ rand 14 ];
        my ( $line, $is_set ) = ( "$kind " . $word->(), $kind =~ /\A(?:select|button)/ );
        if ($is_set) {
            my @values = map { $word->() } 1 .. 1 + rand 4;
            $line .= ' [' . join( ' ', map { rand() < 0.5 ? $_ : "$_=" . $words->() } @values ) . ']' . ( rand() < 0.5 ? " $values[rand @values]" : '' );
        }
        $line .= ' 1 9' if $kind eq 'slider';
        $line .= ' label=' . $words->();
        $line .= $some->( placeholder => $words ) if $kind =~ /\A(?:text|email|tel|number)/;
        $line .= $some->( default => $words )     if $kind =~ /\A(?:text|email|tel)/;
        return $line . $some->( help => $words ) . ( rand() < 0.5 ? ' required=yes' : '' );
    };
    return '``` form ' . $word->() . " \"" . $word->() . "\"\n" . join( '', map { $field->() . "\n" } 1 .. 1 + rand 6 ) . "```\n";
}

# The words of such a page that stand in this text.
sub words_in ($text) { return $text =~ /w[0-9]+e/g }

1;
