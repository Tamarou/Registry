# ABOUTME: Which version of the theme a tenant's pages come from, and whether its own pages (Registry::DAO::ThemePage) go before those.
# ABOUTME: theme_settings of the tenant's schema holds one row at most; without it a tenant is on version 1.
use 5.42.0;
use Object::Pad;

class Registry::DAO::ThemeSettings {
    use Carp       qw(croak);
    use List::Util qw(any);
    use Registry::Theme;

    field $version :param :reader = 1;
    field $is_own  :param :reader = 0;

    my @GIVEN   = qw(version is_own);
    my $COLUMNS = join ', ', @GIVEN;

    my sub raw ($db) { return $db isa Registry::DAO ? $db->db : $db }

    # The settings of the tenant whose schema $db is on. A release from before the table makes tenants without the row.
    sub of ( $class, $db ) {
        my $row = raw($db)->query("SELECT $COLUMNS FROM theme_settings")->hash // {};
        return $class->new(%$row);
    }

    # save( $db, { version, is_own } ) -> the settings as stored. %where is what Registry::Theme->numbers takes.
    sub save ( $class, $db, $data, %where ) {
        for my $key (@GIVEN) {
            croak "the settings of a theme need $key, as a number" if !defined $data->{$key} || ref $data->{$key};
        }
        my %is_given = map { $_ => 1 } @GIVEN;
        my ($unknown) = grep { !$is_given{$_} } sort keys %$data;
        croak "the settings of a theme have no $unknown" if defined $unknown;

        my ( $number, $own ) = @$data{@GIVEN};
        croak "There is no version $number of the theme" if !any { $_ eq $number } Registry::Theme->numbers(%where);
        croak "is_own is 1 or 0, not $own" if $own !~ /\A[01]?\z/;
        my $row = raw($db)->query( <<~"SQL", $number, $own || 0 )->hash;
            INSERT INTO theme_settings ($COLUMNS) VALUES (?, ?)
            ON CONFLICT (only_row) DO UPDATE SET version = EXCLUDED.version, is_own = EXCLUDED.is_own
            RETURNING $COLUMNS
            SQL
        return $class->new(%$row);
    }

    # Shows the tenant's own pages from now on, on the version it is on.
    sub use_own ( $class, $db ) {
        raw($db)->query( "INSERT INTO theme_settings ($COLUMNS) VALUES (?, true) ON CONFLICT (only_row) DO UPDATE SET is_own = true", $class->new->version );
        return;
    }
}

1;
