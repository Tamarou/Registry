#!/usr/bin/env perl
# ABOUTME: No template, a theme's included, holds an inline script, which the browser refuses, and no script of ours builds HTML from
# ABOUTME: strings or runs text as code. Vendored files under public/js/vendor are not ours and are not scanned.

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::File qw(path);
use Test::Registry::InlineScript;

# What a line of script may not hold: HTML set from a string, text run as code, or an event attribute.
my $FORBIDDEN = qr{
      (?: \b(?:inner|outer)HTML | \[\s*["'`](?:inner|outer)HTML["'`]\s*\] ) \s* \+?=(?!=)
    | insertAdjacentHTML | document\.write | \beval\s*\( | new\s+Function\b
    | \.on[a-z]+\s*=(?!=)
    | \bsetAttribute\(\s*["'`]on
}xi;

subtest 'no template holds an inline script' => sub {
    my @files = map { path($_)->list_tree->grep(qr/\.ep\z/)->each } qw(templates themes);
    ok scalar @files, 'there are templates to scan';
    my @hits;
    for my $file (@files) {
        push @hits, map {"$file:$_->{line} $_->{what}"} Test::Registry::InlineScript::find( $file->slurp('UTF-8') );
    }
    is join( "\n", @hits ), '', 'none found';
};

subtest 'no script of ours builds HTML from strings or runs text as code' => sub {
    my $files = path('public/js')->list_tree->grep(qr/\.js\z/)->grep( sub { !m{/vendor/} } );
    ok $files->size, 'there are scripts to scan';
    my @hits;
    for my $file ( $files->each ) {
        my $n = 0;
        for my $line ( split /\n/, $file->slurp('UTF-8') ) {
            $n++;
            push @hits, "$file:$n" if $line =~ $FORBIDDEN;
        }
    }
    is "@hits", '', 'none found';
};

subtest 'the scan of scripts finds what is forbidden and nothing else' => sub {
    like $_, $FORBIDDEN, $_ for (
        q{el.innerHTML = html;}, q{el.outerHTML += html;}, q{el['innerHTML'] = html;}, q{el[ "outerHTML" ] += html;},
        q{el.innerHTML =}, q{el.insertAdjacentHTML('beforeend', html);}, q{document.write(html);}, q{eval(text);},
        q{new Function(text);}, q{el.onclick = go;}, q{el.setAttribute('onclick', text);}, q{el.setAttribute( "onload", text);},
    );
    unlike $_, $FORBIDDEN, $_ for (
        q{if (el.innerHTML === '') return;}, q{if (el.innerHTML == other.innerHTML) return;}, q{if (el['innerHTML'] === '') return;},
        q{if (el.onclick === null) return;}, q{el.setAttribute('data-on', '1');}, q{el.textContent = text;},
    );
};

done_testing;
