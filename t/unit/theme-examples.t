#!/usr/bin/env perl
# ABOUTME: The invented content that stands in for a person: which pages and platform web components need it, and what it shows.
# ABOUTME: Goes through the newest version by its own lists, so a page that is converted later is held to it too.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use List::Util qw(uniq);
use Mojo::Util qw(trim);
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::PageFormat;
use Registry::Theme;
use Registry::Theme::Help;
use Test::Registry::DB;
use Test::Registry::Helpers qw(import_all_workflows);
use Test::Registry::MadeTheme qw( component_class make_theme );
use Test::Registry::Mojo;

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

# One tenant in the real application, with someone of each role.
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my @ROLES  = @Registry::DAO::User::USER_TYPES;
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'North Clay', slug => 'northclay', users => [] } );
my %user;
for my $role (@ROLES) {
    $user{$role} = Registry::DAO::User->create( $db, { username => "te_$role", name => "\u$role Person", email => "$role\@examples.test", user_type => 'parent' } );
    $tenant->add_user( $db, $user{$role}, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'northclay', $user{$role}->id );
}

my $t   = Test::Registry::Mojo->new('Registry');
my $app = $t->app;
$t->ua->on( start => sub ( $, $tx ) { $tx->req->headers->host('northclay.localhost') } );

# What the page at /example-probe/<its name> is shown with: its stash, and what is planted in what page_for gives.
my ( %stash, %planted );
{
    my $routes = $app->routes;
    my $before = $routes->children->@*;
    $routes->get('/sign-in-probe/:id')->to( cb => sub ($c) {
        $c->session( user_id => $c->stash('id') );
        $c->render( text => 'signed in' );
    } );
    $routes->any( [ 'GET', 'POST' ] => '/example-probe/*name' )->to( cb => sub ($c) {
        my $name = $c->stash('name');
        $c->stash->{'registry.pages'}{$name} = { $c->page_for($name)->%*, %planted } if %planted;
        my @page = ( handler => 'page', template => $name, action => '/sent', %stash );
        return $c->render(@page) if !$c->param('death');
        $c->render( text => eval { $c->render_to_string(@page); 1 } ? 'It is shown' : $@ );
    } );
    unshift $routes->children->@*, splice $routes->children->@*, $before;    # ahead of the /:workflow catch-alls
}

my sub sign_in ($role) {
    $t->reset_session;
    $t->get_ok( '/sign-in-probe/' . $user{$role}->id )->status_is(200) if $role ne 'visitor';
}

# What an admin may write in the page, without its layout.
my sub body_of ($name) { return $t->get_ok("/example-probe/$name")->status_is(200)->tx->res->dom->at('.page-content, .landing-page') }

subtest 'the examples of the shipped theme can be shown' => sub {
    my $theme = Registry::Theme->version( Registry::Theme->newest );
    $app->plugin( 'Registry::Plugin::Pages' => { theme => $theme } );

    # What a step of a real family prepared, which no example reads.
    %stash   = ( step_data => { editing => 1, name => 'REAL HALL', time_zones => ['REAL/Zone'] } );
    %planted = ( is_example => 1 );

    my sub example_ok ( $name, $what ) {
        my $body = body_of($name) // return fail "$what has a page";
        unlike $body, qr/Loading/, "$what: nothing is still to be loaded";
        is $body->find('[hx-trigger*="load"], [data-home-panel][hx-get]')->size, 0, '... nor asked for by itself';
        unlike $body, qr/REAL/, '... and nothing the step prepared is there';
        return $body;
    }

    for my $name ( $theme->page_names->@* ) {
        for my $role ( 'visitor', @ROLES ) {
            sign_in($role);
            example_ok( $name, "$name as $role" );
        }
    }

    # Each component in a page of its own, with the block that the help of a page gives for it.
    my %block = map { $_->{name} => $_->{example} } map { Registry::Theme::Help->of( $theme, $_ )->{components}->@* } $theme->page_names->@*;
    my @names = map { $_->new->name } ( $theme->namespace . '::V' . $theme->number )->components;
    is_deeply [ sort keys %block ], [ sort @names ], 'every component can be used in some page, so each is tried';
    for my $name ( sort keys %block ) {
        my $roles = $theme->component($name)->roles;
        %planted = ( is_example => 1, document => Registry::PageFormat->parse("# Made\n\n$block{$name}\n"),
            contract => { title => 'Made', layout => 'app', frame => 'contained' } );
        for my $role ( ref $roles ? @$roles : ( 'visitor', @ROLES ) ) {
            sign_in($role);
            my $body = example_ok( $theme->page_names->[0], "$name as $role" ) || next;
            like trim( ( $body->at($name) // $body->new('') )->all_text ), qr/\S/, "$name as $role shows something";
        }
    }

    %planted = ( is_example => 1 );
    for my $case ( [ parent => 5 ], [ student => 2 ] ) {
        my ( $role, $panels ) = @$case;
        sign_in($role);
        my $lines = body_of('tenant-storefront/program-listing')->find('[data-home-panel]')->map( sub { $_->find('li')->map('text')->to_array } );
        is $lines->size, $panels, "the panels of a $role";
        is scalar( grep { @$_ >= 2 && @$_ <= 3 } @$lines ), $panels, 'each has two or three lines';
        is_deeply [ grep { !/\ASample / } map {@$_} @$lines ], [], 'and each line says that it is a sample';
        is_deeply [ grep {/pottery|clay/i} map {@$_} @$lines ], [], 'and none names a subject that a tenant here may really teach';
    }

    # The example of the location form holds what its step prepares, by the same names.
    my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'location-management' } );
    my ($step)   = Registry::DAO::WorkflowStep->find( $db, { workflow_id => $workflow->id, slug => 'location-details' } );
    my $prepared = $step->prepare_template_data( $db, $workflow->new_run($db) );
    my $example  = $theme->contract('location-management/location-details')->{example}->($db);
    is_deeply [ sort keys %$example ], [ sort keys %$prepared ], 'the example of a location has the names that its step gives';
    is_deeply $example->{time_zones}, $prepared->{time_zones}, 'and the real time zones';
    sign_in('admin');
    my $body = body_of('location-management/location-details');
    is $body->at('[name=name]')->val, 'Sample Hall', 'the form is filled in with it';
    is $body->at('[name=time_zone] [selected]')->text, 'America/New_York', 'and its time zone is one of the list';
};

# Each says which of the two was asked, and what it was given.
subtest 'only a page marked as an example shows one' => sub {
    my %asked;
    no warnings 'once';
    local *MadeForTest::Asked::note = sub ($what) { $asked{$what}++; return };
    my sub component ( $name, $roles, @gives ) {
        return component_class( "MadeForTest::Asked::\u$name", name => "'made-$name'", roles => $roles,
            map { $_ => "do { MadeForTest::Asked::note('$name $_'); +{ word => '$name-$_' } }" } @gives );
    }
    $app->plugin( 'Registry::Plugin::Pages' => { theme => Registry::Theme->version( 1, make_theme(
        {   'pages/made/page.md' => "# Made\n\n{{made.word}}\n\n``` made-admins\n```\n\n``` made-all\n```\n",
            'pages/made/bare.md' => "# Made\n\n``` made-seen\n```\n",
            ( map { ( "components/made-$_.html.ep" => '<b><%= $word %></b>' ) } qw( admins all seen ) ),
        },
        components => 'qw( MadeForTest::Asked::Admins MadeForTest::Asked::All MadeForTest::Asked::Seen )',
        general    => 'qw( made-admins made-all made-seen )',
        besides    => component( 'admins', q{['admin']}, qw(data example) ) . component( 'all', q{'everyone'}, 'data' )
            . component_class( 'MadeForTest::Asked::Seen', name => q{'made-seen'}, data => q[{ word => join ' ', 'seen', %{ $_[2]{step_data} } }] ),
        contracts  => q[{
            'made/page' => {
                title => 'Made', layout => 'app', values => ['made.word'],
                data    => sub ($step_data) { return { values => { 'made.word' => 'word-' . ( $step_data->{word} // 'none' ) } } },
                example => sub ($db) {
                    MadeForTest::Asked::note('page example');
                    return { word => 'example-of-' . $db->query('SELECT current_schema')->array->[0] };
                },
            },
            'made/bare' => { title => 'Made', layout => 'app' },
        }],
    ) ) } );
    sign_in('admin');
    my sub words_of ( $dom ) { return [ $dom->at('.page-content')->find('p, b')->map('text')->to_array->@* ] }

    my %real = ( words => [qw( word-step admins-data all-data )], asked => { 'admins data' => 1, 'all data' => 1 } );
    %planted = ();
    for my $case (
        [ 'a plain request'        => GET  => '', {} ],
        [ 'the address says it'    => GET  => '?is_example=1', {} ],
        [ 'it is posted'           => POST => '', {}, { is_example => 1 } ],
        [ 'a step prepared it'     => GET  => '', { step_data => { word => 'step', is_example => 1 } } ],
        [ 'the stash has it'       => GET  => '', { is_example => 1 } ],
        ) {
        my ( $what, $method, $query, $more, $form ) = @$case;
        %stash = ( step_data => { word => 'step' }, %$more );
        %asked = ();
        my $ask = $method eq 'GET' ? 'get_ok' : 'post_ok';
        my $dom = $t->$ask( "/example-probe/made/page$query", $form ? ( form => $form ) : () )->status_is(200)->tx->res->dom;
        is_deeply words_of($dom), $real{words}, "$what: the page and its components show their data";
        is_deeply \%asked, $real{asked}, '... and no example was asked for';
    }

    %planted = ( is_example => 1 );
    %stash   = ( step_data => { word => 'step' } );
    %asked   = ();
    is_deeply words_of( $t->get_ok('/example-probe/made/page')->status_is(200)->tx->res->dom ), [qw( word-example-of-northclay admins-example all-data )],
        'a marked page shows them, with the database of the tenant, but one for everyone shows its data';
    is_deeply \%asked, { 'page example' => 1, 'admins example' => 1, 'all data' => 1 }, 'and the data of the others is not asked for';
    is_deeply words_of( $t->get_ok('/example-probe/made/bare')->status_is(200)->tx->res->dom ), ['seen'],
        'where the contract has no example, the components get nothing of what the step prepared';

    # Neither what was refused nor a run is an example's, whoever shows the page.
    $app->plugin( 'Registry::Plugin::Pages' => { theme => Registry::Theme->version( Registry::Theme->newest ) } );
    my $refused = { errors => ['REAL refusal'], field_errors => { name => 'REAL error' }, typed => { name => 'REAL HALL' }, shown => ['name'] };
    my $run     = Registry::DAO::Workflow->find( $db, { slug => 'location-management' } )->new_run($db);
    %stash = ( refused => $refused, errors => ['REAL refusal'], run => $run );
    my $sent = sub ($is_example) {
        %planted = ( is_example => $is_example );
        return body_of('location-management/location-details');
    };
    my $real = $sent->(0);
    is scalar( () = "$real" =~ /REAL/g ), 3, 'a page that is none shows what was refused, why, and what was typed';
    ok $real->at('[name=_page_note]'), 'and holds the note of its run';
    my $example = $sent->(1);
    unlike $example, qr/REAL/, 'an example shows none of it';
    is $example->at('[name=_page_note]'), undef, 'and no note';
    is $example->at('[name=name]')->val, 'Sample Hall', 'but what is invented';
    $app->plugin( 'Registry::Plugin::Pages' => { theme => Registry::Theme->version( 1, make_theme(
        { 'pages/made/page.md' => "``` made-told\n```\n", 'components/made-told.html.ep' => '<b><%= $told %></b>' },
        components => q{'MadeForTest::Asked::Told'},
        general    => q{'made-told'},
        besides    => component_class( 'MadeForTest::Asked::Told', name => q{'made-told'},
            data => q[{ told => join ' ', 'told', ( $_[2]{run} ? 'run' : () ), ( $_[2]{typed} ? 'typed' : () ), %{ $_[2]{errors} } }] ),
        contracts  => q[{ 'made/page' => { title => 'Made', layout => 'app' } }],
    ) ) } );
    $sent = sub ($is_example) {
        %planted = ( is_example => $is_example );
        return $t->get_ok('/example-probe/made/page')->status_is(200)->tx->res->dom->at('b')->text;
    };
    is $sent->(0), 'told run typed name REAL error', 'a component of a page that is none is told of them';
    is $sent->(1), 'told', 'and one of an example is not';
    %stash = ();

    # An example that gives something else is a fault of the theme, and says which.
    $app->plugin( 'Registry::Plugin::Pages' => { theme => Registry::Theme->version( 1, make_theme(
        { 'pages/made/page.md' => "Made\n", 'pages/made/note.md' => "``` made-note\n```\n", 'components/made-note.html.ep' => '' },
        components => q{'MadeForTest::Asked::Wrong'},
        general    => q{'made-note'},
        besides    => component_class( 'MadeForTest::Asked::Wrong', roles => q{['admin']}, example => q{'text'} ),
        contracts  => q[{ 'made/page' => { title => 'Made', layout => 'app', example => sub { return [] } }, 'made/note' => { title => 'Made', layout => 'app' } }],
    ) ) } );
    for my $case ( [ 'made/page' => qr/\Apage made\/page: the contract's example gave no hash/ ], [ 'made/note' => qr/\Apage made\/note: the platform web component made-note: its example is no hash/ ] ) {
        my ( $name, $message ) = @$case;
        like $t->get_ok("/example-probe/$name?death=1")->tx->res->body, $message, "$name dies, and says of what";
    }
};

done_testing;
