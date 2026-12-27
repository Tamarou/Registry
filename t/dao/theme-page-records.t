#!/usr/bin/env perl
# ABOUTME: A location or program type that a page's option names must be there for the page to be saved.
# ABOUTME: The message for one that is not says what to write in its place, from what this tenant has and no other.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Async qw(settle);
use Test::Registry::DB;
use Test::Registry::MadeTheme qw( component_class make_theme );
use Registry::DAO;
use Registry::DAO::Location;
use Registry::DAO::ProgramType;
use Registry::DAO::Tenant;
use Registry::DAO::ThemePage;
use Registry::Theme;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $test_db = Test::Registry::DB->new;
my $PAGES   = 'Registry::DAO::ThemePage';
my $PAGE    = 'made/page';
my $ADMIN   = '11111111-2222-4333-8444-555555555555';

my $registry = $test_db->db->db;
my %db       = ( registry => $registry );
for my $slug (qw( east west )) {
    Registry::DAO::Tenant->provision( $registry, { name => "\u$slug", slug => $slug, users => [] } );
    $db{$slug} = Registry::DAO->new( url => $test_db->uri, schema => $slug )->db;
}

# A theme with one page, and a component with an option for each kind of record.
my %MADE = make_theme(
    { "pages/$PAGE.md" => "Made\n", 'components/made-pick.html.ep' => "<p>pick</p>\n" },
    contracts  => qq[{ '$PAGE' => { title => 'Made', layout => 'app' } }],
    components => q['MadeForTest::Pick'],
    general    => q['made-pick'],
    besides    => component_class( 'MadeForTest::Pick',
        name    => q{'made-pick'},
        options => q[{ place => { type => 'record', of => 'location' }, kind => { type => 'record', of => 'program-type' }, word => {} }] ),
);

my sub save ( $db, $source ) {
    my $newest = $PAGES->current( $db, $PAGE, 1 );
    return settle( $PAGES->save_p( $db, { page => $PAGE, source => $source, base_version => 1, saved_by => $ADMIN, opened => $newest && $newest->id }, %MADE ) );
}
my sub saved_ok ( $db, $source, $what = 'it is saved' ) {
    my $saved = save( $db, $source );
    is_deeply $saved->{errors} // [], [], $what;
    return $saved->{page};
}

# Refuses this page with these errors, each as "line code", and stores nothing. Gives their messages.
my sub refused_ok ( $what, $expect, $db, $source ) {
    my $rows   = sub { return $db->query('SELECT count(*) FROM theme_pages')->array->[0] };
    my $before = $rows->();
    my $saved  = save( $db, $source );
    is_deeply [ map {"$_->{line} $_->{code}"} @{ $saved->{errors} } ], $expect, "$what: its errors, with their lines";
    is $rows->(), $before, "$what: and nothing is stored";
    return map { $_->{message} } @{ $saved->{errors} };
}

# A block that names these, and the one message about it at the tenant east.
my sub block (@lines) { return join "\n", '``` made-pick', @lines, '```', '', '' }
my sub message ($line) { return ( refused_ok( $line =~ s/\A(.{30}).+/$1.../r, ['2 unknown_record'], $db{east}, block($line) ) )[0] }

my sub place ( $name, @slug ) { return Registry::DAO::Location->create( $db{east}, { name => $name, time_zone => 'America/New_York', @slug ? ( slug => @slug ) : () } ) }
my sub kind  ( $name, @slug ) { return Registry::DAO::ProgramType->create( $db{east}, { name => $name, @slug ? ( slug => @slug ) : () } ) }
my sub clear () { $db{east}->query("DELETE FROM $_") for qw( theme_pages locations program_types ); return }
clear();    # a new tenant has program types

subtest 'a record that an option names must exist' => sub {
    my $source = "Words\n\n" . block( 'place old-hall', 'word old-hall', 'kind pottery' );
    my @told   = refused_ok( 'neither is there', [ '4 unknown_record', '6 unknown_record' ], $db{east}, $source );
    like $told[0], qr/\AThere is no location called `old-hall`/,    'the location is named';
    like $told[1], qr/\AThere is no program type called `pottery`/, 'and the program type';

    place( 'Old Hall', 'old-hall' );
    refused_ok( 'the location is there', ['6 unknown_record'], $db{east}, $source );
    kind( 'Pottery', 'pottery' );
    saved_ok( $db{east}, $source );

    refused_ok( 'in twenty blocks each is told', [ map { ( 5 * $_ + 2 ) . ' unknown_record', ( 5 * $_ + 3 ) . ' unknown_record' } 0 .. 19 ],
        $db{east}, block( 'place no-hall', 'kind nothing' ) x 20 );
    clear();
};

subtest 'a record of another tenant does not exist here' => sub {
    Registry::DAO::Location->create( $db{west}, { name => 'Secret Kiln Room', slug => 'west-hall', time_zone => 'America/New_York' } );
    Registry::DAO::ProgramType->create( $db{west}, { name => 'Secret Weaving', slug => 'west-type' } );
    saved_ok( $db{west}, block('place west-hall') . block('kind west-type') );

    # What is near, by the short name and by the name, and what is not.
    my @typed = ( [qw( west-hall west-type )], [qw( west-hal west-typ )], [ 'Secret Kiln Room', 'Secret Weaving' ], [qw( zzzzzz yyyyyy )] );
    place( 'Harbour Loft', 'harbour-loft' );
    for my $pair (@typed) {
        my $source = block("place $pair->[0]") . block("kind $pair->[1]");
        is_deeply [ refused_ok( "$pair->[0] in the east", [ '2 unknown_record', '6 unknown_record' ], $db{east}, $source ) ], [
            "There is no location called `$pair->[0]`. You have `harbour-loft`.",
            "There is no program type called `$pair->[1]`. You have none yet: take the line out, or add one first.",
        ], 'the messages hold only what was typed, and what this tenant has';
        my $told = join ' ', refused_ok( "$pair->[0] at the platform", [ '2 unknown_record', '6 unknown_record' ], $db{registry}, $source );
        $told =~ s/called `\Q$_\E`//g for @$pair;
        unlike $told, qr/west-|Secret|harbour/i, 'nor does the platform see one of theirs';
    }
    $db{west}->query("DELETE FROM $_") for qw( theme_pages locations program_types );
    clear();
};

subtest 'a short name with a dot or an apostrophe' => sub {
    my %slug = ( q{St. Mary's Hall} => q{st._mary's_hall}, 'Café' => 'café', 'The "Big" Hall' => 'the_"big"_hall' );
    for my $name ( sort keys %slug ) {
        my $slug = place($name)->slug;
        is $slug, $slug{$name}, "$name: its short name";
        saved_ok( $db{east}, block("place $slug"), 'a page that names it is saved' );
    }

    clear();

    # What the format would read as something else is shown as it must be typed.
    for my $name ( '"Quoted"', '‘Curly’', '"Open', 'Back\slash"', '= Sign', '-Dash' ) {
        place($name);
        my ($shown) = message('place zzzzzzzzzzzz') =~ /You have `(.+)`\.\z/;
        saved_ok( $db{east}, block("place $shown"), "$name: what the message shows can be typed" );
        clear();
    }
};

subtest 'the message names the closest ones' => sub {
    my %of = (
        place => { called => 'location',     make => \&place },
        kind  => { called => 'program type', make => \&kind,  slug => sub ($text) {$text} },
    );
    for my $option ( sort keys %of ) {
        my ( $called, $make ) = @{ $of{$option} }{qw(called make)};
        my $none = "There is no $called called";
        is message("$option main-hal"), "$none `main-hal`. You have none yet: take the line out, or add one first.", "$called: none yet";

        $make->( 'Main Hall', 'main-hall' );
        $make->( 'East Hall', 'east-hall' );
        is message("$option $_"), "$none `$_`. Type `main-hall` for Main Hall.", "$called: a name, however it is written" for 'Main Hall', 'main hall', 'MAIN  HALL';
        is message("$option main-hal"), "$none `main-hal`. Did you mean `main-hall`?", "$called: one that is near";
        is message("$option library"),  "$none `library`. You have `east-hall`, `main-hall`.", "$called: those there are, by their names";

        $make->( "$_ Room", lc "$_-room" ) for qw( Zinc Amber Coral );
        is message("$option library"), "$none `library`. You have `amber-room`, `coral-room`, `east-hall`, `main-hall`, `zinc-room`.", "$called: five of them";
        $make->( "$_ Yard", lc "$_-yard" ) for qw( Brick Yarrow );
        is message("$option library"), "$none `library`. You have `amber-room`, `brick-yard`, `coral-room`, `east-hall`, `main-hall` and 2 more.", "$called: and no more than five";
        clear();

        my ( $long, $slug ) = ( 'N' x 200, 's' x 200 );
        my $cut = 'N' x 60 . "\x{2026}";
        $make->( $long, $slug );
        is message("$option $long"), "$none `$cut`. Type `$slug` for $cut.", "$called: a long name is cut, and a short name to type is whole";
        is message("$option library"), "$none `library`. You have `$slug`.", '... and in a list';
        my ($told) = refused_ok( '5,000 characters', ['2 option'], $db{east}, block( "$option " . 'x' x 5_000 ) );
        cmp_ok length $told, '<', 200, "$called: a name of 5,000 characters is not repeated";
        clear();
    }
};

subtest 'what a message shows can be typed' => sub {
    my $name = "The Community Arts Center at the Old Saint Mary's Elementary School Gymnasium";
    my %make = ( place => \&place, kind => \&kind );
    for my $option ( sort keys %make ) {
        for my $case ( [ $name, $name ], [ '"Old" ' . $name, 'library' ], [ '"' . 'Q' x 100 . '"', 'library' ] ) {
            my ( $called, $typed ) = @$case;
            my $slug = $make{$option}->($called)->slug;
            for my $wrong ( $typed, $slug =~ s/["\\]//gr =~ s/.\z//r ) {
                my ($shown) = message("$option $wrong") =~ /(?:Type|mean|have) `(.+?)`/;
                saved_ok( $db{east}, block("$option $shown"), "$option: the short name in the message is taken" );
            }
            clear();
        }
    }

    # No page can name one of more than 200 characters, so none is offered.
    place( 'Endless', 'e' x 201 );
    my $none = 'Those you have cannot be named in a page, because their short names have more than 200 characters: take the line out.';
    is message("place $_"), "There is no location called `$_`. $none", "$_: one that is too long is not shown" for qw( Endless library );
    place( 'Main Hall', 'main-hall' );
    is message('place Endless'), 'There is no location called `Endless`. You have `main-hall`.', 'but another is';
    clear();
};

subtest 'two records of one name are both named' => sub {
    is place('Main Hall')->slug, 'main_hall', 'the first';
    is place('main hall')->slug, 'main_hall_2', 'the second differs only in capitals';
    like message('place Main Hall'), qr/\. Type `main_hall` or `main_hall_2`: 2 locations are called Main Hall\.\z/, 'the message has both, and does not choose';
    place('MAIN hall');
    like message('place main hall'), qr/\. Type `main_hall`, `main_hall_2` or `main_hall_3`: 3 locations are called Main Hall\.\z/, 'and all of three';
    place($_) for 'mAIN hall', 'maIN hall', 'maiN hall', 'main HALL';
    like message('place main hall'), qr/\. Type one of `main_hall`, `main_hall_2`, `main_hall_3`, `main_hall_4`, `main_hall_5` and 2 more: 7 locations are called Main Hall\.\z/, 'and says how many when there are many';
    clear();

    kind( 'Clay', $_ ) for qw( clay-b clay-a );
    like message('kind clay'), qr/\. Type `clay-a` or `clay-b`: 2 program types are called Clay\.\z/, 'program types too';
    clear();
};

subtest 'a character that cannot be seen is told' => sub {
    place( 'Main Hall', 'main-hall' );
    for my $mark ( "\x{200b}", "\x{200f}", "\x{ad}" ) {
        for my $typed ( "main$mark-hall", "main-hall$mark", "${mark}main-hall", "Main$mark Hall" ) {
            my $says = $typed =~ /Hall/ ? "There is no location called `$typed`." : 'There is a character in `main-hall` that cannot be seen.';
            is message("place $typed"), "$says Type `main-hall` for Main Hall.", 'what it is without the mark is found, and what to type';
        }
        is message("place lib${mark}rary"), 'There is a character here that cannot be seen: delete "library" and type it again.', 'what is like none is to be typed again';
    }
    clear();

    # A name may rightly hold one, and deleting it would lead nowhere.
    for my $name ( "\x{2764}\x{fe0f} Studio", "\x{646}\x{6cc}\x{645}\x{200c}\x{631}\x{648}\x{632} \x{647}\x{646}\x{631}" ) {
        my $slug = place($name)->slug;
        my $told = message("place $name");
        is $told, "There is no location called `$name`. Type `$slug` for $name. Copy it from here, because it holds a character that cannot be seen.", 'the name of a record gives its short name';
        saved_ok( $db{east}, block( 'place ' . ( $told =~ /Type `(.+?)`/ )[0] ), 'which is taken' );
        clear();
    }

    # The name of a place may have been pasted, and its short name is made from it.
    my $slug = place("Main\x{200b} Hall")->slug;
    is $slug, "main\x{200b}_hall", 'a short name may hold one';
    saved_ok( $db{east}, block("place $slug"), 'and can be named' );
    my $copy = 'Copy it from here, because it holds a character that cannot be seen.';
    is message('place Main Hall'), "There is no location called `Main Hall`. Type `$slug` for Main\x{200b} Hall. $copy", 'its name without it says how';
    is message('place main_hall'), "There is no location called `main_hall`. Did you mean `$slug`? $copy", 'and what looks the same is not only said to be meant';
    is message('place library'), "There is no location called `library`. You have `$slug`. $copy", 'nor only listed';
    place("Hall $_") for 'A' .. 'E';
    like message('place library'), qr/`hall_e` and 1 more\.\z/, 'nothing is said of one that is not listed';
    clear();
};

subtest 'a page read earlier is asked again' => sub {
    my $place  = place( 'Old Hall', 'old-hall' );
    my $source = "Words\n\n" . block('place old-hall');
    my $row    = saved_ok( $db{east}, $source );
    my ( $errors, $page ) = Registry::Theme->version( 1, %MADE )->read_source( $PAGE, $row->source );
    is_deeply $PAGES->missing_records( $db{east}, $page ), [], 'none is missing';

    $db{east}->delete( 'locations', { id => $place->id } );
    my $missing = [ { line => 4, code => 'unknown_record', message => 'There is no location called `old-hall`. You have none yet: take the line out, or add one first.' } ];
    is_deeply $PAGES->missing_records( $db{east}, $page ), $missing, 'once it is gone it is told, with its line';
    is_deeply $PAGES->missing_records( Registry::DAO->new( url => $test_db->uri, schema => 'east' ), $page ), $missing, 'a Registry::DAO will do for the connection';
    is_deeply $PAGES->missing_records( $db{east}, Registry::Theme->version( 1, %MADE )->page($PAGE) ), [], 'a page that names none lacks none';
    clear();
};

subtest 'the records of a kind are read once, and only when one is missing' => sub {
    place( "Hall $_", "hall-$_" ) for 1 .. 3;
    my ( $all, $db ) = ( 0, $db{east} );
    $db->dbh->{Callbacks} = { prepare_cached => sub { $all++ if ( $_[1] // '' ) =~ /"locations"\s+ORDER BY "?name/; return } };
    saved_ok( $db, block('place hall-1') . block('place hall-2') );
    is $all, 0, 'not while all are there';
    refused_ok( 'twenty', [ map { ( 4 * $_ + 2 ) . ' unknown_record' } 0 .. 19 ], $db, join '', map { block("place nothing-$_") } 1 .. 20 );
    is $all, 1, 'once for twenty that are missing';
    delete $db->dbh->{Callbacks};
    clear();
};

done_testing;
