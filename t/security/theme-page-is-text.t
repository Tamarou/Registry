#!/usr/bin/env perl
# ABOUTME: What a tenant stores as its own page is only ever text: no Perl in it runs, and no HTML or script in it reaches a browser.
# ABOUTME: And only the page editor's step may store one.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Mojo::File qw( path tempdir );
use Mojo::Util qw(html_unescape);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw(import_all_workflows);
use Test::Registry::MadeTheme qw( component_class make_theme );
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw(accept_solo);
use Registry::DAO::Tenant;
use Registry::DAO::ThemeSettings;
use Registry::DAO::User;
use Registry::Theme;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Clayhouse', slug => 'clayhouse', users => [] } );
accept_solo( $db, $tenant );    # which lets it run the workflow
my $in_tenant = $dao->connect_schema('clayhouse')->db;
Registry::DAO::ThemeSettings->save( $in_tenant, { version => 1, is_own => 1 } );
my $admin     = Registry::DAO::User->create( $db, { username => 'admin', name => 'Admin Person', email => 'admin@text.test', user_type => 'parent' } );
$tenant->add_user( $db, $admin, 0, 'admin' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'clayhouse', $admin->id );

my $t   = Test::Registry::Mojo->new('Registry');
my $app = $t->app;
$t->ua->max_redirects(5);
$t->ua->on( start => sub ( $, $tx ) { $tx->req->headers->host('clayhouse.localhost') } );
{
    my $routes = $app->routes;
    my $before = $routes->children->@*;
    $routes->get('/page-probe/*name')->to( cb => sub ($c) { $c->render( handler => 'page', template => $c->stash('name'), action => '/sent' ) } );
    $routes->get('/sign-in-probe')->to( cb => sub ($c) {
        $c->session( user_id => $admin->id );
        $c->render( text => 'signed in' );
    } );

    # Ahead of the /:workflow catch-alls.
    unshift $routes->children->@*, splice $routes->children->@*, $before;
}

# A made page with a form and a component that shows its option.
my %PLACE = make_theme(
    { 'pages/made/page.md' => "SHIPPED WORDS\n", 'components/made-note.html.ep' => "<b><%= \$options->{says} %></b>\n" },
    contracts  => q[{ 'made/page' => { title => 'Made', layout => 'app', forms => { made => { fields => { word => {}, size => {} } } } } }],
    components => q['MadeForTest::Note'],
    general    => q['made-note'],
    besides    => component_class( 'MadeForTest::Note', options => '{ says => {} }', data => '{}' ),
);
$app->plugin( 'Registry::Plugin::Pages' => { theme => Registry::Theme->version( 1, %PLACE ) } );

# Puts this text in the tenant's table as its newest page, without a check.
my sub plant ( $source, $page = 'made/page' ) {
    $in_tenant->insert( 'theme_pages', { page => $page, source => $source, base_version => 1, saved_by => $admin->id } );
    return;
}
my sub sign_in ($who) {
    $t->reset_session;
    $t->get_ok('/sign-in-probe')->status_is(200) if $who eq 'admin';
    return;
}

# What the application logs meanwhile is looked at, and not on stderr.
open my $log_handle, '>', \my $log or die $!;
$app->log->handle($log_handle)->level('error');

my @PERL = ( '<%= 7 * 191 %>', q{% die 'RAN';}, q{<% die 'RAN'; %>}, q{%= include 'errors/forbidden'}, '<%== 7 * 191 %>', '%= 7 * 191' );

# What 7 * 191 leaves when it runs. A random token of the page may hold these digits, but only among others.
my $RAN = qr/(?<![\w-])1337(?![\w-])/;

# Where a page may hold text, with MARK for what is typed.
my $FORM  = qq(``` form made\nMADE\n```\n);
my %WHERE = (
    paragraph    => "MARK\n",
    heading      => "## MARK\n",
    title        => "# MARK\n",
    link         => "[MARK](/classes)\n",
    list         => "- MARK\n",
    'code block' => "```\nMARK\n```\n",
    'code line 2' => "```\nfirst\nMARK\n```\n",
    code         => "Type `MARK` here\n",
    label        => $FORM =~ s/MADE/text-input word "MARK"/r,
    help         => $FORM =~ s/MADE/text-input word "Word" help="MARK"/r,
    default      => $FORM =~ s/MADE/text-input word "Word" default="MARK"/r,
    choice       => $FORM =~ s/MADE/select size [small="MARK" large="Large"] label="Size"/r,
    button       => $FORM =~ s/form made/form made "MARK"/r =~ s/MADE/text-input word "Word"/r,
    option       => "``` made-note\nsays MARK\n```\n",
);

subtest 'Perl in a stored page never runs' => sub {
    for my $where ( sort keys %WHERE ) {
        for my $mark (@PERL) {
            plant( "OWN WORDS\n\n" . $WHERE{$where} =~ s/MARK/$mark/r );
            for my $who (qw( visitor admin )) {
                my $what = "$who, $where, $mark";
                sign_in($who);
                $t->get_ok('/page-probe/made/page')->status_is( 200, "$what: 200" )->content_unlike( $RAN, "$what: it did not run" );
                my $shown = html_unescape( $t->tx->res->text );
                like $shown, qr/OWN WORDS.*\Q$mark\E/s, "$what: it is shown as typed";
                is $t->tx->res->dom->at('[data-refusal]'), undef, "$what: and includes nothing";
            }
        }
    }

    # All of it at once, in a page of a workflow.
    $app->plugin( 'Registry::Plugin::Pages' => {} );
    my $DETAILS = 'location-management/location-details';
    plant( join( "\n\n", 'OWN WORDS', @PERL, path("themes/1/pages/$DETAILS.md")->slurp('UTF-8') ), $DETAILS );
    sign_in('admin');
    $t->get_ok('/location-management')->status_is(200);
    $t->post_ok( $t->tx->res->dom->at('form[action*="/list-or-create"]')->attr('action') => form => { action => 'new' } )->status_is(200);
    $t->content_unlike( $RAN, 'in a workflow it does not run' );
    like html_unescape( $t->tx->res->text ), qr/OWN WORDS.*@{[ join '.*', map {quotemeta} @PERL ]}/s, 'and is shown as typed';
    $app->plugin( 'Registry::Plugin::Pages' => { theme => Registry::Theme->version( 1, %PLACE ) } );
    is $log, undef, 'nothing died and nothing was refused' or diag $log;
};

subtest 'a script in a stored page never reaches the browser' => sub {
    my %bad = (
        'a script'              => q{<script>evil('EVIL')</script>},
        'a script in a line'    => q{Words <script src="https://evil.example/EVIL.js"></script>},
        'an onclick'            => q{<b onclick="evil('EVIL')">EVIL</b>},
        'an iframe'             => q{<iframe src="https://evil.example/EVIL"></iframe>},
        'a javascript link'     => q{[EVIL](javascript:evil)},
        'one in other letters'  => q{[EVIL](JaVaScRiPt&#58;evil)},
        'one that is defined'   => qq{[EVIL]\n\n[EVIL]: javascript:evil},
        'one in angle brackets' => q{<javascript:EVIL>},
        'a link to elsewhere'   => q{[EVIL](//evil.example)},
        'a photo of a script'   => q{![EVIL](javascript:evil)},
    );
    for my $what ( sort keys %bad ) {
        plant("OWN WORDS\n\n$bad{$what}\n");
        for my $who (qw( visitor admin )) {
            sign_in($who);
            $t->get_ok('/page-probe/made/page')->status_is(200)->content_like( qr/SHIPPED WORDS/, "$who, $what: the shipped page is shown" )
                ->content_unlike( qr/OWN WORDS|EVIL|evil/, "$who, $what: with none of the stored one" );
        }
    }
    is scalar( () = $log =~ /Tenant clayhouse has its own page/g ), keys %bad, 'each was refused, and logged once';

    # The same, typed to be read.
    for my $what ( sort keys %bad ) {
        plant("OWN WORDS\n\n````\n$bad{$what}\n````\n");
        sign_in('visitor');
        $t->get_ok('/page-probe/made/page')->status_is(200)->text_is( 'pre code' => "$bad{$what}\n", "$what in a code block is shown as text" );
        is $t->tx->res->dom->find('main script, main iframe, main [onclick], main a[href*="evil" i], main img')->size, 0, "$what: and is nothing else";
    }
};

# The step of the page editor, the one file that may store a page. It need not be there.
my $EDITOR = 'lib/Registry/DAO/WorkflowSteps/PageEditor.pm';

# The other files under this folder's lib, templates and themes that could store a page: those that name the table, and
# those that name the class and save something, or call a method whose name is worked out. A comment on lines of
# its own does not count. A class or a table whose name is put together from pieces is not found.
my sub savers ($root) {
    my @found;
    for my $file ( map { $root->child($_)->list_tree->each } qw( lib templates themes ) ) {
        my $name = $file->to_rel($root)->to_string;
        next if $name eq 'lib/Registry/DAO/ThemePage.pm';
        my $code = $file->slurp =~ s/^[ \t]*#.*$//gmr;
        my $calls = $code =~ /\bsave_p\b/ || $code =~ /ThemePage/ && $code =~ /\bsave(?:_p)?\b|->\s*(?:\$\w+|\$?\{)\s*\(/;
        push @found, $name if $code =~ /theme_pages/i || $calls && $name ne $EDITOR;    # the editor calls it, and has no SQL
    }
    return \@found;
}

subtest 'only the page editor saves a page' => sub {
    is_deeply savers( path('.') ), [], 'no other file does';

    my $copy = tempdir;
    for my $file ( map { path($_)->list_tree->each } qw( lib templates themes ) ) {
        my $to = $copy->child( $file->to_string );
        $to->dirname->make_path;
        $file->copy_to($to);
    }
    is_deeply savers($copy), [], 'nor in a copy';

    my $controller = 'lib/Registry/Controller/Workflows.pm';
    my $plugin     = 'lib/Registry/Plugin/Pages.pm';
    my $template   = 'templates/terms.html.ep';
    my @planted    = (
        [ 'the table, in SQL',            $controller, q{$db->query('INSERT INTO theme_pages (page) VALUES (?)');} ],
        [ 'the table, in capitals',       $controller, q{$db->query('insert into "east".THEME_PAGES values (1)');} ],
        [ 'the table, by insert',         $controller, q{$db->insert( theme_pages => {} );} ],
        [ 'a call',                       $controller, q{Registry::DAO::ThemePage->save_p( $db, {} );} ],
        [ 'a call over two lines',        $controller, qq{Registry::DAO::ThemePage\n    ->save_p(\$db, {});} ],
        [ 'a call of a named class',      $controller, q{my $class = 'Registry::DAO::ThemePage'; $class->save_p( $db, {} );} ],
        [ 'an indirect call',             $controller, q{save_p Registry::DAO::ThemePage( $db, {} );} ],
        [ 'a function',                   $controller, q{Registry::DAO::ThemePage::save_p( 'Registry::DAO::ThemePage', $db, {} );} ],
        [ 'a method found with can',      $controller, q{Registry::DAO::ThemePage->can('save_p')->( 'Registry::DAO::ThemePage', $db, {} );} ],
        [ 'a method by a variable',       $controller, q{Registry::DAO::ThemePage->$method( $db, {} );} ],
        [ 'a call beside those for show', $plugin,     q{Registry::DAO::ThemePage->save_p( $db, {} );} ],
        [ 'a class that is not named',    $controller, q{$self->pages_class->save_p( $db, {} );} ],
        [ 'the old name',                 $controller, q{Registry::DAO::ThemePage->save( $db, {} );} ],
        [ 'another step',                 'lib/Registry/DAO/WorkflowSteps/AccountCheck.pm', q{Registry::DAO::ThemePage->save_p( $db, {} );} ],
        [ 'a template',                   $template,   q{% Registry::DAO::ThemePage->save_p( $db, {} );} ],
    );
    for my $case (@planted) {
        my ( $what, $name, $code ) = @$case;
        my $file = $copy->child($name);
        my $was  = $file->slurp;
        $file->spew("$was\n$code\n");
        is_deeply savers($copy), [$name], "$what is found";
        $file->spew("$was\n# theme_pages, Registry::DAO::ThemePage->save_p\n");
        is_deeply savers($copy), [], "$what: a comment is not";
        $file->spew($was);
    }

    $copy->child($EDITOR)->spew(qq{Registry::DAO::ThemePage->save_p( \$db, {} );\n});
    is_deeply savers($copy), [], 'the step of the page editor may';
    $copy->child($EDITOR)->spew(qq{\$db->query('DELETE FROM theme_pages');\n});
    is_deeply savers($copy), [$EDITOR], 'but not with SQL of its own';
};

done_testing;
