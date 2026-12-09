# ABOUTME: The one place the suite starts a Test::PostgreSQL cluster, with the encoding it needs.
# ABOUTME: Tests call test_postgresql() instead of Test::PostgreSQL->new, so no cluster inherits the locale's encoding.
use 5.42.0;
package Test::Registry::Postgres;
use Exporter 'import';
use Test::PostgreSQL ();

our @EXPORT = qw( test_postgresql );

# initdb takes its encoding from the locale, so a POSIX-locale shell made a
# SQL_ASCII cluster and every non-ASCII value failed to store, while CI's
# UTF-8 runner made a UTF8 one. Production databases are UTF8; ask for it
# rather than inherit it.
our $INITDB_ENCODING = '-E UTF8';

# Takes Test::PostgreSQL->new's arguments. Returns undef on failure with the
# reason in $Test::PostgreSQL::errstr, as Test::PostgreSQL->new does.
sub test_postgresql (%args) {
    my $extra = delete $args{extra_initdb_args};
    Test::PostgreSQL->new( %args, extra_initdb_args => join ' ', $INITDB_ENCODING, grep { defined } $extra );
}

1;
