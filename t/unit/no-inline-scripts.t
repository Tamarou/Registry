#!/usr/bin/env perl
# ABOUTME: Scans our JavaScript for ways of building HTML from strings or running text as code.
# ABOUTME: Vendored files under public/js/vendor are not ours and are not scanned.

use 5.42.0;
use warnings;
use Test::More;
use Mojo::File qw(path);

subtest 'no script of ours builds HTML from strings or runs text as code' => sub {
    my @hits;
    for my $file ( path('public/js')->list_tree->grep(qr/\.js\z/)->grep( sub { !m{/vendor/} } )->each ) {
        my $n = 0;
        for my $line ( split /\n/, $file->slurp('UTF-8') ) {
            $n++;
            push @hits, "$file:$n"
              if $line =~ /\b(?:innerHTML|outerHTML)\s*\+?=|insertAdjacentHTML|document\.write|\beval\s*\(|new\s+Function\b|\.on[a-z]+\s*=[^=]/;
        }
    }
    is "@hits", '', 'none found';
};

done_testing;
