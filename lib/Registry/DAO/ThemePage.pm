# ABOUTME: A tenant's own version of a page: theme_pages of its schema holds one row for each time it was saved.
# ABOUTME: Checks a page against its contract before it is stored, and only ever adds rows.
use 5.42.0;
use Object::Pad;

class Registry::DAO::ThemePage {
    use Carp qw(croak);
    use Registry::DAO::Location;
    use Registry::DAO::ProgramType;
    use Registry::PageFormat::Kinds qw($HIDDEN cut wrong_word);
    use Registry::PageFormat::Mistakes;
    use Registry::PageFormat::Nearest;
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

    # How a record that an option names is found, by the option's "of", how all are listed in the order of their
    # names, and what a message calls one.
    my %RECORDS = (
        location       => { called => 'location',     list => sub ($db) { Registry::DAO::Location->list($db) },    find => sub ( $db, $slug ) { scalar Registry::DAO::Location->find( $db, { slug => $slug } ) } },
        'program-type' => { called => 'program type', list => sub ($db) { Registry::DAO::ProgramType->list($db) }, find => sub ( $db, $slug ) { scalar Registry::DAO::ProgramType->find_by_slug( $db, $slug ) } },
    );

    my sub raw ($db) { return $db isa Registry::DAO ? $db->db : $db }

    # How many records a message names.
    my $MOST_NAMED = 5;

    # A name as it is compared: capitals, more than one space and what cannot be seen make no difference.
    my sub plain ($name) { return fc join ' ', split ' ', $name =~ s/(?!\s)$HIDDEN//gr }

    # How a message shows this short name: as it must be typed, so whole, and in quotes when the format would take
    # some of it away.
    my sub shown ($slug) {
        my $is_bare = $slug =~ /\A(?!$HIDDEN)[^\s":=\x{2018}-\x{201f}]/ && $slug !~ /\s\z/;
        return '`' . ( $is_bare ? $slug : '"' . $slug =~ s/(["\\])/\\$1/gr . '"' ) . '`';
    }

    # Up to $MOST_NAMED of these short names, joined by commas and, before the last, $and. Then how many more there are.
    my sub some_of ( $and, @slugs ) {
        my $more  = @slugs - $MOST_NAMED;
        my @shown = map { shown($_) } $more > 0 ? @slugs[ 0 .. $MOST_NAMED - 1 ] : @slugs;
        return join( ', ', @shown ) . " and $more more" if $more > 0;
        my $last = pop @shown;
        return @shown ? join( ', ', @shown ) . $and . $last : $last;
    }

    # The records that a message may offer, in the order of their names, and by name and by short name as plain()
    # makes them. No page can name one whose short name is longer than an option of the type record takes.
    my $LONGEST = 200;
    my sub offered (@records) {
        my @short = grep { length $_->slug <= $LONGEST } @records;
        my %offer = ( slugs => [ map { $_->slug } @short ], by_name => {}, by_slug => {}, has_any => !!@records );
        for my $record (@short) {
            push $offer{by_name}{ plain( $record->name ) }->@*, $record;
            push $offer{by_slug}{ plain( $record->slug ) }->@*, $record;
        }
        return \%offer;
    }

    # What is wrong with $typed, which is the short name of no record, and what to write in place of it.
    my sub not_there ( $typed, $called, $offer ) {
        my $problem = "There is no $called called `" . cut($typed) . '`.';
        my ( $say, @slugs );
        my $same = $offer->{by_name}{ plain($typed) };
        if ( $typed =~ $HIDDEN && ( my $looks_like = $offer->{by_slug}{ plain($typed) } ) ) {
            $same    = $looks_like;
            $problem = 'There is a character in `' . cut( $typed =~ s/$HIDDEN//gr ) . '` that cannot be seen.';
        }
        if ($same) {
            my @records = sort { $a->slug cmp $b->slug } @$same;
            my $name    = cut( $records[0]->name );
            @slugs = map { $_->slug } @records;
            $say = @slugs == 1 ? "Type @{[ shown(@slugs) ]} for $name."
                : 'Type ' . ( @slugs > $MOST_NAMED ? 'one of ' : '' ) . some_of( ' or ', @slugs ) . ": @{[ scalar @slugs ]} ${called}s are called $name.";
        }
        elsif ( $typed =~ $HIDDEN ) {
            return wrong_word( $typed, $problem );
        }
        elsif ( defined( my $near = Registry::PageFormat::Nearest::nearest( $typed, $offer->{slugs}->@* ) ) ) {
            @slugs = $near;
            $say   = "Did you mean @{[ shown($near) ]}?";
        }
        elsif ( @slugs = $offer->{slugs}->@* ) {
            $say = 'You have ' . some_of( ', ', @slugs ) . '.';
        }
        else {
            return "$problem " . ( $offer->{has_any}
                ? "Those you have cannot be named in a page, because their short names have more than $LONGEST characters: take the line out."
                : 'You have none yet: take the line out, or add one first.' );
        }

        # Such a short name looks the same as one that is not there, and typing what is seen would not give it.
        splice @slugs, $MOST_NAMED if @slugs > $MOST_NAMED;
        my $hidden = grep { $_ =~ $HIDDEN } @slugs;
        return "$problem $say" if !$hidden;
        return "$problem $say Copy it from here, because " . ( @slugs == 1 ? 'it' : 'one of them' ) . ' holds a character that cannot be seen.';
    }

    # missing_records( $db, $page ) -> \@errors: one for each option of the page's components that names a record this
    # tenant does not have, with the line of the option. $page is what Registry::Theme's read_source gives, or page_for,
    # and has no other mistake. The page of today may name what is gone tomorrow, so it can be asked again.
    sub missing_records ( $class, $db, $page ) {
        $db = raw($db);
        my $mistakes   = Registry::PageFormat::Mistakes->new;
        my $components = $page->{contract}{components};
        my ( %is_there, %all );    # by kind: each short name looked up once, and all records only when one is missing
        for my $component ( $page->{document}->nodes('component') ) {
            my $takes = $components->{ $component->{name} }{options};
            for my $option ( @{ $component->{options} } ) {
                my $of      = $takes->{ $option->{name} }{of} // next;
                my $records = $RECORDS{$of};
                my $slug    = $option->{text};
                next if $is_there{$of}{$slug} //= $records->{find}->( $db, $slug ) ? 1 : 0;

                $all{$of} //= offered( $records->{list}->($db)->@* );
                $mistakes->add( {
                    line    => $option->{line},
                    code    => 'unknown_record',
                    message => not_there( $slug, $records->{called}, $all{$of} ),
                } );
            }
        }
        return [ $mistakes->told ];
    }

    # What is wrong with the page, as Registry::PageFormat::Check tells it: { line, code, message }.
    my sub errors_in ( $class, $db, $theme, $name, $text ) {
        return [ { line => 1, code => 'unknown_page', message => 'There is no page called `' . cut($name) . '` in this version of the theme.' } ]
            if !$theme->contract($name);

        if ( $text =~ $NOT_KEPT ) {
            my $above = substr( $text, 0, $-[0] ) =~ s/\r\n?/\n/gr;
            return [ { line => 1 + $above =~ tr/\n//, code => 'unreadable', message => 'There is a character in this line that cannot be stored: delete the line and type it again.' } ];
        }
        my ( $errors, $read ) = $theme->read_source( $name, $text );
        return $read ? $class->missing_records( $db, $read ) : $errors;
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
        my $errors = errors_in( $class, $db, Registry::Theme->version( $data->{base_version}, %where ), @$data{qw(page source)} );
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
