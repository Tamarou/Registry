#!/usr/bin/env perl
# ABOUTME: Reads one line of a form block into words, strings, lists, list names and pairs.
# ABOUTME: Also checks that a line which cannot be read gives a message saying what to type.
use 5.42.0;
use warnings;
use utf8;
use Test::More;

use Registry::PageFormat::Line;

binmode $_, ':encoding(UTF-8)'
    for Test::More->builder->output, Test::More->builder->failure_output;

sub word ($text) { return { is => 'word',   text => $text } }
sub str  ($text) { return { is => 'string', text => $text } }
sub ref_ ($name) { return { is => 'ref',    name => $name } }
sub pair ( $key, $part ) { return { is => 'pair', key => $key, part => $part } }

# Each item is a value that is its own label, or [ value, label ].
sub list (@items) {
    return {
        is    => 'list',
        items => [ map { my ( $value, $label ) = ref $_ ? @$_ : ( $_, $_ ); { value => $value, label => $label } } @items ],
    };
}

subtest 'lines that can be read' => sub {
    my @table = (
        [ 'text-input name "Full name" "" x', word('text-input'), word('name'), str('Full name'), str(''), word('x') ],
        [ 'select time_zone @time_zones label="Time zone" required=yes',
            word('select'), word('time_zone'), ref_('time_zones'), pair( label => str('Time zone') ), pair( required => word('yes') ) ],

        # Strings
        [ '"say \"hi\" \\\\ bye"',  str('say "hi" \ bye') ],
        [ '"C:\new"',               str('C:\new') ],
        [ '"ends \\\\"',            str('ends \\') ],
        [ '"a=b"',                  str('a=b') ],
        [ '"[a] @b"',               str('[a] @b') ],
        [ '"say “hi”, it’s us"',    str('say “hi”, it’s us') ],

        # Lists
        [ '[Docker "Redis Cache"]',    list( 'Docker', 'Redis Cache' ) ],
        [ '["Docker", "Redis Cache"]', list( 'Docker', 'Redis Cache' ) ],
        [ '[mon="Monday" tue=Tuesday]', list( [ mon => 'Monday' ], [ tue => 'Tuesday' ] ) ],
        [ '[full_until_cutoff, tenant-wide 7]', list( 'full_until_cutoff', 'tenant-wide', '7' ) ],
        [ '[ a , b ]',              list( 'a', 'b' ) ],
        [ "[a\tb\x{a0}c]",          list( 'a', 'b', 'c' ) ],
        [ '["a, b" ""]',            list( 'a, b', '' ) ],
        [ '[]',                     list() ],
        [ '[ ]',                    list() ],

        # Names of lists
        [ '@time_zones',            ref_('time_zones') ],
        [ 'a@b.example',            word('a@b.example') ],

        # Pairs
        [ 'label="Time zone"',      pair( label      => str('Time zone') ) ],
        [ 'min=1',                  pair( min        => word('1') ) ],
        [ 'default=[a b]',          pair( default    => list( 'a', 'b' ) ) ],
        [ 'choices=@time_zones',    pair( choices    => ref_('time_zones') ) ],
        [ 'help="a = b"',           pair( help       => str('a = b') ) ],
        [ 'placeholder=""',         pair( placeholder => str('') ) ],
        [ 'default=a@b.example',    pair( default    => word('a@b.example') ) ],
        [ 'max_length=80',          pair( max_length => word('80') ) ],
        [ 'max-length=80',          pair( 'max-length' => word('80') ) ],
        [ 'Max=5',                  pair( Max        => word('5') ) ],

        # What separates parts
        [ "a\tb",                   word('a'), word('b') ],
        [ 'a    b',                 word('a'), word('b') ],
        [ "a\x{a0}b",               word('a'), word('b') ],
        [ " \t a \x{a0}\t \"b\" \t", word('a'), str('b') ],
        [ '' ],
        [ " \t\x{a0}" ],
    );

    for my $row (@table) {
        my ( $line, @parts ) = @$row;
        my @got = Registry::PageFormat::Line->read($line);
        is_deeply( \@got, [ \@parts, undef ], "<$line>" );
    }

    my $long = '\"' x 50_000;
    my ($parts) = Registry::PageFormat::Line->read(qq("$long"));
    is( length $parts->[0]{text}, 50_000, 'a string as long as a whole page may be' );

    ($parts) = Registry::PageFormat::Line->read( 'x' x 100_000 );
    is( length $parts->[0]{text}, 100_000, 'a word as long as a whole page may be' );
};

subtest 'lines that cannot' => sub {
    my $quote    = qr/closing straight quote/;
    my $curly    = qr/straight quotes/;
    my $equals   = qr/\AWrite = /;
    my $name     = qr/\AAfter \@/;
    my $space    = qr/\APut a space/;
    my $comma    = qr/no comma/;
    my $odd      = qr/looks like a space/;
    my $open     = qr/no \[ before it/;
    my $close    = qr/needs a \] at its end/;
    my $nested   = qr/cannot hold another list/;

    my @table = (
        [ '"unclosed',     $quote ],
        [ '"ends \"',      $quote ],
        [ '"Name”',        $quote ],
        [ '[a "b',         $quote ],
        [ '[a b',          $close ],
        [ '[',             $close ],
        [ 'a]',            $open ],
        [ '] a',           $open ],
        [ '[a]]',          $open ],
        [ '[a [b]]',       $nested ],
        [ '[a[b]]',        $nested ],

        [ 'label=',        $equals ],
        [ 'label= "x"',    $equals ],
        [ 'label = "x"',   $equals ],
        [ '=yes',          $equals ],
        [ '9a=b',          $equals ],
        [ 'a=b=c',         $equals ],
        [ '[mon=]',        $equals ],
        [ '[mon= Monday]', $equals ],
        [ '[=Monday]',     $equals ],
        [ '["a"=b]',       $equals ],

        [ '@',             $name ],
        [ '@ time_zones',  $name ],
        [ '@Time',         $name ],
        [ '@9a',           $name ],
        [ '@a-b',          $name ],
        [ 'choices=@',     $name ],

        [ '"a"b',          $space ],
        [ 'a"b"',          $space ],
        [ '"a""b"',        $space ],
        [ '[a]x',          $space ],
        [ 'a[b]',          $space ],
        [ 'label="a"b',    $space ],
        [ '["a""b"]',      $space ],
        [ '["a"b]',        $space ],
        [ '"say “hi”"x',   $space ],
        [ '"it’s"x',       $space ],

        [ 'label="x", required=yes',        $comma ],
        [ 'select a [x y], required=yes',   $comma ],
        [ 'select a @zones, required=yes',  $comma ],

        [ qq("a"\x{2003}"b"),               $odd ],
        [ qq(a\x{202f}b),                   $odd ],
        [ qq([a\x{2003}b]),                 $odd ],
        [ qq(\@zones\x{2003}b),             $odd ],

        [ '“Name”',        $curly ],
        [ '‘Name’',        $curly ],
        [ 'label=“Name”',  $curly ],
        [ '[“Mon”]',       $curly ],
        [ '[mon=“Mon”]',   $curly ],
        [ 'name“Name”',    $curly ],
        [ '@“zones”',      $curly ],
        [ 'label="Name” required="yes"',    $curly ],
        [ '[mon="Monday” tue="Tuesday"]',   $curly ],
    );

    for my $row (@table) {
        my ( $line, $expected ) = @$row;
        my ( $parts, $message ) = Registry::PageFormat::Line->read($line);
        is( $parts, undef, "<$line> gives no parts" );
        like( $message, $expected, "<$line> says what to do" );
    }
};

# Each line is read after another one, because what was read must not be
# spoilt by, or spoil, the line before it.
subtest 'lines read one after another' => sub {
    my @table = (
        [ '"Director’s C:\\\\ “best”"', 'Director’s C:\\ “best”' ],
        [ '"“best” C:\\\\"',            '“best” C:\\' ],
        [ '"say \"hi\" to us"',         'say "hi" to us' ],
        [ '"C:\\\\ is a disk"',         'C:\\ is a disk' ],
    );
    for my $row ( @table, @table ) {
        my ( $line, $text ) = @$row;
        my ($parts) = Registry::PageFormat::Line->read($line);
        is( $parts->[0]{text}, $text, "<$line>" );
    }

    for my $line ( 'label="Director’s C:\\\\ “best”", required=yes', 'label="“best” C:\\\\", required=yes' ) {
        my ( $parts, $message ) = eval { Registry::PageFormat::Line->read($line) };
        is( $@, '', "<$line> does not die" );
        like( $message, qr/no comma/, "<$line> says what to do" );
    }
};

done_testing;
