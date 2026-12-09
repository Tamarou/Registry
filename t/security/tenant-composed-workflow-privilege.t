#!/usr/bin/env perl
# ABOUTME: The workflow builder composes workflows from step classes, so only an admin may reach or run it.
# ABOUTME: Staff are refused at every entry and make no run; an admin still gets in (perigrin, 2026-12-09).
use 5.42.0;
use warnings;
use utf8;
use experimental 'signatures';

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw(accept_solo);
use Test::Registry::DB;
use Test::Registry::Helpers qw(authenticate_as import_all_workflows);
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

import_all_workflows($dao);
sub person ( $username, $role ) {
    return Registry::DAO::User->create( $db, {
        username => $username, name => "\u$username", user_type => $role,
        email    => "$username\@builder.test",
    } );
}

# Provisioning copies each user in and makes them a member with their user_type as role.
my $admin = person( 'builder_admin', 'admin' );
my $staff = person( 'builder_staff', 'staff' );
accept_solo( $db, Registry::DAO::Tenant->provision( $db,
    { name => 'Builder Studio', slug => 'builder_studio', users => [ $admin, $staff ] } ) );
my $HOST     = { Host => 'builder_studio.localhost' };
my $here_dao = $dao->connect_schema('builder_studio');

sub app_as ($user) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user );
    return $t;
}

# The newest run of the builder in this studio, or undef when it has none.
sub latest_run_id {
    my $run = Registry::DAO::WorkflowRun->find( $here_dao->db,
        { workflow_id => $here_dao->find( 'Registry::DAO::Workflow', { slug => 'workflow-creation' } )->id } );
    return $run && $run->id;
}

is_deeply $dao->find( 'Registry::DAO::Workflow', { slug => 'workflow-creation' } )->roles,
  ['admin'], 'the shipped workflow-creation is for admin alone';

subtest 'staff can neither reach nor run the builder' => sub {
    my $before = latest_run_id();
    my $t      = app_as($staff);
    $t->get_ok( '/workflow-creation' => $HOST )->status_is(403);
    $t->post_ok( '/workflow-creation' => $HOST => form => {} )->status_is(403);
    is latest_run_id(), $before, 'no run was created';
};

subtest 'an admin still gets in and can run it' => sub {
    my $t = app_as($admin);
    $t->get_ok( '/workflow-creation' => $HOST )->status_is(200);
    $t->post_ok( '/workflow-creation' => $HOST => form => {} )->status_is(302);
    my ($run_url) = $t->tx->res->headers->location =~ m{(/workflow-creation/[^/]+/[^/]+)\z};
    ok $run_url, 'and is sent to a step of its run';
    app_as($staff)->get_ok( $run_url => $HOST )->status_is( 403, 'staff cannot open that run' );
    app_as($staff)->post_ok( $run_url => $HOST => form => {} )->status_is( 403, 'or continue it' );
};

done_testing;
