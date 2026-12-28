#!/usr/bin/env perl
# ABOUTME: Tests the catalog of what is on sale: one read, then what a visitor and a page's author chose.
# ABOUTME: Holds it to what the storefront's listing step gave before the catalog was split out of it.
use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Scalar::Util qw(blessed);
use Test::More;

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw(days_from_now);
use Test::Registry::Sessions qw(make_session session_offer);
use Registry::DAO;
use Registry::DAO::ProgramCatalog;
use Registry::DAO::ProgramType;
use Registry::DAO::WorkflowSteps::ProgramListing;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;

# A tenant with a schema of its own, and a handle on it.
sub tenant ($slug) {
    Test::Registry::Fixtures::create_tenant( $dao->db, { name => "Tenant $slug", slug => $slug } );
    $dao->db->query( 'SELECT clone_schema(?)', $slug );
    return Registry::DAO->new( url => $test_db->uri, schema => $slug );
}

sub location ( $db, $name, $slug ) {
    return Test::Registry::Fixtures::create_location( $db, { name => $name, slug => $slug, address_info => {} } );
}

sub program_type ( $db, $name, $slug, %o ) {
    return Registry::DAO::ProgramType->create( $db, { name => $name, slug => $slug, %o } );
}

sub program ( $db, $name, %o ) {
    return Test::Registry::Fixtures::create_project( $db, { name => $name, %o } );
}

# A priced session of $program in $location, three days from $n days away.
sub put_on_sale ( $db, $program, $location, $n, $name = $program->name . ' session' ) {
    my $session = make_session( $db, name => $name, project_id => $program->id, location_id => $location->id,
        days => [ map { days_from_now( $n + $_ ) } 0 .. 2 ] );
    session_offer( $db, $session, price_cents => 10000 );
    return $session;
}

sub step_data ( $db, $filters = {} ) {
    my $step = Registry::DAO::WorkflowSteps::ProgramListing->new(
        id => 1, slug => 'program-listing', workflow_id => 1,
        description => 'test', class => 'Registry::DAO::WorkflowSteps::ProgramListing',
    );
    return $step->prepare_template_data( $db, undef, $filters );
}

# An answer's four keys with every object laid open, so that two can be compared.
sub plain ($value) {
    return [ map { plain($_) } @$value ] if ref $value eq 'ARRAY';
    return { map { $_ => plain( $value->{$_} ) } keys %$value } if ref $value eq 'HASH';
    return $value unless blessed($value) && $value->can('slug');
    my @fields = $value isa Registry::DAO::Project
        ? qw( id name slug notes program_type_slug metadata created_at updated_at status )
        : qw( id name slug config created_at updated_at );
    return { map { $_ => plain( $value->$_ ) } @fields };
}

sub four ($data) {
    return plain( { map { $_ => $data->{$_} } qw( programs grouped_programs filter_locations filter_program_types ) } );
}

# The names in an answer: its programs, their groups, and the two lists of choices.
sub names ($data) {
    return {
        programs => [ map { $_->{project}->name } $data->{programs}->@* ],
        grouped  => { map {
            $_ => [ map { $_->{project}->name } $data->{grouped_programs}{$_}->@* ]
        } keys $data->{grouped_programs}->%* },
        locations => [ map { $_->{name} } $data->{filter_locations}->@* ],
        types     => [ map { $_->{name} } $data->{filter_program_types}->@* ],
    };
}

my %GROUP = ( Ballet => 'dance', Bowls => 'clay', Chess => 'other', Drums => 'ghost' );

# What the main tenant's names are when @programs are shown and every choice is offered.
sub showing (@programs) {
    my %grouped;
    push $grouped{ $GROUP{$_} }->@*, $_ for @programs;
    return {
        programs  => \@programs,
        grouped   => \%grouped,
        locations => [ 'North Hall', 'South Hall' ],
        types     => [ 'Clay', 'Dance' ],
    };
}

# Asks the step and the catalog for $filters: each names @programs, and neither warns.
sub both_give ( $db, $what, $filters, @programs ) {
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    is_deeply names( step_data( $db, $filters ) ), showing(@programs), "$what: the step";
    is_deeply names( Registry::DAO::ProgramCatalog->on_sale($db)->for_public($filters) ), showing(@programs),
        "$what: the catalog";
    is_deeply \@warnings, [], "$what warns of nothing";
}

# The main tenant: two places, two program types, a program with no type, and one
# whose type has no row, which the foreign key has to be taken away to make.
my $main  = tenant('catalog_main');
my $db    = $main->db;
my $north = location( $db, 'North Hall', 'north-hall' );
my $south = location( $db, 'South Hall', 'south-hall' );
program_type( $db, 'Clay',  'clay', config => { session_pattern => 'weekly' } );
program_type( $db, 'Dance', 'dance' );
$db->query('ALTER TABLE projects DROP CONSTRAINT fk_projects_program_type');

put_on_sale( $db, program( $db, 'Bowls', program_type_slug => 'clay', metadata => { tags => ['wheel'] } ), $north, 10 );
put_on_sale( $db, program( $db, 'Ballet', program_type_slug => 'dance' ), $south, 20 );
put_on_sale( $db, program( $db, 'Chess' ), $north, 30 );
put_on_sale( $db, program( $db, 'Drums', program_type_slug => 'ghost' ), $south, 40 );

subtest 'the catalog gives what the step gives' => sub {
    my $catalog = Registry::DAO::ProgramCatalog->on_sale($main);
    my @case = (
        [ 'no filter',    {},                                       qw( Ballet Bowls Chess Drums ) ],
        [ 'a location',   { location     => $south->id },           qw( Ballet Drums ) ],
        [ 'a type',       { program_type => 'clay' },               'Bowls' ],
        [ 'a first day',  { date_from    => days_from_now(20) },    qw( Ballet Chess Drums ) ],
        [ 'a last day',   { date_to      => days_from_now(32) },    qw( Ballet Bowls Chess ) ],
        [ 'all together', {
            location  => $south->id,       program_type => 'dance',
            date_from => days_from_now(15), date_to     => days_from_now(25),
        }, 'Ballet' ],
    );
    for (@case) {
        my ( $what, $filters, @programs ) = @$_;
        my $answer = $catalog->for_public($filters);
        is_deeply names($answer), showing(@programs), "$what: the names";
        is_deeply four($answer), four( step_data( $db, $filters ) ), "$what: what the step gives";
    }
};

# Ballet's days are 20, 21 and 22 days away.
subtest 'a session that spans the chosen day' => sub {
    my $day = days_from_now(21);
    both_give( $db, 'from its middle day', { date_from => $day }, qw( Chess Drums ) );
    both_give( $db, 'to its middle day',   { date_to   => $day }, 'Bowls' );
};

subtest 'odd filters' => sub {
    my @all  = qw( Ballet Bowls Chess Drums );
    my @case = (
        [ 'a date of soon',            { date_from    => 'soon' },                       @all ],
        [ 'an end of soon',            { date_to      => 'soon' },                       @all ],
        [ 'a location that is no uuid', { location    => 'not-a-uuid' } ],
        [ 'a blank location',          { location     => '' },                           @all ],
        [ 'a blank program type',      { program_type => '' },                           @all ],
        [ 'two locations',             { location     => [ $north->id, $south->id ] } ],
        [ 'two program types',         { program_type => [ 'clay', 'dance' ] } ],
        [ 'two dates',                 { date_from    => [ days_from_now(15), days_from_now(25) ] }, @all ],
    );
    both_give( $db, @$_ ) for @case;

    my $catalog = Registry::DAO::ProgramCatalog->on_sale($db);
    for my $key (qw( location program_type )) {
        for my $blank ( undef, '', '  ', [], ['clay'] ) {
            my $what = !defined $blank ? 'undef' : ref $blank ? "a list of " . @$blank : "'$blank'";
            ok !eval { $catalog->for_public( {}, { $key => $blank } ); 1 }, "an author's $key of $what dies";
            like $@, qr/$key/, "and says it was the $key";
        }
    }
    ok !eval { $catalog->for_public( {}, { locaton => $north->id } ); 1 }, 'a misspelt choice dies';
    like $@, qr/locaton/, 'and is named';

    my %filters = ( date_from => 'soon', date_to => days_from_now(32), location => $north->id );
    my %only    = ( location => $north->id );
    my %filters_were = %filters;
    my %only_were    = %only;
    $catalog->for_public( \%filters, \%only );
    is_deeply \%filters, \%filters_were, "the visitor's hash is as it was";
    is_deeply \%only,    \%only_were,    "and the author's";

    my ( %asks_nothing, %chose_nothing );
    $catalog->for_public( \%asks_nothing, \%chose_nothing );
    is_deeply [ \%asks_nothing, \%chose_nothing ], [ {}, {} ], 'and empty hashes gain no keys';
};

subtest 'one read serves every question' => sub {
    my @sql;
    $db->dbh->{Callbacks} = { prepare_cached => sub { push @sql, $_[1] if defined $_[1]; return } };
    $db->query('SELECT 1');
    ok @sql, 'the counter sees a query';

    @sql = ();
    my $catalog = Registry::DAO::ProgramCatalog->on_sale($db);
    ok @sql, 'the read runs some';

    @sql = ();
    my @filters = (
        {}, { location => $north->id }, { location => $south->id }, { location => 'nowhere' },
        { program_type => 'clay' }, { program_type => 'dance' }, { program_type => 'ghost' },
        { date_from => days_from_now(20) }, { date_to => days_from_now(20) }, { date_from => 'soon' },
    );
    $catalog->for_public($_) for @filters;
    $catalog->for_public( $_, { location => $north->id, program_type => 'clay' } ) for @filters;
    is_deeply \@sql, [], 'and twenty questions run none';
    delete $db->dbh->{Callbacks};
};

subtest 'what the author chose narrows the choices too' => sub {
    my $catalog = Registry::DAO::ProgramCatalog->on_sale($db);
    my @case = (
        [ 'a location', { location => $north->id }, {}, {
            programs  => [qw( Bowls Chess )], grouped => { clay => ['Bowls'], other => ['Chess'] },
            locations => ['North Hall'],      types   => ['Clay'],
        } ],
        [ 'a type', { program_type => 'dance' }, {}, {
            programs  => ['Ballet'],     grouped => { dance => ['Ballet'] },
            locations => ['South Hall'], types   => ['Dance'],
        } ],
        [ 'both', { location => $north->id, program_type => 'clay' }, {}, {
            programs  => ['Bowls'],      grouped => { clay => ['Bowls'] },
            locations => ['North Hall'], types   => ['Clay'],
        } ],
        [ 'a visitor on top', { location => $north->id }, { program_type => 'clay' }, {
            programs  => ['Bowls'],      grouped => { clay => ['Bowls'] },
            locations => ['North Hall'], types   => ['Clay'],
        } ],
        [ 'a visitor wanting later days', { location => $north->id }, { date_from => days_from_now(20) }, {
            programs  => ['Chess'],      grouped => { other => ['Chess'] },
            locations => ['North Hall'], types   => ['Clay'],
        } ],
    );
    for (@case) {
        my ( $what, $only, $filters, $expected ) = @$_;
        is_deeply names( $catalog->for_public( $filters, $only ) ), $expected, $what;
    }
};

subtest 'program types that share a name' => sub {
    my $db    = tenant('catalog_same_names')->db;
    my $hall  = location( $db, 'Hall', 'hall' );
    my @slugs = map {"clay-$_"} 'a' .. 'h';
    for my $slug ( reverse @slugs ) {
        program_type( $db, "Name of $slug", $slug );
        put_on_sale( $db, program( $db, "Pots of $slug", program_type_slug => $slug ), $hall, 10 );
    }
    $db->query(q{UPDATE program_types SET name = 'Clay'});

    my $types = Registry::DAO::ProgramCatalog->on_sale($db)->for_public->{filter_program_types};
    is_deeply [ map { $_->{slug} } @$types ], \@slugs, 'stand in the order of their slugs';
};

subtest 'a program at two places' => sub {
    my $db    = tenant('catalog_two_places')->db;
    my $near  = location( $db, 'Near Hall', 'near-hall' );
    my $far   = location( $db, 'Far Hall',  'far-hall' );
    my $wheel = program( $db, 'Wheel' );
    put_on_sale( $db, $wheel, $near, 10, 'Wheel near' );
    put_on_sale( $db, $wheel, $far,  20, 'Wheel far' );

    my $catalog = Registry::DAO::ProgramCatalog->on_sale($db);
    for ( [ $near, 'Wheel near' ], [ $far, 'Wheel far' ] ) {
        my ( $place, $session ) = @$_;
        my $programs = $catalog->for_public( {}, { location => $place->id } )->{programs};
        is_deeply [ map { $_->{project}->name } @$programs ], ['Wheel'], "$session: the program is listed";
        is_deeply [ map { $_->{name} } $programs->[0]{sessions}->@* ], [$session], "$session: with that session only";
    }
};

subtest 'a choice that matches nothing' => sub {
    my $catalog = Registry::DAO::ProgramCatalog->on_sale($db);
    my %nothing = ( programs => [], grouped => {}, locations => [], types => [] );
    my @case = (
        [ 'a location nothing is at', { location => '00000000-0000-0000-0000-000000000000' } ],
        [ 'a type nothing has',       { program_type => 'no-such-type' } ],
        [ 'a location of 0',          { location     => '0' } ],
        [ 'a type of 0',              { program_type => '0' } ],
    );
    for (@case) {
        my ( $what, $only ) = @$_;
        is_deeply names( $catalog->for_public( {}, $only ) ), \%nothing, $what;
    }

    my %north = ( locations => ['North Hall'], types => ['Clay'] );
    is_deeply names( $catalog->for_public( { location => $south->id }, { location => $north->id } ) ),
        { programs => [], grouped => {}, %north }, "a visitor's location outside the author's";
};

subtest 'nothing on sale' => sub {
    my $db      = tenant('catalog_empty')->db;
    my $catalog = Registry::DAO::ProgramCatalog->on_sale($db);
    my %empty   = ( programs => [], grouped_programs => {}, filter_locations => [], filter_program_types => [] );
    is_deeply $catalog->for_public, \%empty, 'empty lists and an empty hash';
    is_deeply $catalog->for_public( { location => $north->id }, { program_type => 'clay' } ), \%empty,
        'and the same when something is asked';
};

subtest 'one answer does not change the next' => sub {
    my $catalog = Registry::DAO::ProgramCatalog->on_sale($db);
    my $first   = $catalog->for_public( { program_type => 'clay' } );

    my $program = $first->{programs}[0];
    my $session = $program->{sessions}[0];
    push $program->{project}->metadata->{tags}->@*, 'changed';
    $program->{program_type}->config->{session_pattern} = 'changed';
    $session->{name} = 'changed';
    push $session->{weekdays}->@*, 'changed';
    push $program->{sessions}->@*, {};
    push $first->{programs}->@*, {};
    $first->{grouped_programs}{clay}->@* = ();
    $first->{filter_locations}[0]{name} = 'changed';
    $first->{filter_program_types}[0]{name} = 'changed';
    delete $program->{project};

    for ( {}, { location => $north->id }, { program_type => 'clay' } ) {
        my $fresh = Registry::DAO::ProgramCatalog->on_sale($db);
        is_deeply four( $catalog->for_public($_) ), four( $fresh->for_public($_) ),
            'as a fresh catalog answers: ' . ( join( ' ', %$_ ) || 'no filter' );
    }
};

subtest 'each tenant has a catalog of its own' => sub {
    my %db;
    for my $name (qw( red blue )) {
        my $db = $db{$name} = tenant("catalog_$name")->db;
        program_type( $db, "\u$name clay", 'clay' );
        put_on_sale( $db, program( $db, "\u$name pots", program_type_slug => 'clay' ),
            location( $db, "\u$name Hall", 'hall' ), 10 );
    }

    my %catalog = map { $_ => Registry::DAO::ProgramCatalog->on_sale( $db{$_} ) } qw( red blue );
    for my $name (qw( red blue red )) {
        my $answer = $catalog{$name}->for_public( {}, { program_type => 'clay' } );
        is_deeply names($answer), {
            programs  => ["\u$name pots"], grouped => { clay => ["\u$name pots"] },
            locations => ["\u$name Hall"], types   => ["\u$name clay"],
        }, "$name has its own program, place and type";
        is $answer->{programs}[0]{program_type}->name, "\u$name clay", 'and the program its own type';
    }
};

subtest 'the next read sees what changed' => sub {
    my $db    = tenant('catalog_changed')->db;
    my $hall  = location( $db, 'Hall', 'hall' );
    my $first = put_on_sale( $db, program( $db, 'First' ), $hall, 10 );
    my $next  = put_on_sale( $db, program( $db, 'Second' ), $hall, 20 );
    $next->set_session_published( $db, 0 );

    my $listed = sub { [ map { $_->{project}->name }
        Registry::DAO::ProgramCatalog->on_sale($db)->for_public->{programs}->@* ] };
    is_deeply $listed->(), ['First'], 'the first is on sale';

    $first->set_session_published( $db, 0 );
    $next->set_session_published( $db, 1 );
    is_deeply $listed->(), ['Second'], 'the next read gives the second and not the first';
};

subtest 'days that do not exist' => sub {
    my @all  = qw( Ballet Bowls Chess Drums );
    my @case = (
        [ 'from 31 February', { date_from => '2026-02-31' }, @all ],
        [ 'to 31 February',   { date_to   => '2026-02-31' } ],
        [ 'from month 99',    { date_from => '9999-99-99' } ],
        [ 'to month 99',      { date_to   => '9999-99-99' }, @all ],
        [ 'from after to',    { date_from => days_from_now(30), date_to => days_from_now(10) } ],
    );
    both_give( $db, @$_ ) for @case;
};

done_testing;
