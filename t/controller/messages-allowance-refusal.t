#!/usr/bin/env perl
# ABOUTME: Compose past the bulk allowance is refused whole: the compose page flashes the copy with a link to /admin/domains, the dashboard answers 422.
# ABOUTME: Posts as the pages do, over HTTP, to a Solo studio whose allowance is spent.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Mojo::JSON qw( true );
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as join_tenant );
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::Family;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

my $SLUG  = 'cm_studio';
my $admin = $dao->create( User => { username => 'cm_admin', name => 'CM Admin', email => 'cm_admin@test.local', user_type => 'admin', password => 'x' } );
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'CM Studio', slug => $SLUG, users => [$admin] } );
accept_solo( $db, $tenant );
join_tenant( $dao, $admin, undef, $SLUG );
my $studio = $dao->connect_schema($SLUG)->db;

my $t = Test::Registry::Mojo->new('Registry');
authenticate_as( $t, $admin );
my %host = ( Host => "$SLUG.localhost" );

# One payer in a program, and 199 of the 200 bulk emails spent: one left.
my $payer   = Test::Registry::Fixtures::create_user( $studio, { username => 'cm_payer', name => 'Payer', user_type => 'parent', email => 'cm_payer@test.local' } );
my $session = make_session($studio);
my $child   = Registry::DAO::Family->add_child( $studio, $payer->id, { child_name => 'Kid', birth_date => '2018-01-01', grade => '3',
    medical_info => {}, emergency_contact => { name => 'Parent', phone => '555' } } );
book_child( $studio, $session, session_offer( $studio, $session ), $payer->id, $child->id );
my $project = $studio->select( 'events', 'project_id', { session_resource_id => $session->id } )->hash->{project_id};
Registry::DAO::MeteringEvent->record( $studio, { meter_key => 'email_sends', resource => 'email sending', source_kind => 'notification',
    source_id => $db->query('SELECT gen_random_uuid()')->array->[0], labels => { type => 'message_announcement', bulk => true } } ) for 1 .. 200;
sub messages () { $studio->query('SELECT count(*) FROM messages')->array->[0] }

my $copy = 'This message goes to 1 family and you have 0 bulk emails left. Verify your domain to send without a limit.';

subtest 'the compose page flashes the refusal with a link to verify a domain' => sub {
    $t->post_ok( '/messages' => { %host, Accept => 'text/html' } => form => { scope => 'program', program_id => $project, message_type => 'announcement',
        subject => 'Hi', body => 'Note', send_now => 1 } )->status_is(302);
    $t->get_ok( '/messages' => \%host )->status_is(200)
        ->text_like( '.alert p' => qr/\Q$copy\E/ )->element_exists('.alert a[href="/admin/domains"]');
    is messages(), 0, 'nothing was sent';
};

subtest 'the dashboard answers 422 with the copy and the verify link' => sub {
    $t->post_ok( '/admin/dashboard/send_bulk_message' => { %host, Accept => 'application/json' } => form => {
        scope => "program_$project", subject => 'Hi', message => 'Note', message_type => 'announcement' } )
      ->status_is(422)->json_is( '/error' => $copy )->json_is( '/verify_url' => '/admin/domains' );
};

subtest 'compose as JSON answers 422 too' => sub {
    $t->post_ok( '/messages' => { %host, Accept => 'application/json' } => form => { scope => 'program', program_id => $project,
        message_type => 'announcement', subject => 'Hi', body => 'Note', send_now => 1 } )
      ->status_is(422)->json_is( '/verify_url' => '/admin/domains' );
};

subtest 'an emergency is not refused' => sub {
    $t->post_ok( '/admin/dashboard/send_bulk_message' => { %host, Accept => 'application/json' } => form => {
        scope => "program_$project", subject => 'Hi', message => 'Note', message_type => 'emergency' } )->status_is(200);
};

# A teacher is staff (ADR 008); instructor was never a role. check_tenant_user_role refuses one now, so the
# row is written as a database from before that CHECK could hold it, and it must grant nothing.
subtest 'legacy instructor gains nothing' => sub {
    my $legacy = $dao->create( User => { username => 'cm_legacy', name => 'Legacy', email => 'cm_legacy@test.local', user_type => 'parent', password => 'x' } );
    join_tenant( $dao, $legacy, 'parent', $SLUG );
    $db->query('ALTER TABLE registry.tenant_users DROP CONSTRAINT check_tenant_user_role');
    $db->query( q{UPDATE registry.tenant_users SET role = 'instructor' WHERE user_id = ?}, $legacy->id );
    is Registry::DAO::Tenant->role_in( $db, $SLUG, $legacy->id ), 'instructor', 'the membership holds the legacy role';

    my $sent = $studio->query('SELECT id FROM messages LIMIT 1')->hash->{id};
    my $lt   = Test::Registry::Mojo->new('Registry');
    authenticate_as( $lt, $legacy );
    my $before = messages();

    $lt->get_ok( '/messages' => \%host )->status_is(403);
    $lt->post_ok( '/messages' => { %host, Accept => 'application/json' } => form => { scope => 'program', program_id => $project,
        message_type => 'announcement', subject => 'Hi', body => 'Note', send_now => 1 } )->status_is(403);
    is messages(), $before, 'nothing was sent';
    $lt->get_ok( "/messages/preview_recipients?scope=program&program_id=$project" => \%host )->status_is(403);
    $lt->get_ok( "/messages/$sent" => \%host )->status_is(403);
    $lt->post_ok( "/messages/$sent/cancel" => \%host )->status_is(403);
    $lt->get_ok( '/admin/dashboard' => \%host )->status_is(403);
    $lt->get_ok( '/teacher/' => \%host )->status_is(403);
    is $lt->app->build_controller->started_by( { user => { id => $legacy->id }, role => 'instructor' } ), 'parent',
        'a run started by the legacy role is a family run, not staff';
};

done_testing;
