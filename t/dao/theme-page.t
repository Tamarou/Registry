#!/usr/bin/env perl
# ABOUTME: A tenant's own version of a page: it is stored only when its contract allows it, and each save adds a revision.
# ABOUTME: What is stored comes back as it was typed, to its own tenant alone, and never for another version of the theme.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Async qw(settle);
use Test::Registry::DB;
use Test::Registry::MadeTheme qw( make_theme write_file write_version );
use Mojo::File qw(path);
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::ThemePage;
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
my %MADE = make_theme(
    { 'pages/made/old.md' => "Old\n", 'pages/made/both.md' => "Both\n" },
    contracts => q[{ map { $_ => { title => 'Made', layout => 'app' } } qw( made/old made/both ) }],
);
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
    is_deeply [ map {"$_->{line} $_->{code}"} @{ $saved->{errors} } ], $expect, "$what: its errors, with their lines";
    is_deeply [ map { rows($_) } sort keys %db ], $before, "$what: the table is as it was";
    return $saved->{errors};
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
