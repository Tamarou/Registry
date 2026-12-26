#!/usr/bin/env perl
# ABOUTME: A tenant's own version of a page, shown by the real application: to its own people, only while its theme is its own.
# ABOUTME: One that cannot be shown gives way to the shipped page, and a page, its components and its note are of one version.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);

use CommonMark;
use Mojo::File qw(path);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw(import_all_workflows);
use Test::Registry::MadeTheme qw( component_class make_theme write_file write_version );
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw(accept_solo);
use Registry::DAO::Location;
use Registry::DAO::Tenant;
use Registry::DAO::ThemePage;
use Registry::DAO::User;
use Registry::FormNote;
use Registry::Theme;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my @TENANTS = qw( clayhouse kilnyard potworks );
my ( %tenant, %in, %admin );
$tenant{registry} = Registry::DAO::Tenant->platform($db);
for my $slug (@TENANTS) {
    $tenant{$slug} = Registry::DAO::Tenant->provision( $db, { name => "\u$slug", slug => $slug, users => [] } );
    accept_solo( $db, $tenant{$slug} );    # which lets it run the workflow
    $in{$slug} = $dao->connect_schema($slug)->db;
}
$in{registry} = $db;
my sub make_user ( $name, $role, $home, @known_at ) {
    my $user = Registry::DAO::User->create( $db, { username => $name, name => "\u$name Person", email => "$name\@own.test", user_type => 'parent' } );
    $tenant{$home}->add_user( $db, $user, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $_, $user->id ) for grep { $_ ne 'registry' } $home, @known_at;
    return $user;
}

# An admin of each, the second known at the first, where it has no role.
$admin{$_} = make_user( "admin_$_", 'admin', $_, $_ eq 'kilnyard' ? 'clayhouse' : () ) for @TENANTS;
$admin{registry} = make_user( 'operator', 'admin', 'registry' );
my $parent = make_user( 'parent', 'parent', 'clayhouse' );

my $t   = Test::Registry::Mojo->new('Registry');
my $app = $t->app;
$t->ua->max_redirects(5);

# Each request goes to this tenant, also one that follows a redirect.
my $host = 'clayhouse';
$t->ua->on( start => sub ( $, $tx ) { $tx->req->headers->host("$host.localhost") } );

my %stash;    # what the next page of the probe is rendered with
{
    my $routes = $app->routes;
    my $before = $routes->children->@*;
    $routes->get('/page-probe/*name')->to( cb => sub ($c) { $c->render( handler => 'page', template => $c->stash('name'), action => '/sent', %stash ) } );
    $routes->get('/sign-in-probe/:id')->to( cb => sub ($c) {
        $c->session( user_id => $c->stash('id') );
        $c->render( text => 'signed in' );
    } );

    # Ahead of the /:workflow catch-alls.
    unshift $routes->children->@*, splice $routes->children->@*, $before;
}

my $DETAILS = 'location-management/location-details';
my $SHIPPED = path("themes/1/pages/$DETAILS.md")->slurp('UTF-8');
my $NO_CITY = $SHIPPED =~ s/^text-input city .*\n//mr;
my %DATA    = ( step_data => { time_zones => ['UTC'] } );    # what the location page needs

# The shipped location page with words of a tenant's own. No random token of a page has these letters.
my sub own_text ( $words, $text = $SHIPPED ) { return $text =~ s/\n\n/\n\n$words\n\n/r }

# With SQL, because a test may put a tenant on a version that does not ship.
my sub set_theme ( $slug, %to ) {
    my %row = ( only_row => 1, version => 1, is_own => 0, %to );
    $in{$slug}->insert( 'theme_settings', \%row, { on_conflict => [ only_row => \%row ] } );
    return;
}
my sub store ( $slug, $source, %but ) {
    my $saved = Registry::DAO::ThemePage->save( $in{$slug}, { page => $DETAILS, source => $source, base_version => 1, saved_by => $admin{$slug}->id, %but } );
    return $saved->{page} // die "not saved: $saved->{errors}[0]{message}";
}

# Into the table without a check, as an older release or a hand may have left it.
my sub plant ( $slug, $source, %but ) {
    return $in{$slug}->insert( 'theme_pages', { page => $DETAILS, source => $source, base_version => 1, saved_by => $admin{$slug}->id, %but }, { returning => 'id' } )->hash->{id};
}
my sub start_again () {
    $_->query('DELETE FROM theme_pages') for values %in;
    set_theme($_) for sort keys %in;
    %stash = %DATA;
    return;
}
my sub use_theme ($theme) { $app->plugin( 'Registry::Plugin::Pages' => { theme => $theme } ) }

my sub sign_in ( $user, $where = $host ) {
    $host = $where;
    $t->reset_session;
    $t->get_ok( '/sign-in-probe/' . $user->id )->status_is(200) if $user;
}

# The words above the form of the location page, as this tenant is shown it.
my sub words_at ( $slug, $name = $DETAILS ) {
    $host = $slug;
    return $t->get_ok("/page-probe/$name")->status_is(200)->tx->res->dom->find('#workflow-content > p, main > p')->map('all_text')->join('|')->to_string;
}

# What the application logs as errors while $code runs, which are then not on stderr.
my sub errors_logged ($code) {
    my @logged;
    my $log         = $app->log;
    my @subscribers = $log->subscribers('message')->@*;
    local $ENV{LOG_LEVEL} = 'error';
    my $level = $log->level;
    $log->level('error');
    $log->unsubscribe('message');
    $log->on( message => sub ( $, $, @lines ) { push @logged, "@lines" } );
    $code->();
    $log->unsubscribe('message');
    $log->on( message => $_ ) for @subscribers;
    $log->level($level);
    return \@logged;
}

# A controller of a request to this tenant, for what a page does not show.
my sub asked_at ($slug) {
    my $c = $app->build_controller;
    $c->req->headers->host("$slug.localhost");
    return $c;
}

# How often each text is read while $code runs, counted where the page reader hands it to CommonMark, which reads it still.
my sub times_read ($code) {
    my $parse = CommonMark->can('parse_document');
    my %read;
    {
        no warnings 'redefine';
        local *CommonMark::parse_document = sub ( $class, $source, @more ) { $read{ $source =~ s/\n\n\z//r }++; return $class->$parse( $source, @more ) };
        $code->();
    }
    return \%read;
}

subtest 'an own page is shown when the theme is its own' => sub {
    start_again();
    my $row = store( 'clayhouse', own_text('Our own words') );
    my sub shown_ok ( $what, $words ) {
        is words_at('clayhouse'), $words, "$what: what the tenant is shown";
        is words_at('kilnyard'), '', "$what: another tenant is shown the shipped page";
        is words_at('registry'), '', "$what: and so is the platform";
        is Registry::DAO::ThemePage->current( $in{clayhouse}, $DETAILS, 1 )->source, $row->source, "$what: the stored page is kept";
    }
    shown_ok( 'stored', '' );
    set_theme( 'clayhouse', is_own => 1 );
    shown_ok( 'its own', 'Our own words' );
    set_theme('clayhouse');
    shown_ok( 'no longer its own', '' );

    set_theme( $_, is_own => 1 ) for qw( clayhouse kilnyard );
    shown_ok( 'both have their own, and the other has not changed this page', 'Our own words' );
    my $found = asked_at('kilnyard')->page_for($DETAILS);
    is_deeply [ sort keys %$found ], [qw( contract document name revision theme )], 'page_for gives all of a page';
    is_deeply [ $found->{name}, $found->{revision}, $found->{theme}->number ], [ $DETAILS, undef, 1 ], 'a shipped one has no revision';
    is asked_at('clayhouse')->page_for($DETAILS)->{revision}, $row->id, 'an own one has its id';
    is asked_at('no_such_tenant')->page_for($DETAILS)->{revision}, undef, 'a host without a tenant gets the shipped page';
};

subtest 'a save is seen at the next request' => sub {
    start_again();
    set_theme( 'clayhouse', is_own => 1 );
    is words_at('clayhouse'), '', 'before the first';
    for my $words ( 'First words', 'Second words' ) {
        store( 'clayhouse', own_text($words) );
        is words_at('clayhouse'), $words, "after: $words";
    }

    # But not in the middle of one.
    my $c     = asked_at('clayhouse');
    my $found = $c->page_for($DETAILS);
    store( 'clayhouse', own_text('Third words') );
    set_theme('clayhouse');
    is $c->page_for($DETAILS)->{revision}, $found->{revision}, 'one request is given the same page each time';
};

subtest 'a page that no longer keeps its contract' => sub {
    start_again();
    set_theme( $_, is_own => 1 ) for qw( clayhouse kilnyard );
    my $wrong = own_text('SPOILT WORDS') =~ s/^text-input city/text-input town/mr;
    my %id    = map { $_ => plant( $_, $wrong ) } qw( clayhouse kilnyard );
    my $logged = errors_logged( sub { is words_at('clayhouse'), '', 'the shipped page is shown' for 1 .. 3 } );
    is scalar @$logged, 1, 'three requests log one error';
    like $logged->[0], qr/clayhouse.*\Q$DETAILS\E.*$id{clayhouse}.*line 9: .*`town`/, 'with the tenant, the page, the revision and the first error';
    is asked_at('clayhouse')->page_for($DETAILS)->{revision}, undef, 'the page that is shown says it is no revision';

    is scalar errors_logged( sub { words_at('kilnyard') } )->@*, 1, 'another tenant has an error of its own';
    plant( 'clayhouse', $wrong . "\n" );
    is scalar errors_logged( sub { words_at('clayhouse') } )->@*, 1, 'and so has another revision';
    is_deeply times_read( sub { words_at('clayhouse') } ), {}, 'a refused page is read once too';
    store( 'clayhouse', own_text('Right again') );
    is words_at('clayhouse'), 'Right again', 'a later one that is right is shown';
};

subtest 'a stored page is read once' => sub {
    start_again();
    my $text = own_text('Read once');
    store( $_, $text ) for qw( clayhouse kilnyard );
    set_theme( $_, is_own => 1 ) for qw( clayhouse kilnyard );
    is_deeply times_read( sub { words_at('clayhouse') for 1 .. 10 } ), { $text => 1 }, 'ten requests read it once';
    is_deeply times_read( sub { words_at($_) for ( 'kilnyard', 'clayhouse' ) x 3 } ), { $text => 1 }, q{another tenant's is read once as well};

    # Of a plugin that has kept nothing yet.
    use_theme( Registry::Theme->version(1) );
    my sub ask () { return asked_at('clayhouse')->page_for($DETAILS)->{revision} }
    my sub newest_is ($id) { $in{clayhouse}->query( 'UPDATE theme_pages SET saved_at = clock_timestamp() WHERE id = ?', $id ) }
    my sub reads ($id) { newest_is($id); my $times = times_read( sub { is ask(), $id, 'the one asked for' } ); return scalar keys %$times }
    my ( $first, $second ) = map { store( 'clayhouse', own_text("Number $_") )->id } 1 .. 2;
    is_deeply [ map { reads($_) } $first, $second, $first ], [ 1, 1, 0 ], 'two are kept beside each other';
    my sub fill ($many) { plant( 'clayhouse', own_text('Filling') ), ask() for 1 .. $many }
    fill(498);
    is reads($_), 0, 'with 500 read, all are kept' for $second, $first;
    fill(1);
    is reads($second), 0, 'with one more, the second is kept';
    is reads($first), 1, 'and the first, the oldest, is not';
    is reads($second), 1, 'which now took the place of the second';
};

subtest 'what an own page leaves out is kept' => sub {
    start_again();
    set_theme( 'clayhouse', is_own => 1 );
    my %address = ( street_address => '1 Quay', unit => '4B', city => 'Tampa', state => 'FL', postal_code => '33601', country => 'US' );
    my $n       = 0;
    my sub make_place () {
        return Registry::DAO::Location->create( $in{clayhouse}, { name => 'Place ' . ++$n, capacity => 12, time_zone => 'America/Chicago', address_info => {%address} } );
    }
    my sub stored ($place) { return Registry::DAO::Location->find( $in{clayhouse}, { id => $place->id } )->address_info }

    # The address of the open form of this place, and what it sends.
    my sub open_place ($place) {
        $t->post_ok( '/location-management' => form => { action => 'edit', id => $place->id } )->status_is(200);
        my $form = $t->tx->res->dom->at('form[action*="/location-details"]');
        return ( $form->attr('action'), { map { $_->attr('name') => $_->val // '' } $form->find('input[name], select[name]')->grep( sub { $_->attr('name') ne 'csrf_token' } )->each } );
    }
    my sub save_ok ( $address, $sent ) {
        $t->post_ok( $address => form => $sent )->status_is(200);
        my $next = $t->tx->res->dom->at('form[action*="/select-contact"]');
        ok $next, 'the details are accepted' or return;
        $t->post_ok( $next->attr('action') => form => { contact_mode => 'existing', contact_id => $admin{clayhouse}->id } )->status_is(200);
    }

    my $row = store( 'clayhouse', own_text( 'No city asked', $NO_CITY ) );
    sign_in( $admin{clayhouse}, 'clayhouse' );
    my $place = make_place();
    my ( $address, $sent ) = open_place($place);
    $t->content_like( qr/No city asked/, 'the own page is shown in the workflow' );
    ok !exists $sent->{city}, 'and has no city';
    my $note = Registry::FormNote->open( $app->secrets->[0], $sent->{_page_note} );
    is_deeply [ @$note{qw( version revision )} ], [ 1, $row->id ], 'the note names the version and the revision';
    save_ok( $address, { %$sent, state => 'GA' } );
    is_deeply stored($place), { %address, state => 'GA' }, 'the city is kept, beside what was changed';

    $place = make_place();
    ( $address, $sent ) = open_place($place);
    store( 'clayhouse', own_text('City asked again') );
    save_ok( $address, { %$sent, state => 'GA' } );
    is_deeply stored($place), { %address, state => 'GA' }, 'a form loaded before a new save is accepted, and the city it did not show is kept';

    $place = make_place();
    ( $address, $sent ) = open_place($place);
    set_theme('clayhouse');
    save_ok( $address, { %$sent, city => '' } );
    delete $address{city};
    is_deeply stored($place), \%address, 'so is one loaded before the tenant went back to the shipped pages';
};

subtest 'all of a page is of one version' => sub {
    start_again();

    # Each version's page, contract, component and the component's file say which they are of. The option of the
    # component has another name in each.
    my %option = ( 1 => 'says', 2 => 'speaks' );
    my sub text_of ( $number, $words ) { return "$words {{made.word}}\n\n``` made-mark\n$option{$number} hello\n```\n\n``` form made\ntext-input word \"Word\"\n```\n" }
    my sub perl_of ($number) {
        return (
            contracts => qq[{ 'made/page' => { title => 'Made $number', layout => 'app', values => ['made.word'], forms => { made => { fields => { word => {} } } },
                data => sub { return { values => { 'made.word' => 'contract-$number' } } } } }],
            components => "'MadeForTest::Mark$number'",
            general    => q['made-mark'],
            besides    => component_class( "MadeForTest::Mark$number", name => q['made-mark'], options => "{ $option{$number} => { required => 1 } }", data => "{ word => 'class-$number' }" ),
        );
    }
    my sub file_of ($number) { return "<b><%= \$word %> file-$number</b>\n" }
    my %where = make_theme( { 'pages/made/page.md' => text_of( 1, 'page-1' ), 'components/made-mark.html.ep' => file_of(1) }, perl_of(1) );
    write_version( $where{namespace}, 2, perl_of(2) );
    write_file( path( $where{root}, 2, 'pages', 'made', 'page.md' ), text_of( 2, 'page-2' ) );
    write_file( path( $where{root}, 2, 'components', 'made-mark.html.ep' ), file_of(2) );

    use_theme( Registry::Theme->version( 2, %where ) );
    set_theme( 'kilnyard', version => 2 );
    set_theme( 'potworks', is_own => 1 );
    my $own = Registry::DAO::ThemePage->save( $in{potworks}, { page => 'made/page', source => text_of( 1, 'own-page' ), base_version => 1, saved_by => $admin{potworks}->id }, %where )->{page};

    $t->reset_session;
    $host = 'clayhouse';
    $stash{run} = $dao->find( Workflow => { slug => 'location-management' } )->new_run($db);
    my %expect = (
        clayhouse => [ 'page-1 contract-1',   'class-1 file-1', 'Made 1', 1, undef ],
        kilnyard  => [ 'page-2 contract-2',   'class-2 file-2', 'Made 2', 2, undef ],
        potworks  => [ 'own-page contract-1', 'class-1 file-1', 'Made 1', 1, $own->id ],
    );
    for my $slug ( @TENANTS, reverse(@TENANTS), @TENANTS ) {
        $host = $slug;
        my $dom  = $t->get_ok('/page-probe/made/page')->status_is(200)->tx->res->dom;
        my $note = Registry::FormNote->open( $app->secrets->[0], $dom->at('input[name=_page_note]')->val );
        my ($title) = $dom->at('title')->text =~ /(Made \d)/;
        is_deeply [ $dom->at('main p')->text, $dom->at('made-mark b')->text, $title, @$note{qw( version revision )} ], $expect{$slug}, "$slug: all of it";
    }

    # The row of version 1 is not the page of a tenant that has gone on to version 2.
    set_theme( 'potworks', version => 2, is_own => 1 );
    $host = 'potworks';
    $t->get_ok('/page-probe/made/page')->status_is(200)->text_is( 'main p' => 'page-2 contract-2', 'made from another version, it is not shown' );
    use_theme( Registry::Theme->version(1) );
};

subtest 'an error page asks nothing of the database' => sub {
    start_again();
    set_theme( 'clayhouse', is_own => 1 );
    my @sql;
    my $connect = $app->renderer->helpers->{dao};
    $app->helper( dao => sub (@args) {
        my $made = $connect->(@args);
        $made->db->dbh->{Callbacks} = { prepare_cached => sub { push @sql, $_[1] if defined $_[1]; return } };
        return $made;
    } );
    my sub queries ( $slug, $name ) { @sql = (); asked_at($slug)->page_for($name); return scalar @sql }

    queries( 'clayhouse', $DETAILS );    # which looks once for the schema
    is queries( 'clayhouse', $DETAILS ), 2, 'the counter sees the settings and the own page asked for';
    like $sql[0], qr/theme_settings/, 'the settings first';
    like $sql[1], qr/theme_pages/, 'then the page';
    is scalar( grep {/registry/} @sql ), 0, 'and nothing of registry';
    is queries( 'kilnyard', $DETAILS ), 1 + grep( {/schemata/} @sql ), 'a tenant without a theme of its own is asked for alone';
    is scalar( grep {/theme_pages/} @sql ), 0, 'and theme_pages is not read';
    is queries( 'clayhouse', $_ ), 0, ( $_ // 'undef' ) . ': none' for qw( not_found exception errors/forbidden layouts/app made/up ), undef;

    my $c = asked_at('clayhouse');
    @sql = ();
    $c->page_for($DETAILS) for 1 .. 4;
    is scalar @sql, 2, 'asked four times in one request, it asks the database once';

    # And with no database there.
    local $ENV{DB_URL} = 'postgresql://nobody@127.0.0.1:1/none';
    is eval { asked_at('clayhouse')->page_for('exception'); 'fine' }, 'fine', 'the page for an exception needs none';
    ok !eval { asked_at('registry')->page_for($DETAILS); 1 }, 'and one that ships does';
    $app->helper( dao => $connect );
};

subtest 'a version that does not ship' => sub {
    start_again();
    set_theme( 'clayhouse', version => 99 );
    set_theme( 'kilnyard', version => 99, is_own => 1 );
    plant( 'kilnyard', own_text('Of version 99'), base_version => 99 );
    plant( 'kilnyard', own_text('Of version 1') );
    for my $slug (qw( clayhouse kilnyard )) {
        my $logged = errors_logged( sub { is words_at($slug), '', "$slug: the shipped page is shown" for 1 .. 3 } );
        is scalar @$logged, 1, "$slug: three requests log one error";
        like $logged->[0], qr/$slug.*\b99\b/, "$slug: with the tenant and the version";
    }
};

subtest 'a tenant without a schema gets nothing of the platform' => sub {
    start_again();

    # The platform has its own page, and is on another version than the newest, which the plugin has.
    my %page  = ( contracts => q[{ 'made/page' => { title => 'Made', layout => 'app' } }] );
    my %where = make_theme( { 'pages/made/page.md' => "Version one\n" }, %page );
    write_version( $where{namespace}, 2, %page );
    write_file( path( $where{root}, 2, 'pages', 'made', 'page.md' ), "Version two\n" );
    use_theme( Registry::Theme->version( 2, %where ) );
    plant( 'registry', "Of the platform\n", page => 'made/page' );
    set_theme( 'registry', is_own => 1 );
    is words_at( 'registry', 'made/page' ), 'Of the platform', 'the platform is shown its own page';

    my $missing = Registry::DAO::Tenant->create( $db, { name => 'Schemaless', slug => 'schemaless' } );
    $db->insert( 'registry.tenant_domains', { tenant_id => $missing->id, domain => 'schemaless.test', status => 'verified' } );
    my %host = ( 'by its subdomain' => 'schemaless.localhost', 'by its own domain' => 'schemaless.test' );
    for my $how ( sort keys %host ) {
        my $c = $app->build_controller;
        $c->req->headers->host( $host{$how} );
        my $found;
        my $logged = errors_logged( sub { $found = $c->page_for('made/page') } );
        is_deeply [ $found->{revision}, $found->{theme}->number ], [ undef, 2 ], "$how: the page of the plugin's own theme";
        is_deeply $logged, [ $how eq 'by its own domain' ? 'Tenant schemaless has no schema: it is shown the pages of version 2 of the theme' : () ], "$how: what is logged";
    }
    is words_at( 'schemaless', 'made/page' ), 'Version two', 'and that is what a browser gets';

    # A schema without the table is another matter, which must not pass unseen.
    $db->query('ALTER TABLE potworks.theme_settings RENAME TO gone');
    ok !eval { asked_at('potworks')->page_for('made/page'); 1 }, 'a schema without the table is an error';
    like $@, qr/theme_settings/, 'which names it';
    $db->query('ALTER TABLE potworks.gone RENAME TO theme_settings');
    use_theme( Registry::Theme->version(1) );
};

subtest 'an operator who acts as a tenant is shown its pages' => sub {
    start_again();
    store( 'clayhouse', own_text('Words of the tenant') );
    store( 'registry',  own_text('Words of the platform') );
    set_theme( $_, is_own => 1 ) for qw( clayhouse registry );
    my %as = ( 'X-As-Tenant' => 'clayhouse' );
    my sub words_ok ( $words, $what, @headers ) {
        $t->get_ok( "/page-probe/$DETAILS" => {@headers} )->status_is(200)->content_like( qr/$words/, $what );
    }
    sign_in( $admin{registry}, 'registry' );
    words_ok( 'Words of the platform', 'at the platform' );
    words_ok( 'Words of the tenant', 'acting as the tenant, at the same address', %as );
    sign_in( undef, 'registry' );
    words_ok( 'Words of the platform', 'a visitor cannot act as it', %as );
};

subtest 'two tenants with the same revision id' => sub {
    start_again();
    my $id = '99999999-8888-4777-8666-555555555555';
    for my $slug (qw( clayhouse kilnyard )) {
        plant( $slug, own_text("Words of $slug"), id => $id );
        set_theme( $slug, is_own => 1 );
    }
    is words_at($_), "Words of $_", "$_ is shown its own" for ( 'clayhouse', 'kilnyard' ) x 2;
};

subtest 'an own page lets nobody else in' => sub {
    start_again();
    my $place = Registry::DAO::Location->create( $in{clayhouse}, { name => 'Hidden Hall', time_zone => 'America/Chicago' } );
    my %open  = ( action => 'edit', id => $place->id );
    sign_in( $admin{clayhouse}, 'clayhouse' );
    $t->post_ok( '/location-management' => form => \%open )->status_is(200);
    my $address = $t->tx->res->dom->at('form[action*="/location-details"]')->attr('action');

    # What each is answered, without what is new in every page.
    my %who = ( visitor => undef, parent => $parent, 'an admin of another tenant' => $admin{kilnyard} );
    my sub answers () {
        my %answer;
        for my $who ( sort keys %who ) {
            sign_in( $who{$who}, 'clayhouse' );
            for my $headers ( {}, { 'HX-Request' => 'true' } ) {
                for my $ask ( [ get_ok => '/location-management' ], [ get_ok => $address ], [ post_ok => '/location-management', \%open ], [ post_ok => $address, { name => '' } ] ) {
                    my ( $method, $path, $form ) = @$ask;
                    $t->$method( $path => $headers => $form ? ( form => $form ) : () );
                    $t->content_unlike( qr/WORDS OF OUR OWN|Hidden Hall/, "$who: none of the page" );
                    push @{ $answer{$who} }, [ $t->tx->res->code, $t->tx->req->url->path->to_string, $t->tx->res->dom->find('main, h1')->map('all_text')->join('|')->to_string ];
                }
            }
        }
        return \%answer;
    }
    my $of_shipped = answers();
    store( 'clayhouse', own_text('WORDS OF OUR OWN') );
    set_theme( 'clayhouse', is_own => 1 );
    is_deeply answers(), $of_shipped, 'each is answered as for the shipped page';
    sign_in( $admin{clayhouse}, 'clayhouse' );
    $t->get_ok($address)->status_is(200)->content_like( qr/WORDS OF OUR OWN/, 'the admin of the tenant is shown it' );
};

done_testing;
