#!/usr/bin/env perl
# ABOUTME: The invented content that stands in for a person: which pages and platform web components need it, and what it shows.
# ABOUTME: Goes through the newest version by its own lists, so a page that is converted later is held to it too.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Registry::Theme;
use Test::Registry::MadeTheme qw( component_class make_theme );

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

# What loading a made theme dies of, or a blank. Nothing is filled in for it.
my sub death_of ( $files, %has ) {
    my %where = make_theme( $files, bare => 1, %has );
    eval { Registry::Theme->version( 1, %where ); 1 } and return '';
    return "$@";
}

my $made = 0;
my sub component_death (%methods) {
    my $class = 'MadeForTest::Needs::Note' . ++$made;
    return death_of( { 'components/made-note.html.ep' => '' }, components => "('$class')", besides => component_class( $class, bare => 1, %methods ) );
}

subtest 'a component for a role needs an example' => sub {
    like component_death( roles => $_ ), qr/::V1: the platform web component made-note: .*\bexample\b/, "roles $_: it dies and names the component"
        for q{['admin']}, q{[ 'parent', 'student' ]};
    is component_death( roles => q{['admin']}, example => '{}' ), '', 'with an example it is loaded';
    is component_death(), '', 'one for everyone needs none';
    like component_death( example => '{}' ), qr/made-note: .*\bexample\b.*everyone/, 'and may have none, because nothing would ever ask for it';
};

subtest 'a page with data needs an example' => sub {
    my sub page_death ($more) {
        return death_of( { 'pages/made/page.md' => "# Made\n" }, contracts => "{ 'made/page' => { title => 'Made', layout => 'app', describe => { page => 'Made page' }, $more } }" );
    }
    my $DATA = 'data => sub { return {} }';
    like page_death($DATA), qr/::V1: page made\/page: .*\bexample\b/, 'it dies and names the page';
    is page_death("$DATA, example => sub { return {} }"), '', 'with an example it is loaded';
    is page_death(''), '', 'one without data needs none';
    is page_death('example => sub { return {} }'), '', 'but may have one, for its components';
    for my $case ( [ 'a hash' => '{}' ], [ 'text' => q{'Ann'} ], [ 'undef' => 'undef' ] ) {
        my ( $what, $example ) = @$case;
        like page_death("$_ example => $example"), qr/page made\/page: example must be code/, "an example that is $what, " . ( $_ ? 'with data' : 'without' ) for '', "$DATA,";
    }
};

done_testing;
