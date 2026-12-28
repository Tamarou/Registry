#!/usr/bin/env perl
# ABOUTME: Every page answers an HTMX request (HX-Request: true, not boosted) with its body alone, no layout.
# ABOUTME: Pins both the `% layout` and the `extends` paths, the full-page cases, authority and 404s under the header.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows tenant_authored_row );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::Utility::WorkflowProcessor;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

import_all_workflows($dao);

my $slug   = 'fragmenttenant';
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Fragment Tenant', slug => $slug, users => [] } );
accept_solo( $db, $tenant );
my $admin = Registry::DAO::User->create( $db,
    { username => 'fragment_admin', name => 'Fragment Admin', user_type => 'staff', email => 'fragment_admin@fragment.test' } );
$tenant->add_user( $db, $admin, 0, 'admin' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $admin->id );
my $tdb = $dao->connect_schema($slug)->db;

my $t = Test::Registry::Mojo->new('Registry');
$t->ua->max_redirects(0);
authenticate_as( $t, $admin );
my $host = { Host => "$slug.localhost" };

# The two ways a page names its layout: `extends` (user-creation, through the
# workflow layout) and `% layout` (the domains page, through the shell,
# layout). Each with a marker of its own body and of its layout's.
my %page = (
    extends => { path => '/user-creation', body => qr/class="workflow-start\b/, layout => qr/data-layout="workflow"/ },
    layout  => { path => '/admin/domains', body => qr{<h1>Custom Domains</h1>}, layout => qr/data-layout="app"/ },
);

sub get_page ( $path, %headers ) { $t->ua->get( $path => { %$host, %headers } ) }

sub fragment_ok ( $tx, $p, $what ) {
    is $tx->res->code, 200, "$what: 200";
    like $tx->res->body, $p->{body}, "$what: the page's body";
    unlike $tx->res->body, qr/<html/i, "$what: no <html>";
    unlike $tx->res->body, $p->{layout}, "$what: no layout";
}

sub full_page_ok ( $tx, $p, $what ) {
    is $tx->res->code, 200, "$what: 200";
    like $tx->res->body, $p->{body}, "$what: the page's body";
    like $tx->res->body, qr/<html/i, "$what: <html>";
    like $tx->res->body, $p->{layout}, "$what: its layout";
}

for my $kind (qw( extends layout )) {
    my $p = $page{$kind};
    subtest "$kind page $p->{path}" => sub {
        fragment_ok( get_page( $p->{path}, 'HX-Request' => 'true' ), $p, 'HX-Request' );
        full_page_ok( get_page( $p->{path} ), $p, 'no header' );
        full_page_ok( get_page( $p->{path}, 'HX-Request' => 'true', 'HX-Boosted' => 'true' ), $p, 'HX-Boosted' );
        # htmx's history restore swaps the answer in for the whole body: it needs the whole page.
        full_page_ok( get_page( $p->{path}, 'HX-Request' => 'true', 'HX-History-Restore-Request' => 'true' ),
            $p, 'history restore' );
    };
}

subtest 'only HX-Request true fragments' => sub {
    for my $kind (qw( extends layout )) {
        my $p = $page{$kind};
        for my $value ( 'false', '', '1', 'TRUE' ) {
            full_page_ok( get_page( $p->{path}, 'HX-Request' => $value ), $p, "$kind, HX-Request '$value'" );
        }
    }
};

subtest 'fragment flag does not leak' => sub {
    for my $kind (qw( extends layout )) {
        my $p = $page{$kind};
        fragment_ok( get_page( $p->{path}, 'HX-Request' => 'true' ), $p, "$kind fragment first" );
        full_page_ok( get_page( $p->{path} ), $p, "$kind plain request after it" );
    }
    my $other = $page{layout};
    fragment_ok( get_page( $page{extends}{path}, 'HX-Request' => 'true' ), $page{extends}, 'extends fragment' );
    full_page_ok( get_page( $other->{path} ), $other, 'then another page, plain' );
};

# A tenant-authored row in the tenant's own schema, written directly: workflow-creation refuses a shipped slug.
sub author ( $wf_slug, @steps ) {
    return tenant_authored_row( $tdb, $wf_slug, map { { slug => $_->[0], class => $_->[1] } } @steps );
}

subtest 'fragments keep page authority' => sub {
    my $signup = author( 'tenant-signup',
        [ landing => 'Registry::DAO::WorkflowSteps::SignupPlace' ], [ profile => 'Registry::DAO::WorkflowStep' ] );
    ok $signup && $signup->authored_by eq $slug, 'a tenant-authored tenant-signup row';
    my $tx = get_page( '/tenant-signup', 'HX-Request' => 'true' );
    is $tx->res->code, 403, 'HX-Request: 403';
    like $tx->res->body, qr/data-refusal/, 'the 403 page';
    unlike $tx->res->body, qr/<html/i, 'alone, as a fragment';
    unlike $tx->res->body, qr/<form|Welcome to|\bplan\b/i, 'none of the page';
    is $tdb->query( 'SELECT count(*) FROM workflow_runs WHERE workflow_id = ?', $signup->id )->array->[0], 0, 'no run';
};

subtest 'unknown path fragment is 404' => sub {
    for my $path ( '/no-such-page-anywhere', '/admin/no-such-page-anywhere' ) {
        my $tx = get_page( $path, 'HX-Request' => 'true' );
        is $tx->res->code, 404, "$path: 404";
        unlike $tx->res->body, qr/<html/i, "$path: a fragment, not a page";
    }
};

# A browser keeps answers by address, and shows what it kept when someone goes Back.
subtest 'a fragment is not kept as the page of its address' => sub {
    for my $case ( [ 'a fragment', '/user-creation', 'HX-Request' => 'true' ], [ 'a page', '/user-creation' ], [ 'a missing page', '/no-such-page-anywhere' ] ) {
        my ( $what, $path, %headers ) = @$case;
        my %varies = map { lc $_ => 1 } split /\s*,\s*/, get_page( $path, %headers )->res->headers->vary // '';
        ok $varies{$_}, "$what varies by $_" for qw( hx-request hx-boosted hx-history-restore-request );
    }
    unlike get_page('/css/app.css')->res->headers->vary // '', qr/HX-/i, 'a file is one answer';
};

done_testing;
