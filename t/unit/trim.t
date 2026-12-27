#!/usr/bin/env perl
# ABOUTME: No module trims a text, whole or in a split, with the usual pattern, which takes the square of a long inner run of spaces:
# ABOUTME: 100,000 of them took 3 seconds of the one server process. Perl's own trim, which use 5.42 brings, takes none.
use 5.42.0;
use warnings;
use Test::More;
use Mojo::File qw(path);

my $inner = 'a' . ' ' x 5_000_000 . 'b';
my ($before) = times;
is length trim(" $inner\n"), length $inner, 'a long inner run stays';
my ($after) = times;
cmp_ok $after - $before, '<', 1, 'and takes no time';

my @slow;
path('lib')->list_tree->grep(qr/\.pm\z/)->each( sub ( $file, $ ) {
    my $n = 0;
    for ( split /\n/, $file->slurp ) {
        $n++;
        push @slow, "$file:$n" if /\\s\+\|\\s\+(?:\\z|\$)/ || /Mojo::Util.*\btrim\b/ || /split \/\\s[*+]/;
    }
} );
is_deeply \@slow, [], 'nothing trims the slow way';

done_testing;
