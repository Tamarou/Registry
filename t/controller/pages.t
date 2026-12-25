#!/usr/bin/env perl
# ABOUTME: A Markdown page of the theme, shown by the real application: its layout, title, form, errors and components.
# ABOUTME: What a visitor, a tenant's name, a stored row or a step's own data holds changes nothing else on it.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);

use Data::Dumper ();
use Mojo::JSON qw(from_json);
use Object::Pad;
use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows join_tenant );
use Test::Registry::MadeTheme qw( component_class make_theme );
use Test::Registry::Mojo;
use Registry::Controller;
use Registry::DAO::Location;
use Registry::DAO::Template;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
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
    our $STORED;
    method stored  { $self->render( template => $STORED, action => '/sent' ) }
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
    $routes->get('/sign-in-probe/:id')->to( cb => sub ($c) {
        $c->session( user_id => $c->stash('id') );
        $c->render( text => 'signed in' );
    } );
    $routes->get('/stored-probe')->to( namespace => 'Test::PageProbe', controller => 'probe', action => 'stored' );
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

# What the application logs as an error while $code runs, which is then not on stderr.
my sub errors_logged ($code) {
    my @logged;
    my $log = $app->log;
    my @subscribers = $log->subscribers('message')->@*;
    local $ENV{LOG_LEVEL} = 'error';    # which the log of each request reads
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
    shown_ok('at the start of its workflow');

    $t->post_ok( $address => form => { name => 'Pier', time_zone => 'America/Chicago' } )->status_is(200);
    form_of('select-contact');

    $t->get_ok('/user-creation')->status_is(200)->element_exists( '.workflow-start', 'a name with no page shows its .ep file' );
};

subtest 'a stored row is not shown' => sub {
    my $content = "<%= die 'ran' %>\n% die 'ran';\nSTORED\n";
    my %row;
    for my $name (qw( location-management/location-details probe/plain probe-note components/probe-note made/other )) {
        my %of = ( content => $name eq 'made/other' ? 'STORED' : $content );

        # A migration stores the first.
        $dao->create( Template => { name => $name, slug => $name =~ s/\W/-/gr, %of } ) if !$dao->find( Template => { name => $name } );
        $db->update( 'templates', \%of, { name => $name } );
        $row{$name} = $dao->find( Template => { name => $name } );
    }
    $app->renderer->warmup;
    $t->get_ok('/ep-probe/made/other')->status_is(200)->content_like( qr/STORED/, 'a row of a name with no page is shown, so rows are found here' );

    sign_in('platform');
    $t->get_ok('/location-management')->status_is(200);
    $t->post_ok( form_of('list-or-create') => form => { action => 'new' } )->status_is(200)->text_is( h1 => 'New Location', 'the page of a workflow' );
    is page_ok('probe/full')->at('probe-note h2')->text, 'A note for you', 'a component';

    $Test::PageProbe::Probe::STORED = $row{'probe/plain'};
    $t->get_ok('/stored-probe')->status_is(200)->text_is( h1 => "Good morning from $PLATFORM", 'a stored template handed to render' )->content_unlike(qr/STORED/);
    $Test::PageProbe::Probe::STORED = $row{'made/other'};
    $t->get_ok('/stored-probe')->status_is(200)->content_like( qr/STORED/, 'one whose name has no page is still shown' );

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
    method options  { return { says => {} } }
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
        query => { a => '2', b => '<b>', 'c[x]' => '1', d => '' }, errors => {}, typed => undef, db => 'Mojo::Pg::Database',
        keys => [ sort qw( tenant person roles run step_data action query number heading_level errors typed ) ] );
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
    is $dom->at('main shows-all ~ script')->attr('src'), $app->static_url . '/js/components/nav-sheet.js', 'after the page';
    %stash = ();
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

# A workflow whose steps say back whatever they are sent, as a step that stores a record's fields does.
my $steered = Registry::DAO::Workflow->create( $db, { name => 'Steered', slug => 'steered', description => 'Repeats', first_step => 'one', public => 1 } );
$steered->add_step( $db, { slug => $_, description => $_, class => 'Registry::DAO::WorkflowStep' } ) for qw( one two three );
my %STEERED = ( map {
    ( "steered/$_" => {
        text     => "# Page \u$_\n\n{{made.word}}\n\n``` form made \"Send\"\ntext-input word \"Word\"\nselect-multi words [A B] label=\"Words\"\n```\n",
        contract => q{values => ['made.word'], forms => { made => { fields => { word => {}, words => {} } } },
            data => sub { my $has = $_[0]; return { values => { 'made.word' => $has->{word} // 'nothing' }, fields => { made => { %$has{ grep { exists $has->{$_} } qw(word words) } } } } }},
    } )
} qw( one two three ) );

subtest 'the step cannot steer the page' => sub {
    use_theme( theme_of( \%STEERED ) );
    sign_in('visitor');
    my %own = ( title => 'Mine', title_html => 'Mine', description => 'Mine', status => 503, action => '/elsewhere', layout => 'app', extends => 'layouts/app',
        handler => 'ep', template => 'exception', format => 'txt', inline => 'Mine', text => 'Mine', json => 'Mine', data => 'Mine', step_data => 'Mine', step => 'Mine', word => 'Kept' );

    my sub shown_ok ( $what, $step, $word = 'Kept' ) {
        $t->status_is( 200, "$what: 200" )->content_unlike( qr/Mine|elsewhere/, "$what: nothing of the step's" );
        my $dom = $t->tx->res->dom;
        is_deeply texts( $dom, 'h1' ), ["Page \u$step"], "$what: its own title";
        like $dom->at('form')->attr('action'), qr{\A/steered/[-0-9a-f]{36}/$step\z}, "$what: its form is sent to the step";
        is $dom->at('input[name=word]')->val, $word, "$what: with the step's answer";
        is $dom->find('.errors')->size, 0, "$what: no error is listed";
        return $dom;
    }
    my sub whole_ok (@what) {
        my ( $what, $step ) = @what;
        my $dom = shown_ok(@what);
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
    $t->post_ok( "/steered/$id/two" => form => { stay => 1, ( map { ( "template_data[$_]" => $own{$_} ) } keys %own ), 'template_data[word]' => 'Merged' } );
    whole_ok( 'after stay', 'two', 'Merged' );

    my %htmx = ( 'HX-Request' => 'true' );
    $t->post_ok( "/steered/$id/two" => \%htmx => form => { errors => 'Mine' } );
    shown_ok( 'after a refusal over HTMX', 'two' );
    $run->update_data( $db, { errors => undef } );    # which the step would give back, as a refusal
    $t->post_ok( "/steered/$id/two" => \%htmx => form => {%own} );
    shown_ok( 'the next step over HTMX', 'three' );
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

done_testing;
