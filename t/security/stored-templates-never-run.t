#!/usr/bin/env perl
# ABOUTME: No text of a `templates` row is compiled as Perl, whatever the row's name or schema and whichever step links to it.
# ABOUTME: Every page asked for here, by visitors and admins, in a tenant and on the platform, is the one that is shipped.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Mojo::File qw( path );
use Object::Pad;
use Test::More;
use Test::Registry::Audiences;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Registry::Controller;
use Registry::DAO;
use Registry::DAO::Template;
use Registry::DAO::Workflow;
use Registry::Theme;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $TENANT    = 'stored_tenant';
my $audiences = Test::Registry::Audiences->new( db => $db, slug => $TENANT );
my %schema_db = ( registry => $db, $TENANT => $dao->connect_schema($TENANT)->db );
my @WHO       = ( 'platform admin', 'tenant admin', 'visitor, platform', 'visitor, tenant' );
my %HOST      = map { $_->[0] => $_->[2] } $audiences->audiences;

# What each row holds: a page that shows RAN- was made of a row's text, and RAN-1337 says that it ran.
my $STORED = 'RAN-<%= 7 * 191 %>';

# What asks the renderer in the ways that no page of Registry's does: for a name that nothing shipped has,
# as a page, a layout and a partial, and for a step with no template named. A controller has a method called workflow.
class Test::StoredTemplates::Probe :isa(Registry::Controller) {
    method by_page     { $self->render( template => 'nobody/ships-this' ) }
    method by_layout   { $self->render( template => 'terms', terms_version => 1, layout => 'nobody/ships-this' ) }
    method by_partial  { $self->render( text => $self->include('nobody/ships-this') // 'nothing' ) }
    method by_workflow { $self->render( workflow => 'user-creation' ) }
    method by_step     { $self->render( workflow => 'user-creation', step => 'info' ) }
    method by_row      { $self->render( template => $self->dao->find( Template => { name => 'linked/thing' } ) ) }
}
my @BY_NAME = qw( by_page by_layout by_partial );
my @BY_STEP = qw( by_workflow by_step by_row );

my $log = '';
open my $log_handle, '>', \$log or die $!;
for my $who (@WHO) {
    my $app = $audiences->client($who)->app;
    $app->log->handle($log_handle);
    my $routes = $app->routes;
    my $before = $routes->children->@*;
    $routes->get("/stored-probe/$_")->to( namespace => 'Test::StoredTemplates', controller => 'probe', action => $_ ) for @BY_NAME, @BY_STEP;

    # Ahead of the /:workflow catch-alls.
    unshift $routes->children->@*, splice $routes->children->@*, $before;
}

# Puts $STORED in a row of each of these names, in registry and in the tenant. A renderer that knows names
# from a list of its own, made when it starts, is made to look again.
sub store_rows (@names) {
    for my $sdb ( values %schema_db ) {
        $sdb->query( q{INSERT INTO templates (name, slug, content) VALUES (?, ?, ?) ON CONFLICT (name) DO UPDATE SET content = EXCLUDED.content},
            $_, 'stored-' . s{\W}{-}gr, $STORED ) for @names;
    }
    $audiences->client($_)->app->renderer->warmup for @WHO;
}

# The code and the text of $who's answer at $path, less what is another at each request.
sub page_of ( $who, $path ) {
    my $res = $audiences->client($who)->ua->get( $path => { Host => $HOST{$who} } )->res;
    return $res->code . "\n" . ( $res->text =~ s/\b[0-9a-f]{40,}\b/TOKEN/gr =~ s/\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b/ID/gr );
}

# A menu, a form, a Markdown page, pages of a workflow, an error and a refusal, each with its layout and partials.
my @PATHS = qw( / /auth/login /terms /user-creation /location-management /workflow-creation /admin-dashboard /platform-dashboard /no-such-page );
my %shipped;
for my $who (@WHO) { $shipped{$who}{$_} = page_of( $who, $_ ) for @PATHS }

subtest 'the pages asked for are worth asking for' => sub {
    my %codes = map { $_ => join ' ', map { substr $_, 0, 3 } $shipped{$_}->@{@PATHS} } @WHO;
    is_deeply \%codes, {
        'platform admin'    => '200 200 200 200 200 200 200 200 404',
        'tenant admin'      => '200 200 200 200 200 200 200 403 404',
        'visitor, platform' => '200 200 200 302 302 302 302 302 404',
        'visitor, tenant'   => '200 200 200 302 302 302 302 403 404',
    }, 'each page answers as it should';
};

subtest 'a stored row is never run, whatever its name' => sub {
    my @files = path('templates')->list_tree->map( sub { $_->to_rel('templates')->to_string =~ s/\.html\.ep\z//r } )->each;
    my $theme = Registry::Theme->version( Registry::Theme->newest );
    my @names = ( @files, $theme->page_names->@*, 'nobody/ships-this' );
    cmp_ok scalar @files, '>', 100, 'every shipped template is among the names';
    store_rows(@names);
    for my $schema ( sort keys %schema_db ) {
        is $schema_db{$schema}->query( 'SELECT count(*) FROM templates WHERE name = ANY(?) AND content = ?', \@names, $STORED )->array->[0],
            scalar @names, "$schema has a row of each name";
    }

    for my $who (@WHO) {
        for my $path (@PATHS) {
            my $page = page_of( $who, $path );
            unlike $page, qr/RAN-/, "$who: $path holds nothing of a row";
            is $page, $shipped{$who}{$path}, "$who: $path is as it was";
        }
        unlike page_of( $who, "/stored-probe/$_" ), qr/RAN-/, "$who: nor does a name that is not shipped, $_" for @BY_NAME;
    }
};

# Links the step $step of the workflow $slug, in this schema, to the stored template of this name.
sub link_step ( $sdb, $slug, $step, $name ) {
    return $sdb->query( q{UPDATE workflow_steps SET template_id = (SELECT id FROM templates WHERE name = ?)
        WHERE slug = ? AND workflow_id = (SELECT id FROM workflows WHERE slug = ?)}, $name, $step, $slug )->rows;
}

subtest 'a template linked to a step is never run' => sub {
    my %built = ( 'platform admin' => 'built-by-platform', 'tenant admin' => 'built-by-tenant' );
    store_rows('linked/thing');
    for my $schema ( sort keys %schema_db ) {
        is link_step( $schema_db{$schema}, 'user-creation', $_, 'linked/thing' ), 1, "$schema: the step $_ of a shipped workflow is linked" for qw( landing info );
    }
    for my $who (@WHO) {
        my $page = page_of( $who, '/user-creation' );
        is $page, $shipped{$who}{'/user-creation'}, "$who: the page of its workflow is as it was";
        unlike page_of( $who, "/stored-probe/$_" ), qr/RAN-/, "$who: nor is it run when a caller asks $_" for @BY_STEP;
    }

    # A workflow made with the builder, as an admin of each does it. The builder links its step to no template,
    # though the form names one; it is linked here, as the builder once did. A row gets the name of its page
    # once it is made, because the builder takes a stored name for one in use.
    for my $who ( sort keys %built ) {
        my $t      = $audiences->client($who);
        my $schema = $who eq 'tenant admin' ? $TENANT : 'registry';
        my $slug   = $built{$who};
        my %host   = ( Host => $HOST{$who} );
        $t->post_ok( '/workflow-creation' => \%host )->status_is(302);
        $t->post_ok( $t->tx->res->headers->location => \%host => form => { name => 'Built', slug => $slug, description => 'Built',
            'steps[0][slug]' => 'landing', 'steps[0][class]' => 'Registry::DAO::WorkflowStep', 'steps[0][template]' => 'stored-linked-thing' } )->status_is(302);
        $audiences->get_on( $t, $HOST{$who}, $t->tx->res->headers->location )->status_is(200);
        $t->post_ok( $t->tx->res->dom->at('main form[method=POST]')->attr('action') => \%host )->status_is(302);
        is_deeply $schema_db{$schema}->query( q{SELECT s.slug, s.template_id FROM workflow_steps s JOIN workflows w ON w.id = s.workflow_id
            WHERE w.slug = ?}, $slug )->arrays->to_array, [ [ landing => undef ] ], "$who: the workflow is there, with its step linked to nothing";
        is link_step( $schema_db{$schema}, $slug, 'landing', 'linked/thing' ), 1, "$who: its step is linked";

        store_rows("$slug/landing");
        my $page = page_of( $who, "/$slug" );
        like $page, qr/\A500\n/, "$who: its page answers 500, because no file has its name";
        unlike $page, qr/RAN-/, "$who: and shows nothing of the template, nor of the row that has the page's name";
    }
};

subtest 'a stored name does not lead out of the folder of templates' => sub {
    my $outside = path('t')->to_abs->child( 'outside-' . $$ . '.html.ep' )->spew("OUTSIDE <%= 7 * 191 %>\n");
    my $slug    = '../../t/' . $outside->basename =~ s/\.html\.ep\z//r;
    my %visitor = ( registry => 'visitor, platform', $TENANT => 'visitor, tenant' );
    for my $schema ( sort keys %schema_db ) {
        my $sdb = $schema_db{$schema};
        my $wf  = $schema eq 'registry' ? 'registry-storefront' : 'tenant-storefront';
        my ( $id, $first ) = $sdb->query( 'SELECT id, first_step FROM workflows WHERE slug = ?', $wf )->array->@*;
        $sdb->query( 'UPDATE workflow_steps SET slug = ? WHERE workflow_id = ? AND slug = ?', $slug, $id, $first );
        $sdb->query( 'UPDATE workflows SET first_step = ? WHERE id = ?', $slug, $id );
        my $page = page_of( $visitor{$schema}, '/' );
        like $page, qr/\A500\n/, "$schema: a step whose slug climbs out of it has no page";
        unlike $page, qr/OUTSIDE/, 'and the file it leads to is not shown';
        $sdb->query( 'UPDATE workflow_steps SET slug = ? WHERE workflow_id = ? AND slug = ?', $first, $id, $slug );
        $sdb->query( 'UPDATE workflows SET first_step = ? WHERE id = ?', $first, $id );
    }
    $outside->remove;
};

subtest 'the landing page and the storefront are the shipped ones' => sub {
    store_rows(qw( registry-storefront/landing tenant-storefront/program-listing ));
    is link_step( $_, 'tenant-storefront', 'program-listing', 'registry-storefront/landing' ), 1, 'the storefront is linked to a landing page, as once in production'
        for values %schema_db;
    is link_step( $db, 'registry-storefront', 'landing', 'tenant-storefront/program-listing' ), 1, 'and the landing page to a storefront';
    my %is_at = ( 'platform admin' => 'landing page', 'visitor, platform' => 'landing page', 'tenant admin' => 'storefront', 'visitor, tenant' => 'storefront' );
    for my $who (@WHO) {
        my $page = page_of( $who, '/' );
        is $page, $shipped{$who}{'/'}, "$who: / is as it was";
        my %has = ( 'landing page' => scalar $page =~ /Your art deserves a real business/, storefront => scalar $page =~ /<title>Programs - / );
        is_deeply [ grep { $has{$_} } sort keys %has ], [ $is_at{$who} ], "$who: the $is_at{$who}, and not the other";
    }
};

done_testing;
