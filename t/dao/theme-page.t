#!/usr/bin/env perl
# ABOUTME: A tenant's own version of a page: it is stored only when its contract allows it, and each save adds a revision.
# ABOUTME: What is stored comes back as it was typed, to its own tenant alone, and never for another version of the theme.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Test::Registry::MadeTheme qw( component_class make_theme write_file write_version );
use Mojo::File qw(path);
use Registry::DAO;
use Registry::DAO::Location;
use Registry::DAO::ProgramType;
use Registry::DAO::Tenant;
use Registry::DAO::ThemePage;
use Registry::Theme;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $test_db = Test::Registry::DB->new;
my $PAGES   = 'Registry::DAO::ThemePage';
my $DETAILS = 'location-management/location-details';
my $SOURCE  = path("themes/1/pages/$DETAILS.md")->slurp('UTF-8');
my $ADMIN   = '11111111-2222-4333-8444-555555555555';

my $registry = $test_db->db->db;
my %tenant   = map { $_ => Registry::DAO::Tenant->provision( $registry, { name => "\u$_", slug => $_, users => [] } ) } qw( east west );

# A connection of its own to the schema of this tenant, or of the platform.
my sub connect_to ($slug) { return Registry::DAO->new( url => $test_db->uri, schema => $slug )->db }
my %db = map { $_ => connect_to($_) } qw( registry east west );

# A theme of two versions. Version 1 has the page made/old and version 2 the page made/new, both have made/both,
# and only version 1 has a component, with an option for each kind of record.
my %MADE = make_theme(
    { 'pages/made/old.md' => "Old\n", 'pages/made/both.md' => "Both\n", 'components/made-pick.html.ep' => "<p>pick</p>\n" },
    contracts  => q[{ map { $_ => { title => 'Made', layout => 'app' } } qw( made/old made/both ) }],
    components => q['MadeForTest::Pick'],
    general    => q['made-pick'],
    besides    => component_class( 'MadeForTest::Pick',
        name    => q{'made-pick'},
        options => q[{ place => { type => 'record', of => 'location' }, kind => { type => 'record', of => 'program-type' }, word => {} }] ),
);
write_version( $MADE{namespace}, 2, contracts => q[{ map { $_ => { title => 'Made', layout => 'app' } } qw( made/new made/both ) }] );
write_file( path( $MADE{root}, 2, 'pages', 'made', "$_.md" ), "Second\n" ) for qw( new both );

my sub given (%but) { return { page => $DETAILS, source => $SOURCE, base_version => 1, saved_by => $ADMIN, %but } }
my sub made  (%but) { return ( given( page => 'made/both', source => "Mine\n", %but ), %MADE ) }
my sub rows ($slug) { return $db{$slug}->query('SELECT * FROM theme_pages ORDER BY saved_at, id')->hashes->to_array }
my sub clear () { $_->query('DELETE FROM theme_pages') for values %db; return }
my sub ids (@pages) { return [ map { $_->id } @pages ] }

# Saves what must be right, and gives the row.
my sub saved_ok ( $db, @args ) {
    my $saved = $PAGES->save( $db, @args );
    is_deeply $saved->{errors} // [], [], 'it is saved';
    return $saved->{page};
}

# Refuses what is wrong: each error as "line code", with nothing stored anywhere. Gives the errors.
my sub refused_ok ( $what, $expect, $db, @args ) {
    my $before = [ map { rows($_) } sort keys %db ];
    my $saved  = $PAGES->save( $db, @args );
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
    my @more = map { saved_ok( $db{east}, given( source => "$_\n\n$SOURCE" ) ) } qw( Third Fourth );
    $tx->commit;
    is $PAGES->current( $db{east}, $DETAILS, 1 )->id, $more[1]->id, 'of two in one transaction the second is current';
    is_deeply ids( $PAGES->revisions( $db{east}, $DETAILS )->@* ), ids( reverse $first, $second, @more ), 'and all four are in order';

    # A clock that gives the same time twice.
    $db{east}->query(q{UPDATE theme_pages SET saved_at = '2026-01-01'});
    my @by_id = reverse sort { $a cmp $b } ids( $first, $second, @more )->@*;
    is $PAGES->current( $db{east}, $DETAILS, 1 )->id, $by_id[0], 'saved at the same time: by id';
    is_deeply ids( $PAGES->revisions( $db{east}, $DETAILS )->@* ), \@by_id, 'and all of them so';

    is $PAGES->current( Registry::DAO->new( url => $test_db->uri, schema => 'east' ), $DETAILS, 1 )->id, $by_id[0], 'a Registry::DAO will do for the connection';
    clear();
};

subtest 'a record that an option names must exist' => sub {
    my $source = "Words\n\n``` made-pick\nplace old-hall\nword old-hall\nkind pottery\n```\n";
    my @args   = made( source => $source );
    my $errors = refused_ok( 'neither is there', [ '4 unknown_record', '6 unknown_record' ], $db{east}, @args );
    like $errors->[0]{message}, qr/\AThere is no location called `old-hall`/,    'the location is named';
    like $errors->[1]{message}, qr/\AThere is no program type called `pottery`/, 'and the program type';

    Registry::DAO::Location->create( $db{east}, { name => 'Old Hall', slug => 'old-hall', time_zone => 'America/New_York' } );
    refused_ok( 'the location is there', ['6 unknown_record'], $db{east}, @args );
    Registry::DAO::ProgramType->create( $db{east}, { name => 'Pottery', slug => 'pottery' } );
    saved_ok( $db{east}, @args );

    my $block = "``` made-pick\nplace no-hall\n```\n\n";
    $errors = $PAGES->save( $db{east}, made( source => $block x 3000 ) )->{errors};
    is_deeply [ scalar @$errors, $errors->[-1]{code} ], [ 101, 'too_many' ], 'of thousands the first hundred are told, as for any other mistake';

    my $long = 'x' x 5000;
    $errors = $PAGES->save( $db{east}, made( source => "``` made-pick\nplace $long\n```\n" ) )->{errors};
    ok length $errors->[0]{message} < 400, 'a long name is cut short';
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
    my $newest  = Registry::Theme->newest;
    my %by      = ( create => { name => 'By Create', slug => 'by_create' }, provision => { name => 'By Provision', slug => 'by_provision', users => [] } );
    for my $method ( sort keys %by ) {
        my $made = Registry::DAO::Tenant->$method( $registry, $by{$method} );
        $registry->query( 'SELECT registry.clone_schema(?)', $made->slug ) if $method eq 'create';
        for my $tenant ( $made, Registry::DAO::Tenant->find( $registry, { slug => $made->slug } ) ) {
            is_deeply [ $tenant->theme_version, $tenant->theme_is_own ], [ $newest, 0 ], "$method: on the newest version, with no theme of its own";
        }
        is_deeply $PAGES->revisions( connect_to( $made->slug ), $DETAILS ), [], "$method: and no pages, though the platform has one";
    }

    # A later version than any that ships, for as long as its class is there: 1 is also the column's default.
    write_version( 'Registry::Theme', 1000 );
    is( Registry::DAO::Tenant->create( $registry, { name => 'Later', slug => 'on_later' } )->theme_version, 1000, 'the newest is asked for, not taken to be 1' );
    is( Registry::DAO::Tenant->create( $registry, { name => 'First', slug => 'on_first', theme_version => 1 } )->theme_version, 1, 'one that is given a version keeps it' );
    unlink grep {-f} map {"$_/Registry/Theme/V1000.pm"} @INC;
    is( Registry::Theme->newest, $newest, 'and that version is gone again' );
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

subtest 'a fault of the caller dies' => sub {
    my sub dies_ok ( $what, $says, $data ) {
        ok !eval { $PAGES->save( $db{east}, $data ); 1 }, "$what: it dies";
        like $@, $says, "$what: and says why";
        is_deeply rows('east'), [], "$what: the table is as it was";
    }
    for my $key (qw( page source base_version saved_by )) {
        my $data = given();
        delete $data->{$key};
        dies_ok( "without $key", qr/needs its $key/, $data );
        dies_ok( "$key is undef", qr/needs its $key/, given( $key => undef ) );
        dies_ok( "$key is a reference", qr/needs its $key/, given( $key => \"'x'" ) );
    }
    dies_ok( 'an unknown key', qr/has no saved_at/, given( saved_at => '2020-01-01' ) );
    dies_ok( "the version '$_'", qr/There is no version/, given( base_version => $_ ) ) for ( 99, 0, -1, '01', 'one', '' );
    dies_ok( "saved by '$_'", qr/uuid/, given( saved_by => $_ ) ) for ( '', 'someone' );
    ok !eval { $PAGES->save( $db{east}, given(), rot => 't' ); 1 }, 'an unknown place of a theme dies too';
};

subtest 'a source that cannot be stored' => sub {
    my $errors = refused_ok( 'a zero byte', ['3 unreadable'], $db{east}, made( source => "One\r\nTwo\nThr\0ee\n" ) );
    like $errors->[0]{message}, qr/cannot be stored/, 'it says so';
    refused_ok( 'in a page with a mistake above it', ['2 unreadable'], $db{east}, made( source => "<b>\r\0" ) );
    refused_ok( 'half a character', ['1 unreadable'], $db{east}, made( source => "a\x{d83d}b" ) );
    refused_ok( '102,401 characters', ['1 too_long'], $db{east}, made( source => 'a' x 102_401 ) );
};

subtest 'two people save at once' => sub {
    my @people = map { connect_to('east') } 1 .. 2;
    $_->query(q{SET lock_timeout = '5s'}) for @people;
    my @open  = map { $_->begin } @people;
    my @saved = map { saved_ok( $people[$_], given( source => "Person $_\n\n$SOURCE" ) ) } 0 .. 1;
    $_->commit for reverse @open;

    is_deeply [ map { $_->{id} } rows('east')->@* ], ids(@saved), 'both are kept';
    is_deeply [ map { $PAGES->current( $_, $DETAILS, 1 )->id } @people ], [ ( $saved[1]->id ) x 2 ], 'and both people get the one that was saved last';
    clear();
};

subtest 'a page comes back as it was saved' => sub {
    my %source = (
        'what a browser sends' => "\x{feff}Caf\x{e9} \x{1f3fa} a\\\\b \\* 'q' \$1 ? :x\r\n\r\nna\x{ef}ve \x{2028}\r\n\r\n",
        'the longest'          => "\x{e9}" x 102_400,
    );
    for my $what ( sort keys %source ) {
        my $saved = saved_ok( $db{east}, made( source => $source{$what} ) );
        ok $saved->source eq $source{$what}, "$what: as it is saved";
        ok $PAGES->current( $db{east}, 'made/both', 1 )->source eq $source{$what}, "$what: and as it is read";
    }
    clear();
};

subtest 'a record of another tenant does not exist here' => sub {
    Registry::DAO::Location->create( $db{west}, { name => 'Secret Kiln Room', slug => 'west-hall', time_zone => 'America/New_York' } );
    Registry::DAO::ProgramType->create( $db{west}, { name => 'Secret Weaving', slug => 'west-type' } );
    my @args = made( source => "``` made-pick\nplace west-hall\n```\n\n``` made-pick\nkind west-type\n```\n" );
    saved_ok( $db{west}, @args );
    for my $slug (qw( east registry )) {
        my $errors = refused_ok( $slug, [ '2 unknown_record', '6 unknown_record' ], $db{$slug}, @args );
        is_deeply [ map { $_->{message} } @$errors ], [
            'There is no location called `west-hall`: use the short name of one you have, or take the block out.',
            'There is no program type called `west-type`: use the short name of one you have, or take the block out.',
        ], "$slug: the messages hold only what was typed";
    }
};

done_testing;
