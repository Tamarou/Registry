#!/usr/bin/env perl
# ABOUTME: Pages no menu lists are reached from home panels: each link shows only to a requester the run gate admits,
# ABOUTME: and /admin/dashboard, a second address of the admin and staff home, redirects to /admin-dashboard.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Audiences;
use Test::Registry::OperatorRight qw( revoke_operator restore_operator );
use Registry::DAO;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

# One signed-in client per audience, kept for the whole file: each app holds its own database pool.
my $audiences = Test::Registry::Audiences->new( db => $db, slug => 'hpl_tenant' );
my $tdb       = Registry::DAO->new( url => $test_db->uri, schema => $audiences->slug )->db;

# $who's page at $path on their own host, as get_ok.
sub page_as ( $who, $path ) {
    my ($audience) = grep { $_->[0] eq $who } $audiences->audiences;
    return $audiences->get_on( $audiences->client($who), $audience->[2], $path );
}

sub menu_hrefs ($t) { $t->tx->res->dom->find('#shell-nav a[data-menu-entry]')->map( attr => 'href' )->to_array }

# Narrows the tenant's own row of $slug to $roles, so the run gate refuses everyone else.
sub tenant_roles ( $slug, $roles ) { $tdb->update( 'workflows', { roles => $roles }, { slug => $slug } ) }

subtest '/admin/dashboard redirects to the admin home' => sub {
    for my $who ( 'tenant admin', 'tenant staff' ) {
        page_as( $who, '/admin/dashboard' )->status_is( 302, "$who: /admin/dashboard redirects" )
          ->header_is( Location => '/admin-dashboard', "$who: to the admin home's address" );
    }
    page_as( 'tenant parent', '/admin/dashboard' )->status_is( 403, 'a parent is refused, not redirected' );
    my $visitor = page_as( 'visitor, tenant', '/admin/dashboard' );
    isnt $visitor->tx->res->headers->location // '', '/admin-dashboard', 'a visitor is not sent to the admin home';
};

# Location assignment is in no menu: the programs panel links it, for whoever the run gate admits to
# start it (admin and staff, as its roles admit), and nobody else.
subtest 'the programs panel links location assignment for whoever may start it' => sub {
    for my $who ( 'tenant admin', 'tenant staff' ) {
        my $t = page_as( $who, '/admin-dashboard' )->status_is(200)
          ->element_exists( '#home-programs a[href="/program-location-assignment"]', "$who: the programs panel links location assignment" );
        ok !( grep { $_ eq '/program-location-assignment' } @{ menu_hrefs($t) } ), "$who: and the menu gains no entry";
        page_as( $who, '/program-location-assignment' )->status_is( 200, "$who: following it answers" );
    }
};

subtest 'the programs panel hides location assignment when the run gate refuses it' => sub {
    tenant_roles( 'program-location-assignment', ['admin'] );
    page_as( 'tenant staff', '/admin-dashboard' )->status_is( 200, 'the staff home still renders' )
      ->element_exists( '#home-programs', 'with its programs panel' )
      ->element_exists_not( 'a[href="/program-location-assignment"]', 'and no location assignment link anywhere on it' );
    page_as( 'tenant staff', '/program-location-assignment' )->status_is( 403, 'the page it would link refuses staff' );
    tenant_roles( 'program-location-assignment', [qw( admin staff )] );
};

# The operator's fee-refund exception is in no menu: the platform home's More panel, which carries
# the operator's tools, links it when the run gate admits the viewer.
subtest 'the platform home links the fee-refund exception for the operator' => sub {
    my $t = page_as( 'platform admin', '/platform-dashboard' )->status_is(200)
      ->element_exists( '#home-links a[href="/platform-fee-refund-exception"]', 'More links the fee-refund exception' );
    ok !( grep { $_ eq '/platform-fee-refund-exception' } @{ menu_hrefs($t) } ), 'and the menu gains no entry';
    page_as( 'platform admin', '/platform-fee-refund-exception' )->status_is( 200, 'which answers' );

    my $held = revoke_operator($db);
    page_as( 'platform admin', '/platform-dashboard' )->status_is( 200, 'without the operator right the home still renders' )
      ->element_exists_not( 'a[href="/platform-fee-refund-exception"]', 'and links no fee-refund exception' );
    page_as( 'platform admin', '/platform-fee-refund-exception' )->status_is( 403, 'the page it would link is refused' );
    restore_operator( $db, $held );
};

# Minion's dashboard is mounted under the operator guard, so the platform home links it for an operator
# alone; a platform admin without the operator right sees no link to a page that would refuse them.
subtest 'the platform home links Jobs for the operator only' => sub {
    page_as( 'platform admin', '/platform-dashboard' )->status_is(200)
      ->element_exists( '#home-links a[href="/platform/jobs"]', "More links Minion's dashboard for an operator" );
    page_as( 'platform admin', '/platform/jobs' )->status_is( 200, 'which answers' );

    my $held = revoke_operator($db);
    page_as( 'platform admin', '/platform-dashboard' )->status_is( 200, 'without the operator right the home still renders' )
      ->element_exists_not( 'a[href="/platform/jobs"]', 'and links no Jobs' );
    page_as( 'platform admin', '/platform/jobs' )->status_is( 403, 'the page it would link is refused' );
    restore_operator( $db, $held );
};

# The workflow builder is in no menu: each home's Settings panel links it when the run gate admits the viewer.
subtest 'Settings links the workflow builder for whoever may start it' => sub {
    page_as( 'platform admin', '/platform-dashboard' )->status_is(200)
      ->element_exists( '#home-settings a[href="/workflow-creation"]', "the platform home's Settings links the workflow builder" );
    page_as( 'platform admin', '/workflow-creation' )->status_is( 200, 'which answers the platform admin' );

    my $t = page_as( 'tenant admin', '/admin-dashboard' )->status_is(200)
      ->element_exists( '#home-settings a[href="/workflow-creation"]', "the tenant admin's Settings links it" );
    ok !( grep { $_ eq '/workflow-creation' } @{ menu_hrefs($t) } ), 'and the menu gains no entry';
    page_as( 'tenant admin', '/workflow-creation' )->status_is( 200, 'which answers the tenant admin' );

    page_as( 'tenant staff', '/admin-dashboard' )->status_is(200)
      ->element_exists_not( 'a[href="/workflow-creation"]', 'staff, whom the run gate refuses, see no link' );
    page_as( 'tenant staff', '/workflow-creation' )->status_is( 403, 'and are refused the page' );
};

done_testing;
