#!/usr/bin/env perl
# ABOUTME: Registry works on a database without the `templates` table, whose steps still name the templates they were linked to.
# ABOUTME: The server starts, a tenant signs up and is healthy, its pages open, and its copy of a workflow is replaced.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Mojo::Server::Daemon;
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures ();
use Test::Registry::Helpers qw( authenticate_as import_all_workflows link_stored_templates platform_solo_offer_version_id );
use Test::Registry::Mojo;
use Registry;
use Registry::DAO qw( Workflow );
use Registry::DAO::Tenant;
use Registry::Utility::WorkflowProcessor;
use Registry::WorkflowDivergence;

# Signup's checkout step makes no Stripe call on Solo's $0 base.
delete @ENV{qw( STRIPE_PUBLISHABLE_KEY STRIPE_SECRET_KEY )};

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

sub slugs () { return $db->query('SELECT slug FROM registry.workflows ORDER BY slug')->arrays->flatten->to_array }

# One workflow is left for the server to import.
my $shipped = slugs();
$db->query(q{DELETE FROM registry.workflow_steps WHERE workflow_id = (SELECT id FROM registry.workflows WHERE slug = 'user-creation')});
$db->query(q{DELETE FROM registry.workflows WHERE slug = 'user-creation'});

link_stored_templates($db);

# Which template each of registry's steps names.
sub links () {
    return $db->query('SELECT id, template_id FROM registry.workflow_steps WHERE template_id IS NOT NULL ORDER BY id')->arrays->to_array;
}
my $links = links();

$db->query('SET client_min_messages = warning');
$db->query('DROP TABLE registry.templates CASCADE');

# The tables called templates, in any schema.
sub tables () { return $db->query(q{SELECT count(*) FROM pg_class WHERE relname = 'templates'})->array->[0] }

subtest 'the table is gone and the links are not' => sub {
    is tables(), 0, 'no schema has a table called templates';
    cmp_ok scalar @$links, '>', 50, q{registry's steps are linked, as in production};
    is_deeply links(), $links, 'and still name the templates that are gone';
};

subtest 'the server starts without the table' => sub {
    ok eval { Registry->new->server( Mojo::Server::Daemon->new( silent => 1 ) ); 1 }, 'what a server runs as it starts does not die' or diag $@;
    is_deeply slugs(), $shipped, 'and imports the workflow that was missing';
};

# What the plan holds and a tenant's admin cannot open: two that only a job starts, and one for the platform's operator.
my %CLOSED = ( 'attendance-check' => 404, 'entitlement-stripe-move' => 404, 'platform-fee-refund-exception' => 403 );

subtest 'a tenant is provisioned, healthy and shown without the table' => sub {
    my $run = $dao->find( Workflow => { slug => 'tenant-signup' } )->new_run($db);
    $run->process( $db, $run->next_step($db), $_ ) for {}, { slug => 'untabled', name => 'Untabled Clay' },
        { admin_username => 'untabled_owner', admin_name => 'Owner', admin_email => 'owner@untabled.test' }, { terms_accepted => 1, offer_version => platform_solo_offer_version_id($dao) };
    my $tenant = Registry::DAO::Tenant->find( $db, { slug => 'untabled' } );
    ok $tenant, 'signup makes the tenant' or return;
    is tables(), 0, 'and no table for templates';

    my ($row) = grep { $_->{slug} eq 'untabled' } Registry::DAO::Tenant->fleet($db)->@*;
    is_deeply $row->{problems}, [], 'its health has no problem';
    ok $row->{healthy}, 'so it is healthy';

    my $t  = Test::Registry::Mojo->new('Registry');
    my %at = ( Host => 'untabled.localhost' );
    $t->get_ok( '/' => \%at )->status_is(200)->content_like( qr/Untabled Clay/, 'a visitor sees its storefront' );

    authenticate_as( $t, $tenant->primary_user($db) );
    my $tdao = $dao->connect_schema('untabled');
    my $tdb  = $tdao->db;
    my @held = $tdb->query('SELECT slug FROM workflows ORDER BY slug')->arrays->flatten->each;
    cmp_ok scalar @held, '>', 15, 'it holds the workflows of its plan';
    $t->get_ok( "/$_" => \%at )->status_is( $CLOSED{$_} // 200, "/$_ answers its admin as it should" ) for @held;

    # Its own workflow: whether a slug is taken is asked without the table too.
    my %made;
    for my $slug (qw( our-own-flow tenant-signup )) {
        my $builder = Registry::DAO::Workflow->find( $tdb, { slug => 'workflow-creation' } );
        my $own     = Registry::WorkflowProcessor->new( dao => $tdao )->new_run( $builder, { name => "Mine $slug", slug => $slug, steps => [ { slug => 'landing' } ] } );
        $made{$slug} = $own->process( $tdb, $builder->get_step( $tdb, { slug => $_ } ), {} ) for qw( landing info complete );
    }
    ok !$made{'our-own-flow'}{errors}, 'it makes a workflow of its own' or diag explain $made{'our-own-flow'};
    ok $made{'tenant-signup'}{errors}, 'but not under a slug that Registry ships';
    is_deeply $tdb->query('SELECT slug FROM workflows WHERE authored_by = ?', 'untabled')->arrays->flatten->to_array, ['our-own-flow'], 'and only the first is stored';
};

subtest q{a tenant's copy of a workflow is replaced} => sub {
    my $owner  = Test::Registry::Fixtures::create_user( $db, { username => 'older_owner', name => 'Older Owner', email => 'owner@older.test', user_type => 'admin' } );
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Older Clay', slug => 'older', users => [$owner] } );

    # A copy as earlier releases made it, its steps linked, and changed since.
    $db->query( q{SELECT copy_workflow(dest_schema => 'older', workflow_id => id) FROM registry.workflows WHERE slug = 'location-management'} );
    $db->query( q{UPDATE older.workflow_steps SET template_id = ?, class = 'Registry::DAO::WorkflowStep'}, $links->[0][1] );
    my $steps = sub ($schema) {
        $db->query( qq{SELECT s.slug, s.class FROM $schema.workflow_steps s JOIN $schema.workflows w ON w.id = s.workflow_id
                        WHERE w.slug = 'location-management' ORDER BY s.slug} )->hashes->to_array;
    };
    ok !eq_array( $steps->('older'), $steps->('registry') ), q{the copy is not the platform's};

    my $result = Registry::DAO::Tenant->accept_platform_offer( $db, $tenant,
        { offer_version_id => platform_solo_offer_version_id($dao), payment_plan_id => 'revenue_share' },
        Registry::WorkflowDivergence::rulings("Ruling: replace older/location-management\n") );
    is $result->{workflows}{'location-management'}, 'replaced', 'accepting the plan replaces it';
    is_deeply $steps->('older'), $steps->('registry'), q{with the platform's steps};
    is $db->query('SELECT count(*) FROM older.workflow_steps WHERE template_id IS NOT NULL')->array->[0], 0, 'which are linked to nothing';

    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $owner );
    $t->get_ok( '/location-management' => { Host => 'older.localhost' } )->status_is(200)->text_is( h1 => 'Locations', 'and its page opens' );
};

subtest 'the platform is shown without the table' => sub {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, Registry::DAO::Tenant->platform($db)->primary_user($db) );
    $t->get_ok("/$_")->status_is(200) for '', qw( platform-dashboard platform-tenants platform-runbook admin-dashboard user-creation workflow-creation );
    is_deeply links(), $links, q{and registry's steps name the templates they did};
};

done_testing;
