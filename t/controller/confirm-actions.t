#!/usr/bin/env perl
# ABOUTME: A form that needs a yes first carries its question in data-confirm, whole whatever name is in it, and no event attribute:
# ABOUTME: deactivating a person, removing a domain and reverting a template.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant workflow_process_step_url );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Template;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $HOSTILE = q{O'Brien "Bo" <b>};

# A tenant holding Solo, with an admin and a staff member whose name is made of HTML and quotes.
my $slug   = 'ca_tenant';
my $host   = { Host => "$slug.localhost" };
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'CA Tenant', slug => $slug, users => [] } );
accept_solo( $db, $tenant );
my %name = ( admin => 'CA Admin', staff => $HOSTILE );
my %member;
for my $role ( sort keys %name ) {
    $member{$role} = Registry::DAO::User->create( $db,
        { username => "ca_$role", name => $name{$role}, user_type => $role, email => "ca_$role\@confirm.test" } );
    $tenant->add_user( $db, $member{$role}, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $member{$role}->id );
}

sub app_as ($user) {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user );
    return $t;
}

# The page $t holds has one form matching $selector; it asks $question and has no on* attribute.
sub asks ( $t, $selector, $question ) {
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    my $forms = $t->tx->res->dom->find($selector);
    is $forms->size, 1, "one form matches $selector" or return;
    my $attr = $forms->first->attr;
    is $attr->{'data-confirm'}, $question, 'it carries its question whole';
    is_deeply [ grep {/^on/i} keys %$attr ], [], 'and no event attribute';
    my $buttons = $forms->first->find('button');
    is $buttons->size, 1, 'it has one button';
    ok exists $buttons->first->attr->{disabled}, 'which confirm.js must enable';
}

subtest 'deactivating a person asks, with their name as written' => sub {
    my $t = app_as( $member{admin} );
    $t->get_ok( '/user-creation' => $host )->status_is(200);
    asks( $t, 'form[action$="/deactivate"]',
        "$HOSTILE will no longer be able to sign in. Their attendance records and the classes they taught are kept. Continue?" );
};

subtest 'removing a domain asks, with the domain as written' => sub {
    # The add form refuses such a name; the row must hold whatever the table does.
    for my $domain ( 'confirm.example.com', $HOSTILE ) {
        my $id = $db->insert( 'tenant_domains', { tenant_id => $tenant->id, domain => $domain, status => 'pending' },
            { returning => 'id' } )->hash->{id};
        my $t = app_as( $member{admin} );
        $t->get_ok( '/admin/domains' => $host )->status_is(200);
        asks( $t, qq{form[action="/admin/domains/$id/remove"]}, "Remove domain $domain? This cannot be undone." );
        $db->delete( 'tenant_domains', { id => $id } );
    }
};

subtest 'reverting a template asks' => sub {
    my $operator = Registry::DAO::User->create( $db,
        { username => 'ca_operator', name => 'CA Operator', user_type => 'admin', email => 'ca_operator@confirm.test' } );
    join_tenant( $dao, $operator );
    my $template = Registry::DAO::Template->create( $db,
        { name => 'test/confirm', slug => 'test-confirm', content => '<h1>Original</h1>' } );

    my $t = app_as($operator);
    $t->get_ok('/template-editor')->status_is(200);
    my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'template-editor' } );
    my $run      = $workflow->latest_run($db);
    $t->post_ok( workflow_process_step_url( $workflow, $run, $workflow->first_step($db) ) =>
            form => { action => 'edit', template_id => $template->id } )->status_is(200);
    asks( $t, 'form:has(input[name="action"][value="revert"])',
        'Revert to default content? Your changes will be lost.' );
};

done_testing;
