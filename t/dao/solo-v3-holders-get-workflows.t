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
use Registry::DAO::User;
use Registry::DAO::Entitlement;
use Registry::DAO::Workflow;
use Registry::PriceOps::PlatformTerms ();
use Registry::WorkflowDivergence ();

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

# Holders that must get nothing: an ended entitlement, and one held by a person.
my $ended = studio('ended_solo');
my $ended_e = Registry::DAO::Entitlement->accept( $db,
    { offer_version_id => $solo, payment_plan_id => 'revenue_share', holder_tenant_id => $ended->id } );
$db->query( q{UPDATE registry.entitlements SET state = 'refunded', ended_at = now(), ended_reason = 'refunded',
                     in_effect = tstzrange(lower(in_effect), now()) WHERE id = ?}, $ended_e->id );
my $person = studio('person_solo');
my $user = Registry::DAO::User->create( $db, { username => 'solo_person', name => 'P', email => 'p@solo.test' } );
Registry::DAO::Entitlement->accept( $db,
    { offer_version_id => $solo, payment_plan_id => 'revenue_share', holder_user_id => $user->id } );

my $files = Mojo::Home->new->child('workflows')->list->grep(qr/\.ya?ml$/)->to_array;

# A studio whose schema has drifted so that a copied step is refused: its copy fails for real; it sorts before the good one.
my $broken = studio('aaa_broken');
Registry::DAO::Entitlement->accept( $db,
    { offer_version_id => $solo, payment_plan_id => 'revenue_share', holder_tenant_id => $broken->id } );
$db->query('ALTER TABLE aaa_broken.workflow_steps ADD CONSTRAINT drifted CHECK (false) NOT VALID');

my @warned;
{ local $SIG{__WARN__} = sub { push @warned, @_ }; $dao->import_workflows($files); }

subtest 'a studio moved to v3 can run the session workflows' => sub {
    my %have = map { $_ => 1 } copied('moved_v3')->@*;
    ok $have{$_}, "it holds a copy of $_" for @session;
    my $tdao   = $dao->connect_schema('moved_v3');
    my $tenant = Registry::DAO::Tenant->find( $db, { slug => 'moved_v3' } );
    ok( ( Registry::DAO::Workflow->can_run( $tdao->db, $tdao->find( Workflow => { slug => $_ } ), { tenant_id => $tenant->id } ) )[0],
        "and can run $_" ) for @session;
};

subtest 'a current-Solo holder holds exactly the workflows Solo grants and no retired one' => sub {
    cmp_ok $db->query( 'SELECT version FROM registry.offer_versions WHERE id = ?', $solo )->array->[0], '>=', 4,
        'Solo is at v4 or later';
    my $granted = $db->query( q{SELECT w.slug FROM registry.workflows w
                                 JOIN registry.resources r ON r.name = 'run:' || w.slug
                                 JOIN registry.offer_version_resources s ON s.resource_id = r.id AND s.offer_version_id = ?
                                ORDER BY w.slug}, $solo )->arrays->flatten->to_array;
    is_deeply copied('moved_v3'), [ grep { !Registry::WorkflowDivergence::never_copied($_) } @$granted ], 'its copies are Solo\'s set';
    my %retired = map { $_ => 1 } qw( summer-camp-registration pricing-plan-creation session-creation parent-drop-request
        parent-transfer-request admin-drop-approval admin-transfer-approval drop-request-processing transfer-request-processing );
    is_deeply [ grep { $retired{$_} } copied('moved_v3')->@* ], [], 'none of them is retired';
};

subtest 'a studio without Solo gets no session workflows' => sub {
    is_deeply copied('no_solo'), [], 'its schema holds no workflow';
};

subtest 'importing again changes nothing' => sub {
    my $before = copied('moved_v3');
    my @again;
    { local $SIG{__WARN__} = sub { push @again, @_ }; $dao->import_workflows($files); }
    is_deeply copied('moved_v3'), $before, 'the same copies';
    is scalar(@again), 1, 'one warning';
    like $again[0], qr/tenant 'aaa_broken'/, 'about the broken tenant alone';
};

subtest 'an ended entitlement brings no copies' => sub {
    is_deeply copied('ended_solo'), [], 'a refunded holder gets nothing';
};

subtest 'an entitlement held by a person brings no copies' => sub {
    is_deeply copied('person_solo'), [], 'the person\'s studio gets nothing';
};

subtest 'a tenant whose copy fails does not stop the others' => sub {
    is_deeply copied('aaa_broken'), [], 'the failing tenant has no partial copy';
    ok scalar copied('moved_v3')->@*, 'a later tenant still got its copies';
    is scalar( grep { /aaa_broken/ } @warned ), 1, 'the failure was reported once, naming the tenant';
};

subtest "a failing tenant inside a caller's transaction does not stop the others" => sub {
    my $late = studio('zzz_late');
    Registry::DAO::Entitlement->accept( $db,
        { offer_version_id => $solo, payment_plan_id => 'revenue_share', holder_tenant_id => $late->id } );
    my $tx = $db->begin;
    my @w;
    { local $SIG{__WARN__} = sub { push @w, @_ }; Registry::DAO::Tenant->reconcile_granted_workflows($db) }
    ok eval { $tx->commit; 1 }, 'the caller\'s transaction still commits' or diag $@;
    ok scalar copied('zzz_late')->@*, 'the later tenant got its copies';
    is_deeply copied('aaa_broken'), [], 'the failing tenant has none';
    is scalar(@w), 1, 'one warning';
};

done_testing;
