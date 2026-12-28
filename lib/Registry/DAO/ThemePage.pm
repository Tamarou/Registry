# ABOUTME: A tenant's own version of a page: theme_pages of its schema holds one row for each time it was saved.
# ABOUTME: Checks a page against its contract before it is stored, and only ever adds rows.
use 5.42.0;
use Object::Pad;

class Registry::DAO::ThemePage {
    use Carp qw(croak);
    use Mojo::Promise;
    use Registry::DAO::Location;
    use Registry::DAO::ProgramType;
    use Registry::DAO::Tenant;
    use Registry::DAO::ThemeSettings;
    use Registry::PageFormat;
    use Registry::PageFormat::Kinds qw($HIDDEN cut wrong_word);
    use Registry::PageFormat::Mistakes;
    use Registry::PageFormat::Nearest;
    use Registry::PageReader;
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

    my $UUID = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;

    # How often a tenant may save in an hour, all its pages together, and how often when it only puts a page back.
    my $MOST_SAVED    = 60;
    my $MOST_PUT_BACK = 120;

    # Among how many of its newest revisions a page's text is looked for, to see whether it is put back. The server waits
    # for the answer, and texts of one length are compared whole.
    my $MOST_LOOKED_AT = 500;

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

    # The records of this kind (record_kinds of Registry::Theme) that the tenant has, in the order of their names.
    sub records ( $class, $db, $kind ) { return $RECORDS{$kind}{list}->( raw($db) ) }

    # An error for each of these, which are what records_named of Registry::Theme gives, that this tenant does not have.
    my sub not_had ( $db, $named ) {
        my $mistakes = Registry::PageFormat::Mistakes->new;
        my ( %is_there, %all );    # by kind: each short name looked up once, and all records only when one is missing
        for my $record (@$named) {
            my ( $of, $slug, $line ) = @$record{qw(of slug line)};
            my $records = $RECORDS{$of};
            next if $is_there{$of}{$slug} //= $records->{find}->( $db, $slug ) ? 1 : 0;

            $all{$of} //= offered( $records->{list}->($db)->@* );
            $mistakes->add( { line => $line, code => 'unknown_record', message => not_there( $slug, $records->{called}, $all{$of} ) } );
        }
        return [ $mistakes->told ];
    }

    # missing_records( $db, $page ) -> \@errors: one for each option of the page's components that names a record this
    # tenant does not have, with the line of the option. $page is what Registry::Theme's read_source gives, or page_for,
    # and has no other mistake. The page of today may name what is gone tomorrow, so it can be asked again.
    sub missing_records ( $class, $db, $page ) { return not_had( raw($db), Registry::Theme->records_named($page) ) }

    # What is wrong with the page that can be told without reading it, as Registry::PageFormat::Check tells it, or undef.
    my sub error_unread ( $theme, $name, $text ) {
        return { line => 1, code => 'unknown_page', message => 'There is no page called `' . cut($name) . '` in this version of the theme.' }
            if !$theme->contract($name);
        my $too_long = Registry::PageFormat->too_long($text);
        return $too_long if $too_long;
        return undef if $text !~ $NOT_KEPT;
        return { line => 1 + substr( $text, 0, $-[0] ) =~ tr/\n//, code => 'unreadable', message => 'There is a character in this line that cannot be stored: delete the line and type it again.' };
    }

    # A copy of what the caller of save_p gave, with one kind of line end unless it is too long for a page, or death for a fault of the caller.
    my sub page_to_save ($data) {
        my %page = %$data;
        for my $key (@GIVEN) {
            croak "a page to save needs its $key, as plain text" if !defined $page{$key} || ref $page{$key};
        }
        croak 'a page to save needs opened: the id of the newest revision there was, or undef' if !exists $page{opened} || ref $page{opened};
        my %is_known = map { $_ => 1 } @GIVEN, qw(opened make_own);
        my ($unknown) = grep { !$is_known{$_} } sort keys %page;
        croak "a page to save has no $unknown"       if defined $unknown;
        croak 'saved_by must be the uuid of a user' if $page{saved_by} !~ $UUID;
        $page{source} = Registry::PageReader->with_lf( $page{source} ) if !Registry::PageFormat->too_long( $page{source} );
        return \%page;
    }

    my sub check_no_transaction ($db) {
        croak 'save_p makes a transaction of its own, and this handle has one open' if !$db->dbh->{AutoCommit};
        return;
    }

    # The error that this tenant saved too often in the last hour, or undef. A text that is $put_back may be saved for longer.
    my sub too_many_saves ( $db, $put_back ) {
        my $minutes = $db->query( <<~'SQL' )->arrays->flatten;
            SELECT ceil( extract( epoch FROM saved_at + interval '1 hour' - now ) / 60 )::int
            FROM theme_pages, clock_timestamp() AS now
            WHERE saved_at > now - interval '1 hour'
            ORDER BY saved_at DESC
            SQL
        my $times = @$minutes;
        return undef if $times < $MOST_SAVED;
        my $most = $put_back->() ? $MOST_PUT_BACK : $MOST_SAVED;
        return undef if $times < $most;

        # Once this row is an hour old, there are fewer than $most.
        my $wait = $minutes->[ $most - 1 ];
        return { code => 'too_many_saves', message => "Your pages were saved $times times in the last hour. Try again in $wait " . ( $wait == 1 ? 'minute.' : 'minutes.' ) };
    }

    # Whether the page has this text already: that of its $newest revision, or the shipped one when there is none.
    my sub is_there ( $page, $shipped, $newest ) { return $page->{source} eq ( $newest ? $newest->source : $shipped ) }

    # Why this page is not stored, whatever stands in it: { newer } when somebody else saved, { errors } when the tenant
    # saved too often, or undef. The same text comes first: Save pressed twice must not say that somebody else saved.
    my sub refusal ( $db, $page, $shipped, $opened, $newest ) {
        return undef if is_there( $page, $shipped, $newest );
        return { newer => $newest } if $newest && $newest->id ne $opened;
        my $source = $page->{source};
        my $error  = too_many_saves( $db, sub {
            return $source eq $shipped || $db->query( <<~"SQL", $page->{page}, $MOST_LOOKED_AT, $source )->array->[0];
                SELECT EXISTS ( SELECT FROM ( SELECT source FROM theme_pages WHERE page = ? $NEWEST LIMIT ? ) AS lately WHERE source = ? )
                SQL
        } );
        return $error && { errors => [$error] };
    }

    # Stores a page that has no mistake, unless it is there or refused, in the transaction that is open.
    my sub store ( $class, $db, $page, $shipped, $opened ) {

        # For all pages of the tenant, because the limit counts them all. The server waits here with everybody in it, so not
        # for long: a save that cannot have the lock is refused, and nothing is stored.
        $db->query(q{SET LOCAL lock_timeout = '5s'});
        $db->query(q{SELECT pg_advisory_xact_lock( hashtextextended( 'theme_pages:' || current_schema(), 0 ) )});

        my $newest = $class->current( $db, @$page{qw(page base_version)} );
        my $refusal = refusal( $db, $page, $shipped, $opened, $newest );
        return $refusal if $refusal;
        if ( !is_there( $page, $shipped, $newest ) ) {
            my $row = $db->query( "INSERT INTO theme_pages (page, source, base_version, saved_by) VALUES (?, ?, ?, ?) RETURNING $COLUMNS", @$page{@GIVEN} )->hash;
            $newest = $class->new(%$row);
        }
        Registry::DAO::ThemeSettings->use_own($db) if $page->{make_own};
        return { page => $newest };
    }

    # read_p( $db, { page, source, base_version }, %where ) -> a promise of { errors, hints }: what is wrong with this page for the
    # tenant whose schema $db is on, and, when nothing is, what it may show otherwise than was meant (Registry::PageFormat::Hints).
    sub read_p ( $class, $db, $page, %where ) {
        my ( $name, $source, $version ) = @$page{qw(page source base_version)};
        my $error = error_unread( Registry::Theme->version( $version, %where ), $name, $source );
        return Mojo::Promise->resolve( { errors => [$error] } ) if $error;
        $db = raw($db);
        my $tenant = Registry::DAO::Tenant->schema_slug($db);
        return Registry::PageReader->read_p( [ { version => $version, name => $name, source => $source } ], { %where, tenant => $tenant } )->then( sub ($answers) {
            my ( $errors, $records, $hints ) = $answers->[0]->@{qw(errors records hints)};
            $errors = not_had( $db, $records ) if $records;
            return { errors => $errors, hints => $hints // [] };
        } );
    }

    # save_p( $db, { page, source, base_version, saved_by, opened, make_own } ) -> a promise of { errors => [...] }, of
    # { newer => $revision } when somebody saved since the page was opened, or of { page => $revision, hints => [...] }, hints as read_p gives them, if any, whose revision is
    # undef when there is none and the text is the shipped one. opened is the id of the newest revision of this version, as
    # current gives it, that there was when the page was opened, or undef, and make_own shows the tenant's own pages from now on. The promise is rejected for a fault
    # of the caller. $db is on the tenant's schema, with no transaction open, and does one save at a time. %where is what
    # Registry::Theme->version takes. No other code may store a page.
    sub save_p ( $class, $db, $data, %where ) {
        my $saving = eval {
            $db = raw($db);
            my $page = page_to_save($data);
            check_no_transaction($db);
            my ( $name, $source, $version ) = @$page{qw(page source base_version)};
            my $theme = Registry::Theme->version( $version, %where );
            my $error = error_unread( $theme, $name, $source );
            return Mojo::Promise->resolve( { errors => [$error] } ) if $error;

            my $opened = '';
            if ( defined $page->{opened} ) {
                my $revision = $class->revision( $db, $name, $page->{opened} ) // croak "opened must be the id of a revision of $name";
                $opened = $revision->id;
            }

            # What refuses it whatever the text says is asked before anybody reads the text, and again before it is stored. A
            # text that the page has already is read all the same: it may name a record that is gone since.
            my $shipped = Registry::PageReader->with_lf( $theme->source($name) );
            my $refusal = refusal( $db, $page, $shipped, $opened, $class->current( $db, $name, $version ) );
            return Mojo::Promise->resolve($refusal) if $refusal;
            $class->read_p( $db, $page, %where )->then( sub ($read) {
                return { errors => $read->{errors} } if $read->{errors}->@*;

                check_no_transaction($db);
                my $tx     = $db->begin;
                my $answer = store( $class, $db, $page, $shipped, $opened );
                $tx->commit;
                return $answer->{page} && $read->{hints}->@* ? { %$answer, hints => $read->{hints} } : $answer;
            } );
        };
        return $saving // Mojo::Promise->reject($@);
    }

    # The newest revision of $page that was made from version $base_version, or undef.
    sub current ( $class, $db, $page, $base_version ) {
        my $row = raw($db)->query( "SELECT $COLUMNS FROM theme_pages WHERE page = ? AND base_version = ? $NEWEST LIMIT 1", $page, $base_version )->hash;
        return $row ? $class->new(%$row) : undef;
    }

    # The revision of $page with this id, or undef, also when $id is no uuid.
    sub revision ( $class, $db, $page, $id ) {
        return undef if ( $id // '' ) !~ $UUID;
        my $row = raw($db)->query( "SELECT $COLUMNS FROM theme_pages WHERE page = ? AND id = ?", $page, $id )->hash;
        return $row ? $class->new(%$row) : undef;
    }

    # Every revision of $page, or the $most newest, newest first, whatever version it was made from.
    sub revisions ( $class, $db, $page, $most = undef ) {
        return raw($db)->query( "SELECT $COLUMNS FROM theme_pages WHERE page = ? $NEWEST LIMIT ?", $page, $most )->hashes->map( sub { $class->new(%$_) } )->to_array;
    }

    # The $most newest revisions of $page in the same order, each { id, saved_by, saved_at, is_original, number,
    # same_as }: whether it has the text $original, its place among all of the page, of which the oldest is 1, and the
    # number of the first of these revisions that has the same text, or undef when that is itself. A list needs no text,
    # and fifty of them may hold five million characters, so the database gives a hash of each.
    sub saves ( $class, $db, $page, $most, $original ) {
        my $saves = raw($db)->query( <<~"SQL", $original, $page, $page, $most )->hashes->to_array;
            SELECT id, saved_by, saved_at, source = ? AS is_original, md5(source) AS hash, ( SELECT count(*) FROM theme_pages WHERE page = ? ) AS number
            FROM theme_pages WHERE page = ? $NEWEST LIMIT ?
            SQL
        $saves->[$_]{number} -= $_ for keys @$saves;
        my %first;
        for my $save ( reverse @$saves ) {
            my $first = $first{ delete $save->{hash} } //= $save->{number};
            $save->{same_as} = $first == $save->{number} ? undef : $first;
        }
        return $saves;
    }

    # The number that saves gives this revision.
    sub number_of ( $class, $db, $revision ) {
        return raw($db)->query( <<~'SQL', $revision->page, $revision->id )->array->[0];
            SELECT count(*) FROM theme_pages
            WHERE page = ? AND ( saved_at, id ) <= ( SELECT saved_at, id FROM theme_pages WHERE id = ? )
            SQL
    }
}

1;
