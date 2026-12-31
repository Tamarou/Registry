#!/usr/bin/env perl
# ABOUTME: A Markdown page of the theme, shown by the real application: its layout, title, form, errors and components.
# ABOUTME: What a visitor, a tenant's name, a stored row or a step's own data holds changes nothing else on it.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);

use Data::Dumper ();
use Mojo::File ();
use Mojo::JSON qw(from_json);
use Mojo::Transaction::HTTP;
use Mojo::URL;
use Object::Pad;
use Test::More;
use Test::Registry::CpuTime qw(least_cpu_time);
use Test::Registry::DB;
use Test::Registry::Helpers qw( as_platform_copy import_all_workflows join_tenant );
use Test::Registry::MadeTheme qw( component_class make_theme );
use Test::Registry::Mojo;
use Registry::Controller;
use Registry::DAO::Location;
use Registry::DAO::ProgramType;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::FormNote;
use Registry::Theme;
use Registry::Theme::Component;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $PROBE = Registry::Theme->version( 1, root => 't/fixtures/themes', namespace => 'Test::Registry::Theme' );

# Three tenants, the last with a name that is read as something else wherever it is not escaped.
my $HOSTILE = q[A & <b>"Kiln"</b> {{tenant.name}}];
my %TENANT  = ( northpages => 'North Clay', southpages => 'South Clay', oddpages => $HOSTILE );
my %tenant  = map { $_ => Registry::DAO::Tenant->provision( $db, { name => $TENANT{$_}, slug => $_, users => [] } ) } sort keys %TENANT;
my %HOST    = map { $_ => { Host => "$_.localhost" } } keys %TENANT;

my sub make_user ($name) {
    return Registry::DAO::User->create( $db, { username => $name, name => "\u$name Person", email => "$name\@pages.test", user_type => 'parent' } );
}

# Someone of each role at northpages, and an admin of southpages whom northpages knows but gives no role.
my %user = map { $_ => make_user($_) } qw( parent student staff admin elsewhere platform );
for my $name (qw( parent student staff admin elsewhere )) {
    my @known_at = $name eq 'elsewhere' ? qw( northpages southpages ) : 'northpages';
    $tenant{ $known_at[-1] }->add_user( $db, $user{$name}, 0, $name eq 'elsewhere' ? 'admin' : $name );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $_, $user{$name}->id ) for @known_at;
}
join_tenant( $dao, $user{platform}, 'admin' );

my $PLATFORM = Registry::DAO::Tenant->platform($db)->brand($db)->{display_name};

# One application for the whole test, as one process serves everyone.
my $t   = Test::Registry::Mojo->new('Registry');
my $app = $t->app;
$t->ua->max_redirects(5);

# A controller of Registry's own kind, for what a plain route's does not go through.
class Test::PageProbe::Probe :isa(Registry::Controller) {
    method plain   { $self->render( template => 'probe/plain', action => '/sent' ) }
    method by_name { $self->render( template => $self->param('name') ) }
}

my %stash;    # what else the next page is rendered with
{
    my $routes = $app->routes;
    my $before = $routes->children->@*;
    $routes->get('/page-probe/*name')->to( cb => sub ($c) {
        $c->render( handler => 'page', template => $c->stash('name'), action => '/sent', %stash );
    } );
    $routes->get('/ep-probe/*name')->to( cb => sub ($c) { $c->render( template => $c->stash('name') ) } );
    $routes->get( '/*any' => { any => '' } )->requires( headers => { 'X-Any-Path' => qr/1/ } )
        ->to( cb => sub ($c) { $c->render( handler => 'page', template => 'made/page' ) } );
    $routes->get('/sign-in-probe/:id')->to( cb => sub ($c) {
        $c->session( user_id => $c->stash('id') );
        $c->render( text => 'signed in' );
    } );
    $routes->get('/plain-probe')->to( namespace => 'Test::PageProbe', controller => 'probe', action => 'plain' );
    $routes->get('/named-probe/*name')->to( namespace => 'Test::PageProbe', controller => 'probe', action => 'by_name' );

    # Ahead of the /:workflow catch-alls.
    unshift $routes->children->@*, splice $routes->children->@*, $before;
}

my sub use_theme ($theme) { $app->plugin( 'Registry::Plugin::Pages' => { theme => $theme } ) }

# A theme of these pages, by name: each is its text, or { text, the Perl of its contract }.
my sub theme_of ( $pages, %has ) {
    my ( %files, @contracts );
    for my $name ( sort keys %$pages ) {
        my $page = ref $pages->{$name} ? $pages->{$name} : { text => $pages->{$name} };
        $files{"pages/$name.md"} = $page->{text};
        push @contracts, "'$name' => { title => 'Made <title>', layout => 'workflow', @{[ $page->{contract} // '' ]} }";
    }
    %files = ( %files, %{ delete $has{files} // {} } );
    return Registry::Theme->version( 1, make_theme( \%files, contracts => '{ ' . join( ', ', @contracts ) . ' }', %has ) );
}

my sub sign_in ($name) {
    $t->reset_session;
    $t->get_ok( '/sign-in-probe/' . $user{$name}->id )->status_is(200) if $name ne 'visitor';
}

my sub page_ok ( $name, $headers = {} ) { return $t->get_ok( "/page-probe/$name" => $headers )->status_is(200)->tx->res->dom }
my sub texts ( $dom, $selector ) { return $dom->find($selector)->map('all_text')->to_array }

# What the application logs at $level or above while $code runs, which is then not on stderr.
my sub errors_logged ( $code, $level = 'error' ) {
    my @logged;
    my $log = $app->log;
    my @subscribers = $log->subscribers('message')->@*;
    local $ENV{LOG_LEVEL} = $level;    # which the log of each request reads
    $log->unsubscribe('message');
    $log->on( message => sub ( $, $, @lines ) { push @logged, "@lines" } );
    $code->();
    $log->unsubscribe('message');
    $log->on( message => $_ ) for @subscribers;
    return join "\n", @logged;
}

# What is kept of the test theme from one request to the next, as text.
my sub kept () {
    return Data::Dumper->new( [ map { [ $_->{document}->tree, @{ $_->{contract} }{ grep { $_ ne 'data' } sort keys %{ $_->{contract} } } ] } map { $PROBE->page($_) } @{ $PROBE->page_names } ] )
        ->Sortkeys(1)->Dump;
}
my $KEPT = kept();
use_theme($PROBE);

subtest 'a page in its layout' => sub {
    %stash = (
        description => 'Of a step',
        step_data   => { description => 'Of a step', greeting => 'Hi', answers => { name => 'Ann', color => 'red' } },
        errors      => [ 'Say <who> you are', { field => 'color', message => 'Choose a color' } ],
    );
    my $dom = page_ok('probe/plain');
    is $dom->at('body')->attr('data-layout'), 'workflow', 'the layout its contract names';
    is $dom->at('title')->text, "Hi from $PLATFORM", 'its title in <title>';
    is_deeply texts( $dom, 'h1' ), ["Hi from $PLATFORM"], 'and at the top';
    is_deeply texts( $dom, 'header[data-component=workflow-header] p' ), ['A page for tests, with a form.'], 'under it, the description of its contract';
    is $dom->find('form')->size, 1, 'one form';
    is $dom->at('form')->attr('action'), '/sent', 'sent where the controller says';
    is $dom->find('form input[name=csrf_token]')->size, 1, 'with one CSRF field';
    is $dom->at('input[name=name]')->val, 'Ann', 'an answer of the step';
    is $dom->at('select[name=color]')->val, 'red', 'and a chosen one';
    is_deeply texts( $dom, 'ul.errors li' ), [ 'Say <who> you are', 'Choose a color' ], 'the errors, of both kinds';

    $stash{action} = $app->build_controller->url_for('/an address?a=1&b=2');
    delete @stash{qw( errors step_data )};
    $dom = page_ok('probe/plain');
    is $dom->at('form')->attr('action'), '/an%20address?a=1&b=2', 'an address that url_for made';
    is_deeply texts( $dom, 'ul.errors' ), [], 'no errors, no list';
    is $dom->at('input[name=name]')->val, '', 'and no answers yet';

    use_theme( theme_of( { 'made/page' => "# Made\n" } ) );
    is_deeply texts( page_ok('made/page'), 'header[data-component=workflow-header] p' ), [], q{a contract without a description does not take the step's};
    use_theme($PROBE);
    %stash = ();
};

subtest 'a field that the contract asks for is marked' => sub {
    use_theme( theme_of( { 'made/page' => {
        text     => "# Made\n\n``` form made\ntext-input word \"Word\"\nselect size [S M] label=\"Size\" required=no\ntext-input note \"Note\"\n```\n",
        contract => 'forms => { made => { fields => { word => { required => 1 }, size => { required => 1 }, note => {} } } }',
    } } ) );
    $stash{action} = '/sent';
    my $dom = page_ok('made/page');
    is_deeply [ map { exists $dom->at("[name=$_]")->{required} ? 1 : 0 } qw( word size note ) ], [ 1, 1, 0 ], 'a browser asks for what the step needs';
    is_deeply texts( $dom, 'label.required' ), [qw( Word Size )], 'and people see it';
    use_theme($PROBE);
    %stash = ();
};

subtest 'what an admin writes can be told from what a template writes' => sub {
    use_theme( theme_of( { 'made/page' => "# Made\n\nWords.\n" } ) );
    my $dom = page_ok('made/page');
    is $dom->at('#workflow-content > .page-content > p')->text, 'Words.', 'the words';
    is $dom->at('h1.page-heading')->text, 'Made', 'and the heading';
    use_theme($PROBE);
    ok !page_ok('probe/full')->at('.page-content'), 'a page of full width has its own';
};

subtest 'one heading' => sub {
    my %pages = map {
        my $layout = $_;
        my %with   = ( contract => "layout => '$layout', photos => ['kiln'], values => ['none'], data => sub { return { values => { none => '' }, photos => { kiln => '/img/kiln.jpg' } } }" );
        ( "$layout/plain" => { text => "# Made *here*\n\nWords.\n", %with },
          "$layout/link"  => { text => "# See [the classes](/classes)\n\nWords.\n", %with },
          "$layout/none"  => { text => "Words.\n", %with },
          "$layout/zero"  => { text => "# 0\n\nWords.\n", %with },
          "$layout/photo" => { text => "# ![{{none}}](kiln)\n\nWords.\n", %with } )
    } qw( workflow app );
    use_theme( theme_of( \%pages ) );
    my %fragment = ( 'HX-Request' => 'true' );

    for my $layout (qw( workflow app )) {
        for my $name (qw( plain link zero )) {
            my $words = { plain => 'Made here', link => 'See the classes', zero => '0' }->{$name};
            my $dom   = page_ok("$layout/$name");
            is_deeply texts( $dom, 'body h1' ), [$words], "$layout/$name: once";
            like $dom->at('title')->text, qr/\A\Q$words\E - /, "$layout/$name: and in <title>";
            is_deeply texts( page_ok( "$layout/$name", \%fragment ), 'h1' ), [$words], "$layout/$name: once in a fragment";
        }
        is page_ok("$layout/link")->at('h1 a')->attr('href'), '/classes', "$layout: a link in it is kept";

        my $dom = page_ok("$layout/none");
        is_deeply texts( $dom, 'body h1' ), $layout eq 'workflow' ? ['Made <title>'] : [], "$layout: a page without one";
        like $dom->at('title')->text, qr/\AMade <title> - /, "$layout: has the contract's title in <title>";

        $dom = page_ok("$layout/photo");
        is $dom->find('body h1')->size, 1, "$layout: a heading that is only a photo";
        is $dom->at('h1 img')->attr('src'), '/img/kiln.jpg', "$layout: shows the photo";
        like $dom->at('title')->text, qr/\AMade <title> - /, "$layout: with the contract's title in <title>";
    }
    use_theme($PROBE);
};

subtest 'a full page' => sub {
    my $dom = page_ok('probe/full');
    is $dom->at('body')->attr('data-layout'), 'app', 'the layout its contract names';
    is $dom->find('.grid-background')->size, 1, 'the background';
    is $dom->find('main:not(.shell-main)')->size, 1, 'the full width';
    is $dom->find('.landing-page')->size, 1, 'one landing-page';
    is $dom->find('main > .landing-page > h1')->size, 1, 'around the page';

    use_theme( theme_of( { 'made/contained' => { text => "# Made\n", contract => q{layout => 'app'} } } ) );
    $dom = page_ok('made/contained');
    is $dom->find('main.shell-main')->size, 1, 'a contained page has the usual width';
    is $dom->find('.grid-background, .landing-page')->size, 0, 'and neither of the others';
    use_theme($PROBE);
};

subtest 'an HTMX request gets the fragment' => sub {
    for my $name (qw( probe/plain probe/full )) {
        my $dom = page_ok( $name, { 'HX-Request' => 'true' } );
        is $dom->find('html, body, header, main')->size, 0, "$name: no shell";
        is $dom->find('h1')->size, 1, "$name: the page";
        is $dom->find('form input[name=csrf_token]')->size, 1, "$name: whose form can be sent";
        for my $kind (qw( HX-Boosted HX-History-Restore-Request )) {
            is page_ok( $name, { 'HX-Request' => 'true', $kind => 'true' } )->find('html > body h1')->size, 1, "$name: the whole page with $kind";
        }
    }
};

# The form of $step on the page shown now.
my sub form_of ($step) {
    my $form = $t->tx->res->dom->at(qq{form[action*="/$step"]});
    ok $form, "the form of $step is shown" or return '';
    return $form->attr('action');
}

subtest 'the workflow shows the page' => sub {
    my $stored = Registry::DAO::Location->create( $db, { name => 'Pier & <Sons>', capacity => 12, time_zone => 'America/Chicago',
        address_info => { street_address => '1 "Quay"', city => 'Tampa' } } );
    sign_in('platform');
    $t->get_ok('/location-management')->status_is(200);
    $t->post_ok( form_of('list-or-create') => form => { action => 'edit', id => $stored->id } )->status_is(200);

    my sub shown_ok ($what) {
        my $dom = $t->tx->res->dom;
        is_deeply texts( $dom, 'h1, h2' ), ['Edit Location'], "$what: the page, not the .ep file";
        like $dom->at('main p:not(header p)')->text, qr/own page of this step/, "$what: its words";
        my %fields = map { $_->attr('name') => $_->val } $dom->find('form[action*="/location-details"] .form-group [name]:not([type=checkbox])')->each;
        is_deeply \%fields, { name => 'Pier & <Sons>', capacity => '12', time_zone => 'America/Chicago', street_address => '1 "Quay"', city => 'Tampa', state => '', postal_code => '' },
            "$what: the answers are the step's";
        ok $dom->at('workflow-progress'), "$what: with the progress of the run";
    }
    shown_ok('at its step');
    my $address = form_of('location-details');
    $t->post_ok( $address => form => {} )->status_is(200);
    shown_ok('after a step that says stay');

    $t->get_ok('/location-management')->status_is(200);
    form_of('list-or-create');
    $t->get_ok($address)->status_is(200);
    shown_ok('opened again by its address');

    $t->post_ok( $address => form => { name => 'Pier', time_zone => 'America/Chicago' } )->status_is(200);
    form_of('select-contact');

    $t->get_ok('/user-creation')->status_is(200)->element_exists( '.workflow-start', 'a name with no page shows its .ep file' );
};

subtest 'a stored row is not shown' => sub {
    my $content = "<%= die 'ran' %>\n% die 'ran';\nSTORED\n";
    my %was;
    for my $name (qw( location-management/location-details probe/plain probe-note components/probe-note made/other )) {
        my $was = $db->select( 'templates', 'content', { name => $name } )->array;
        $was{$name} = $was->[0] if $was;
        $db->query( 'INSERT INTO templates (name, slug, content) VALUES (?, ?, ?) ON CONFLICT (name) DO UPDATE SET content = EXCLUDED.content',
            $name, $name =~ s/\W/-/gr, $name eq 'made/other' ? 'STORED' : $content );
        like $db->select( 'templates', 'content', { name => $name } )->array->[0], qr/STORED/, "there is a row of the name $name";
    }
    $app->renderer->warmup;

    # What asks for something that only a row has: an error, and none of the row.
    my sub not_found_ok ( $path, $what ) {
        like errors_logged( sub { $t->get_ok($path)->status_is( 500, "$what: 500" )->content_unlike( qr/STORED/, "$what: none of the row" ) } ),
            qr/Could not render a response/, "$what: because there is no such template";
    }
    not_found_ok( '/ep-probe/made/other',    'a name that only a row has' );
    not_found_ok( '/named-probe/made/other', q{the same through Registry's controller} );

    sign_in('platform');
    $t->get_ok('/location-management')->status_is(200);
    $t->post_ok( form_of('list-or-create') => form => { action => 'new' } )->status_is(200)->text_is( h1 => 'New Location', 'the page of a workflow' );
    is page_ok('probe/full')->at('probe-note h2')->text, 'A note for you', 'a component';
    $t->get_ok('/plain-probe')->status_is(200)->text_is( h1 => "Good morning from $PLATFORM", 'a page asked for by name' )->content_unlike(qr/STORED/);

    $db->update( 'templates', { content => $was{$_} }, { name => $_ } ) for keys %was;
};

subtest 'a component asks who is there' => sub {
    my %in = ( visitor => 0, parent => 0, student => 0, staff => 0, admin => 1, elsewhere => 0 );

    # Each after the admin, and the admin after each.
    for my $name ( map { ( 'admin', $_ ) } sort keys %in ) {
        sign_in($name);
        my $dom = page_ok( 'probe/full', $HOST{northpages} );
        is $dom->find('probe-note')->size,   1, "$name: the note for everyone";
        is $dom->find('probe-answer')->size, 1, "$name: the form for everyone";
        is_deeply texts( $dom, 'probe-admins' ), $in{$name} ? ["\nFor admins only: you are Admin Person\n"] : [], "$name: what is for admins";
        if ( !$in{$name} ) { $t->content_unlike( qr/probe-admins|admins only|Admin Person/i, "$name: nor a trace of it" ) }
    }

    sign_in('visitor');
    my $dom = page_ok('probe/full');
    my $form = $dom->at('probe-answer form');
    is $form->attr('action'), '/sent', q{a component's form is sent where the page's are};
    is $form->find('input[name=csrf_token]')->size, 1, 'with one CSRF field';

    use_theme( theme_of(
        { 'made/page' => { text => "# Made\n\n``` made-note\n```\n", contract => q[components => { 'made-note' => {} }] } },
        files      => { 'components/made-note.html.ep' => "% page_requires 'admin';\nHELD\n" },
        components => q{'MadeForTest::Asks::Note'},
        besides    => component_class('MadeForTest::Asks::Note'),
    ) );
    is errors_logged( sub { $t->get_ok( '/page-probe/made/page' => $HOST{northpages} )->status_is( 403, 'a template that asks a guard refuses the page' ) } ), '', 'which is no fault';
    $t->content_unlike( qr/Made|HELD/, 'and none of it is shown' );
    sign_in('admin');
    is page_ok( 'made/page', $HOST{northpages} )->at('made-note')->text, "\nHELD\n", 'to those it is for, it is';
    use_theme($PROBE);
};

# A component that gives its template all it is asked with, and keys that mean something to the renderer.
class Test::PageProbe::ShowsAll :isa(Registry::Theme::Component) {
    method name     { return 'shows-all' }
    method describe { return 'Shows all it is given.' }
    method options  { return { says => { describe => 'What the note says.' } } }
    method roles    { return 'everyone' }
    method script   { return '/js/components/nav-sheet.js' }

    method data ( $db, $options, $request ) {
        my %seen = ( %$request, person => $request->{person}{name}, keys => [ sort keys %$request ], db => ref $db );
        delete $request->{person}{name};
        return { seen => \%seen, ( map { $_ => 'theirs' } qw( title layout handler template inline status action mojo.content current_user heading number ) ) };
    }
}

subtest 'what a component is given' => sub {
    use_theme( theme_of(
        { 'made/page' => {
            text => <<~'PAGE',
                # Title

                ``` shows-all
                # First {{tenant.name}}
                says "{{tenant.name}} & {{tenant.name}}"
                ```

                ## Section

                ``` shows-all
                # {{made.blank}}
                ```
                PAGE
            contract => q[components => { 'shows-all' => {} }, values => ['made.blank'], data => sub { return { values => { 'made.blank' => '' } } }],
        } },
        components => q{'Test::PageProbe::ShowsAll'},
        files      => { 'components/shows-all.html.ep' => <<~'TEMPLATE' },
            % my @stash = grep { !/[.]/ } sort keys %{ $c->stash };
            % title 'Of the component', description => 'Of the component';
            % layout 'app';
            % content_for head => 'HEAD';
            <pre><%= Mojo::JSON::to_json($seen) %></pre>
            <i><%= $heading // 'none' %>|<%= $heading_level %>|<%= $number %>|<%= $options->{says} // 'none' %></i>
            <u><%= join ' ', @stash %></u>
            <s><%= ref $current_user %></s>
            TEMPLATE
    ) );
    sign_in('staff');
    %stash = ( step_data => { greeting => 'Hi' }, title => 'Of the caller' );
    my $dom = $t->get_ok( '/page-probe/made/page?a=1&a=2&b=%3Cb%3E&c[x]=1&d' => $HOST{northpages} )->status_is(200)->tx->res->dom;
    my @seen = map { from_json( $_->text ) } $dom->find('shows-all pre')->each;
    my %same = ( tenant => 'northpages', person => 'Staff Person', roles => ['staff'], run => undef, step_data => { greeting => 'Hi' }, action => '/sent',
        path => '/page-probe/made/page', count => 2, query => { a => '2', b => '<b>', 'c[x]' => '1', d => '' }, errors => {}, typed => undef, has_title => 1, db => 'Registry::DAO::Handle',
        keys => [ sort qw( tenant person roles run step_data action path query number count heading_level has_title errors typed ) ] );
    is_deeply $seen[0], { %same, number => 1, heading_level => 2 }, 'all that it may ask of the request';
    is_deeply $seen[1], { %same, number => 2, heading_level => 3 }, 'and the second block has its own place';
    is_deeply texts( $dom, 'shows-all i' ), [ 'First North Clay|2|1|North Clay & North Clay', 'none|3|2|none' ], 'its heading and options are text, with the values put in';
    is $dom->at('shows-all u')->text, 'action current_user handler heading heading_level inline layout number options seen status template title',
        'its stash has what it gave, who is there, and nothing of the page';
    is $dom->at('shows-all s')->text, 'HASH', 'and it cannot say who is there';
    is_deeply texts( $dom, 'body h1' ), ['Title'], 'nothing that it sets';
    like $dom->at('title')->text, qr/\ATitle - /, 'changes the page';
    is $dom->at('body')->attr('data-layout'), 'workflow', 'or its layout';
    is $seen[1]{person}, 'Staff Person', 'or who is there';
    unlike $dom->at('head')->to_string, qr/HEAD/, 'or its head';
    is $dom->find('main script[src$="/js/components/nav-sheet.js"][defer]')->size, 1, 'its script is there once';
    is $dom->at('main .page-content:has(shows-all) ~ script')->attr('src'), $app->static_url . '/js/components/nav-sheet.js', 'after the page';
    %stash = ();
    use_theme($PROBE);
};

# The answer to a request for $target as it is, which no URL object has tidied up.
my sub ask_for ($target) {
    my $loop = $t->ua->ioloop;
    my $tx   = Mojo::Transaction::HTTP->new;
    $loop->client( { port => $t->ua->server->url->port } => sub ( $, $error, $stream ) {
        die $error if $error;
        $stream->on( read  => sub ( $, $bytes ) { $tx->res->parse($bytes) } );
        $stream->on( close => sub { $loop->stop } );
        $stream->write("GET $target HTTP/1.1\r\nHost: localhost\r\nX-Any-Path: 1\r\nConnection: close\r\n\r\n");
    } );
    $loop->start;
    return $tx->res;
}

subtest 'a path that leads elsewhere' => sub {
    use_theme( theme_of(
        { 'made/page' => { text => "``` shows-all\n```\n", contract => q[components => { 'shows-all' => {} }] } },
        components => q{'Test::PageProbe::ShowsAll'},
        files      => { 'components/shows-all.html.ep' => qq{<pre><%= Mojo::JSON::to_json(\$seen) %></pre><a href="<%= \$seen->{path} %>">x</a>\n} },
    ) );
    my %path = (
        '/a/page?x=1'             => '/a/page',
        '/'                       => '/',
        '//evil.example/x'        => '/',
        '///evil.example'         => '/',
        '//evil.example%2Fx?a=//' => '/',
        '/%2Fevil.example'        => '/%2Fevil.example',
        '/%2F%2Fevil.example/x'   => '/%2F%2Fevil.example/x',
        '/\\evil.example'         => '/%5Cevil.example',
        '/%5Cevil.example'        => '/%5Cevil.example',
        '\\\\evil.example/x'      => '/',
        '/a"onclick=x'            => '/a%22onclick=x',
        '/a%22onclick=x'          => '/a%22onclick=x',
        q{/a'b}                   => q{/a'b},
        '/<b>evil'                => '/%3Cb%3Eevil',
        '/%3Cb%3Eevil'            => '/%3Cb%3Eevil',
        '/a%0d%0ab%09'            => '/a%0D%0Ab%09',
    );
    for my $target ( sort keys %path ) {
        my $res = ask_for($target);
        is $res->code, 200, "$target: 200";
        my $path = from_json( $res->dom->at('shows-all pre')->text )->{path};
        is lc $path, lc $path{$target}, "$target: the path";
        is $res->dom->at('shows-all a')->attr('href'), $path, 'is one attribute';
        is( Mojo::URL->new($path)->to_abs( Mojo::URL->new('https://here.example/y') )->host, 'here.example', 'and leads to no other host' );
    }
    use_theme($PROBE);
};

subtest 'a component with nothing to show' => sub {
    my %page = map { ( "made/$_" => { text => "# Made\n\nBefore.\n\n``` made-$_\n# Heading\n```\n\nAfter.\n", contract => "components => { 'made-$_' => {} }" } ) } qw( undef list text );
    my %data = ( undef => 'undef', list => '[]', text => q{'words'} );
    use_theme( theme_of(
        \%page,
        files      => { map { ( "components/made-$_.html.ep" => "HELD\n" ) } keys %data },
        components => 'qw( ' . join( ' ', map {"MadeForTest::Nothing::\u$_"} sort keys %data ) . ' )',
        besides    => join( '', map { component_class( "MadeForTest::Nothing::\u$_", name => "'made-$_'", data => $data{$_}, script => q{'/js/components/nav-sheet.js'} ) } sort keys %data ),
    ) );
    sign_in('visitor');

    my $dom;
    my $logged = errors_logged( sub { $dom = page_ok( 'made/undef', $HOST{northpages} ) }, 'warn' );
    is_deeply texts( $dom, '#workflow-content p' ), [ 'Before.', 'After.' ], 'the rest of the page is there';
    $t->content_unlike( qr/made-undef|HELD|Heading/, 'and no trace of the component' );
    is $dom->find('main script[src$="nav-sheet.js"]')->size, 0, 'nor its script';
    my @lines = split /\n/, $logged;
    is scalar @lines, 1, 'one line is logged' or diag $logged;
    like $logged, qr/\b\Q$_\E\b/, "that names $_" for qw( northpages made/undef made-undef );

    is errors_logged( sub { page_ok( 'made/undef', $HOST{northpages} ) } ), '', 'which is a warning and no error';

    for my $name (qw( list text )) {
        $logged = errors_logged( sub { $t->get_ok("/page-probe/made/$name")->status_is( 500, "a $name is a fault" ) } );
        like $logged, qr/made-$name: its data is no hash/, 'and the log says so';
    }
    use_theme($PROBE);
};

subtest 'a value is shown as typed' => sub {
    my $dom = page_ok( 'probe/full', $HOST{oddpages} );
    is_deeply texts( $dom, 'main h1' ), ["Welcome to $HOSTILE"], 'in the heading';
    is $dom->at('title')->text, "Welcome to $HOSTILE", 'in <title>';
    is $dom->at('probe-note p')->text, "Bring an apron to $HOSTILE", q{in a component's option};
    is $dom->find('main b')->size, 0, 'and nowhere as HTML';

    use_theme( theme_of( { 'made/page' => "# Hello [{{tenant.name}}](/x)\n\nThis is {{tenant.name}}.\n" } ) );
    $dom = page_ok( 'made/page', $HOST{oddpages} );
    is $dom->at('h1 a')->text, $HOSTILE, 'in a heading with a link, which the layout prints';
    is $dom->at('#workflow-content p')->text, "This is $HOSTILE.", 'in a paragraph';
    is $dom->find('main b')->size, 0, 'nor here as HTML';
    use_theme($PROBE);
};

subtest 'two tenants, one process' => sub {
    sign_in('visitor');
    for my $slug ( ( qw( northpages southpages ) ) x 2 ) {
        my ($other) = grep { $_ ne $slug } qw( northpages southpages );
        my $dom = page_ok( 'probe/full', $HOST{$slug} );
        is_deeply texts( $dom, 'main h1' ), ["Welcome to $TENANT{$slug}"], "$slug: in the heading";
        is $dom->at('title')->text, "Welcome to $TENANT{$slug}", "$slug: in <title>";
        is_deeply texts( $dom, 'probe-note p' ), [ "Bring an apron to $TENANT{$slug}", "Seen at $slug" ], "$slug: in a component";
        $t->content_unlike( qr/\Q$TENANT{$other}\E|$other/, "$slug: nothing of $other" );
    }

    ok kept() eq $KEPT, 'what is kept of the pages is as it was before all of this';

    # A contract may give the same hash each time, so nothing may be written into it.
    use_theme( theme_of( { 'made/page' => { text => "# {{made.word}} {{tenant.name}}\n",
        contract => q{values => ['made.word'], data => do { my $same = { values => { 'made.word' => 'At' } }; sub { die 'changed' if keys %{ $same->{values} } != 1; return $same } }} } } ) );
    page_ok( 'made/page', $HOST{$_} ) && $t->text_is( h1 => "At $TENANT{$_}" ) for ( qw( northpages southpages ) ) x 2;
    use_theme($PROBE);
};

# A public workflow of the steps one, two and three. They say back whatever they are sent, as a step that stores a
# record's fields does. %$needs names, by step, a field that has to be sent, and %$class another class for a step.
my sub make_workflow ( $slug, $needs = {}, $class = {} ) {
    my $workflow = Registry::DAO::Workflow->create( $db, { name => "\u$slug", slug => $slug, description => 'Repeats', first_step => 'one', public => 1 } );
    for my $step (qw( one two three )) {
        my $needed = $needs->{$step} && $dao->create( OutcomeDefinition => { name => "$slug $step", schema => { fields => [ { id => $needs->{$step}, required => 1 } ] } } );
        $workflow->add_step( $db, { slug => $step, description => $step, class => 'Registry::DAO::' . ( $class->{$step} // 'WorkflowStep' ),
            ( $needed ? ( outcome_definition_id => $needed->id ) : () ) } );
    }
    return $workflow;
}

# Its last step stays where it is when it is sent nothing.
make_workflow( 'steered', { two => 'word' }, { three => 'WorkflowSteps::AccountCheck' } );
my %STEERED = ( map {
    ( "steered/$_" => {
        text     => "# Page \u$_\n\n{{made.word}}\n\n``` form made \"Send\"\ntext-input word \"Word\"\nselect-multi words [A B] label=\"Words\"\n```\n",
        contract => q{values => ['made.word'], forms => { made => { fields => { word => {}, words => {} } } },
            data => sub { my $has = $_[0]; return { values => { 'made.word' => $has->{word} // 'nothing' }, fields => { made => { %$has{ grep { exists $has->{$_} } qw(word words) } } } } }},
    } )
} qw( one two three ) );

# The run that this address is of.
my sub run_at ($address) {
    my ($id) = $address =~ m{/([-0-9a-f]{36})/} or return;
    return $dao->find( WorkflowRun => { id => $id } );
}

subtest 'the step cannot steer the page' => sub {
    use_theme( theme_of( \%STEERED ) );
    sign_in('visitor');
    my %own = ( title => 'Mine', title_html => 'Mine', description => 'Mine', status => 503, action => '/elsewhere', layout => 'app', extends => 'layouts/app',
        handler => 'ep', template => 'exception', format => 'txt', inline => 'Mine', text => 'Mine', json => 'Mine', data => 'Mine', step_data => 'Mine', step => 'Mine', word => 'Kept' );

    my sub shown_ok ( $what, $step, $is_answer = 0 ) {
        $t->status_is( 200, "$what: 200" )->content_unlike( qr/Mine|elsewhere/, "$what: nothing of the step's" );
        my $dom = $t->tx->res->dom;
        is_deeply texts( $dom, 'h1' ), [ $is_answer ? () : "Page \u$step" ], "$what: its own title" . ( $is_answer ? ', which is on the screen already' : '' );
        like $dom->at('form')->attr('action'), qr{\A/steered/[-0-9a-f]{36}/$step\z}, "$what: its form is sent to the step";
        is $dom->at('input[name=word]')->val, 'Kept', "$what: with the step's answer";
        return $dom;
    }
    my sub whole_ok (@what) {
        my ( $what, $step ) = @what;
        my $dom = shown_ok(@what);
        is $dom->find('.errors')->size, 0, "$what: no error is listed";
        is $dom->at('body')->attr('data-layout'), 'workflow', "$what: its own layout";
        like $dom->at('title')->text, qr/\APage \u$step - /, "$what: its own <title>";
        is $dom->at('header[data-component=workflow-header] p'), undef, "$what: and no description";
    }

    $t->get_ok('/steered')->status_is(200);
    my ($id) = $t->tx->res->dom->at('form')->attr('action') =~ m{/([-0-9a-f]{36})/};
    my $run = $dao->find( WorkflowRun => { id => $id } );
    $run->update_data( $db, { %own, errors => ['Mine'], refused => { typed => 'Mine' } } );
    $t->get_ok('/steered');
    whole_ok( 'at the start', 'two' );
    $t->get_ok("/steered/$id/two");
    whole_ok( 'at a step', 'two' );

    my %htmx = ( 'HX-Request' => 'true' );
    $t->post_ok( "/steered/$id/two" => \%htmx => form => {} );
    is_deeply texts( $t->tx->res->dom, '.errors li' ), ['Field is required'], 'a refusal over HTMX: its own errors alone';
    shown_ok( 'after a refusal over HTMX', 'two', 1 );
    $run->update_data( $db, { errors => undef } );    # which the step would give back, as a refusal
    $t->post_ok( "/steered/$id/two" => \%htmx => form => {%own} );
    shown_ok( 'the next step over HTMX', 'three' );
    $t->post_ok( "/steered/$id/three" => form => {} );
    whole_ok( 'after stay', 'three' );

    # This step stays with something to show, which goes over what it prepared and leaves the rest.
    make_workflow( 'stayed', {}, { two => 'WorkflowSteps::OfferBasics' } );
    use_theme( theme_of( { 'stayed/two' => { text => "# Stayed\n\n{{made.name}} of {{made.sessions}}\n",
        contract => q[values => ['made.name', 'made.sessions'], data => sub { my $has = $_[0];
            return { values => { 'made.name' => $has->{offer_name} // 'nothing', 'made.sessions' => ref $has->{sessions} } } }] } } ) );
    $t->post_ok('/stayed');
    my $address = $t->tx->req->url->path->to_string;
    run_at($address)->update_data( $db, { session_program => { project_id => undef } } );
    $t->get_ok($address)->status_is(200)->text_is( '#workflow-content p' => 'nothing of ARRAY', 'what a step prepared' );
    $t->post_ok( $address => form => { offer_name => 'Wheel' } )->status_is(200)->text_is( '#workflow-content p' => 'Wheel of ARRAY', 'with what it gives when it stays' );
    use_theme($PROBE);
};

subtest 'what a visitor sends is only ever text' => sub {
    use_theme( theme_of( \%STEERED ) );
    my $odd = "<script>\"'&{{tenant.name}} \x{202e}é";
    for my $case (
        [ 'markup and values' => { word => $odd, words => [ $odd, 'A' ] }, $odd, [ $odd, 'A' ] ],
        [ 'a name sent twice' => { word => [ 'first', 'last' ] }, 'last', [] ],
        [ 'a hash'            => { 'word[a]' => 'x', 'words[b][c]' => 'x' }, '', [] ],
        [ 'a list of hashes'  => { 'word[0][a]' => 'x', 'words[0][a]' => 'x', 'words[1]' => 'A' }, '', ['A'] ],
        [ 'an operator'       => { 'word[!=]' => 'x', 'words[!=]' => 'x' }, '', [] ],
    ) {
        my ( $what, $sent, $word, $words ) = @$case;
        sign_in('visitor');
        $t->get_ok('/steered')->status_is(200);
        $t->post_ok( $t->tx->res->dom->at('form')->attr('action') => form => $sent )->status_is( 200, "$what: 200" );
        my $dom = $t->tx->res->dom;
        is $dom->at('input[name=word]')->val, $word, "$what: the answer";
        is_deeply $dom->find('input[name=words][checked]')->map( attr => 'value' )->to_array, $words, "$what: the answers to choose from";
        is $dom->find('main script:not([src])')->size, 0, "$what: no element of theirs";
        unlike $dom->to_string, qr/(?:HASH|ARRAY)\(/, "$what: no address of a hash";
    }
    use_theme($PROBE);
};

subtest 'a broken page does not take the site down' => sub {
    my $mode = $app->mode;
    $app->mode('production');
    my %broken = (
        'made/mistake'  => "# Made\n\nBEFORE {{secret.word}}\n",
        'made/data'     => { text => "# Made\n\nBEFORE\n", contract => q{data => sub { die "secret words\n" }} },
        'made/key'      => { text => "# Made\n\nBEFORE\n", contract => q{data => sub { return { valeus => {} } }} },
        'made/form'     => { text => "# Made\n\nBEFORE\n", contract => q{data => sub { return { fields => { valeus => {} } } }} },
        'made/shape'    => { text => "# Made\n\nBEFORE\n", contract => q{data => sub { return [] }} },
        'made/value'    => { text => "# Made\n\nBEFORE {{made.gone}}\n", contract => q{values => ['made.gone']} },
        'made/template' => { text => "# Made\n\nBEFORE\n\n``` made-broken\n```\n", contract => q{components => { 'made-broken' => {} }} },
        'made/part'     => { text => "# Made\n\nBEFORE\n\n``` made-part\n```\n", contract => q{components => { 'made-part' => {} }} },
        'made/odd-part' => { text => "# Made\n\nBEFORE\n\n``` made-odd\n```\n", contract => q{components => { 'made-odd' => {} }} },
        'location-management/location-details' => "# Made\n\n{{secret.word}}\n",
    );
    use_theme( theme_of(
        { %broken, 'made/good' => "# Good\n" },
        files      => { map { ( "components/made-$_.html.ep" => $_ eq 'broken' ? "HALF\n% die 'secret words';\n" : "HALF\n" ) } qw( broken part odd ) },
        components => q{qw( MadeForTest::Broken::A MadeForTest::Broken::B MadeForTest::Broken::C )},
        besides    => component_class( 'MadeForTest::Broken::A', name => q{'made-broken'} )
            . component_class( 'MadeForTest::Broken::B', name => q{'made-part'}, data => q{die "secret words\n"} )
            . component_class( 'MadeForTest::Broken::C', name => q{'made-odd'}, data => q{'secret'} ),
    ) );

    my sub error_page_ok ( $what, $name, $ask ) {
        my $logged = errors_logged($ask);
        $t->status_is( 500, "$what: 500" )->text_is( '.error-page h1', 'Something went wrong', "$what: the ordinary error page" );
        $t->content_unlike( qr/secret|BEFORE|HALF|Made|valeus|New Location|Page One/, "$what: and nothing of the page or its fault" );
        is $t->tx->res->dom->find('h1')->size, 1, "$what: with its own heading alone";
        like $logged, qr/page \Q$name\E\b/, "$what: the log names the page";
        page_ok('made/good') && $t->text_is( h1 => 'Good', "$what: the next page works" );
        return $logged;
    }
    for my $name ( sort grep {/\Amade/} keys %broken ) {
        error_page_ok( $name, $name, sub { $t->get_ok("/page-probe/$name") } ) for 1, 2;
    }
    like error_page_ok( 'a page with a key that nothing reads', 'made/key', sub { $t->get_ok('/page-probe/made/key') } ), qr/valeus/, 'the log names the key';

    sign_in('platform');
    $t->get_ok('/location-management')->status_is(200);
    my $address = form_of('list-or-create');
    error_page_ok( 'a real workflow', 'location-management/location-details', sub { $t->post_ok( $address => form => { action => 'new' } ) } );

    # A route puts the name of its method under the key that holds a form's address.
    use_theme( theme_of( { %STEERED, 'made/good' => "# Good\n" } ) );
    like error_page_ok( 'a form with no address', 'steered/one', sub { $t->get_ok('/named-probe/steered/one') } ), qr/address/, 'the log says what is missing';

    # A browser reads each of these as an address on another site.
    for my $elsewhere ( '//evil.example/x', '/\\evil.example/x', "/\t/evil.example/x", 'https://evil.example/x' ) {
        local $stash{action} = $elsewhere;
        like error_page_ok( "a form for $elsewhere", 'steered/one', sub { $t->get_ok('/page-probe/steered/one') } ), qr/address/, 'the log says what is missing';
    }
    use_theme($PROBE);
    $app->mode($mode);
};

# The rest is about forms that are refused. Redirects are followed, so an answer that has $t->tx->previous was one.
$t->reset_session;

# The form shown now that is sent to $step, the one of $number when there are more. What it would send if nothing in
# it were touched, as a browser does it: a box that is not ticked is not sent. Empty when there is none.
my sub as_sent ( $step, $number = 0 ) {
    my $form = $t->tx->res->dom->find(qq{form[action*="/$step"]})->[$number];
    ok $form, "the form of $step is shown" or return {};
    my %sent;
    for my $field ( $form->find('input[name]:not([type=checkbox]):not([type=file]), input[name][checked], textarea[name], select[name]')->each ) {
        next if $field->attr('name') eq 'csrf_token';
        push @{ $sent{ $field->attr('name') } }, $field->val // '';
    }
    return { map { $_ => $sent{$_}->@* > 1 ? $sent{$_} : $sent{$_}[0] } keys %sent };
}

# And without the note.
my sub answers_in (@form) {
    my $sent = as_sent(@form);
    delete $sent->{_page_note};
    return $sent;
}

# What is said about each field of the forms shown now, by the field's id, and the list of all errors.
my sub said_beside () {
    return { map { $_->attr('id') => $t->tx->res->dom->find( join ', ', map {qq([id="$_"].error)} split / /, $_->attr('aria-describedby') // 'none' )->map('text')->join('')->to_string }
            $t->tx->res->dom->find('[aria-invalid]')->each };
}
my sub listed () { return texts( $t->tx->res->dom, '.errors li' ) }

my sub step_of ($address) { return run_at($address)->next_step($db)->slug }

my %HTMX     = ( 'HX-Request' => 'true' );
my $CAPACITY = 'Capacity must be a positive integer';
my $places   = 0;
my sub make_place (%has) {
    return Registry::DAO::Location->create( $db, { name => 'Place ' . ++$places, capacity => 12, time_zone => 'America/Chicago',
        address_info => { street_address => '1 Quay', city => 'Tampa', state => 'FL', postal_code => '33601' }, %has } );
}

# The details form of this place, opened in a new run by whoever is signed in.
my sub open_place ($place) {
    $t->post_ok( '/location-management' => form => { action => 'edit', id => $place->id } )->status_is(200);
    return form_of('location-details');
}

# The details form of this program type, opened in the same way. Its page is still an .ep file.
my $EP_REFUSAL = 'Default capacity must be a positive integer';
my sub open_type ($type) {
    $t->post_ok( '/program-type-management' => form => { action => 'edit', slug => $type->slug } )->status_is(200);
    return form_of('type-details');
}

# The answer was the page itself.
my sub answered_ok ( $address, $what ) {
    $t->status_is( 200, "$what: 200" );
    is $t->tx->previous, undef, "$what: no redirect";
    is $t->tx->req->url->path, $address, "$what: at the same address";
    return $t->tx->res->dom;
}

subtest 'a refused form comes back as typed' => sub {
    sign_in('platform');
    for my $case ( [ 'without HTMX' => {} ], [ 'with HTMX' => \%HTMX ], [ 'boosted' => { %HTMX, 'HX-Boosted' => 'true' } ] ) {
        my ( $what, $headers ) = @$case;
        my $place   = make_place();
        my $address = open_place($place);
        ok as_sent('location-details')->{probe_box}, "$what: the box was ticked";

        my %typed = ( name => 'New "name" & <b>', time_zone => 'America/Denver', street_address => '2 Quay', city => '', state => 'FL', postal_code => '33601', capacity => '1e2' );
        $t->post_ok( $address => $headers => form => { %typed, _page_note => as_sent('location-details')->{_page_note} } );
        my $dom = answered_ok( $address, $what );
        is_deeply answers_in('location-details'), \%typed, "$what: each field holds what was typed, and the box is not ticked";
        is_deeply said_beside(), { 'location.capacity' => $CAPACITY }, "$what: the error is beside its field";
        is_deeply listed(), [$CAPACITY], "$what: and in the list";
        is $dom->find('input[name=_page_note]')->size, 1, "$what: with a note";

        my $is_fragment = $what eq 'with HTMX';
        is_deeply texts( $dom, 'h1, h2' ), [ $is_fragment ? () : 'Edit Location' ], "$what: " . ( $is_fragment ? 'no heading' : 'one heading' );
        is $dom->find('html > body main')->size, $is_fragment ? 0 : 1, "$what: " . ( $is_fragment ? 'no shell' : 'the shell' );
        is $dom->find('workflow-progress')->size, $is_fragment ? 0 : 1, "$what: " . ( $is_fragment ? 'nor its progress' : 'with the progress of the run' );

        my $stored = Registry::DAO::Location->find( $db, { id => $place->id } );
        is_deeply [ $stored->name, $stored->capacity, $stored->time_zone, $stored->address_info ], [ $place->name, 12, 'America/Chicago', $place->address_info ],
            "$what: the stored location is unchanged";
        is run_at($address)->data->{location_pending}, undef, "$what: and nothing is pending";
    }
};

subtest 'refused twice' => sub {
    sign_in('platform');
    for my $case ( [ 'without HTMX' => {} ], [ 'with HTMX' => \%HTMX ] ) {
        my ( $what, $headers ) = @$case;
        my $place   = make_place();
        my $address = open_place($place);
        my $sent    = as_sent('location-details');
        delete $sent->{probe_box};
        my $name = "Twice $places";
        $sent->@{qw( name city capacity )} = ( $name, '', '1e2' );
        $t->post_ok( $address => $headers => form => $sent );
        answered_ok( $address, "$what, once" );
        my $first = as_sent('location-details');

        # Only what the answer holds is sent from here on.
        $t->post_ok( $address => $headers => form => {%$first} );
        answered_ok( $address, "$what, twice" );
        is_deeply answers_in('location-details'), { $sent->%{ grep { $_ ne '_page_note' && $_ ne 'csrf_token' } keys %$sent } }, "$what: all of it is there the second time";
        is_deeply listed(), [$CAPACITY], "$what: with the error once";

        $t->post_ok( $address => $headers => form => { as_sent('location-details')->%*, capacity => 30 } )->status_is(200);
        form_of('select-contact');
        is_deeply [ run_at($address)->data->{location_pending}->@{qw( name capacity address_info )} ],
            [ $name, 30, { street_address => '1 Quay', state => 'FL', postal_code => '33601' } ], "$what: corrected, it goes through with all that was typed";
    }
};

subtest 'answers come back as typed' => sub {
    make_workflow( 'typed', {}, { two => 'WorkflowSteps::ProgramTypeDetails' } );
    my @lines = qw( name street city );
    use_theme( theme_of( { 'typed/two' => {
        text     => "# Typed\n\n``` form made \"Send\"\n" . join( '', map {"text-input $_ \"\u$_\" default=Default\n"} @lines )
            . "textarea description \"Description\"\nselect-multi words [A B C] label=\"Words\" default=[A]\ntext-input default_capacity \"Capacity\"\ncheckbox agree \"Agree\" default=yes\n```\n",
        contract => 'forms => { made => { fields => { ' . join( ', ', map {"$_ => {}"} @lines, qw( description words default_capacity agree ) ) . ' } } }',
    } } ) );
    my $seed = $ENV{PAGES_TEST_SEED} // 4235;
    srand $seed;
    my @pieces = ( ' ', '  ', '"', q{'}, '<', '>', '&', '&amp;', '&#39;', '&lt;b&gt;', '{{tenant.name}}', '<%= 1 %>', '% x', '</textarea>', '<script>alert(1)</script>', '\\', '`',
        "\x{e9}", "e\x{301}", "\x{df}", "\x{4e2d}\x{6587}", "\x{1f3fa}", "\x{a0}", "\x{202e}", "\x{200b}", '%20', '+', '=', ';', '0', 'a', 'Quay', '$1', '@x', '#' );
    my $text = sub (@more) { return join '', map { ( @pieces, @more )[ rand @pieces + @more ] } 1 .. rand 9 };
    $t->reset_session;
    $t->post_ok('/typed')->status_is(200);
    my $address = form_of('two');

    my ( @wrong, %seen );
    for my $number ( 1 .. 200 ) {
        my %typed = ( ( map { $_ => $text->() } @lines ), description => $text->( ("\r\n") x 9 ), default_capacity => '1e2', words => [ grep { rand > 0.5 } qw( A B C ) ], agree => [ rand > 0.5 ? 1 : () ] );
        my $all   = join '|', '', @typed{ @lines, 'description' }, '';
        $seen{$_}++ for grep { $all =~ $_ } ( qr/\| | \|/, qr/[^\x00-\x7f]/, qr/\{\{/, qr/["<&]/, qr/\|\r\n/ ), map { @$_ ? () : qr// } $typed{agree};

        my $before = $t->tx->res->dom;
        my $tx     = $t->ua->post( $address => form => { %typed, map { $_ => $before->at("input[name=$_]")->val } qw( csrf_token _page_note ) } );
        $t->tx($tx);
        my $dom   = $tx->res->dom;
        my %shown = map { $_->attr('name') => $_->val } $dom->find('.form-group input:not([type=checkbox])')->each;
        $shown{$_} = $dom->find(".form-group input[name=$_][checked]")->map('val')->to_array for qw( words agree );

        # A browser drops the first line break in a <textarea>.
        $shown{description} = $dom->at('textarea')->val =~ s/\A\n//r if $dom->at('textarea');
        push @wrong, [ \%typed, \%shown ] if $tx->res->code != 200 || $tx->previous || !eq_hash( \%typed, \%shown ) || $dom->find('.errors li')->size != 1 + !length $typed{name};
    }
    is_deeply $wrong[0], undef, "200 forms read back exactly (seed $seed)";
    is scalar( grep { $_ >= 10 } values %seen ), 6, 'among them spaces at an end, characters outside ASCII, values, marks, a line break at the start and a box that is not ticked';
    use_theme($PROBE);
};

# A theme whose pages of the workflow $slug hold these forms, and $besides. They stand in a list, where a page may
# have them too.
my sub forms_theme ( $slug, $forms, $besides = '' ) {
    my $blocks = join "\n\n", ( map {qq(``` form $_ "Send $_"\ntext-input word "Word"\nselect-multi words [A B] label="Words" default=[A]\ncheckbox agree "Agree" default=yes\nfile-input photo "Photo"\n```)} @$forms ), $besides || ();
    my $answers = join ', ', map {"$_ => { %answers }"} @$forms;
    return theme_of(
        { map { ( "$slug/$_" => { text => "# Page \u$_\n\n- One\n\n" . ( $blocks =~ s/^/  /gmr ) . "\n",
            contract => "forms => { " . join( ', ', map {"$_ => { fields => { word => {}, words => {}, agree => {}, photo => {} } }"} @$forms ) . " }, components => { 'probe-answer' => {} },
                data => sub { my \$has = \$_[0]; my %answers = map { \$_ => \$has->{\$_} } grep { exists \$has->{\$_} } qw(word words); return { fields => { $answers } } }" } ) } qw( one two three ) },
        components => q{'Test::Registry::Theme::V1::ProbeAnswer'},
        files      => { 'components/probe-answer.html.ep' => Mojo::File->new('t/fixtures/themes/1/components/probe-answer.html.ep')->slurp },
    );
}

# A new run of $slug at its second step, which holds these answers already: the address of the step.
my sub at_two ( $slug, %stored ) {
    $t->reset_session;
    $t->get_ok("/$slug")->status_is(200);
    my $address = form_of('two');
    run_at($address)->update_data( $db, \%stored ) if %stored;
    $t->get_ok($address)->status_is(200);
    return $address;
}

subtest 'which form was sent' => sub {
    make_workflow( 'paired', { two => 'agree' } );
    my @secrets = $app->secrets->@*;
    my %stored  = ( word => 'stored', words => ['B'] );
    my $needed  = 'Field is required';

    my sub note ( $address, %other ) {
        my $secret = delete $other{secret} // $secrets[0];
        my %note   = ( run => run_at($address)->id, page => 'paired/two', form => 'first', fields => [qw( word words agree photo )], version => 1, revision => undef, %other );
        return Registry::FormNote->seal( $secret, \%note );
    }

    use_theme( forms_theme( 'paired', [qw( first second )] ) );
    my $address = at_two( 'paired', %stored );
    my @form    = map { as_sent( 'two', $_ ) } 0, 1;
    isnt $form[0]{_page_note}, $form[1]{_page_note}, 'each form has its own note';
    is_deeply [ map { Registry::FormNote->open( $secrets[0], $_->{_page_note} ) } @form ],
        [ map { { run => run_at($address)->id, page => 'paired/two', form => $_, fields => [qw( word words agree photo )], version => 1, revision => undef } } qw( first second ) ],
        'which says what form it is, and where';

    my $untouched = { word => 'stored', words => 'B', agree => 1 };
    for my $sent ( 0, 1 ) {
        my ( $id, $other ) = ( qw( first second ) )[ $sent, 1 - $sent ];
        $t->post_ok( $address => form => { word => 'typed', _page_note => $form[$sent]{_page_note} } );
        answered_ok( $address, $id );
        is_deeply answers_in( 'two', $sent ), { word => 'typed' }, "$id: what was typed is in it, and what was not sent is blank";
        is_deeply answers_in( 'two', 1 - $sent ), $untouched, "$id: the form $other keeps its own answers";
        is_deeply said_beside(), { "$id.agree" => $needed }, "$id: and has no error";
        is_deeply listed(), [$needed], "$id: the list is there once";
        is_deeply $t->tx->res->dom->find('.form-help')->map( attr => 'id' )->to_array, ["$id.photo.again"], "$id: and only here a file has to be chosen again";
    }

    my $elsewhere = at_two('paired');
    $address = at_two( 'paired', %stored );
    my $good = note($address);
    my %bad  = (
        'no note'                 => [],
        'a note of another run'   => [ _page_note => note($elsewhere) ],
        'a note of another page'  => [ _page_note => note( $address, page => 'paired/one' ) ],
        'a note of another form'  => [ _page_note => note( $address, form => 'third' ) ],
        'a changed note'          => [ _page_note => $good =~ s/(.)\z/$1 eq 'a' ? 'b' : 'a'/er ],
        'a note sent twice'       => [ _page_note => [ $good, $good ] ],
        'an earlier secret'       => [ _page_note => note( $address, secret => 'the secret before' ) ],
        'a note in brackets'      => [ '_page_note[0]' => $good ],
        'a long word'             => [ _page_note => 'x' x 100_000 ],
        'no letters'              => [ _page_note => "\x{202e}.\n" ],
        'an empty note'           => [ _page_note => '' ],
    );
    $app->secrets( [ @secrets, 'the secret before' ] );
    for my $what ( sort keys %bad ) {
        $t->post_ok( $address => form => { word => 'typed', $bad{$what}->@* } );
        answered_ok( $address, $what );
        is_deeply [ map { answers_in( 'two', $_ ) } 0, 1 ], [ $untouched, $untouched ], "$what: nobody can say which form it was";
        is_deeply said_beside(), {}, "$what: so no field has the error";
        is_deeply listed(), [$needed], "$what: and the list does";
    }

    # With one form there is no doubt.
    use_theme( forms_theme( 'paired', ['first'] ) );
    for my $what ( sort keys %bad ) {
        $t->post_ok( $address => form => { word => 'typed', $bad{$what}->@* } );
        answered_ok( $address, "$what, one form" );
        is_deeply answers_in('two'), { word => 'typed', words => 'B' }, "$what, one form: what was typed is put over its answers, and a default does not tick a box";
        is_deeply said_beside(), { 'first.agree' => $needed }, "$what, one form: with the error";
    }
    for my $case ( [ 'a name sent twice' => { word => [ 'typed', 'last' ] }, 'last' ], [ 'a name in brackets' => { 'word[a]' => 'typed' }, '' ] ) {
        my ( $what, $sent, $word ) = @$case;
        for my $note ( [], [ _page_note => $good ] ) {
            $t->post_ok( $address => form => { %$sent, @$note } );
            answered_ok( $address, $what );
            is answers_in('two')->{word}, $word, "$what is the text it is in the run";
        }
    }
    $app->secrets( \@secrets );
    use_theme($PROBE);
};

subtest 'a refused form in a component' => sub {
    make_workflow( 'asked', { two => 'sure' } );
    my $needed = 'Field is required';
    my $odd    = q{<b>"typed"</b> {{tenant.name}}};

    my sub component_ok ( $what, $answer, @errors ) {
        my $dom = $t->tx->res->dom;
        is_deeply listed(), [$needed], "$what: the list is shown once";
        is $dom->at('probe-answer input[name=answer]')->val, $answer, "$what: what was typed in the component";
        is $dom->find('probe-answer input[checked]')->size, 0, "$what: its box, left blank";
        is_deeply texts( $dom, 'probe-answer .error' ), \@errors, "$what: its errors";
    }
    for my $case ( [ 'alone' => [] ], [ 'beside a form' => ['first'] ], [ 'beside two' => [qw( first second )] ] ) {
        my ( $what, $forms ) = @$case;
        use_theme( forms_theme( 'asked', $forms, "``` probe-answer\n```" ) );
        my $address = at_two( 'asked', word => 'stored' );
        $t->post_ok( $address => form => { answer => $odd } );
        answered_ok( $address, $what );
        component_ok( $what, $odd, $needed );
        my %own = map { $_->{word} => $_->{agree} } map { answers_in( 'two', $_ ) } 0 .. $#$forms;
        is_deeply \%own, { @$forms ? ( stored => 1 ) : () }, "$what: the page's own forms are as they were";
        next if !@$forms;

        $t->post_ok( $address => form => { word => 'typed', _page_note => as_sent('two')->{_page_note} } );
        answered_ok( $address, "$what, which was sent" );
        component_ok( "$what, which was sent", '' );
        is answers_in('two')->{word}, 'typed', "$what, which was sent: has its answer";
    }

    # What a component is given of the form is what the person sent, and nothing that Registry put in it.
    use_theme( theme_of(
        { map { ( "asked/$_" => { text => "# Page\n\n``` shows-all\n```\n", contract => q[components => { 'shows-all' => {} }] } ) } qw( one two three ) },
        components => q{'Test::PageProbe::ShowsAll'},
        files      => { 'components/shows-all.html.ep' => '<pre><%= Mojo::JSON::to_json( { map { $_ => $seen->{$_} } qw( typed errors ) } ) %></pre>' },
    ) );
    $t->reset_session;
    $t->post_ok('/asked')->status_is(200);
    my $address = $t->tx->req->url->path->to_string;
    $t->post_ok( $address => form => { answer => [ $odd, 'last' ], other => '', _page_note => 'x' } )->status_is(200);
    is_deeply from_json( $t->tx->res->dom->at('shows-all pre')->text ), { typed => { answer => [ $odd, 'last' ], other => '' }, errors => { sure => $needed } }, 'all that was typed, without the CSRF token and the note';
    use_theme($PROBE);
};

subtest 'an earlier page sent again and refused' => sub {
    sign_in('platform');
    for my $case ( [ 'without HTMX' => {} ], [ 'with HTMX' => \%HTMX ] ) {
        my ( $what, $headers ) = @$case;
        my $address = open_place( make_place() );
        my $name    = "Again $places";
        $t->post_ok( $address => form => { as_sent('location-details')->%*, name => $name, capacity => 20 } )->status_is(200);
        is step_of($address), 'select-contact', "$what: at the contact step";
        my $pending = run_at($address)->data->{location_pending};

        $t->get_ok($address)->status_is(200);
        my $sent = as_sent('location-details');
        is $sent->{capacity}, 20, "$what: back at the location, with what was sent";
        $t->post_ok( $address => $headers => form => { %$sent, name => "$name <again>", city => '', capacity => '1e2' } );
        answered_ok( $address, $what );
        is_deeply answers_in('location-details'), { ( map { $_ => $sent->{$_} } qw( time_zone street_address state postal_code probe_box ) ), name => "$name <again>", city => '', capacity => '1e2' },
            "$what: as typed";
        is_deeply said_beside(), { 'location.capacity' => $CAPACITY }, "$what: the error beside its field";
        is_deeply listed(), [$CAPACITY], "$what: and in the list";
        is step_of($address), 'select-contact', "$what: the run is still at the contact step";
        is_deeply run_at($address)->data->{location_pending}, $pending, "$what: with what it had";

        $t->post_ok( $address => $headers => form => { as_sent('location-details')->%*, capacity => 25 } )->status_is(200);
        form_of('select-contact');
        is step_of($address), 'select-contact', "$what: sent right, on to the contact step";
        is_deeply [ run_at($address)->data->{location_pending}->@{qw( name capacity )} ], [ "$name <again>", 25 ], "$what: with what is new";
        is_deeply [ grep {/_page_note|field_errors/} keys run_at($address)->data->%* ], [], "$what: and neither the note nor the errors";
    }
};

subtest 'what a step may return' => sub {
    my @fields = qw( name description capacity agree );
    my $page   = "# Page\n\n``` form made \"Send\"\n" . join( '', map {"text-input $_ \"\u$_\"\n"} @fields ) . "```\n";
    my $form   = { text => $page, contract => 'forms => { made => { fields => { ' . join( ', ', map {"$_ => {}"} @fields ) . ' } } }' };
    my %case   = (
        'errors-alone' => [ 'WorkflowSteps::CurriculumDetails', { name => 'Clay' }, { description => 'Wheel' }, { description => 'Program description is required' }, 'Program description is required' ],
        'field-errors' => [ 'WorkflowSteps::LocationDetails', { name => 'Of a step', capacity => 'x' }, undef,
            { capacity => $CAPACITY, time_zone => 'Choose the time zone this location is in' }, $CAPACITY, 'Choose the time zone this location is in' ],
        'the-base'     => [ 'WorkflowStep', { name => 'Clay' }, { agree => 1 }, { agree => 'Field is required' }, 'Field is required' ],
        'stay-errors'  => [ 'WorkflowSteps::RecordEntitlementUse', { name => 'Clay' }, undef, {}, 'Choose a booking and an occurrence to mark' ],
    );
    use_theme( theme_of( { map { my $slug = $_; map { ( "$slug/$_" => $form ) } qw( one two three ) } keys %case } ) );
    for my $slug ( sort keys %case ) {
        my ( $class, $typed, $right, $beside, @errors ) = $case{$slug}->@*;
        make_workflow( $slug, { $class eq 'WorkflowStep' ? ( two => 'agree' ) : () }, { two => $class } );
        my $address = at_two($slug);
        my $before  = run_at($address)->data;
        $t->post_ok( $address => form => { as_sent('two')->%{'_page_note'}, %$typed } );
        answered_ok( $address, $slug );
        is_deeply listed(), \@errors, "$slug: the list";
        my %shown = map { ( "made.$_" => $beside->{$_} ) } grep { my $id = $_; grep { $_ eq $id } @fields } keys %$beside;
        is_deeply said_beside(), \%shown, "$slug: beside the fields";
        is_deeply answers_in('two'), { ( map { $_ => '' } @fields ), %$typed }, "$slug: as typed";
        is_deeply run_at($address)->data, $before, "$slug: the run's data is as it was";
        next if !$right;

        $t->post_ok( $address => form => { as_sent('two')->%*, %$right } )->status_is(200);
        is step_of($address), 'three', "$slug: and then accepted";
        is_deeply [ grep {/errors|_page_note/} keys run_at($address)->data->%* ], [], "$slug: with neither the note nor errors in the run's data";
    }

    # What the step gave for each field is not kept either when it gives it with something to keep.
    my $run = run_at( at_two('the-base') );
    my $gave = $run->process( $db, $run->next_step($db), { agree => 1, field_errors => { agree => 'No' } } );
    is_deeply [ $gave->{agree}, exists $gave->{field_errors} ], [ 1, !!0 ], 'errors by field are not data';
    use_theme($PROBE);
};

subtest 'a visitor cannot speak for a step' => sub {
    make_workflow('spoken');
    my @NAMES = qw( redirect stay errors field_errors _validation_errors template_data next_step _page_note );
    my $evil  = 'https://evil.example/';
    my $pages = theme_of( { map { ( "spoken/$_" => $STEERED{'steered/two'} ) } qw( one two three ) } );
    my $none  = theme_of( { 'made/other' => "# Other\n" } );

    # No redirect is followed, because an .ep step here has no file.
    $t->ua->max_redirects(0);
    for my $theme ( [ 'an .ep step' => $none ], [ 'a page' => $pages ] ) {
        my ( $of, $its ) = @$theme;
        use_theme($its);
        for my $name (@NAMES) {
            for my $shape ( [''], [qw( [0] [] [word] [0][message] [ )] ) {
                my $what = "$of: $name" . ( length $shape->[0] ? ' in brackets' : '' );
                my sub spoken ($says) { return { word => 'Kept', map { ( "$name$_" => $says ) } @$shape } }
                $t->reset_session;
                $t->post_ok( '/spoken' => form => spoken($evil) )->status_is( 302, "$what: starts" );
                my $address = $t->tx->res->headers->location;
                like $address, qr{\A/spoken/[-0-9a-f]{36}/two\z}, "$what: and goes on" or next;
                my $id = run_at($address)->next_step($db)->id;
                $t->post_ok( $address => form => spoken( $name eq 'next_step' ? $id : $evil ) )->status_is( 302, "$what: is accepted" );
                is $t->tx->res->headers->location, $address =~ s/two\z/three/r, "$what: and goes on again";
                my $data = run_at($address)->data;
                is_deeply [ $data->{word}, grep { $_ eq $name } keys %$data ], ['Kept'], "$what: which is not in the run";
            }
        }
    }
    $t->ua->max_redirects(5);
    use_theme($PROBE);
};

subtest 'an unconverted page still redirects' => sub {
    sign_in('platform');
    is $app->build_controller->page_for('session-setup/program'), undef, 'the page is not converted, and its step keeps nothing that was typed';
    $t->ua->max_redirects(0);
    $t->post_ok( '/session-setup' => form => {} )->status_is(302);
    my $address = $t->tx->res->headers->location;
    $t->post_ok( $address => form => { program_name => 'Typed' } )->status_is(302)->header_is( Location => $address, 'back to the step' );
    $t->get_ok($address)->status_is(200)->content_like( qr/Choose one of your programs, or create one/, 'which shows the error' )->content_unlike( qr/Typed/, 'and nothing that was typed' );

    # What Stripe sends someone back with is a GET, and the page of its step is converted.
    make_workflow( 'returned', {}, { two => 'WorkflowSteps::OneTimePayment' } );
    use_theme( theme_of( { 'returned/two' => "# Pay\n\nWords.\n" } ) );
    $t->reset_session;
    $t->post_ok( '/returned' => form => {} )->status_is(302);
    $address = $t->tx->res->headers->location;
    $t->get_ok("$address?payment_intent=pi_unknown")->status_is( 302, 'a GET that is refused' )->header_is( Location => $address, 'goes back to the step' );
    $t->get_ok($address)->status_is(200)->text_is( h1 => 'Pay' );
    is scalar listed()->@*, 1, 'which shows the error once';
    $t->get_ok($address)->status_is(200);
    is scalar listed()->@*, 0, 'and not again';
    $t->ua->max_redirects(5);
    use_theme($PROBE);
};

subtest 'a refusal leaves nothing behind' => sub {
    join_tenant( $dao, my $second = make_user('second'), 'admin' );
    $user{second} = $second;
    my $place = make_place();
    my $theirs = Test::Registry::Mojo->new($app);
    $theirs->ua->max_redirects(5);
    $theirs->get_ok( '/sign-in-probe/' . $second->id )->status_is(200);
    $theirs->get_ok('/location-management')->status_is(200);
    $theirs->post_ok( $theirs->tx->res->dom->at('form[action*="/list-or-create"]')->attr('action') => form => { action => 'edit', id => $place->id } )->status_is(200);
    my $other = $theirs->tx->res->dom->at('form[action*="/location-details"]')->attr('action');

    sign_in('platform');
    for my $headers ( {}, \%HTMX ) {
        my $address = open_place($place);
        my $stored  = answers_in('location-details');
        $t->post_ok( $address => $headers => form => { as_sent('location-details')->%*, name => 'SECRETLY TYPED', capacity => '1e2' } )->status_is(200)->content_like(qr/SECRETLY TYPED/);
        for my $again ( $other, $address ) {
            my $who = $again eq $other ? $theirs : $t;
            $who->get_ok($again)->status_is(200)->content_unlike( qr/SECRETLY TYPED|\Q$CAPACITY\E/, $again eq $other ? q{another admin's page has nothing of it} : 'nor has the page asked for again' );
            is $who->tx->res->dom->at('input[name=name]')->val, $place->name, 'but what is stored';
        }
        is_deeply answers_in('location-details'), $stored, 'in every field';
        is_deeply [ listed(), said_beside() ], [ [], {} ], 'with no error';
        $theirs->post_ok( $address => form => { name => 'x', capacity => '1e2' } )->status_is( 404, q{nor can the other admin send this run's form} );
        ok kept() eq $KEPT, 'nor is it in what is kept of the pages';
    }
};

subtest 'two tabs on one step' => sub {
    sign_in('platform');
    my $address = open_place( make_place() );
    my $tab     = as_sent('location-details');    # of either tab
    $t->post_ok( $address => form => { %$tab, name => "First tab $places" } )->status_is(200);
    is step_of($address), 'select-contact', 'the first tab went on';
    my $data = run_at($address)->data;

    # Its next step takes the location again, so the late one is a correction, and refused as one.
    $t->post_ok( $address => form => { %$tab, name => 'Second tab', capacity => '1e2' } );
    answered_ok( $address, 'the second tab' );
    is_deeply [ step_of($address), run_at($address)->data ], [ 'select-contact', $data ], 'the run is where the first tab left it, with what it sent';

    # Without a note, a field that was not sent has what the location step has for it, not the step the run is at.
    $t->get_ok($address)->status_is(200);
    my $progress = $t->tx->res->dom->at('workflow-progress')->attr('data-current-step');
    my $held     = answers_in('location-details');
    is $held->{name}, "First tab $places", 'the page has what the first tab sent';
    delete $held->{probe_box};    # ticked by the page's default, which is no answer
    $t->post_ok( $address => form => { name => 'Second tab', capacity => '1e2' } );
    answered_ok( $address, 'a part of the form' );
    is_deeply answers_in('location-details'), { %$held, name => 'Second tab', capacity => '1e2' }, 'what was not sent is still there';
    is_deeply texts( $t->tx->res->dom, 'h1' ), ['Edit Location'], 'under the heading of the location step';
    is $t->tx->res->dom->at('workflow-progress')->attr('data-current-step'), $progress, 'which is the step the progress shows';
    isnt $progress, $t->get_ok( $address =~ s/location-details\z/select-contact/r )->tx->res->dom->at('workflow-progress')->attr('data-current-step'), 'and not the one the run is at';
    $t->get_ok($address)->status_is(200);
    $t->post_ok( form_of('location-details') =~ s/location-details\z/select-contact/r => form => { contact_mode => 'existing', contact_id => $user{platform}->id } )->status_is(200);
    ok( Registry::DAO::Location->find( $db, { name => "First tab $places" } ), 'and it is saved' );
    $t->post_ok( $address => form => { %$tab, name => 'Second tab', capacity => '1e2' } )->status_is( 200, 'after the end, too, it is no error' )->content_unlike(qr/Second tab/);

    # A step that only keeps its answers is answered again, or refuses, with what was typed.
    make_workflow( 'tabbed', { two => 'agree', three => 'more' } );    # the last one is answered too
    use_theme( forms_theme( 'tabbed', ['first'] ) );
    $address = at_two('tabbed');
    $tab     = as_sent('two');
    $t->post_ok( $address => form => { %$tab, word => 'First' } )->status_is(200);
    for my $headers ( {}, \%HTMX ) {
        delete $tab->{agree};
        $t->post_ok( $address => $headers => form => { %$tab, word => 'Second' } )->status_is(200);
        is $t->tx->req->url->path, $address, 'a late form that lacks an answer is shown again';
        is_deeply [ step_of($address), run_at($address)->data->{word}, listed() ], [ 'three', 'First', ['Field is required'] ], 'says so, and changes nothing';
    }
    $t->post_ok( $address => form => { %$tab, word => 'Second', agree => 1 } )->status_is(200);
    is $t->tx->req->url->path, $address =~ s/two\z/three/r, 'a whole one goes on to the next step';
    is_deeply [ step_of($address), run_at($address)->data->{word} ], [ 'three', 'Second' ], 'and is what the run has';
    use_theme($PROBE);
};

subtest 'a refusal shows nothing to someone signed out' => sub {
    my $place = make_place( name => 'HELD PLACE' );
    my $type  = Registry::DAO::ProgramType->create( $db, { name => 'HELD TYPE', config => {} } );

    # A page in Markdown, and one that is still an .ep file: its step, how it is opened, and what is typed.
    my @pages = (
        [ 'location-details', sub { open_place($place) }, 'capacity' ],
        [ 'type-details',     sub { open_type($type) },   'default_capacity' ],
    );

    # What is looked for has letters that no random token of a page has, as those are hex.
    my %gone  = (
        'signed out in another tab' => sub { $t->ua->post( '/auth/logout' => form => { csrf_token => $t->tx->res->dom->at('input[name=csrf_token]')->val } ) },
        'no longer an admin'        => sub { $db->query( 'DELETE FROM registry.tenant_users WHERE user_id = ?', $user{second}->id ) },
    );
    for my $what ( sort keys %gone ) {
        my @answers;
        for my $page (@pages) {
            my ( $step, $open, $field ) = @$page;
            join_tenant( $dao, $user{second}, 'admin' ) if !$db->query( 'SELECT 1 FROM registry.tenant_users WHERE user_id = ?', $user{second}->id )->rows;
            sign_in('second');
            my $address = $open->();
            my $sent    = as_sent($step);
            is exists $sent->{_page_note}, $step eq 'location-details', "$what: the form of $step " . ( $step eq 'location-details' ? 'has a note' : 'has none' );
            my $token   = $t->tx->res->dom->at('input[name=csrf_token]')->val;
            $gone{$what}->();
            $t->ua->max_redirects(0);
            my @tries;
            for my $headers ( {}, \%HTMX ) {

                # With the form's own token, and with one of the session there is now.
                for my $with ( $token, undef ) {
                    $t->get_ok('/user-creation') if !$with;
                    $t->post_ok( $address => $headers => form => { %$sent, $field => 'TYPED SEATS', $with ? ( csrf_token => $with ) : () } );
                    my $res = $t->tx->res;
                    push @tries, my $try = [ $res->code, $res->headers->location, $res->dom->find('main, h1')->map('all_text')->join('|') . '' ];
                    like $try->[0], qr/\A(?:302|403)\z/, "$what: not answered with a page";
                    $t->content_unlike( qr/HELD PLACE|HELD TYPE|TYPED SEATS|$step|_page_note|\Q$CAPACITY\E|\Q$EP_REFUSAL\E/, "$what: nothing of the form or of what is stored" );
                }
            }
            $t->ua->max_redirects(5);
            push @answers, \@tries;
        }
        is_deeply $answers[0], $answers[1], "$what: the answer is the one an .ep page gives";
    }
};

subtest 'a very long answer' => sub {
    sign_in('platform');
    my $address = open_place( make_place() );
    my $sent    = as_sent('location-details');
    for my $piece ( 'a', '"', '<form>' ) {
        my $street = $piece x ( 1_000_000 / length $piece );
        my $time   = least_cpu_time( 4, sub { $t->post_ok( $address => form => { %$sent, street_address => $street, capacity => '1e2' } ) } );

        # It takes 0.9 at most on the machine the limits were set on. A time that grows with the square of the length is far beyond 4.
        cmp_ok $time, '<', 4, "answered in under 4 CPU seconds (a million of $piece)";
        answered_ok( $address, $piece );
        ok $t->tx->res->dom->at('input[name=street_address]')->val eq $street, 'with all of it';
    }
};

# From here on, a page of the location step leaves something out, and its form is sent and saved.
my $DETAILS   = 'location-management/location-details';
my $WITH_CITY = Mojo::File->new("t/fixtures/themes/1/pages/$DETAILS.md")->slurp('UTF-8');
my $NO_CITY   = $WITH_CITY =~ s/^text-input city .*\n//mr;

# While this is set, the contract below gives no answers: 'dies', or gives them for a form it does not have.
our $UNREADABLE;

# The test theme's location page with this text, under the contract it has there.
my sub details_theme ($text) {
    my $contract = <<~"PERL";
        do {
            my \$of = Test::Registry::Theme::V1->contracts->{'$DETAILS'};
            +{ %\$of, data => sub {
                die "no answers today\\n" if ( \$main::UNREADABLE // '' ) eq 'dies';
                return { fields => { place => {} } } if \$main::UNREADABLE;
                return \$of->{data}->(\@_);
            } };
        }
        PERL
    return Registry::Theme->version( 1, make_theme( { "pages/$DETAILS.md" => $text }, contracts => "{ '$DETAILS' => $contract }" ) );
}
my $with_city = details_theme($WITH_CITY);
my $no_city   = details_theme($NO_CITY);

my %ADDRESS = ( street_address => '1 Quay', unit => '4B', city => 'Tampa', state => 'FL', postal_code => '33601', country => 'US' );
my sub without (@parts) {
    my %address = %ADDRESS;
    delete @address{@parts};
    return \%address;
}
my sub stored_address ($place) { return Registry::DAO::Location->find( $db, { id => $place->id } )->address_info }

# Answers the contact step, after which the location is saved.
my sub choose_contact ($address) {
    $t->post_ok( $address =~ s/location-details\z/select-contact/r => form => { contact_mode => 'existing', contact_id => $user{platform}->id } )->status_is(200);
    is step_of($address), 'complete', 'the location is saved';
}

# Sends the details, which are accepted, and goes on to the end.
my sub save ( $address, $sent ) {
    $t->post_ok( $address => form => $sent )->status_is(200);
    is step_of($address), 'select-contact', 'the details are accepted';
    choose_contact($address);
}

subtest 'a field the page leaves out is kept' => sub {
    sign_in('platform');
    use_theme($no_city);
    my $place   = make_place( address_info => {%ADDRESS} );
    my $address = open_place($place);
    my $sent    = as_sent('location-details');
    is_deeply [ sort grep { $_ ne '_page_note' } keys %$sent ], [qw( capacity name postal_code probe_box state street_address time_zone )], 'the page has no city, country or unit';
    save( $address, { %$sent, state => 'GA' } );
    is_deeply stored_address($place), { %ADDRESS, state => 'GA' }, 'all three are stored still, beside what was changed';

    # From the contact step the details can be sent again, and that step knows nothing of a city.
    for my $headers ( {}, \%HTMX ) {
        $place   = make_place( address_info => {%ADDRESS} );
        $address = open_place($place);
        $t->post_ok( $address => $headers => form => as_sent('location-details') )->status_is(200);
        $t->get_ok($address)->status_is(200);
        $t->post_ok( $address => $headers => form => { as_sent('location-details')->%*, state => 'GA' } )->status_is(200);
        is_deeply run_at($address)->data->{location_pending}{address_info}, { %ADDRESS, state => 'GA' }, 'sent again from the contact step: kept too';
        choose_contact($address);
        is_deeply stored_address($place), { %ADDRESS, state => 'GA' }, 'and stored';
    }

    use_theme($with_city);
    $place   = make_place( address_info => {%ADDRESS} );
    $address = open_place($place);
    $sent    = as_sent('location-details');
    is $sent->{city}, 'Tampa', 'the other page shows the city';
    save( $address, { %$sent, city => '' } );
    is_deeply stored_address($place), without('city'), 'sent empty, it is cleared, and the country and the unit are kept';
    use_theme($PROBE);
};

subtest 'only a note of this form fills anything in' => sub {
    sign_in('platform');
    use_theme($no_city);
    my $place = make_place( address_info => {%ADDRESS} );
    open_place($place);
    my $of_another_run = as_sent('location-details')->{_page_note};
    my $secret         = $app->secrets->[0];
    my %case           = (
        'no note'                => sub ($note) { return },
        'a note of another run'  => sub ($note) { return $of_another_run },
        'a note of another page' => sub ($note) { return Registry::FormNote->seal( $secret, { Registry::FormNote->open( $secret, $note )->%*, page => 'probe/plain' } ) },
        'a note of another form' => sub ($note) { return Registry::FormNote->seal( $secret, { Registry::FormNote->open( $secret, $note )->%*, form => 'place' } ) },
        'a changed note'         => sub ($note) { return $note =~ s/(.)\z/$1 eq 'a' ? 'b' : 'a'/er },
    );
    for my $what ( sort keys %case ) {
        $place->update( $db, { address_info => {%ADDRESS} } );
        my $address = open_place($place);
        my $sent    = as_sent('location-details');
        my @note    = $case{$what}->( delete $sent->{_page_note} );
        save( $address, { %$sent, map { ( _page_note => $_ ) } @note } );
        is_deeply stored_address($place), without(qw( city country unit )), "$what: accepted, and what was not sent is lost";
    }
    use_theme($PROBE);
};

subtest 'the note decides, not the page' => sub {
    sign_in('platform');
    my $place = make_place( address_info => {%ADDRESS} );
    use_theme($no_city);
    my $address = open_place($place);
    my $sent    = as_sent('location-details');
    use_theme($with_city);
    save( $address, $sent );
    is_deeply stored_address($place), \%ADDRESS, 'a city that the form did not show is kept, though the page shows it now';

    for my $case ( [ 'left blank' => ( city => '' ) ], ['not sent at all'] ) {
        my ( $what, @city ) = @$case;
        $place->update( $db, { address_info => {%ADDRESS} } );
        use_theme($with_city);
        $address = open_place($place);
        $sent    = as_sent('location-details');
        delete $sent->{city};
        use_theme($no_city);
        save( $address, { %$sent, @city } );
        is_deeply stored_address($place), without('city'), "one that it showed, $what, is cleared, though the page has none now";
    }
    use_theme($PROBE);
};

subtest 'what was sent wins' => sub {
    sign_in('platform');
    use_theme($no_city);
    my $place = make_place( address_info => {%ADDRESS} );
    for my $case ( [ 'another city' => { city => 'Ocala' }, { %ADDRESS, city => 'Ocala' } ], [ 'an empty one' => { city => '' }, without('city') ], [ 'one in brackets' => { 'city[a]' => 'Ocala' }, without('city') ] ) {
        my ( $what, $sent, $expected ) = @$case;
        $place->update( $db, { address_info => {%ADDRESS} } );
        my $address = open_place($place);
        save( $address, { as_sent('location-details')->%*, %$sent } );
        is_deeply stored_address($place), $expected, "$what, which the page does not show, is used as sent";
    }

    use_theme( details_theme( $NO_CITY =~ s/^(text-input state .*)$/$1 default=GA/mr ) );
    $t->post_ok( '/location-management' => form => { action => 'new' } )->status_is(200);
    my $address = form_of('location-details');
    my $name    = 'New ' . ++$places;
    save( $address, { as_sent('location-details')->%*, name => $name, time_zone => 'America/Chicago' } );
    is_deeply( Registry::DAO::Location->find( $db, { name => $name } )->address_info, { state => 'GA' }, q{a new location has the page's default, and nothing is filled in} );

    # A step that says back all it is sent shows what was filled in.
    make_workflow('echoed');
    my @fields = qw( word zero none blank gone one several nothing hash yes );
    use_theme( theme_of( { map { ( "echoed/$_" => {
        text     => "# Page\n\n``` form made \"Send\"\ntext-input word \"Word\" required=yes\n```\n",
        contract => 'forms => { made => { fields => { ' . join( ', ', map { "$_ => {" . ( $_ eq 'word' ? 'required => 1' : '' ) . '}' } @fields ) . ' } } }, data => sub { return { fields => { made => '
            . q[{ word => 'now', zero => 0, none => undef, blank => '', one => ['a'], several => [ 'a', '', 'b' ], nothing => [], hash => { '!=' => 'x' }, yes => Mojo::JSON->true } } } }],
    } ) } qw( one two three ) } ) );
    $address = at_two('echoed');
    $t->post_ok( $address => form => { as_sent('two')->%*, word => 'typed' } )->status_is(200);
    is step_of($address), 'three', 'accepted';
    my $data = run_at($address)->data;
    is_deeply { map { $_ => $data->{$_} } grep { exists $data->{$_} } @fields }, { word => 'typed', zero => '0', one => 'a', several => [qw( a b )], yes => '1' },
        '0 is a value, and undef, a blank and a hash are none; each is as a form sends it';

    # As when the page had no such field yet, and nobody was asked for it.
    $address = at_two('echoed');
    my $secret = $app->secrets->[0];
    my $note   = Registry::FormNote->open( $secret, as_sent('two')->{_page_note} );
    $t->post_ok( $address => form => { _page_note => Registry::FormNote->seal( $secret, { %$note, fields => [] } ) } )->status_is(200);
    $data = run_at($address)->data;
    is_deeply [ $data->{zero}, exists $data->{word} ], [ '0', !!0 ], 'a required field that was not sent is for the step to refuse';
    use_theme($PROBE);
};

subtest 'a refusal does not count it as typed' => sub {
    my $refused;
    $app->hook( before_render => sub ( $c, $args ) { $refused = $args->{refused} // $refused } );
    sign_in('platform');
    for my $again ( 0, 1 ) {
        my $what  = $again ? 'sent again from the contact step' : 'at its step';
        my $place = make_place( address_info => {%ADDRESS} );
        use_theme($no_city);
        my $address = open_place($place);
        my $sent    = as_sent('location-details');
        $t->post_ok( $address => form => $sent )->status_is(200) if $again;
        $sent->{name} = '';
        use_theme($with_city);
        $t->post_ok( $address => form => $sent );
        answered_ok( $address, $what );
        is_deeply listed(), ['Location name is required'], "$what: refused";
        is answers_in('location-details')->{city}, 'Tampa', "$what: the answer shows the stored city";
        delete $sent->@{qw( csrf_token _page_note )};    # the first is the test client's own
        is_deeply $refused->{typed}, $sent, "$what: which is not among what was typed";
    }
    use_theme($PROBE);
};

subtest 'what is filled in is what is stored now' => sub {
    sign_in('platform');
    use_theme($no_city);
    for my $case ( [ changed => { %ADDRESS, city => 'Ocala' } ], [ cleared => without('city') ] ) {
        my ( $what, $theirs ) = @$case;
        my $place   = make_place( address_info => {%ADDRESS} );
        my $address = open_place($place);
        my $sent    = as_sent('location-details');
        $place->update( $db, { address_info => {%$theirs} } );
        save( $address, $sent );
        is_deeply stored_address($place), $theirs, "a city that was $what since stays so";
    }
    use_theme($PROBE);
};

subtest 'kept after a refusal too' => sub {
    sign_in('platform');
    use_theme($no_city);
    for my $again ( 0, 1 ) {
        my $what    = $again ? 'sent again from the contact step' : 'at its step';
        my $place   = make_place( address_info => {%ADDRESS} );
        my $address = open_place($place);
        my $sent    = as_sent('location-details');
        $t->post_ok( $address => form => $sent )->status_is(200) if $again;
        $t->post_ok( $address => form => { %$sent, capacity => '1e2' } );
        answered_ok( $address, $what );
        is_deeply listed(), [$CAPACITY], "$what: refused";
        save( $address, { as_sent('location-details')->%*, capacity => 100 } );
        is_deeply stored_address($place), \%ADDRESS, "$what: corrected, it keeps the city, the country and the unit";
        is( Registry::DAO::Location->find( $db, { id => $place->id } )->capacity, 100, "$what: with what was corrected" );
    }
    use_theme($PROBE);
};

subtest 'a look-up that fails saves nothing' => sub {
    sign_in('platform');
    use_theme($no_city);
    for my $fault (qw( dies misnames )) {
        for my $again ( 0, 1 ) {
            my $what    = "$fault, " . ( $again ? 'sent again from the contact step' : 'at its step' );
            my $place   = make_place( address_info => {%ADDRESS} );
            my $address = open_place($place);
            my $sent    = as_sent('location-details');
            $t->post_ok( $address => form => $sent )->status_is(200) if $again;
            my ( $step, $data ) = ( step_of($address), run_at($address)->data );
            my $logged = errors_logged( sub {
                local $UNREADABLE = $fault;
                $t->post_ok( $address => form => { %$sent, name => "Lost $places" } )->status_is( 500, "$what: an error" );
            } );
            like $logged, qr/page \Q$DETAILS\E: /, "$what: the log names the page";
            is_deeply [ step_of($address), run_at($address)->data ], [ $step, $data ], "$what: the step did not run";
            is_deeply stored_address($place), \%ADDRESS, "$what: the stored location is unchanged";
            save( $address, $sent );
            is_deeply stored_address($place), \%ADDRESS, "$what: sent once more, all of it is kept";
        }
    }
    use_theme($PROBE);
};

subtest q{what is filled in is this run's own} => sub {
    use_theme($no_city);

    # Two tenants with a location of the same id, and a second one that a form may name.
    my $ours    = make_place( address_info => {%ADDRESS} );
    my $other   = make_place( address_info => { %ADDRESS, city => 'Ocala', country => 'CA' } );
    my $north   = Registry::DAO->new( url => $test_db->uri, schema => 'northpages' );
    my %of_them = ( %ADDRESS, city => 'Miami', unit => '9', country => 'MX' );
    my $theirs  = Registry::DAO::Location->create( $north->db, { id => $ours->id, name => 'Theirs', time_zone => 'America/Chicago', address_info => {%of_them} } );
    is $theirs->id, $ours->id, 'two locations of one id';
    as_platform_copy( $north, Registry::DAO::Workflow->from_yaml( $north, Mojo::File->new('workflows/location-management.yaml')->slurp ) );

    sign_in('platform');
    my $address = open_place($ours);
    my $sent    = as_sent('location-details');
    save( $address, { %$sent, id => $other->id, editing_location_id => $other->id, run => 'x', location_pending => 'x' } );
    is_deeply stored_address($ours), \%ADDRESS, 'the location that this run edits, whatever the form names';

    # A redirect is not followed, because the next request would go to the platform's own host.
    sign_in('admin');
    $t->ua->max_redirects(0);
    $t->post_ok( '/location-management' => $HOST{northpages} => form => { action => 'edit', id => $theirs->id } )->status_is(302);
    $address = Mojo::URL->new( $t->tx->res->headers->location )->path->to_string;
    $t->get_ok( $address => $HOST{northpages} )->status_is(200);
    my $form = as_sent('location-details');
    is $form->{name}, 'Theirs', q{the other tenant's page};
    $t->post_ok( $address => $HOST{northpages} => form => $form )->status_is(302);
    $t->ua->max_redirects(5);
    my ($id) = $address =~ m{/([-0-9a-f]{36})/};
    is_deeply $north->find( WorkflowRun => { id => $id } )->data->{location_pending}{address_info}, \%of_them, q{has the other tenant's location};
    is_deeply stored_address($ours), \%ADDRESS, 'and ours is as it was';
    use_theme($PROBE);
};

subtest 'what is filled in cannot speak for a step' => sub {
    make_workflow('quiet');
    my @names = qw( redirect stay next_step errors field_errors template_data user user_id tenant stripe_account_id owed_payment );
    use_theme( theme_of( { map { ( "quiet/$_" => {
        text     => "# Page\n\n``` form made \"Send\"\ntext-input word \"Word\"\n```\n",
        contract => 'forms => { made => { fields => { word => {}, more => {}, ' . join( ', ', map {"$_ => {}"} @names ) . ' } } }, data => sub { return { fields => { made => { more => 1, '
            . join( ', ', map {"$_ => 'https://evil.example/'"} @names ) . ' } } } }',
    } ) } qw( one two three ) } ) );
    my $address = at_two('quiet');
    $t->post_ok( $address => form => { as_sent('two')->%*, word => 'typed' } )->status_is(200);
    is $t->tx->req->url->path, $address =~ s/two\z/three/r, 'the run goes on';
    my $data = run_at($address)->data;
    is_deeply { map { $_ => $data->{$_} } grep { exists $data->{$_} } qw( word more ), @names }, { word => 'typed', more => '1' }, 'with only what a form may say';

    # Signup's profile step keeps all that it is sent, and its review step lets the profile be sent again.
    $t->reset_session;
    use_theme( theme_of( { 'tenant-signup/profile' => {
        text     => "# Page\n\n``` form made \"Send\"\ntext-input name \"Name\"\n```\n",
        contract => 'forms => { made => { fields => { name => {}, more => {}, user_id => {}, redirect => {} } } }, '
            . q[data => sub { return { fields => { made => { more => 1, user_id => 'someone', redirect => 'https://evil.example/' } } } }],
    } } ) );
    $t->post_ok('/tenant-signup')->status_is(200);
    $address = form_of('profile');
    my %profile = ( subdomain => 'filled-in', billing_email => 'a@example.test' );
    $t->post_ok( $address => form => { as_sent('profile')->%*, %profile, name => 'First' } )->status_is(200);
    $t->post_ok( $address =~ s/profile\z/users/r => form => { admin_name => 'Ada', admin_email => 'ada@example.test', admin_username => 'ada_filled', admin_user_type => 'admin' } )->status_is(200);
    is step_of($address), 'review', 'signup is at its review';
    run_at($address)->update_data( $db, { more => 'before' } );
    $t->get_ok($address)->status_is(200);
    $t->post_ok( $address => form => { as_sent('profile')->%*, %profile, name => 'Second' } )->status_is(200);
    $data = run_at($address)->data;
    is_deeply { map { $_ => $data->{$_} } grep { exists $data->{$_} } qw( name more user_id redirect ) }, { name => 'Second', more => '1' }, 'nor when a step is sent again';
    use_theme($PROBE);
};

done_testing;
