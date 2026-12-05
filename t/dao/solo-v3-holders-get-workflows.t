#!/usr/bin/env perl
# ABOUTME: A studio holding Solo gets copies of the workflows its version grants once registry imports them.
# ABOUTME: Covers holders a migration moved onto a new version, which never went through accept_platform_offer.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::Home;

use Test::Registry::DB;
use Registry::DAO::Tenant;
use Registry::DAO::Entitlement;
use Registry::PriceOps::PlatformTerms ();

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my @session = qw( session-setup session-checkout entitlement-decision makeup-booking );

sub studio ($slug) {
    my $tenant = Registry::DAO::Tenant->create( $db, { name => "Studio $slug", slug => $slug } );
    $db->query( 'SELECT clone_schema(dest_schema => ?)', $slug );
    $db->query('SET search_path = registry, public');
    return $tenant;
}

sub copied ($slug) {
    my $q = $db->dbh->quote_identifier($slug);
    return $db->query( "SELECT slug FROM $q.workflows ORDER BY slug" )->arrays->flatten->to_array;
}

# Solo's current version, which a migration put its holders on without a copy.
my $solo = $db->query( q{SELECT id FROM registry.offer_versions
                          WHERE offer_id = ? AND published_at IS NOT NULL AND superseded_at IS NULL},
    $Registry::PriceOps::PlatformTerms::SOLO_OFFER_ID )->array->[0];
my $holder = studio('moved_v3');
Registry::DAO::Entitlement->accept( $db,
    { offer_version_id => $solo, payment_plan_id => 'revenue_share', holder_tenant_id => $holder->id } );
my $bystander = studio('no_solo');

my $files = Mojo::Home->new->child('workflows')->list->grep(qr/\.ya?ml$/)->to_array;
$dao->import_workflows($files);

subtest 'a studio moved to v3 can run the session workflows' => sub {
    my %have = map { $_ => 1 } copied('moved_v3')->@*;
    ok $have{$_}, "it holds a copy of $_" for @session;
    ok Registry::DAO::Entitlement->tenant_may_run( $db, 'moved_v3', $_ ), "and may run $_" for @session;
};

subtest 'a studio without Solo gets no session workflows' => sub {
    is_deeply copied('no_solo'), [], 'its schema holds no workflow';
};

subtest 'importing again changes nothing' => sub {
    my $before = copied('moved_v3');
    $dao->import_workflows($files);
    is_deeply copied('moved_v3'), $before, 'the same copies';
};

done_testing;
