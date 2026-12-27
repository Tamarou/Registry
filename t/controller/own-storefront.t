#!/usr/bin/env perl
# ABOUTME: A tenant's own storefront in the real application: its own words around two program lists, saved through Registry::DAO::ThemePage.
# ABOUTME: Its programs cannot be left out, a location that goes takes only its list along, and a tenant's name is only ever text.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Async qw(settle);
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now import_all_workflows );
use Test::Registry::Mojo;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::SoloVersion qw(accept_solo);
use Registry::DAO::Location;
use Registry::DAO::ProgramType;
use Registry::DAO::Tenant;
use Registry::DAO::ThemePage;
use Registry::DAO::ThemeSettings;
use Registry::DAO::User;
use Registry::Theme;
use Registry::Theme::Help;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $PAGE  = 'tenant-storefront/program-listing';
my $MARKS = q{A & <b>"Kiln"</b> {{tenant.name}}};

# Three tenants whose theme is their own. Each has a program in an East Hall and one in a West Hall.
my %name = ( clayhouse => 'Clayhouse', kilnyard => 'Kilnyard', marks => $MARKS );
my ( %in, %hall );
my $parent = Registry::DAO::User->create( $db, { username => 'parent', name => 'Parent Person', email => 'parent@own.test', user_type => 'parent' } );
my $admin  = Registry::DAO::User->create( $db, { username => 'admin', name => 'Admin Person', email => 'admin@own.test', user_type => 'admin' } );
for my $slug ( sort keys %name ) {
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => $name{$slug}, slug => $slug, users => [] } );
    accept_solo( $db, $tenant );    # which lets it run the workflow
    $in{$slug} = $dao->connect_schema($slug)->db;
    Registry::DAO::ThemeSettings->save( $in{$slug}, { version => 1, is_own => 1 } );
    if ( $slug eq 'clayhouse' ) {
        $tenant->add_user( $db, $parent, 0, 'parent' );
        $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $parent->id );
    }
    for my $place (qw( East West )) {
        $hall{$slug}{$place} = Registry::DAO::Location->create( $in{$slug}, { name => "$place Hall", slug => lc "$place-hall", time_zone => 'America/New_York' } );
        my $program = Test::Registry::Fixtures::create_project( $in{$slug}, { name => "$place program" } );
        my $session = make_session( $in{$slug}, name => "$place at $slug", project_id => $program->id, location_id => $hall{$slug}{$place}->id,
            days => [ map { days_from_now( 10 + $_ ) } 0 .. 2 ] );
        session_offer( $in{$slug}, $session, price_cents => 10000 );
    }
}

my $t   = Test::Registry::Mojo->new('Registry');
my $app = $t->app;
{
    my $routes = $app->routes;
    my $before = $routes->children->@*;
    $routes->get('/sign-in-probe')->to( cb => sub ($c) {
        $c->session( user_id => $parent->id );
        $c->render( text => 'signed in' );
    } );
    unshift $routes->children->@*, splice $routes->children->@*, $before;    # ahead of the /:workflow catch-alls
}

my sub save ( $slug, $source ) {
    my $newest = Registry::DAO::ThemePage->current( $in{$slug}, $PAGE, 1 );
    return settle( Registry::DAO::ThemePage->save_p( $in{$slug},
        { page => $PAGE, source => $source, base_version => 1, saved_by => $admin->id, opened => $newest && $newest->id } ) );
}
my sub saved_ok ( $slug, $source ) { return is_deeply save( $slug, $source )->{errors}, undef, "$slug: it is saved" }
my sub stored   ($slug)            { return scalar Registry::DAO::ThemePage->revisions( $in{$slug}, $PAGE )->@* }

my sub storefront ($slug) { return $t->get_ok( '/' => { Host => "$slug.localhost" } )->status_is(200)->tx->res->dom }
my sub texts ( $dom, $selector ) { return $dom->find($selector)->map('all_text')->map( sub {s/\A\s+|\s+\z//gr} )->to_array }

# The sessions in each list of the page, by the list's place on it.
my sub listed ($dom) { return $dom->find('program-list')->map( sub { texts( $_, 'li > strong' ) } )->to_array }

# What is logged as a warning or worse while $code runs, which is then not on stderr.
my sub logged ($code) {
    my @logged;
    my $log = $app->log;
    my ( $level, @subscribers ) = ( $log->level, $log->subscribers('message')->@* );
    local $ENV{LOG_LEVEL} = 'warn';
    $log->level('warn');
    $log->unsubscribe('message');
    $log->on( message => sub ( $, $of, @lines ) { push @logged, "$of: @lines" } );
    $code->();
    $log->unsubscribe('message');
    $log->on( message => $_ ) for @subscribers;
    $log->level($level);
    return \@logged;
}

my $OWN = <<~'PAGE';
    # Spring at {{tenant.name}}

    Wear old clothes.

    ``` program-list
    # In the east
    location east-hall
    ```

    ``` program-list
    # In the west
    location west-hall
    ```
    PAGE

subtest 'an own storefront with words and two lists' => sub {
    is_deeply listed( storefront('clayhouse') ), [ [ 'East at clayhouse', 'West at clayhouse' ] ], 'before it is saved, one list of everything';
    saved_ok( clayhouse => $OWN );

    for my $who (qw( visitor parent )) {
        $t->reset_session;
        $t->get_ok( '/sign-in-probe' => { Host => 'clayhouse.localhost' } )->status_is(200) if $who eq 'parent';
        my $dom = storefront('clayhouse');
        is_deeply texts( $dom, 'main h1' ), ['Spring at Clayhouse'], "$who: the heading, with the tenant's name";
        is $dom->at('title')->text, 'Spring at Clayhouse', "$who: which is the page's title too";
        is_deeply texts( $dom, '.landing-page > p' ), ['Wear old clothes.'], "$who: the paragraph";
        is_deeply texts( $dom, 'program-list > section:first-child h2' ), [ 'In the east', 'In the west' ], "$who: the headings of both lists";
        is_deeply listed($dom), [ ['East at clayhouse'], ['West at clayhouse'] ], "$who: and in each what is on sale there";
        is $dom->find('family-home')->size, 0, "$who: no panels, because this page has none";
    }

    $t->reset_session;
    my $dom = storefront('kilnyard');
    is_deeply listed($dom), [ [ 'East at kilnyard', 'West at kilnyard' ] ], 'another tenant, whose theme is its own as well, still has the shipped page';
    $t->content_unlike( qr/Clayhouse|clayhouse|old clothes|In the east/, 'and nothing of this one' );
};

subtest 'a storefront without its programs is not saved' => sub {
    my $before = stored('clayhouse');
    my $saved  = save( clayhouse => "# Spring at {{tenant.name}}\n\nNothing to register for.\n" );
    is_deeply [ sort keys %$saved ], ['errors'], 'no page comes back';
    is_deeply [ map { $_->{code} } $saved->{errors}->@* ], ['missing_component'], 'there is one error';
    like $saved->{errors}[0]{message}, qr/needs the ready-made part \(platform web component\) `program-list`/, 'which names what is missing';
    is stored('clayhouse'), $before, 'nothing is stored';
    is_deeply listed( storefront('clayhouse') ), [ ['East at clayhouse'], ['West at clayhouse'] ], 'and the page is as it was';
};

subtest 'a location that is deleted afterwards' => sub {
    my $before = stored('clayhouse');
    my $saved  = save( clayhouse => $OWN =~ s/west-hall/north-hall/r );
    is_deeply [ map {"$_->{line} $_->{code}"} $saved->{errors}->@* ], ['12 unknown_record'], 'one that is not there is refused, with its line';
    like $saved->{errors}[0]{message}, qr/no location called `north-hall`/, 'and its name';
    is stored('clayhouse'), $before, 'nothing is stored';

    my %gone = map { $_ => Registry::DAO::Location->create( $in{clayhouse}, { name => "$_ Hall", slug => lc "$_-hall", time_zone => 'America/New_York' } ) } qw( Old Moved );
    for my $place ( sort keys %gone ) {
        saved_ok( clayhouse => $OWN =~ s/west-hall/\L$place\E-hall/r );
        is storefront('clayhouse')->find('program-list')->size, 2, "$place: while it is there, so are both lists";
        $in{clayhouse}->update( 'locations', { name => "New name of $place" }, { id => $gone{$place}->id } );
        is storefront('clayhouse')->find('program-list')->size, 2, "$place: another name changes nothing, because the short name stays";

        $place eq 'Old'
            ? $in{clayhouse}->delete( 'locations', { id => $gone{$place}->id } )
            : $in{clayhouse}->update( 'locations', { slug => 'elsewhere' }, { id => $gone{$place}->id } );
        my $dom;
        my $logged = logged( sub { $dom = storefront('clayhouse') } );
        is_deeply texts( $dom, 'main h1, .landing-page > p' ), [ 'Spring at Clayhouse', 'Wear old clothes.' ], "$place: once it is gone, the words are still there";
        is_deeply listed($dom), [ ['East at clayhouse'] ], "$place: and the other list";
        $t->content_unlike( qr/In the west|\L$place\E-hall/, "$place: with no trace of its own" );
        is scalar @$logged, 1, "$place: one line is logged";
        like $logged->[0], qr/\Awarn: .*\Q$PAGE\E of the tenant clayhouse .* program-list/, "$place: a warning, which says where";
    }
};

# An admin copies what stands beside the editor's text box. A line that narrows the list is only ever added on purpose.
subtest 'copying an example hides no program' => sub {
    my %has  = ( location => 'Registry::DAO::Location', 'program-type' => 'Registry::DAO::ProgramType' );
    my $help = Registry::Theme::Help->of( Registry::Theme->version(1), $PAGE,
        { map { $_ => [ map { { name => $_->name, slug => $_->slug } } $has{$_}->list( $in{kilnyard} )->@* ] } keys %has } );
    my ($list) = grep { $_->{name} eq 'program-list' } @{ $help->{components} };

    saved_ok( kilnyard => "$list->{example}\n" );
    is_deeply [ map { sort @$_ } listed( storefront('kilnyard') )->@* ], [ 'East at kilnyard', 'West at kilnyard' ], 'every program is there';

    my %shows = ( location => ['East at kilnyard'], 'program-type' => [] );    # no program is of the first type
    is_deeply [ map { $_->{name} } @{ $list->{options} } ], [ sort keys %shows ], 'the lines that can be added';
    for my $option ( @{ $list->{options} } ) {
        saved_ok( kilnyard => $list->{example} =~ s/\n(?=```\z)/\n$option->{example}\n/r . "\n" );
        is_deeply [ map {@$_} listed( storefront('kilnyard') )->@* ], $shows{ $option->{name} }, "$option->{example}: it narrows the list, as it says";
    }
};

subtest 'a name full of marks' => sub {
    saved_ok( marks => $OWN =~ s/# In the east/# East of {{tenant.name}}/r . "\n[See {{tenant.name}}](/classes)\n" );
    my $dom = storefront('marks');
    is_deeply texts( $dom, 'main h1' ), ["Spring at $MARKS"], 'the heading has it as it was typed';
    is_deeply texts( $dom, 'program-list > section:first-child h2' ), [ "East of $MARKS", 'In the west' ], 'so has the heading of a list';
    is $dom->at('main a[href="/classes"]')->text, "See $MARKS", 'and a link';
    is $dom->at('title')->text, "Spring at $MARKS", 'and the title of the page';
    is $dom->find('b')->size, 0, 'nowhere is it HTML';
    $t->content_unlike( qr{<b>"Kiln"}, 'nor in a place where a browser would show the marks, as in the title' );
    is_deeply listed($dom), [ ['East at marks'], ['West at marks'] ], 'and the lists are there';
};

done_testing;
