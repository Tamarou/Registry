# ABOUTME: A tenant's own version of a page: theme_pages of its schema holds one row for each time it was saved.
# ABOUTME: Checks a page against its contract before it is stored, and only ever adds rows.
use 5.42.0;
use Object::Pad;

class Registry::DAO::ThemePage {
    use Carp qw(croak);
    use Registry::DAO::Location;
    use Registry::DAO::ProgramType;
    use Registry::PageFormat::Kinds qw(cut);
    use Registry::PageFormat::Mistakes;
    use Registry::Theme;

    field $id           :param :reader;
    field $page         :param :reader;
    field $source       :param :reader;
    field $base_version :param :reader;    # the version of the theme whose page this one was made from
    field $saved_by     :param :reader;
    field $saved_at     :param :reader;

    my @GIVEN   = qw(page source base_version saved_by);
    my $COLUMNS = join ', ', 'id', @GIVEN, 'saved_at';
    my $NEWEST  = 'ORDER BY saved_at DESC, id DESC';

    # What PostgreSQL does not store as text: a zero byte, half a character, and what is no character at all.
    my $NOT_KEPT = qr/[\0\x{d800}-\x{dfff}]|[^\0-\x{10ffff}]/;

    # How a record that an option names is found, by the option's "of", and what a message calls one.
    my %RECORDS = (
        location       => { called => 'location',     find => sub ( $db, $slug ) { scalar Registry::DAO::Location->find( $db, { slug => $slug } ) } },
        'program-type' => { called => 'program type', find => sub ( $db, $slug ) { scalar Registry::DAO::ProgramType->find_by_slug( $db, $slug ) } },
    );

    my sub raw ($db) { return $db isa Registry::DAO ? $db->db : $db }

    # The errors for options of the page's components that name a record this tenant does not have.
    my sub unknown_records ( $db, $read ) {
        my $mistakes   = Registry::PageFormat::Mistakes->new;
        my $components = $read->{contract}{components};
        my %is_there;    # by kind and slug, each looked up once
        for my $component ( $read->{document}->nodes('component') ) {
            my $takes = $components->{ $component->{name} }{options};
            for my $option ( @{ $component->{options} } ) {
                my $of      = $takes->{ $option->{name} }{of} // next;
                my $records = $RECORDS{$of};
                my $slug    = $option->{text};
                next if $is_there{$of}{$slug} //= $records->{find}->( $db, $slug ) ? 1 : 0;
                $mistakes->add( {
                    line    => $option->{line},
                    code    => 'unknown_record',
                    message => "There is no $records->{called} called `" . cut($slug) . '`: use the short name of one you have, or take the block out.',
                } );
            }
        }
        return [ $mistakes->told ];
    }

    # What is wrong with the page, as Registry::PageFormat::Check tells it: { line, code, message }.
    my sub errors_in ( $db, $theme, $name, $text ) {
        return [ { line => 1, code => 'unknown_page', message => 'There is no page called `' . cut($name) . '` in this version of the theme.' } ]
            if !$theme->contract($name);

        if ( $text =~ $NOT_KEPT ) {
            my $above = substr( $text, 0, $-[0] ) =~ s/\r\n?/\n/gr;
            return [ { line => 1 + $above =~ tr/\n//, code => 'unreadable', message => 'There is a character in this line that cannot be stored: delete the line and type it again.' } ];
        }
        my ( $errors, $read ) = $theme->read_source( $name, $text );
        return $read ? unknown_records( $db, $read ) : $errors;
    }

    # save( $db, { page, source, base_version, saved_by } ) -> { errors => [...] }, or { page => $row } once it is stored.
    # $db is on the tenant's schema, and %where is what Registry::Theme->version takes. Nothing that a browser can
    # reach may call this until reading a page has a time limit.
    sub save ( $class, $db, $data, %where ) {
        for my $key (@GIVEN) {
            croak "a page to save needs its $key, as plain text" if !defined $data->{$key} || ref $data->{$key};
        }
        my %is_given = map { $_ => 1 } @GIVEN;
        my ($unknown) = grep { !$is_given{$_} } sort keys %$data;
        croak "a page to save has no $unknown" if defined $unknown;

        $db = raw($db);
        my $errors = errors_in( $db, Registry::Theme->version( $data->{base_version}, %where ), @$data{qw(page source)} );
        return { errors => $errors } if @$errors;
        my $row = $db->query( "INSERT INTO theme_pages (page, source, base_version, saved_by) VALUES (?, ?, ?, ?) RETURNING $COLUMNS", @$data{@GIVEN} )->hash;
        return { page => $class->new(%$row) };
    }

    # The newest revision of $page that was made from version $base_version, or undef.
    sub current ( $class, $db, $page, $base_version ) {
        my $row = raw($db)->query( "SELECT $COLUMNS FROM theme_pages WHERE page = ? AND base_version = ? $NEWEST LIMIT 1", $page, $base_version )->hash;
        return $row ? $class->new(%$row) : undef;
    }

    # Every revision of $page, newest first, whatever version it was made from.
    sub revisions ( $class, $db, $page ) {
        return raw($db)->query( "SELECT $COLUMNS FROM theme_pages WHERE page = ? $NEWEST", $page )->hashes->map( sub { $class->new(%$_) } )->to_array;
    }
}

1;
