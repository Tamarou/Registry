#!/usr/bin/env perl
# ABOUTME: The 403 page: a refused signed-in request gets the shell, a heading naming the refusal and a link home;
# ABOUTME: JSON and XHR clients get {"error":"Forbidden"}, htmx a fragment, nobody signed in the sign-in redirect.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Mojo::File qw( tempdir );
use Mojo::JSON qw( decode_json );
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows authenticate_as );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::WorkflowSteps::PeopleLanding;
use Registry::Refusal;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $made = 0;

# A tenant holding Solo, its users each a member with one role.
sub tenant ( $slug, $name ) {
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => $name, slug => $slug, users => [] } );
    accept_solo( $db, $tenant );
    return $tenant;
}

sub member ( $tenant, $role ) {
    my $n    = ++$made;
    my $user = Registry::DAO::User->create( $db, {
        username => "fp_$role$n", name => "Forbidden \u$role", user_type => $role, email => "fp_$role$n\@fp.test",
    } );
    $tenant->add_user( $db, $user, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $tenant->slug, $user->id );
    return $user;
}

my $tenant = tenant( 'fp_tenant', 'Forbidden Page Tenant' );
my $other  = tenant( 'fp_other',  'Some Other Tenant' );
my $staff  = member( $tenant, 'staff' );
my $parent = member( $tenant, 'parent' );
my $outsider = member( $other, 'admin' );
my %HOST   = ( Host => 'fp_tenant.localhost' );

# Two probe pages, routed ahead of /:workflow: /fp-declares renders a template whose first line
# declares the operator's authority (page_requires) above content of its own, and /fp-landing
# answers as the workflow controller does with a step's landing_data refusal.
my $probe_templates = tempdir;
$probe_templates->child('fp-declares.html.ep')->spew(<<~'EP');
    % page_requires 'operator';
    % layout 'app';
    % title 'Refused probe title';
    % content_for head => begin
    <meta name="refused-head" content="from the refused page">
    % end
    <p id="refused-body">REFUSED-PAGE-CONTENT</p>
    EP

sub app () {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    my $app = $t->app;
    push $app->renderer->paths->@*, "$probe_templates";
    $app->routes->get('/fp-declares')->to( cb => sub ($c) { $c->render( template => 'fp-declares' ) } );
    $app->routes->get('/fp-landing')->to( cb => sub ($c) {
        my $landing = Registry::DAO::WorkflowSteps::PeopleLanding->landing_data( $c->dao->db, {},
            requester => $c->requester, log => $c->app->log );
        return $c->render_forbidden if $landing isa Registry::Refusal;
        $c->render( text => 'LANDING-ADMITTED' );
    } );
    unshift $app->routes->children->@*, pop $app->routes->children->@* for 1 .. 2;
    return $t;
}

sub app_as ($user) {
    my $t = app();
    authenticate_as( $t, $user );
    return $t;
}

# Where $user's home is on $host, asked of the app on a controller of its own.
sub home_url_of ( $t, $user, $schema, $host ) {
    my $c = $t->app->build_controller;
    $c->req->headers->host($host);
    my $role = Registry::DAO::Tenant->role_in( $db, $schema, $user->id );
    return $c->home_url( { user => { id => $user->id }, role => $role, tenant => $schema } );
}

# The 403 page in the shell: status, the bar, the heading and the link home.
sub is_forbidden_page ( $t, $home, $name ) {
    $t->status_is( 403, "$name: 403" )
      ->element_exists( 'body[data-layout="app"] header.shell-bar', "$name: in the shell" )
      ->element_exists( 'main.shell-main [data-refusal] h1', "$name: with a heading" )
      ->text_like( 'main.shell-main [data-refusal] h1', qr/do not have access to this page/, "$name: saying what was refused" )
      ->element_exists( qq{main.shell-main [data-refusal] a[href="$home"]}, "$name: and a link to $home" );
    is scalar( () = $t->tx->res->body =~ /<!DOCTYPE/gi ), 1, "$name: one document";
    is $t->tx->res->dom->find('header.shell-bar')->size, 1, "$name: one bar";
    return $t;
}

subtest 'staff refused offer-publishing get the page' => sub {
    my $t    = app_as($staff);
    my $home = home_url_of( $t, $staff, 'fp_tenant', 'fp_tenant.localhost' );
    isnt $home, '/', "staff have a home of their own ($home)";
    $t->get_ok( '/offer-publishing' => \%HOST );
    is_forbidden_page( $t, $home, 'staff on /offer-publishing' );
    $t->text_like( 'head title', qr/\AForbidden - /, 'titled Forbidden' );
};

subtest 'json and xhr stay json' => sub {
    my $t = app_as($staff);
    $t->get_ok( '/offer-publishing' => { %HOST, Accept => 'application/json' } )->status_is(403)
      ->json_is( '' => { error => 'Forbidden' }, 'Accept: application/json gets JSON' );
    $t->get_ok( '/offer-publishing' => { %HOST, 'X-Requested-With' => 'XMLHttpRequest' } )->status_is(403)
      ->json_is( '' => { error => 'Forbidden' }, 'X-Requested-With gets JSON' );
};

subtest 'anonymous is sent to sign in' => sub {
    app()->get_ok( '/offer-publishing' => \%HOST )->status_is( 302, 'nobody signed in is redirected' )
      ->header_like( Location => qr{/auth/login\z}, 'to sign in' );
};

subtest 'page_requires refusal renders the same page' => sub {
    my $t    = app_as($staff);
    my $home = home_url_of( $t, $staff, 'fp_tenant', 'fp_tenant.localhost' );
    $t->get_ok( '/fp-declares' => \%HOST );
    is_forbidden_page( $t, $home, 'a page_requires refusal' );
};

subtest 'landing_data refusal renders the same page' => sub {
    my $t    = app_as($parent);
    my $home = home_url_of( $t, $parent, 'fp_tenant', 'fp_tenant.localhost' );
    $t->get_ok( '/fp-landing' => \%HOST )->content_unlike( qr/LANDING-ADMITTED/, 'the parent is not admitted' );
    is_forbidden_page( $t, $home, 'a landing_data refusal' );
};

subtest '403 reveals nothing' => sub {
    my $t = app_as($staff);
    $t->get_ok( '/fp-declares' => \%HOST )->status_is( 403, 'a 403, not a 200' )
      ->content_unlike( qr/REFUSED-PAGE-CONTENT|refused-body/, "none of the refused page's body" )
      ->content_unlike( qr/refused-head|Refused probe title/, "nor its head or title" )
      ->content_unlike( qr/Refused by|guard/i, 'no refusal message' )
      ->content_unlike( qr/\bat \S+ line \d+|Registry::|\.pm\b|\.ep\b/, 'no stack text' );
    my $main = $t->tx->res->dom->at('main')->all_text;
    unlike $main, qr/\boperator\b|page_requires|platform_admin/, 'no predicate name in the page';

    $t->get_ok( '/offer-publishing' => \%HOST )->status_is(403)
      ->content_unlike( qr/Offer Publishing|Name an offer|offer-basics/, 'none of the refused workflow' )
      ->content_unlike( qr/\bat \S+ line \d+|Registry::/, 'no stack text' );
};

subtest 'htmx refusal has no shell' => sub {
    my $t  = app_as($staff);
    my $tx = $t->ua->get( '/offer-publishing' => { %HOST, 'HX-Request' => 'true' } );
    is $tx->res->code, 403, 'HX-Request: 403';
    unlike $tx->res->body, qr/<html|<head|shell-bar/i, 'no second document or bar';
    like $tx->res->body, qr/data-refusal/, 'the refusal itself';

    $tx = $t->ua->get( '/fp-declares' => { %HOST, 'HX-Request' => 'true' } );
    is $tx->res->code, 403, 'a page_requires refusal over htmx: 403';
    unlike $tx->res->body, qr/<html|shell-bar|REFUSED-PAGE-CONTENT/i, 'a fragment with none of the page';
};

subtest 'no home links to slash' => sub {
    my $t = app_as($outsider);
    is home_url_of( $t, $outsider, 'fp_tenant', 'fp_tenant.localhost' ), '/', 'another tenant\'s admin has no home here';
    $t->get_ok( '/offer-publishing' => \%HOST );
    is_forbidden_page( $t, '/', 'a viewer with no home here' );
};

subtest '403 survives removing old layouts' => sub {
    ok !-e "templates/layouts/$_.html.ep", "layouts/$_ is gone" for qw( dashboard default teacher );
    my $t    = app_as($staff);
    my $home = home_url_of( $t, $staff, 'fp_tenant', 'fp_tenant.localhost' );
    $t->get_ok( '/offer-publishing' => \%HOST );
    isnt $t->tx->res->code, 500, 'not a missing-layout 500';
    is_forbidden_page( $t, $home, 'staff on /offer-publishing without the old layouts' );
    $t->element_exists_not( $_, "no $_ from an old layout" ) for qw( nav.dashboard-nav .teacher-layout .landing-logo );
};

subtest 'htmx refusal is shown' => sub {
    # htmx swaps no 4xx body by default, so a refused panel or button would show nothing. The shell's
    # htmx config swaps a 403: the refusal fragment lands where the request's content would have.
    my $t  = app_as($staff);
    my $tx = $t->ua->get( '/offer-publishing' => { %HOST, 'HX-Request' => 'true' } );
    is $tx->res->code, 403, 'HX-Request: 403';
    is $tx->res->headers->header('HX-Refresh'), undef, 'no reload, which a refused panel on a page would repeat forever';

    $t->get_ok( '/admin-dashboard' => \%HOST )->status_is(200);
    my $meta = $t->tx->res->dom->at('head meta[name="htmx-config"]');
    ok $meta, "the shell's head configures htmx" or return;
    my $config  = decode_json( $meta->attr('content') );
    my @handled = map { $_->{code} } $config->{responseHandling}->@*;
    my ($swap)  = grep { $_->{code} eq '403' } $config->{responseHandling}->@*;
    ok $swap && $swap->{swap}, 'a 403 is swapped in';
    ok $swap && $swap->{error}, 'and still raised as an error';
    my %at = map { $handled[$_] => $_ } 0 .. $#handled;
    ok defined $at{'[45]..'} && $at{403} < $at{'[45]..'}, 'ahead of the rule that swaps no other 4xx or 5xx';
    is_deeply [ grep { $_ ne '403' } @handled ], [ '204', '[23]..', '[45]..' ], "htmx's other rules are kept";
};

# The app with the database failing for a request that sets fp.db_down: its lookups die from then on.
sub app_db_down ($user) {
    my $t   = app_as($user);
    my $app = $t->app;
    my $dao = $app->renderer->get_helper('dao');
    $app->helper( dao => sub ( $c, @args ) {
        die "the database is down\n" if $c->stash('fp.db_down');
        return $c->$dao(@args);
    } );
    $app->routes->get('/fp-down/:then')->to( cb => sub ($c) {
        $c->stash( 'fp.db_down' => 1 );
        return $c->render_forbidden if $c->param('then') eq 'forbidden';
        return $c->render_not_included if $c->param('then') eq 'not-included';
        return $c->reply->not_found;
    } );
    unshift $app->routes->children->@*, pop $app->routes->children->@*;
    return $t;
}

subtest 'the 403 page survives a failing home lookup' => sub {
    my $t = app_db_down($staff);
    $t->get_ok( '/fp-down/forbidden' => \%HOST )->status_is( 403, 'still the 403' )
      ->element_exists( 'main.shell-main [data-refusal] h1', 'the 403 page, not an error page' )
      ->element_exists( 'main.shell-main [data-refusal] a.btn.btn-primary[href="/"]', 'its link home falls back to /' );
};

subtest 'error pages link home as the 403 page does' => sub {
    my $t    = app_as($staff);
    my $home = home_url_of( $t, $staff, 'fp_tenant', 'fp_tenant.localhost' );
    isnt $home, '/', "staff have a home of their own ($home)";

    $t->get_ok( '/attendance-check' => \%HOST )->status_is( 404, 'a background workflow is not found' )
      ->element_exists( 'main.shell-main .error-page h1', 'the not-found page' )
      ->element_exists( qq{main.shell-main .error-page a.btn.btn-primary[href="$home"]}, "linking the staff home, $home" )
      ->element_exists_not( 'a.button', 'no unstyled button link' );

    my $tdb = Registry::DAO->new( url => $test_db->uri, schema => 'fp_tenant' )->db;
    $tdb->update( 'workflows', { disabled_at => \'now()' }, { slug => 'program-setup' } );
    $t->get_ok( '/program-setup' => \%HOST )->status_is( 403, 'a disabled copy is not included' )
      ->element_exists( 'main.shell-main .error-page h1', 'the not-included page' )
      ->element_exists( qq{main.shell-main .error-page a.btn.btn-primary[href="$home"]}, "linking the staff home, $home" )
      ->element_exists_not( 'a.button', 'no unstyled button link' );
    $tdb->update( 'workflows', { disabled_at => undef }, { slug => 'program-setup' } );

    my $down = app_db_down($staff);
    for my $then (qw( not-found not-included )) {
        $down->get_ok( "/fp-down/$then" => \%HOST )
          ->element_exists( 'main.shell-main .error-page a.btn.btn-primary[href="/"]', "$then: a failing home lookup links /" );
    }
};

subtest '403 carries the host brand' => sub {
    my $t = app_as($staff);
    $t->get_ok( '/offer-publishing' => \%HOST )->status_is(403)
      ->text_is( 'a.shell-brand .brand-name', 'Forbidden Page Tenant', "the tenant's display name in the bar" )
      ->text_like( 'head title', qr/ - Forbidden Page Tenant\z/, 'and in the title' )
      ->content_unlike( qr/Some Other Tenant/, "not another tenant's" )
      ->element_exists( 'footer.shell-footer', 'with the tenant-host footer' );
    unlike $t->tx->res->dom->at('a.shell-brand')->all_text, qr/\bRegistry\b/, "not the platform's brand";
};

done_testing;
