# ABOUTME: Each file of the page format loads by itself, without the rest of Registry, a database driver or the web framework.
# ABOUTME: That keeps the format usable outside Registry, and keeps SQL and web code out of it.
use 5.42.0;
use Test::More;
use Mojo::File qw(path);

my $lib   = path(__FILE__)->dirname->dirname->sibling('lib');
my @files = map { $_->to_rel($lib)->to_string } $lib->list_tree->grep(qr{/Registry/PageFormat[^/]*(?:/.*)?\.pm\z})->each;
ok scalar @files, 'the page format has files to load';

for my $file (@files) {
    open my $perl, '-|', $^X, "-I$lib", '-e', 'require $ARGV[0]; print map { "$_\n" } sort keys %INC', $file
        or die "Cannot start perl: $!";
    chomp( my @loaded = <$perl> );
    ok close($perl), "$file loads by itself";
    is_deeply [ grep { m{\ARegistry(?:/|\.pm\z)} && !m{\ARegistry/PageFormat} || /\A(?:DBI|Mojolicious)\.pm\z/ } @loaded ], [],
        "$file brings in nothing of Registry's, no database driver and no web framework";
}

done_testing;
