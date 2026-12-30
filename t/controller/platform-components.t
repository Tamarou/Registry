#!/usr/bin/env perl
# ABOUTME: The storefront's platform web components in the real application: family-home, for the family, and program-list, for everyone.
# ABOUTME: Who sees them, what an option and a filter narrow, several lists on one page, and what a visitor may send.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);

use Mojo::File qw(path);
use Mojo::URL;
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now import_all_workflows );
use Test::Registry::MadeTheme qw( make_theme );
use Test::Registry::Mojo;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::Location;
use Registry::DAO::ProgramType;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::Theme;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

# Two tenants with a storefront. Their halls and program types have the same slugs and names of their own.
my ( %tenant, %of );
for my $slug (qw( northclay southclay )) {
    $tenant{$slug} = Registry::DAO::Tenant->provision( $db, { name => ucfirst $slug, slug => $slug, users => [] } );
    accept_solo( $db, $tenant{$slug} );
    $of{$slug} = Registry::DAO->new( url => $test_db->uri, schema => $slug );
}
my $north = $of{northclay}->db;
my $south = $of{southclay}->db;

my sub hall ( $db, $name, $slug ) {
    return Test::Registry::Fixtures::create_location( $db, { name => $name, slug => $slug, address_info => {} } );
}
my sub program ( $db, $name, %has ) { return Test::Registry::Fixtures::create_project( $db, { name => $name, %has } ) }
my sub kind ( $db, $name, $slug ) { return Registry::DAO::ProgramType->create( $db, { name => $name, slug => $slug } ) }

# A session of $program in $hall, on sale, three days from $days away. Returns it and its offer's version.
my sub on_sale ( $db, $program, $hall, $name, $days, %has ) {
    my $session = make_session( $db, name => $name, project_id => $program->id, location_id => $hall->id,
        days => [ map { days_from_now( $days + $_ ) } 0 .. 2 ], %has );
    return ( $session, session_offer( $db, $session, price_cents => 10000 ) );
}

my %hall = ( east => hall( $north, 'East Hall', 'east' ), west => hall( $north, 'West Hall', 'west' ) );
kind( $north, 'Clay', 'clay' );
kind( $north, 'Dance', 'dance' );
on_sale( $north, my $bowls = program( $north, 'Bowls', program_type_slug => 'clay' ), $hall{east}, 'Bowls east', 10 );
on_sale( $north, $bowls, $hall{west}, 'Bowls west', 20 );
my ( $full, $offer ) = on_sale( $north, program( $north, 'Ballet', program_type_slug => 'dance' ), $hall{west}, 'Ballet west', 30,
    capacity => 1, waitlist => { kind => 'queue', offer_hold_hours => 24 } );
Registry::DAO::Entitlement->grant( $north, {
    holder_user_id => Test::Registry::Fixtures::create_user( $north, { username => 'pc_holder' } )->id, offer_version_id => $offer->id,
    payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z', resource_id => $full->id, units => 1,
} );
my @ALL = ( 'Bowls east', 'Bowls west', 'Ballet west' );

my $south_hall = hall( $south, 'South Pier', 'west' );
kind( $south, 'Southern clay', 'clay' );
on_sale( $south, program( $south, 'Southern pots', program_type_slug => 'clay' ), $south_hall, 'Pots south', 10 );
on_sale( $south, program( $south, 'Southern songs' ), hall( $south, 'South Barn', 'barn' ), 'Songs south', 12 );

# Someone of each role at northclay, and an admin and a parent of southclay.
my %user;
my sub member ( $name, $slug, $role ) {
    my $user = $user{$name} = Registry::DAO::User->create( $db, { username => "pc_$name", name => "\u$name Person", email => "$name\@components.test", user_type => 'parent' } );
    $tenant{$slug}->add_user( $db, $user, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $user->id );
}
member( $_, 'northclay', $_ ) for qw( parent student staff admin );
member( "south_$_", 'southclay', $_ ) for qw( parent student admin );

# One application for the whole test, as one process serves everyone.
my $t   = Test::Registry::Mojo->new('Registry');
my $app = $t->app;
{
    my $routes = $app->routes;
    my $before = $routes->children->@*;
    $routes->get('/sign-in-probe/:id')->to( cb => sub ($c) {
        $c->session( user_id => $c->stash('id') );
        $c->render( text => 'signed in' );
    } );
    unshift $routes->children->@*, splice $routes->children->@*, $before;    # ahead of the /:workflow catch-alls
}

my sub sign_in ($name) {
    $t->reset_session;
    $t->get_ok( '/sign-in-probe/' . $user{$name}->id )->status_is(200) if $name ne 'visitor';
}

my sub use_theme ($theme) { $app->plugin( 'Registry::Plugin::Pages' => { theme => $theme } ) }
my sub shipped () { use_theme( Registry::Theme->version(1) ) }

# A theme whose storefront is $text, with the components that ship.
my sub theme_with ($text) {
    my %files = map { ( 'components/' . $_->basename => $_->slurp ) } path('themes/1/components')->list->each;
    return Registry::Theme->version( 1, make_theme(
        { 'pages/tenant-storefront/program-listing.md' => $text, %files },
        components => 'qw( Registry::Theme::V1::FamilyHome Registry::Theme::V1::ProgramList )',
        contracts  => q[{ 'tenant-storefront/program-listing' => { title => 'Made', layout => 'app', frame => 'full', components => { 'family-home' => {}, 'program-list' => {} } } }],
    ) );
}
my sub storefront ($text) { use_theme( theme_with($text) ) }
my $LIST = "``` program-list\n```\n";

# The page at $path of $slug's host. \%query has names and values as they are typed, or a list where order counts.
my sub page_at ( $path, $query = {}, %headers ) {
    my $slug = delete $headers{at} // 'northclay';
    my $url  = Mojo::URL->new($path);
    $url->query( ref $query eq 'ARRAY' ? @$query : %$query ) if ref $query;
    $url = "$path?$query" if !ref $query;    # as it is
    return $t->get_ok( $url => { Host => "$slug.localhost", %headers } )->status_is(200)->tx->res->dom;
}
my sub shown ( $query = {}, %headers ) { return page_at( '/tenant-storefront', $query, %headers ) }
my sub htmx  ( $query = {}, %headers ) { return shown( $query, 'HX-Request' => 'true', %headers ) }

my sub texts  ( $dom, $selector ) { return $dom->find($selector)->map('all_text')->map( sub {s/\A\s+|\s+\z//gr} )->to_array }
my sub block  ( $dom, $number = 1 ) { return $dom->find('program-list')->[ $number - 1 ] }
my sub listed ( $dom, $number = 1 ) { return texts( block( $dom, $number ), 'li > strong' ) }

# What the filter form of a block would send as it is, and of that what its <noscript> holds.
my sub sent   ( $dom, $number = 1 ) { return { map { $_->attr('name') => $_->val // '' } block( $dom, $number )->find('form [name]')->each } }
my sub carried ( $dom, $number = 1 ) { return { map { $_->attr('name') => $_->val } block( $dom, $number )->find('noscript input[type=hidden]')->each } }

# What is logged as a warning and as an error while $code runs, which is then not on stderr.
my sub logged ($code) {
    my %logged = ( warn => [], error => [] );
    my $log = $app->log;
    my ( $level, @subscribers ) = ( $log->level, $log->subscribers('message')->@* );
    local $ENV{LOG_LEVEL} = 'warn';
    $log->level('warn');
    $log->unsubscribe('message');
    $log->on( message => sub ( $, $of, @lines ) { push $logged{ $of eq 'warn' ? 'warn' : 'error' }->@*, "@lines" } );
    $code->();
    $log->unsubscribe('message');
    $log->on( message => $_ ) for @subscribers;
    $log->level($level);
    return \%logged;
}

my $NOTHING = { warn => [], error => [] };
my @PANELS  = ( 'My bookings', 'Upcoming events', 'Recent attendance', 'Waitlist', 'Messages' );

subtest 'who sees each component' => sub {
    my %panels = ( parent => \@PANELS, student => [ @PANELS[ 0, 4 ] ], map { $_ => [] } qw( visitor staff admin south_admin ) );
    for my $name ( sort keys %panels ) {
        sign_in($name);
        for my $dom ( shown(), htmx() ) {
            is $dom->find('program-list')->size, 1, "$name: the programs";
            is_deeply listed($dom), \@ALL, "$name: all of them";
            is $dom->find('family-home')->size, $panels{$name}->@* ? 1 : 0, "$name: the family's panels, or not";
            is_deeply texts( $dom, 'family-home article.card h2' ), $panels{$name}, "$name: just theirs";
            $t->content_unlike( qr/family-home|family-panels|data-home|\/parent\/dashboard/, "$name: nor a trace" ) if !$panels{$name}->@*;
        }
    }
    sign_in('parent');
    my $dom = shown();
    is_deeply $dom->find('[data-home="tenant-storefront"] [data-home-panel]')->map( attr => 'hx-get' )->to_array,
        [qw( /parent/dashboard/bookings /parent/dashboard/upcoming_events /parent/dashboard/recent_attendance /waitlist/status /parent/dashboard/messages )],
        'each panel comes from its own route';
    is $dom->at('#family-messages a')->attr('href'), '/messages', 'and the messages lead to all of them';

    storefront( "``` family-home\n```\n" x 2 );
    my @ids = shown()->find('family-home [id]')->map( attr => 'id' )->each;
    is_deeply [ grep {/panels|bookings/} @ids ], [qw( family-panels family-bookings family-panels-2 family-bookings-2 )], 'a second block has ids of its own';
    shipped();
};

subtest 'the page around them' => sub {
    sign_in('parent');
    my $dom = shown();
    like $dom->at('title')->text, qr/\APrograms - /, 'the title';
    is $dom->find('.landing-page')->size, 1, 'one landing-page';
    is_deeply $dom->find('main > .landing-page > *')->map('tag')->to_array, [qw( family-home program-list )], 'holds both, the family first';
    is $dom->find('.grid-background')->size, 1, 'the background';
    is $dom->find('[style]')->grep( sub { $_->matches('.landing-page *') } )->size, 0, 'no style of its own';

    $dom = htmx();
    is $dom->find('html, body, header, main')->size, 0, 'over HTMX there is no shell';
    is_deeply $dom->find('.landing-page > *')->map('tag')->to_array, [qw( family-home program-list )], 'and all of the page';
};

subtest 'an option narrows the list' => sub {
    sign_in('visitor');
    my @case = (
        [ 'a location',     q{location "east"},      ['Bowls east'],                ['filter-location'] ],
        [ 'a program type', q{program-type "clay"},  [ 'Bowls east', 'Bowls west' ], ['filter-type'] ],
        [ 'both', qq{location "west"\nprogram-type "clay"}, ['Bowls west'], [qw( filter-location filter-type )] ],
    );
    for (@case) {
        my ( $what, $options, $sessions, $without ) = @$_;
        storefront("``` program-list\n$options\n```\n");
        my $dom = shown();
        is_deeply listed($dom), $sessions, "$what: what is on sale there";
        is $dom->find("#$_")->size, 0, "$what: no $_" for @$without;
    }

    storefront("``` program-list\nlocation \"west\"\n```\n");
    my $dom = shown();
    is_deeply texts( $dom, '#filter-type option' ), [ 'All Types', 'Clay', 'Dance' ], 'the other list stays, with what is there';
    is_deeply listed( shown( { location     => $hall{east}->id } ) ), [ 'Bowls west', 'Ballet west' ], q{a visitor's other place changes nothing};
    is_deeply listed( shown( { program_type => 'clay' } ) ), ['Bowls west'], 'and their program type narrows it further';
    shipped();
};

subtest 'a record that is gone' => sub {
    sign_in('visitor');
    my %gone = (
        location       => [ hall( $north, 'Old Hall', 'old-hall' ),  hall( $north, 'Moved Hall', 'moved-hall' ), 'locations' ],
        'program-type' => [ kind( $north, 'Old Type', 'old-type' ),  kind( $north, 'Moved Type', 'moved-type' ), 'program_types' ],
    );
    for my $option ( sort keys %gone ) {
        my ( $deleted, $renamed, $table ) = $gone{$option}->@*;
        for my $record ( $deleted, $renamed ) {
            my $slug = $record->slug;
            storefront("Words before.\n\n``` program-list\n# Its heading\n$option \"$slug\"\n```\n\nWords after.\n");
            is shown()->find('program-list')->size, 1, "$slug: while it is there, so is the list";
            $record == $deleted
                ? $north->delete( $table, { id => $record->id } )
                : $north->update( $table, { slug => "$slug-now" }, { id => $record->id } );

            my $dom;
            my $logged = logged( sub { $dom = shown() } );
            is_deeply texts( $dom, '.landing-page > p' ), [ 'Words before.', 'Words after.' ], "$slug: the rest of the page";
            $t->content_unlike( qr/program-list|program-catalog|Its heading|\Q$slug\E/, "$slug: and no trace of the list" );
            is_deeply $logged->{error}, [], "$slug: no error";
            is $logged->{warn}->@*, 1, "$slug: one warning";
            like $logged->{warn}[0], qr{\b$_\b}, "$slug: that names $_" for qw( northclay tenant-storefront/program-listing program-list );
        }
    }
    shipped();
};

subtest 'two lists on one page' => sub {
    sign_in('parent');
    storefront( "``` family-home\n```\n" . $LIST x 3 );
    my ( $east, $west ) = map { $hall{$_}->id } qw( east west );
    my %chosen = ( location => $east, location_2 => $west, program_type_2 => 'clay', date_from_3 => days_from_now(25) );
    my $dom    = shown( \%chosen );
    my %times;
    $times{$_}++ for $dom->find('[id]')->map( attr => 'id' )->each;
    is_deeply [ grep { $times{$_} > 1 } sort keys %times ], [], 'no id is there twice';
    ok $times{$_}, "there is a $_" for map { ( $_, "$_-2", "$_-3" ) } qw( program-catalog filter-location filter-type );
    is_deeply [ map { listed( $dom, $_ ) } 1 .. 3 ], [ ['Bowls east'], ['Bowls west'], ['Ballet west'] ], 'each is narrowed in its own way';

    for my $number ( 1 .. 3 ) {
        my $end   = $number > 1 ? "-$number" : '';
        my $block = block( $dom, $number );
        my $of    = $number > 1 ? qr/_$number\z/ : qr/[a-z]\z/;
        is_deeply carried( $dom, $number ), { map { $_ => $chosen{$_} } grep { $_ !~ $of } keys %chosen }, "block $number: its <noscript> holds the others' choices";
        my %names;
        $names{ $_->attr('name') }++ for $block->find('form [name]')->each;
        is_deeply [ grep { $names{$_} > 1 } keys %names ], [], "block $number: no name is sent twice";
        is $block->at("label[for=filter-location$end]")->text, 'Location', "block $number: the label is its list's";

        my $asks = $block->at('[hx-get]');
        is $asks->tag, 'div', "block $number: a script asks from around the form";
        is_deeply [ $asks->attr->@{qw( hx-target hx-select hx-trigger hx-include hx-push-url hx-history )} ],
            [ "#program-catalog$end", "#program-catalog$end", 'change', 'program-list form select', 'true', 'false' ], "block $number: for its own catalog, with the lists of all";
        is $block->find('form[hx-get]')->size, 0, "block $number: and not from the form";
    }
    is $dom->at('#filter-location')->val,   $east, 'the first shows what was chosen in it';
    is $dom->at('#filter-location-2')->val, $west, 'and the second';
    is $dom->find('#filter-location-3 option[selected]')->size, 0, 'and in the third nothing was';
    shipped();
};

subtest 'one read of what is on sale' => sub {
    my $other = Test::Registry::Mojo->new('Registry');
    my $given = $other->app->renderer->helpers->{dao};
    $other->app->helper( dao => sub ( $c, @schema ) { return @schema ? $given->( $c, @schema ) : $of{northclay} } );
    my $reads = 0;
    $north->dbh->{Callbacks} = { prepare_cached => sub { $reads++ if ( $_[1] // '' ) =~ /JOIN resources r ON r\.id = e\.session_resource_id/; return } };
    my sub reads_of ($theme) {
        $other->app->plugin( 'Registry::Plugin::Pages' => { theme => $theme } );
        $reads = 0;
        $other->get_ok( '/tenant-storefront' => { Host => 'northclay.localhost' } )->status_is(200);
        return $reads;
    }
    is reads_of( Registry::Theme->version(1) ), 1, 'the shipped page';
    is reads_of( theme_with( $LIST x 3 ) ), 1, 'a page with three lists';
    is $other->tx->res->dom->find('program-list li')->size, 9, 'which has all three';
    delete $north->dbh->{Callbacks};
};

subtest 'a filter stays on its page' => sub {
    sign_in('visitor');
    shown();
    my $run = $north->query(q{SELECT r.id FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id WHERE w.slug = 'tenant-storefront' ORDER BY r.created_at DESC LIMIT 1})->array->[0];
    for my $path ( '/', '/tenant-storefront', "/tenant-storefront/$run/program-listing" ) {
        my $dom = page_at( $path, { date_from => '2199-01-01' } );
        is $dom->at('program-list form')->attr('action'),     $path, "$path: the form";
        is $dom->at('program-list form')->attr('method'),     'GET', "$path: which asks and does not post";
        is $dom->at('program-list [hx-get]')->attr('hx-get'), $path, "$path: a choice with a script";
        my $all = $dom->at('.landing-hero a');
        is $all->text, 'view all programs', "$path: the way back";
        is $all->attr('href'), $path, "$path: leads there too";
        is_deeply listed( page_at( $path, { location => $hall{east}->id } ) ), ['Bowls east'], "$path: and it filters";
    }
};

subtest 'the words when nothing is listed' => sub {
    sign_in('visitor');
    my sub words_ok ( $dom, $words, $what, $number = 1 ) {
        is_deeply texts( block( $dom, $number ), '.landing-hero :is(h1, h2, h3)' ), [$words], $what;
        is block( $dom, $number )->find('li')->size, 0, "$what: and nothing is listed";
    }
    my ( $NONE, $NO_MATCH ) = ( 'Coming Soon', 'No programs match your filters' );
    words_ok( shown( { date_from => '2199-01-01' } ), $NO_MATCH, 'a filter that matches none' );
    is block( $t->tx->res->dom )->at('h1')->text, $NO_MATCH, 'is the heading of the page';

    storefront( $LIST x 2 );
    my $dom = shown( { location_2 => 'nowhere' } );
    words_ok( $dom, $NO_MATCH, 'the second block', 2 );
    is block( $dom, 2 )->find('h1')->size, 0, 'whose words are no h1';
    is listed( $dom, 1 )->@*, 3, 'and the first lists all';

    storefront( "``` program-list\nlocation \"$_\"\n```\n" ) for hall( $north, 'Empty Hall', 'empty' )->slug;
    words_ok( shown(), $NONE, 'a place with nothing on sale' );
    words_ok( shown( { location => $hall{east}->id } ), $NONE, q{a filter that the author's choice took away} );
    words_ok( shown( { program_type => 'clay' } ), $NO_MATCH, 'and one that is still there' );

    shipped();
    $north->update( 'projects', { status => 'draft' }, { status => 'published' } );
    words_ok( shown(), $NONE, 'nothing on sale' );
    words_ok( shown( { location => '', program_type => '', date_from => '', date_to => '' } ), $NONE, 'blank filters are none' );
    words_ok( shown( { date_from => 'soon' } ), $NO_MATCH, 'a date that is ignored is a filter' );
    words_ok( shown( { location_2 => 'x' } ), $NONE, 'that of a block that is not there is none' );
    storefront( $LIST x 2 );
    $dom = shown( { date_to_2 => 'soon' } );
    words_ok( $dom, $NONE, 'the first of two' );
    words_ok( $dom, $NO_MATCH, 'and the second', 2 );
    $north->update( 'projects', { status => 'published' }, { status => 'draft' } );
    shipped();
};

my $MARKS = q{<b>Pots</b> & "two" 'one' {{tenant.name}} <%= 7 * 191 %>};
subtest 'names are shown as typed' => sub {
    sign_in('visitor');
    my $hall = hall( $north, "Hall $MARKS", 'marks' );
    kind( $north, "Type $MARKS", 'marks' );
    my $program = program( $north, "Program $MARKS", program_type_slug => 'marks', notes => "Notes $MARKS" );
    my ($session) = on_sale( $north, $program, $hall, "Session $MARKS", 40 );

    storefront( "``` program-list\n# {{tenant.name}} <i>x</i>\n```\n" . $LIST );
    my $dom   = shown( { location => $hall->id, location_2 => "Sent $MARKS" } );
    my $block = block($dom);
    is $block->at('h2')->text, 'Northclay <i>x</i>', 'the heading';
    is $block->at('h3')->text, "Type $MARKS", 'a program type';
    is $block->at('h4.landing-feature-title')->text, "Program $MARKS", 'a program';
    is $block->at('p.landing-feature-description')->text, "Notes $MARKS", 'its notes';
    is_deeply listed($dom), ["Session $MARKS"], 'its session';
    like $block->at('li')->all_text, qr/\QHall $MARKS\E/, 'where it is';
    is $block->at('#filter-location option[selected]')->text, "Hall $MARKS", 'in the list of places';
    ok( ( grep { $_ eq "Type $MARKS" } texts( $dom, '#filter-type option' )->@* ), 'and in that of types' );
    is_deeply carried($dom), { location_2 => "Sent $MARKS" }, 'a filter comes back as it was sent';
    is $dom->find('program-list b, program-list i')->size, 0, 'nowhere as HTML';
    # In the text, for a random token of a form can hold these digits.
    unlike $dom->all_text, qr/7 \* 191/, 'nor as Perl';
    $dom = shown( { location => qq{"><b>$MARKS}, program_type => $MARKS } );
    is $dom->find('program-list b')->size, 0, 'nor is a filter of its own';
    is $dom->at('.landing-hero h3')->text, 'No programs match your filters', 'which matches nothing';

    $session->set_session_published( $north, 0 );
    shipped();
};

subtest 'a filter sent twice' => sub {
    sign_in('visitor');
    my ( $east, $west ) = map { $hall{$_}->id } qw( east west );
    my $dom;
    is_deeply logged( sub { $dom = shown( [ location => $west, location => $east ] ) } ), $NOTHING, 'nothing is logged';
    is_deeply listed($dom), ['Bowls east'], 'the last counts';
    is_deeply $dom->find('#filter-location option[selected]')->map('val')->to_array, [$east], 'and is the one marked';

    is_deeply logged( sub { $dom = shown( { 'location[x]' => $east, 'program_type[]' => 'dance' } ) } ), $NOTHING, 'a name with brackets: nothing is logged';
    is listed($dom)->@*, 3, 'it is no filter';
    is $dom->find('program-list option[selected]')->size, 0, 'and marks nothing';
};

subtest 'two tenants with the same slugs' => sub {
    sign_in('visitor');
    storefront(qq{``` program-list\nlocation "west"\nprogram-type "clay"\n```\n});
    for ( 1, 2 ) {
        is_deeply listed( shown() ), ['Bowls west'], 'one lists its own';
        is_deeply listed( shown( {}, at => 'southclay' ) ), ['Pots south'], 'and so does the other';
    }
    shipped();
    my $dom = shown( { location => $south_hall->id } );
    is_deeply listed($dom), [], q{the id of the other's place lists nothing};
    $t->content_unlike( qr/South|Pots south/, 'and does not say its name' );
};

subtest 'a parent of another tenant' => sub {
    for my $name (qw( parent student )) {
        for my $case ( [ $name => qw( northclay southclay ) ], [ "south_$name" => qw( southclay northclay ) ] ) {
            my ( $who, $home, $away ) = @$case;
            sign_in($who);
            my $panels = $name eq 'parent' ? 5 : 2;
            is $_->( {}, at => $home )->find('family-home article')->size, $panels, "$who: the panels at home" for \&shown, \&htmx;
            for my $ask ( \&shown, \&htmx ) {
                is $ask->( {}, at => $away )->find('program-list')->size, 1, "$who: elsewhere the programs";
                $t->content_unlike( qr/family-home|data-home|family-panels/, 'and no trace of the panels' );
            }
        }
    }
};

subtest 'each session has its way to register' => sub {
    sign_in('visitor');
    storefront("$LIST\n``` program-list\nlocation \"west\"\n```\n");
    my sub ways ( $dom, $number ) {
        return { map {
            my $link = $_->at('a.landing-cta-button');
            $_->at('strong')->text => $link ? [ $link->text, $link->attr('href') ] : undef
        } block( $dom, $number )->find('li')->each };
    }
    my @register = ( 'Register', '/session-checkout' );
    my @wait     = ( 'Join the waitlist', '/session-checkout' );
    my $dom = shown();
    is_deeply ways( $dom, 1 ), { 'Bowls east' => \@register, 'Bowls west' => \@register, 'Ballet west' => \@wait }, 'the first list';
    is_deeply ways( $dom, 2 ), { 'Bowls west' => \@register, 'Ballet west' => \@wait }, 'the second';
    $dom = shown( { location => $hall{east}->id, program_type_2 => 'dance' } );
    is_deeply ways( $dom, 1 ), { 'Bowls east'  => \@register }, 'the first, filtered';
    is_deeply ways( $dom, 2 ), { 'Ballet west' => \@wait }, 'and the second';
    shipped();
};

subtest 'a query that names no block' => sub {
    sign_in('visitor');
    my %names = map { $_ => 'x' } qw( location_0 location_1 location_02 location_99 location_x location_ Location program_type_1 csrf_token layout ),
        "location_2\n", 'location_' . 9 x 40, map {"name_$_"} 1 .. 500;
    for my $blocks ( 1, 2 ) {
        storefront( $LIST x $blocks );
        my $dom = shown( \%names );
        for my $number ( 1 .. $blocks ) {
            is listed( $dom, $number )->@*, 3, "$blocks blocks: number $number lists every program";
            is_deeply carried( $dom, $number ), {}, 'and carries none of them';
        }
    }
    is_deeply carried( shown( { %names, location_2 => 'y', location_3 => 'z' } ) ), { location_2 => 'y' }, 'only what is a filter of a block that is there';

    storefront(qq{``` program-list\nlocation "empty"\n```\n});
    is_deeply texts( shown( \%names ), '.landing-hero h1' ), ['Coming Soon'], 'an empty list does not speak of filters';
    shipped();
};

subtest 'a query that is broken' => sub {
    sign_in('visitor');
    storefront( $LIST x 2 );
    my %broken = ( 'a zero byte' => 'a%00b', 'no UTF-8' => 'a%FF%C3', 'very long' => 'x' x 5000 );
    for my $what ( sort keys %broken ) {
        for my $name (qw( location program_type date_from location_2 program_type_2 date_to_2 )) {
            my $dom;
            is_deeply logged( sub { $dom = shown("$name=$broken{$what}") } ), $NOTHING, "$what in $name: nothing is logged";
            is $dom->find('body .shell-bar')->size, 1, 'the shell is there';
            is $dom->find('program-list form select')->size, 4, 'and every list to choose from';
        }
    }
    shipped();
};

subtest 'headings in their order' => sub {
    sign_in('parent');
    my sub levels ( $dom, $number = 1 ) { return $dom->find('program-list')->[ $number - 1 ]->find('h1, h2, h3, h4, h5, h6, h7, h8')->map('tag')->uniq->join(' ')->to_string }
    is levels( shown() ), 'h2 h3', 'the shipped page';
    is shown()->find('main h1')->size, 0, 'has no h1 while programs are listed';

    my $WITH = "``` program-list\n# Its heading\n```\n";
    my @case = (
        [ "$WITH",                 'h2 h3 h4',    'a heading of its own' ],
        [ "# Title\n\n$LIST",      'h2 h3',       'after #' ],
        [ "# Title\n\n$WITH",      'h2 h3 h4',    'after #, with a heading' ],
        [ "## Part\n\n$LIST",      'h3 h4',       'after ##' ],
        [ "## Part\n\n$WITH",      'h3 h4 h5',    'after ##, with a heading' ],
        [ "###### Deep\n\n$LIST",  'h6',          'after ######' ],
        [ "###### Deep\n\n$WITH",  'h6',          'after ######, with a heading' ],
    );
    my %EMPTY = ( date_from => '2199-01-01' );
    for (@case) {
        my ( $text, $levels, $what ) = @$_;
        storefront($text);
        my $dom = shown();
        is levels($dom), $levels, $what;
        is $dom->find('program-list h1')->size, 0, "$what: no h1";
        my $empty = shown( \%EMPTY )->at('.landing-hero :is(h1, h2, h3, h4, h5, h6)')->tag;
        my ( undef, $below ) = split / /, $levels;
        is $empty, $text =~ /Its heading/ ? $below // 'h6' : $text =~ /^# Title/ ? ( split / /, $levels )[0] : 'h1', "$what: the words when nothing is listed";
    }
    storefront("## Part\n\n``` family-home\n# Yours\n```\n");
    is_deeply shown()->find('family-home :is(h2, h3, h4)')->map('tag')->uniq->to_array, [qw( h3 h4 )], q{the family's panels are under their heading};
    shipped();
};

done_testing;
