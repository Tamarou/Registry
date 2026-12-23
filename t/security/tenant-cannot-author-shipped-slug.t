#!/usr/bin/env perl
# ABOUTME: A tenant cannot write a workflow under a slug Registry ships, so it cannot reach a page its plan leaves out (#569).
# ABOUTME: Covers every shipped workflow, a slug that has only templates, and the slugs a tenant may still use.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::Template;
use Registry::DAO::Workflow;
use Registry::Utility::WorkflowProcessor;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
import_all_workflows($dao);

my $schema = 'slugtaker';
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Slug Taker', slug => $schema, users => [] } );
accept_solo( $db, $tenant );
my $tdao = $dao->connect_schema($schema);
my $tdb  = $tdao->db;

# Walks workflow-creation in $d's schema to the end for a one-step workflow under $slug, as the screens do.
sub author ( $d, $slug ) {
    my $wc  = Registry::DAO::Workflow->find( $d->db, { slug => 'workflow-creation' } );
    my $run = Registry::WorkflowProcessor->new( dao => $d )->new_run( $wc, { name => "Mine $slug", slug => $slug, steps => [ { slug => 'landing' } ] } );
    my $result;
    $result = $run->process( $d->db, $wc->get_step( $d->db, { slug => $_ } ), {} ) for qw( landing info complete );
    return $result;
}
sub count ( $sql, @bind ) { $tdb->query( $sql, @bind )->array->[0] }

subtest 'a shipped workflow the plan does not grant' => sub {
    my @ungranted = grep { !Registry::DAO::Tenant->holds( $db, $tenant->id, "run:$_" ) }
        $db->query(q{SELECT slug FROM registry.workflows WHERE authored_by = 'registry' ORDER BY slug})->arrays->flatten->each;
    ok scalar @ungranted, 'Solo leaves some shipped workflows out' or return;
    for my $slug (@ungranted) {
        my $result = author( $tdao, $slug );
        like join( ' ', ( $result->{errors} // [] )->@* ), qr/\Q$slug\E.*another slug/, "$slug is refused, saying what to do";
        is count( 'SELECT count(*) FROM workflows WHERE slug = ? AND authored_by = ?', $slug, $schema ), 0, "and no $slug row is stored";
        is count( 'SELECT count(*) FROM resources WHERE name = ?', "run:$slug" ), 0, "nor a right to run it";
    }
};

subtest 'a shipped workflow the tenant already holds' => sub {
    my $before = count(q{SELECT count(*) FROM workflows WHERE slug = 'workflow-creation'});
    is $before, 1, 'the tenant has a copy';
    ok author( $tdao, 'workflow-creation' )->{errors}, 'refused with a reason, not a database error';
    is count(q{SELECT count(*) FROM workflows WHERE slug = 'workflow-creation'}), 1, 'and the copy is left alone';
};

subtest 'a slug with shipped templates and no workflow' => sub {
    Registry::DAO::Template->create( $db, { name => 'retired-flow/index', slug => 'retired-flow-index', content => 'SHIPPED' } );
    ok author( $tdao, 'retired-flow' )->{errors}, 'refused: its shipped page would render';
    # An underscore is a LIKE wildcard, and must not match the hyphen here.
    ok !author( $tdao, 'retired_flow' )->{errors}, 'a slug that only resembles it is free';
};

subtest 'the slugs a tenant may use' => sub {
    ok !author( $tdao, 'our-own-flow' )->{errors}, 'its own slug is accepted';
    my $mine = Registry::DAO::Workflow->find( $tdb, { slug => 'our-own-flow' } );
    is $mine && $mine->authored_by, $schema, 'and stored as its own';
};

subtest 'the platform writes its own workflows' => sub {
    ok !author( $dao, 'new-platform-flow' )->{errors}, 'registry may author under a new slug';
    ok author( $tdao, 'new-platform-flow' )->{errors}, 'which a tenant can then no longer take';
};

done_testing;
