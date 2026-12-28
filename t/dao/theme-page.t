#!/usr/bin/env perl
# ABOUTME: A tenant's own version of a page: it is stored only when its contract allows it, and each save adds a revision.
# ABOUTME: What is stored comes back as it was typed, to its own tenant alone, and never for another version of the theme.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);

use CommonMark;
use Test::More;
use Test::Registry::Async qw(settle);
use Test::Registry::DB;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::MadeTheme qw( make_theme write_file write_version );
use Test::Registry::ReadingChild qw(reading_child);
use Mojo::File qw( path tempdir );
use Mojo::IOLoop;
use Mojo::Promise;
use Mojo::Server::Daemon;
use Mojo::Util qw(steady_time);
use Mojolicious;
use POSIX ();
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::ThemePage;
use Registry::PageReader;
use Registry::Theme;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $test_db = Test::Registry::DB->new;
my $PAGES   = 'Registry::DAO::ThemePage';
my $DETAILS = 'location-management/location-details';
my $SHIPPED = path("themes/1/pages/$DETAILS.md")->slurp('UTF-8');
my $SOURCE  = $SHIPPED =~ s/"Continue"/"Go on"/r;    # a tenant's own words, because the shipped text is not stored
my $ADMIN   = '11111111-2222-4333-8444-555555555555';

my $registry = $test_db->db->db;
my %tenant   = map { $_ => Registry::DAO::Tenant->provision( $registry, { name => "\u$_", slug => $_, users => [] } ) } qw( east west );

# A connection of its own to the schema of this tenant, or of the platform.
my sub connect_to ($slug) { return Registry::DAO->new( url => $test_db->uri, schema => $slug )->db }
my %db = map { $_ => connect_to($_) } qw( registry east west );

# A theme of two versions. Version 1 has the page made/old and version 2 the page made/new, and both have made/both.
# The page made/slow has so many values that a text which names a hundred others takes longer than it may.
my %MADE = make_theme(
    { 'pages/made/old.md' => "Old\n", 'pages/made/both.md' => "Both\n", 'pages/made/slow.md' => "Slow\n" },
    contracts => q[{
        ( map { $_ => { title => 'Made', layout => 'app' } } qw( made/old made/both ) ),
        'made/slow' => { title => 'Slow', layout => 'app', values => [ map {"some.name$_"} 1 .. 20_000 ] },
    }],
);
my $SLOW = join '', map {"{{some.nbme$_}}\n"} 1 .. 110;
write_version( $MADE{namespace}, 2, contracts => q[{ map { $_ => { title => 'Made', layout => 'app' } } qw( made/new made/both ) }] );
write_file( path( $MADE{root}, 2, 'pages', 'made', "$_.md" ), "Second\n" ) for qw( new both );

my sub given (%but) { return { page => $DETAILS, source => $SOURCE, base_version => 1, saved_by => $ADMIN, %but } }
my sub made  (%but) { return ( given( page => 'made/both', source => "Mine\n", %but ), %MADE ) }
my sub rows ($slug) { return $db{$slug}->query('SELECT * FROM theme_pages ORDER BY saved_at, id')->hashes->to_array }
my sub clear () { $_->query('DELETE FROM theme_pages') for values %db; return }

# Into the table with SQL, so without a check, a limit or a look at who else saved. Gives the id.
my sub plant ( $slug, %but ) { return $db{$slug}->insert( 'theme_pages', given(%but), { returning => 'id' } )->hash->{id} }
my sub ids (@pages) { return [ map { $_->id } @pages ] }

# Saves a page that was opened just before, unless the test says what was open.
my sub save_p ( $db, $data, %where ) {
    my $newest = exists $data->{opened} ? undef : $PAGES->current( $db, @$data{qw( page base_version )} );
    return $PAGES->save_p( $db, { opened => $newest && $newest->id, %$data }, %where );
}

# Saves what must be right, and gives the row.
my sub saved_ok ( $db, @args ) {
    my $saved = settle( save_p( $db, @args ) );
    is_deeply $saved->{errors} // [], [], 'it is saved';
    return $saved->{page};
}

# Refuses what is wrong: each error as "line code", with nothing stored anywhere. Gives the errors.
my sub refused_ok ( $what, $expect, $db, @args ) {
    my $before = [ map { rows($_) } sort keys %db ];
    my $saved  = settle( save_p( $db, @args ) );
    is_deeply [ sort keys %$saved ], ['errors'], "$what: no page comes back";
    is_deeply [ map { ( $_->{line} // '' ) . " $_->{code}" } @{ $saved->{errors} } ], $expect, "$what: its errors, with their lines";
    is_deeply [ map { rows($_) } sort keys %db ], $before, "$what: the table is as it was";
    return $saved->{errors};
}

# Saves with what is wrong for the database: it is rejected, says why, and leaves nothing open.
my sub fails_ok ( $what, $says, $db, $data ) {
    ok !eval { settle( save_p( $db, $data ) ); 1 }, "$what: it is rejected";
    like $@, $says, "$what: and says why";
    ok $db->dbh->{AutoCommit}, "$what: no transaction is open";
    return;
}
my sub is_own ($slug) { return $db{$slug}->query('SELECT is_own FROM theme_settings')->array->[0] }
my sub own_off () { $db{$_}->query('UPDATE theme_settings SET is_own = false') for qw( east west ); return }

# The locks of saves that somebody has, or waits for.
my sub locks ($granted) { return $db{registry}->query( q{SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND granted = ?}, $granted )->array->[0] }

# Makes this table of the tenant east refuse every row, at once or only at the commit, while $code runs.
my sub refusing ( $table, $when, $code ) {
    $db{east}->query(q{CREATE FUNCTION east.refuse_row() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'the test refuses this row'; END $$});
    $db{east}->query( $when eq 'commit'
        ? "CREATE CONSTRAINT TRIGGER refuse_row AFTER INSERT OR UPDATE ON east.$table DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION east.refuse_row()"
        : "CREATE TRIGGER refuse_row BEFORE INSERT OR UPDATE ON east.$table FOR EACH ROW EXECUTE FUNCTION east.refuse_row()" );
    $code->();
    $db{east}->query('DROP FUNCTION east.refuse_row() CASCADE');
    return;
}

# A row for each of these ages, in minutes, with a text of its own.
my sub plant_aged (@minutes) {
    my $number = 0;
    $db{east}->query( q{INSERT INTO theme_pages (page, source, base_version, saved_by, saved_at) VALUES (?, ?, 1, ?, clock_timestamp() - ? * interval '1 minute')},
        $number % 2 ? 'made/both' : 'made/old', 'Planted ' . $number++, $ADMIN, $_ ) for @minutes;
    return;
}

subtest 'a page with a mistake is not saved' => sub {
    saved_ok( $db{east}, given() );
    my $wrong  = $SOURCE =~ s/^text-input city/text-input town/mr . "\n<b>Bold</b>\n";
    my $errors = refused_ok( 'two mistakes', [ '7 unknown_field', '13 html' ], $db{east}, given( source => $wrong ) );
    is_deeply $errors, ( Registry::Theme->version(1)->read_source( $DETAILS, $wrong ) )[0], 'they are what the check says';
    refused_ok( 'without the form', ['1 missing_form'], $db{east}, given( source => "Words\n" ) );
    refused_ok( 'with nothing',     ['1 missing_form'], $db{east}, given( source => '' ) );
    clear();
};

subtest 'an unknown page is refused' => sub {
    for my $name ( 'made/up', "../pages/$DETAILS", "$DETAILS.md", "$DETAILS\n", '', "nul\0/page", uc $DETAILS ) {
        my $errors = refused_ok( $name =~ s/([\0\n])/ord $1/ger, ['1 unknown_page'], $db{east}, given( page => $name ) );
        like $errors->[0]{message}, qr/There is no page called `\Q$name\E`/, 'its name is told';
    }
    my ( $new, %where ) = made( page => 'made/new' );
    refused_ok( 'a page that only version 2 has', ['1 unknown_page'], $db{east}, $new, %where );
    refused_ok( 'a page that only version 1 has', ['1 unknown_page'], $db{east}, made( page => 'made/old', base_version => 2 ) );
    saved_ok( $db{east}, { %$new, base_version => 2 }, %where );
    clear();
};

subtest 'two saves keep both' => sub {
    is $PAGES->current( $db{east}, $DETAILS, 1 ), undef, 'before the first there is no current one';
    is_deeply $PAGES->revisions( $db{east}, $DETAILS ), [], 'nor any other';

    my $first = saved_ok( $db{east}, given() );
    is $first->$_, given()->{$_}, "$_ is kept" for qw( page source base_version saved_by );
    like $first->id, qr/\A[0-9a-f-]{36}\z/, 'it has an id';
    like $first->saved_at, qr/\A\d{4}-\d\d-\d\d /, 'and the time';
    my $second = saved_ok( $db{east}, given( source => "Second\n\n$SOURCE" ) );
    is $PAGES->current( $db{east}, $DETAILS, 1 )->id, $second->id, 'the second is current';
    is_deeply ids( $PAGES->revisions( $db{east}, $DETAILS )->@* ), ids( $second, $first ), 'both are there, newest first';
    is $PAGES->revisions( $db{east}, $DETAILS )->[1]->source, $SOURCE, 'the first as it was';

    my $tx   = $db{east}->begin;
    my @more = map { plant( 'east', source => "$_\n\n$SOURCE" ) } qw( Third Fourth );
    $tx->commit;
    is $PAGES->current( $db{east}, $DETAILS, 1 )->id, $more[1], 'of two in one transaction the second is current';
    is_deeply ids( $PAGES->revisions( $db{east}, $DETAILS )->@* ), [ reverse ids( $first, $second )->@*, @more ], 'and all four are in order';

    # A clock that gives the same time twice.
    $db{east}->query(q{UPDATE theme_pages SET saved_at = '2026-01-01'});
    my @by_id = reverse sort { $a cmp $b } ids( $first, $second )->@*, @more;
    is $PAGES->current( $db{east}, $DETAILS, 1 )->id, $by_id[0], 'saved at the same time: by id';
    is_deeply ids( $PAGES->revisions( $db{east}, $DETAILS )->@* ), \@by_id, 'and all of them so';

    is $PAGES->current( Registry::DAO->new( url => $test_db->uri, schema => 'east' ), $DETAILS, 1 )->id, $by_id[0], 'a Registry::DAO will do for the connection';
    clear();
};

subtest 'one tenant never sees the pages of another' => sub {
    my %saved = map { $_ => saved_ok( $db{$_}, given( source => "Of $_\n\n$SOURCE" ) ) } sort keys %db;
    for my $slug ( sort keys %db ) {
        is $PAGES->current( $db{$slug}, $DETAILS, 1 )->id, $saved{$slug}->id, "$slug: its own is current";
        is_deeply ids( $PAGES->revisions( $db{$slug}, $DETAILS )->@* ), ids( $saved{$slug} ), "$slug: and the only one";
    }
    $db{west}->query('DELETE FROM theme_pages');
    is $PAGES->current( $db{west}, $DETAILS, 1 ), undef, 'one without any is not given another\'s';
    clear();
};

subtest 'a new tenant starts on the newest theme with no pages' => sub {
    saved_ok( $db{registry}, given() );
    my %by = ( create => { name => 'By Create', slug => 'by_create' }, provision => { name => 'By Provision', slug => 'by_provision', users => [] } );
    for my $method ( sort keys %by ) {
        my $tenant = Registry::DAO::Tenant->$method( $registry, $by{$method} );
        $registry->query( 'SELECT registry.clone_schema(?)', $tenant->slug ) if $method eq 'create';
        is_deeply $PAGES->revisions( connect_to( $tenant->slug ), $DETAILS ), [], "$method: it has no pages, though the platform has one";
        is_deeply connect_to( $tenant->slug )->query('SELECT version, is_own FROM theme_settings')->arrays->to_array,
            $method eq 'create' ? [] : [ [ Registry::Theme->newest, 0 ] ], "$method: " . ( $method eq 'create' ? 'which does nothing about themes' : 'it is on the newest version, with no theme of its own' );
    }
    clear();
};

subtest 'own pages of two versions do not mix' => sub {
    my $of_one = saved_ok( $db{east}, made( source => "One\n" ) );
    my $of_two = saved_ok( $db{east}, made( source => "Two\n", base_version => 2 ) );
    is $PAGES->current( $db{east}, 'made/both', 1 )->id, $of_one->id, 'version 1 has its own, though the other is newer';
    is $PAGES->current( $db{east}, 'made/both', 2 )->id, $of_two->id, 'and version 2';
    is $PAGES->current( $db{east}, 'made/both', 3 ), undef, 'and another version none';
    is_deeply ids( $PAGES->revisions( $db{east}, 'made/both' )->@* ), ids( $of_two, $of_one ), 'the revisions are those of both';
    is_deeply $PAGES->revisions( $db{east}, 'made/old' ), [], 'another page has none';
    clear();
};

subtest 'a fault of the caller rejects' => sub {
    my sub rejects_ok ( $what, $says, $data, @where ) {
        my $promise = eval { $PAGES->save_p( $db{east}, $data, @where ) };
        isa_ok $promise, 'Mojo::Promise', "$what: nothing is thrown, and what comes back";
        ok !eval { settle($promise); 1 }, "$what: it is rejected";
        like $@, $says, "$what: and says why";
        is_deeply rows('east'), [], "$what: the table is as it was";
    }
    my sub first_save (%but) { return given( opened => undef, %but ) }
    for my $key (qw( page source base_version saved_by )) {
        my $data = first_save();
        delete $data->{$key};
        rejects_ok( "without $key", qr/needs its $key/, $data );
        rejects_ok( "$key is undef", qr/needs its $key/, first_save( $key => undef ) );
        rejects_ok( "$key is a reference", qr/needs its $key/, first_save( $key => \"'x'" ) );
    }
    rejects_ok( 'without opened', qr/needs opened/, given() );
    rejects_ok( 'opened is a reference', qr/needs opened/, first_save( opened => \'x' ) );
    rejects_ok( 'an unknown key', qr/has no saved_at/, first_save( saved_at => '2020-01-01' ) );
    rejects_ok( 'no hash', qr/HASH/, 'x' );
    rejects_ok( "the version '$_'", qr/There is no version/, first_save( base_version => $_ ) ) for ( 99, 0, -1, '01', 'one', '' );
    rejects_ok( "saved by '$_'", qr/uuid/, first_save( saved_by => $_ ) ) for ( '', 'someone', "$ADMIN\n" );
    rejects_ok( 'an unknown place of a theme', qr/not rot/, first_save(), rot => 't' );

    my $tx = $db{east}->begin;
    rejects_ok( 'a transaction is open', qr/transaction/, first_save() );
    rejects_ok( 'a transaction is open, and the page has a mistake', qr/transaction/, first_save( source => "Words\n" ) );
    ok !$db{east}->dbh->{AutoCommit}, 'and it is still open, for whoever opened it';
    undef $tx;

    # Opened while the page was read.
    my $promise = $PAGES->save_p( $db{east}, first_save() );
    $tx = $db{east}->begin;
    ok !eval { settle($promise); 1 }, 'one that was opened since: it is rejected too';
    like $@, qr/transaction/, 'and says why';
    ok !$db{east}->dbh->{AutoCommit}, 'and leaves it open';
    undef $tx;
    is_deeply rows('east'), [], 'and nothing is stored';
};

subtest 'a source that cannot be stored' => sub {
    my $errors = refused_ok( 'a zero byte', ['3 unreadable'], $db{east}, made( source => "One\r\nTwo\nThr\0ee\n" ) );
    like $errors->[0]{message}, qr/cannot be stored/, 'it says so';
    refused_ok( 'in a page with a mistake above it', ['2 unreadable'], $db{east}, made( source => "<b>\r\0" ) );
    refused_ok( 'half a character', ['1 unreadable'], $db{east}, made( source => "a\x{d83d}b" ) );
    refused_ok( '102,401 characters', ['1 too_long'], $db{east}, made( source => 'a' x 102_401 ) );
};

subtest 'two processes save at once' => sub {
    for my $round ( 1 .. 20 ) {
        my $opened = plant( 'east', source => "Round $round\n\n$SOURCE" );
        my $before = rows('east')->@*;

        # Both have read the page and wait here, so that they come to the table at one moment.
        my $gate = connect_to('east');
        my $tx   = $gate->begin;
        $gate->query(q{SELECT pg_advisory_xact_lock( hashtextextended( 'theme_pages:east', 0 ) )});
        my @people;
        for my $person ( 1, 2 ) {
            pipe my $from, my $to or die "pipe: $!";
            my $pid = fork // die "fork: $!";
            if ( !$pid ) {
                my $told = eval {
                    forget_inherited_handles();
                    Mojo::IOLoop->reset;
                    my $db    = connect_to('east');
                    my $saved = settle( $PAGES->save_p( $db, given( source => "Round $round, person $person\n\n$SOURCE", opened => $opened ) ) );
                    join ' ', map { $_, $_ eq 'errors' ? $saved->{errors}[0]{code} : $saved->{$_}->id } sort keys %$saved;
                } // "died $@";
                syswrite $to, $told;
                POSIX::_exit(0);
            }
            close $to;
            push @people, { pid => $pid, from => $from };
        }
        my $deadline = steady_time() + 20;
        select undef, undef, undef, 0.005 while locks(0) < 2 && steady_time() < $deadline;
        my $both_wait = is locks(0), 2, "round $round: both wait for the lock";
        $tx->commit;
        my %told;
        for my $person (@people) {
            my $told = do { local $/; readline $person->{from} };
            reap( $person->{pid} );
            my ( $what, $id ) = split / /, $told, 2;
            push $told{$what}->@*, $id;
        }
        my $rows = rows('east');
        is_deeply \%told, { page => [ $rows->[-1]{id} ], newer => [ $rows->[-1]{id} ] }, "round $round: one is stored, and the other is given that one";
        is scalar @$rows, $before + 1, "round $round: there is one row more";
        clear();
        last if !$both_wait;    # the next rounds would each wait as long
    }
};

subtest 'the same text stores nothing' => sub {
    my sub unchanged_ok ( $what, $expect, $data, %where ) {
        for my $make_own ( 0, 1 ) {
            own_off();
            my $before = rows('east');
            my $saved  = settle( $PAGES->save_p( $db{east}, { %$data, make_own => $make_own }, %where ) );
            is_deeply [ keys %$saved ], ['page'], "$what: it counts as saved";
            is $saved->{page} && $saved->{page}->id, $expect, "$what: with the revision there is";
            is_deeply rows('east'), $before, "$what: the table is as it was";
            is is_own('east'), $make_own, "$what: is_own is $make_own";
        }
    }
    unchanged_ok( 'the shipped text, without a revision', undef, given( source => $SHIPPED, opened => undef ) );
    unchanged_ok( 'the same with other line ends', undef, given( source => $SHIPPED =~ s/\n/\r\n/gr, opened => undef ) );

    my $first  = saved_ok( $db{east}, given( opened => undef ) );
    unchanged_ok( 'the newest, opened before there was one', $first->id, given( opened => undef ) );
    my $second = saved_ok( $db{east}, given( source => "Second\n\n$SOURCE" ) );
    unchanged_ok( 'the newest, opened before it', $second->id, given( source => "Second\n\n$SOURCE", opened => $first->id ) );
    unchanged_ok( 'the newest, opened as it is',  $second->id, given( source => "Second\n\n$SOURCE", opened => $second->id ) );

    # One that is there and not the newest is a change.
    my $third = saved_ok( $db{east}, given( opened => $second->id ) );
    isnt $third->id, $first->id, 'an earlier text is stored again';
    my $back = saved_ok( $db{east}, given( source => $SHIPPED, opened => $third->id ) );
    is $back && $back->source, $SHIPPED, 'and so is the shipped one, once there is a revision';
    own_off();
    clear();
};

subtest 'a newer revision is given back' => sub {
    my $other  = '99999999-2222-4333-8444-555555555555';
    my $first  = saved_ok( $db{east}, given() );
    my $second = saved_ok( $db{east}, given( source => "Second\n\n$SOURCE", saved_by => $other ) );
    for my $case ( [ 'the one before it', $first->id ], [ 'none', undef ] ) {
        my ( $what, $opened ) = @$case;
        for my $source ( "Third\n\n$SOURCE", $SOURCE, $SHIPPED ) {
            my $before = rows('east');
            my $saved  = settle( $PAGES->save_p( $db{east}, given( source => $source, opened => $opened, make_own => 1 ) ) );
            is_deeply [ keys %$saved ], ['newer'], "$what was open: it is not saved";
            is_deeply [ map { $saved->{newer}->$_ } qw( id source saved_by ) ], [ $second->id, "Second\n\n$SOURCE", $other ], 'the newer one comes back, with its text and who saved it';
            is_deeply rows('east'), $before, 'the table is as it was';
            is is_own('east'), 0, 'and is_own';
        }
    }

    # The shipped pages are shown again. The newest revision is still the one that was open.
    $db{east}->query('UPDATE theme_settings SET is_own = true');
    own_off();
    my $third = saved_ok( $db{east}, given( source => "Third\n\n$SOURCE", opened => uc $second->id, make_own => 1 ) );
    is $PAGES->current( $db{east}, $DETAILS, 1 )->id, $third->id, 'with the newest id it is stored, though is_own was set back';
    is is_own('east'), 1, 'and is_own is set';

    # A tenant that went on to another version has none there yet, so nobody saved.
    my ( $data, %where ) = made( opened => undef );
    my $of_one = saved_ok( $db{east}, $data, %where );
    my $of_two = saved_ok( $db{east}, { %$data, base_version => 2, opened => $of_one->id }, %where );
    is $of_two->base_version, 2, 'a revision of another version may have been open';
    own_off();
    clear();
};

subtest 'opened must be a revision of this page' => sub {
    my $id = plant('east');
    my ( $data, %where ) = made( opened => undef );
    my %opened = (
        'that of another page'   => saved_ok( $db{east}, $data, %where )->id,
        'that of another tenant' => plant('west'),
        'one that nobody has'    => '12345678-1234-4234-8234-123456789abc',
        'x'                      => 'x',
        'nothing'                => '',
        'one with a line end'    => "$id\n",
    );
    my $before = [ map { rows($_) } sort keys %db ];
    for my $what ( sort keys %opened ) {
        for my $source ( "New\n\n$SOURCE", $SOURCE ) {
            fails_ok( $what, qr/opened must be the id of a revision of \Q$DETAILS\E/, $db{east}, given( source => $source, opened => $opened{$what} ) );
        }
        is $PAGES->revision( $db{east}, $DETAILS, $opened{$what} ), undef, "$what: and it is no revision of this page";
    }
    is $PAGES->revision( $db{east}, $DETAILS, undef ), undef, 'nor is undef';
    is $PAGES->revision( $db{east}, $DETAILS, $id )->source, $SOURCE, 'the id of one gives it';
    is_deeply [ map { rows($_) } sort keys %db ], $before, 'the table is as it was';
    clear();
};

subtest 'only the newest revisions' => sub {
    my @ids = reverse map { plant( 'east', source => "$_\n" ) } 1 .. 4;
    is_deeply ids( $PAGES->revisions( $db{east}, $DETAILS, $_ )->@* ), [ grep {defined} @ids[ 0 .. $_ - 1 ] ], "$_ at most" for 1, 3, 4;
    is_deeply ids( $PAGES->revisions( $db{east}, $DETAILS, 9 )->@* ), \@ids, 'all when there are fewer';
    is_deeply ids( $PAGES->revisions( $db{east}, $DETAILS )->@* ), \@ids, 'and all when no number is given';
    clear();
};

subtest 'line ends are made one kind' => sub {
    my $lf   = "One\n\nTwo\n";
    my %text = ( CRLF => $lf =~ s/\n/\r\n/gr, CR => $lf =~ s/\n/\r/gr, LF => $lf );
    for my $first ( sort keys %text ) {
        my $saved = saved_ok( $db{east}, made( source => $text{$first} ) );
        is $saved->source, $lf, "$first is stored with LF";
        is saved_ok( $db{east}, made( source => $text{$_} ) )->id, $saved->id, "$_ after $first is the same text" for sort keys %text;
        clear();
    }
    my $wrong = "One\n\nTwo\n\n<b>Bold</b>\n";
    refused_ok( 'LF: an error',   ['5 html'], $db{east}, made( source => $wrong ) );
    refused_ok( 'CRLF: an error', ['5 html'], $db{east}, made( source => $wrong =~ s/\n/\r\n/gr ) );
    refused_ok( 'CR: an error',   ['5 html'], $db{east}, made( source => $wrong =~ s/\n/\r/gr ) );
};

subtest 'line ends do not make a page too long' => sub {
    my $longest = ( 'a' x 99 . "\n" ) x 1_024;
    is length $longest, 102_400, 'as many characters as a page may have';
    is saved_ok( $db{east}, made( source => $longest =~ s/\n/\r\n/gr ) )->source, $longest, 'with CRLF it is stored';
    clear();
    refused_ok( 'one character more', ['1 too_long'], $db{east}, made( source => "a$longest" =~ s/\n/\r\n/gr ) );
};

subtest 'make_own is in the same transaction' => sub {
    for my $table (qw( theme_pages theme_settings )) {
        for my $when (qw( once commit )) {
            refusing( $table, $when, sub {
                fails_ok( "$table refuses at $when", qr/the test refuses/, $db{east}, given( make_own => 1 ) );
            } );
            is_deeply rows('east'), [], 'no page is stored';
            is is_own('east'), 0, 'and is_own is as it was';
        }
    }
    saved_ok( $db{east}, given( make_own => 1 ) );
    is is_own('east'), 1, 'without that both are stored';
    is is_own('west'), 0, 'for this tenant alone';
    is $db{east}->query('SELECT version FROM theme_settings')->array->[0], 1, 'on the version it has';

    # The version stays, and a tenant from before the table has no row.
    $db{east}->query('UPDATE theme_settings SET version = 2, is_own = false');
    saved_ok( $db{east}, given( make_own => 1 ) );
    is_deeply $db{east}->query('SELECT version, is_own FROM theme_settings')->arrays->to_array, [ [ 2, 1 ] ], 'also when that is another';
    $db{east}->query('DELETE FROM theme_settings');
    saved_ok( $db{east}, given( make_own => 1 ) );
    is_deeply $db{east}->query('SELECT version, is_own FROM theme_settings')->arrays->to_array, [ [ 1, 1 ] ], 'one without the row is on version 1';
    own_off();
    clear();
};

subtest 'a failed save holds nobody up' => sub {
    my $other = connect_to('east');
    $_->query(q{SET lock_timeout = '2s'}) for $db{east}, $other;
    for my $when (qw( once commit )) {
        refusing( 'theme_pages', $when, sub {
            fails_ok( "it fails at $when", qr/the test refuses/, $db{east}, given() );
        } );
        is locks(1), 0, 'the lock is gone';
        saved_ok( $other, given( source => "Of another\n\n$SOURCE" ) );
        saved_ok( $db{east}, given( source => "Of the same\n\n$SOURCE" ) );
        is scalar rows('east')->@*, 2, 'the next on another handle and on the same are stored';
        clear();
    }
    $db{east}->query('RESET lock_timeout');
};

subtest 'one tenant never waits for the lock of another' => sub {
    my $holder = connect_to('east');
    my $tx     = $holder->begin;
    $holder->query(q{SELECT pg_advisory_xact_lock( hashtextextended( 'theme_pages:east', 0 ) )});
    fails_ok( 'its own tenant waits for it, and not for ever', qr/lock timeout/, $db{east}, given() );
    saved_ok( $db{west}, given() );
    is scalar rows('west')->@*, 1, 'another is stored meanwhile';
    $tx->commit;
    saved_ok( $db{east}, given() );
    clear();
};

subtest 'sixty saves an hour' => sub {
    my sub refused_until ( $what, $minutes, $data, $times = 60 ) {
        my $errors = refused_ok( $what, [' too_many_saves'], $db{east}, $data );
        is_deeply $errors, [ { code => 'too_many_saves', message => "Your pages were saved $times times in the last hour. Try again in $minutes." } ], "$what: when to try again, and no line";
    }

    # In no order, and with some that are too old to count.
    plant_aged( 90, 61, ( map { $_ / 2 } 1 .. 59 ) );
    saved_ok( $db{east}, given( source => "The 60th\n\n$SOURCE" ) );
    clear();
    plant_aged( 48.5, 61, 90, ( map { $_ / 2 } 1 .. 59 ) );
    refused_until( 'the 61st', '12 minutes', given( make_own => 1 ) );
    is is_own('east'), 0, 'nor is is_own set';
    saved_ok( $db{west}, given() );

    # The row that has to grow old is the 60th, not the oldest.
    clear();
    plant_aged( 59.5, 58.5, 30.5, ( map { $_ / 2 } 1 .. 59 ) );
    refused_until( 'after 62', '30 minutes', given(), 62 );
    clear();
    plant_aged( 59.5, (1) x 59 );
    refused_until( 'just before', '1 minute', given() );
    clear();
    plant_aged( 59.99, (1) x 59 );
    refused_until( 'less than a second before', '1 minute', given() );
    select undef, undef, undef, 0.7;
    saved_ok( $db{east}, given() );
    is scalar rows('east')->@*, 61, 'once the oldest is an hour old, it is stored';
    clear();
};

subtest 'a text the page had before is let through' => sub {
    my $old = "Long ago\n\n$SOURCE";
    plant( 'east', source => $old, saved_at => '2026-01-01' );
    plant( 'east', saved_at => '2026-01-02' );
    plant_aged( map { $_ / 4 } 1 .. 60 );
    refused_ok( 'a new text', [' too_many_saves'], $db{east}, given( source => "New\n\n$SOURCE" ) );
    my ( $data, %where ) = made( source => "Mine\n" );
    plant( 'east', page => 'made/old', source => "Mine\n", saved_at => '2026-01-01' );
    refused_ok( 'a text that another page had', [' too_many_saves'], $db{east}, $data, %where );
    my $back = saved_ok( $db{east}, given( source => $old ) );
    is $back->source, $old, 'an old one is stored';
    is saved_ok( $db{east}, given( source => $SHIPPED ) )->source, $SHIPPED, 'and the shipped one';

    plant_aged( (20) x 57 );
    saved_ok( $db{east}, given( source => $old ) );
    is $db{east}->query(q{SELECT count(*) FROM theme_pages WHERE saved_at > now() - interval '1 hour'})->array->[0], 120, 'the 120th is one';
    for my $source ( $SHIPPED, $SOURCE ) {
        my $errors = refused_ok( 'after 120', [' too_many_saves'], $db{east}, given( source => $source ) );
        like $errors->[0]{message}, qr/saved 120 times in the last hour\. Try again in 40 minutes\.\z/, 'and says when';
    }
    is saved_ok( $db{east}, given( source => $old ) )->source, $old, 'the newest text is still no error';
    clear();
};

subtest 'a slow page is not saved' => sub {
    my @slow = ( given( page => 'made/slow', source => $SLOW, opened => undef ), %MADE );
    refused_ok( 'a slow one', [' too_slow'], $db{east}, @slow );

    my @line = map { Registry::PageReader->read_p( [ { version => 1, name => 'made/slow', source => $SLOW } ], { tenant => 'east', %MADE } ) } 1 .. 4;
    refused_ok( 'one that finds the line full', [' busy'], $db{east}, given() );
    saved_ok( $db{west}, given() );
    settle( Mojo::Promise->all(@line) );
    clear();

    reading_child()->then( sub ($pid) { kill KILL => $pid } );
    ok !eval { settle( $PAGES->save_p( $db{east}, @slow ) ); 1 }, 'its process dies: it is rejected';
    like $@, qr/ended by signal 9/, 'and says why';
    is_deeply rows('east'), [], 'nothing is stored';
};

subtest 'no transaction is open while it reads' => sub {
    my $pid   = $db{east}->pid;
    my $state = sub { return $db{registry}->query( 'SELECT state, xact_start FROM pg_stat_activity WHERE pid = ?', $pid )->array };
    {
        my $tx = $db{east}->begin;
        $db{east}->query('SELECT 1');
        is $state->()[0], 'idle in transaction', 'one that is open would be seen';
    }
    my ( @seen, $ended );
    my $saving = $PAGES->save_p( $db{east}, given( page => 'made/slow', source => $SLOW, opened => undef ), %MADE )->finally( sub { $ended = 1 } );
    my $look   = Mojo::IOLoop->recurring( 0.02 => sub { push @seen, $state->() if !$ended } );
    settle($saving);
    Mojo::IOLoop->remove($look);
    cmp_ok scalar @seen, '>', 5, 'it was looked at while the page was read';
    is_deeply [ grep { $_->[0] ne 'idle' || defined $_->[1] } @seen ], [], 'and never had a transaction';
};

subtest 'a browser that leaves during the reading' => sub {
    my @warned;
    local $SIG{__WARN__} = sub ($warning) { push @warned, $warning };
    my ( $app, $answer, $left ) = ( Mojolicious->new );
    $app->log->level('fatal');
    $app->routes->get('/save')->to( cb => sub ($c) {
        my $tx = $c->render_later->tx;
        $tx->on( finish => sub { $left = !$answer } );
        $PAGES->save_p( $db{east}, given( opened => undef, make_own => 1 ) )
            ->then( sub ($saved) {
                $answer = $saved;
                $c->render( text => 'saved' ) if $tx;    # named here, or it would be gone and nothing could be rendered
            } )
            ->catch( sub ($death) { $answer = { death => $death } } );
    } );
    my $server = Mojo::Server::Daemon->new( app => $app, listen => ['http://127.0.0.1'], silent => 1 )->start;

    # The process that reads is held until the server has seen the browser go.
    my $reading = reading_child()->then( sub ($pid) {
        kill STOP => $pid;
        return $pid;
    } );
    my $browser = Mojo::IOLoop->client( { port => $server->ports->[0] } => sub ( $, $error, $stream ) {
        $stream->write("GET /save HTTP/1.1\r\nHost: localhost\r\n\r\n");

        # Not close, because the held process has this end of the connection too.
        $reading->then( sub { shutdown $stream->handle, 2 } );
    } );
    my $deadline = steady_time() + 10;
    my $wait     = sub ($until) { Mojo::IOLoop->one_tick while !$until->() && steady_time() < $deadline };
    my $tick     = Mojo::IOLoop->recurring( 0.05 => sub { } );
    $wait->( sub {$left} );
    ok $left, 'the browser left before there was an answer';
    is_deeply rows('east'), [], 'and before anything was stored';
    $reading->then( sub ($pid) { kill CONT => $pid } );
    $wait->( sub {$answer} );
    Mojo::IOLoop->one_tick for 1 .. 3;
    Mojo::IOLoop->remove($tick);
    is_deeply [ keys %{ $answer // {} } ], ['page'], 'the promise settles all the same';
    is_deeply [ map { $_->{source} } rows('east')->@* ], [$SOURCE], 'the page is stored';
    is is_own('east'), 1, 'and is_own set';
    is_deeply \@warned, [], 'no rejection is left over';
    own_off();
    clear();
};

# The processes that parse a text while $code runs, this one or another, each as often as it does.
my sub parsed_by ($code) {
    my $dir   = tempdir;
    my $file  = $dir->child('parsed');
    my $parse = CommonMark->can('parse_document');
    no warnings 'redefine';
    local *CommonMark::parse_document = sub ( $class, $source, @more ) {
        open my $handle, '>>', "$file" or die "$file: $!";
        syswrite $handle, "$$\n";
        return $class->$parse( $source, @more );
    };
    $code->();
    return -f $file ? [ split /\n/, $file->slurp ] : [];
}

subtest 'the server itself reads no text, and nobody reads one that cannot be stored' => sub {
    my $front = 'tenant-storefront/program-listing';
    my $list  = sub ($words) { return "# $words\n\n``` program-list\nprogram-type afterschool\n```\n" };
    my $given = sub ( $words, %but ) { return given( page => $front, source => $list->($words), %but ) };
    my $by    = parsed_by( sub { saved_ok( $db{east}, $given->('One') ) } );
    is scalar @$by, 1, 'a page that names a record is read once';
    is_deeply [ grep { $_ == $$ } @$by ], [], 'by another process';
    $by = parsed_by( sub { refused_ok( 'a record that is not there', ['4 unknown_record'], $db{east}, $given->( 'x', source => $list->('x') =~ s/afterschool/no-such/r ) ) } );
    is_deeply [ scalar @$by, scalar grep { $_ == $$ } @$by ], [ 1, 0 ], 'and so is one that names none there is';

    my $newest = $PAGES->current( $db{east}, $front, 1 )->id;
    $by = parsed_by( sub { is_deeply [ keys settle( $PAGES->save_p( $db{east}, $given->( 'Late', opened => undef ) ) )->%* ], ['newer'], 'one that is late is told of the newer one' } );
    is_deeply $by, [], 'and is not read';

    plant_aged( map { $_ / 2 } 1 .. 60 );
    $by = parsed_by( sub { refused_ok( 'after sixty', [' too_many_saves'], $db{east}, $given->('Too many') ) } );
    is_deeply $by, [], 'nor is one too many';
    clear();
};

subtest 'what changed while a text was read counts' => sub {
    my $opened = plant('east');
    for my $case ( [ newer => sub { plant( 'east', source => "Meanwhile\n\n$SOURCE" ) } ], [ errors => sub { plant_aged( (1) x 60 ) } ] ) {
        my ( $what, $meanwhile ) = @$case;
        reading_child()->then( sub ($) { $meanwhile->() } );
        my $before = rows('east')->@*;
        my $saved  = settle( $PAGES->save_p( $db{east}, given( source => "Mine\n\n$SOURCE", opened => $opened ) ) );
        is_deeply [ keys %$saved ], [$what], "$what: it is asked again under the lock";
        is_deeply [ grep { $_->{source} =~ /\AMine/ } rows('east')->@* ], [], 'and not stored';
        $db{east}->query( 'DELETE FROM theme_pages WHERE id <> ?', $opened );
    }
    clear();
};

subtest 'a page comes back as it was saved' => sub {
    my %source = (
        'what a browser sends' => "\x{feff}Caf\x{e9} \x{1f3fa} a\\\\b \\* 'q' \$1 ? :x\r\n\r\nna\x{ef}ve \x{2028}\r\n\r\n",
        'the longest'          => "\x{e9}" x 102_400,
    );
    for my $what ( sort keys %source ) {
        my $saved = saved_ok( $db{east}, made( source => $source{$what} ) );
        my $stored = $source{$what} =~ s/\r\n/\n/gr;
        ok $saved->source eq $stored, "$what: as it is saved";
        ok $PAGES->current( $db{east}, 'made/both', 1 )->source eq $stored, "$what: and as it is read";
    }
    clear();
};

done_testing;
