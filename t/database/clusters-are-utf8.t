#!/usr/bin/env perl
# ABOUTME: Every Test::PostgreSQL cluster the suite starts must be UTF8, even from a POSIX-locale shell.
# ABOUTME: One shared constructor in t/lib/Test/Registry/Postgres.pm; a direct ->new bypasses it (01a204d7).

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use File::Find ();
use DBI ();
use Test::PostgreSQL ();

# initdb takes its encoding from the locale, so a bare Test::PostgreSQL->new
# under LANG=C makes a SQL_ASCII cluster: green in CI, red the first time a
# test stores non-ASCII data in a POSIX shell.
subtest 'no test constructs a cluster directly' => sub {
    my $shared = 't/lib/Test/Registry/Postgres.pm';
    my @bare;
    File::Find::find( { no_chdir => 1, wanted => sub {
        return unless /\.(?:t|pm)\z/ && $_ ne $shared && $_ ne __FILE__;
        my $file = $_;
        open my $fh, "<", $file or die "read $file: $!";
        while (<$fh>) { push @bare, "$file:$." if !/^\s*#/ && /Test::PostgreSQL(?:::)?\s*->\s*new\b|new\s*\(\s*['"]Test::PostgreSQL['"]/ }
    } }, 't' );
    is_deeply \@bare, [], 'every cluster comes from test_postgresql()'
        or diag join "\n", @bare;
};

subtest 'the shared constructor gives UTF8 under a POSIX locale' => sub {
    local @ENV{qw(LANG LC_ALL)} = ( 'C', 'C' );
    require Test::Registry::Postgres;
    my $pg = Test::Registry::Postgres::test_postgresql()
        or plan skip_all => $Test::PostgreSQL::errstr;
    my $dbh = DBI->connect( $pg->dsn, undef, undef, { RaiseError => 1 } );
    is $dbh->selectrow_array('SHOW server_encoding'), 'UTF8', 'server_encoding';
};

done_testing;
