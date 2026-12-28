#!/usr/bin/env perl
# ABOUTME: The template editor is gone: its page, its old address and a run left open are not found, whoever asks.
# ABOUTME: What a new release does at its start, imports and reconciliation, brings back neither the workflow nor a menu entry.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Capture::Tiny qw( capture );
use Mojo::File qw( path );
use Mojo::Server;
use Test::Registry::Audiences;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::OperatorRight qw( grant_in_schema );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

# The editor as the release before stored it, and a tenant that has the right to it, as Solo gave it then, and so a copy.
Registry::DAO::Workflow->from_yaml( $dao, <<~'YAML' );
    name: Template Editor
    slug: template-editor
    roles: [admin]
    description: Admin tool for viewing and customizing tenant templates
    first_step: editor
    steps:
      - slug: editor
        description: Template Editor
    YAML
my $audiences = Test::Registry::Audiences->new( db => $db, slug => 'editor_tenant' );
grant_in_schema( $dao, 'registry', $audiences->tenant->id, 'run:template-editor' );
Registry::DAO::Tenant->reconcile_granted_workflows($db);
my %schema_db = ( registry => $db, editor_tenant => $dao->connect_schema('editor_tenant')->db );

sub stored ($schema) { Registry::DAO::Workflow->find( $schema_db{$schema}, { slug => 'template-editor' } ) }

sub menu_slugs ($schema) {
    return [ map { $_->{slug} } Registry::DAO::Workflow->home_of( $schema_db{$schema}, 'admin-dashboard' )->{menu}->@* ];
}

# In each schema: its entry last in the home's menu, and a run left open by an admin.
my $alex = Registry::DAO::Tenant->platform($db)->primary_user($db);
my ( %run, %menu );
for my $schema ( sort keys %schema_db ) {
    my $sdb  = $schema_db{$schema};
    my $home = Registry::DAO::Workflow->home_of( $sdb, 'admin-dashboard' );
    $menu{$schema} = menu_slugs($schema);
    push $home->{menu}->@*, { slug => 'template-editor', label => 'Templates', group => 'Site' };
    Registry::DAO::Workflow->set_home( $sdb, 'admin-dashboard', $home );
    my $step = stored($schema)->first_step($sdb);
    $run{$schema} = $sdb->insert( 'workflow_runs',
        { workflow_id => $step->workflow_id, latest_step_id => $step->id, data => { -json => { user => { id => $alex->id } } } },
        { returning => 'id' } )->hash->{id};
    # The step's class, which is not shipped any more, so only the row can be given it.
    $sdb->update( 'workflow_steps', { class => 'Registry::DAO::WorkflowSteps::TemplateEditor' }, { id => $step->id } );
}

# The release deploys.
$db->dbh->do( path('sql/deploy/retire-template-editor.sql')->slurp );

subtest 'the old addresses and an open run are not found' => sub {
    for my $audience ( $audiences->audiences ) {
        my ( $who, undef, $host ) = @$audience;
        my $schema = $host eq $audiences->platform_host ? 'registry' : 'editor_tenant';
        my $t      = $audiences->client($who);
        for my $path ( '/template-editor', '/admin/templates', "/template-editor/$run{$schema}/editor" ) {
            $audiences->get_on( $t, $host, $path )->status_is( 404, "$who: GET $path" );
        }
        $t->post_ok( $_ => { Host => $host } => form => { action => 'list' } )->status_is( 404, "$who: POST $_" )
            for '/template-editor', "/template-editor/$run{$schema}/editor";
    }
};

subtest 'nothing brings it back at the next start' => sub {
    ok( Registry::DAO::Tenant->holds( $db, $audiences->tenant->id, 'run:template-editor' ),
        'the tenant still holds the run right, which a copy would follow' );

    # As docker-entrypoint.sh does, then the server's own start.
    my ( $out, $err, $exit ) = capture { system $^X, '-Ilib', './registry', qw( workflow import registry ) };
    is $exit, 0, 'registry workflow import registry' or diag $err;
    like $out, qr/admin-dashboard/, 'which imports what is shipped';
    $audiences->client('platform admin')->app->server( Mojo::Server->new );
    my $reconciled = Registry::DAO::Tenant->reconcile_granted_workflows($db);
    is_deeply $reconciled->{failed}, [], 'and the sweep that runs every few minutes';

    for my $schema ( sort keys %schema_db ) {
        ok !stored($schema), "$schema has no such workflow";
        is_deeply menu_slugs($schema), $menu{$schema}, "$schema: the home's menu does not list it";
        ok !( grep { $_ eq 'template-editor' } $menu{$schema}->@* ), 'as no home shipped does';
    }
};

done_testing;
