#!/usr/bin/env perl
# ABOUTME: Tests the people screen's finances control: admins grant and revoke it, staff cannot reach it.
# ABOUTME: The control appears on staff rows only, and only for an admin looking at them.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo );
use Test::Registry::Connector qw( connector_tenant );
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
# The people screen is user-creation's landing page: the tenant holds Solo, which brings its copy.
import_all_workflows($dao);
my $slug = 'finctl';
my $p    = connector_tenant( $dao, $slug );
accept_solo( $db, $p->{tenant} );
my $op = Registry::DAO::User->create( $db, { username => 'finctl_op', name => 'Op', user_type => 'admin', email => 'op@connector.test' } );
Test::Registry::Helpers::join_tenant( $db, $op, 'admin', 'registry' );
$p->{platform_admin} = $op;
my $host = { Host => "$slug.localhost" };

sub app_as ($user) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user );
    return $t;
}

sub sees ($user) { Registry::DAO::Tenant->can_see_finances( $db, $slug, $user->id ) ? 1 : 0 }

subtest 'an admin grants and revokes finances on the people screen' => sub {
    my $t  = app_as( $p->{admin} );
    my $id = $p->{staff}->id;
    $t->post_ok( "/admin/people/$id/finances" => $host => form => { finances => 1 } )->status_is(302);
    is sees( $p->{staff} ), 1, 'granted';
    $t->post_ok( "/admin/people/$id/finances" => $host => form => { finances => 0 } )->status_is(302);
    is sees( $p->{staff} ), 0, 'revoked';
    my $pid = $p->{parent}->id;
    $t->post_ok( "/admin/people/$pid/finances" => $host => form => { finances => 1 } )->status_is(302);
    is sees( $p->{parent} ), 0, 'a parent cannot be granted it';
    is $db->query( "SELECT finances FROM $slug.users WHERE id = ?", $pid )->array->[0], 0, 'the column stayed false';
    $t->get_ok( '/user-creation' => $host )->content_like( qr/Finances is a permission for staff/, 'and the refusal was flashed' );
};

subtest 'staff are refused the finances route' => sub {
    my $t  = app_as( $p->{staff} );
    my $id = $p->{staff}->id;
    $t->post_ok( "/admin/people/$id/finances" => $host => form => { finances => 1 } )->status_is(403);
    is sees( $p->{staff} ), 0, 'and nothing changed';
};

subtest 'the finances control is shown to admins on staff rows only' => sub {
    my $t = app_as( $p->{admin} );
    $t->get_ok( '/user-creation' => $host )->status_is(200);
    my ( $sid, $aid ) = ( $p->{staff}->id, $p->{admin}->id );
    $t->element_exists( qq{form[action\$="/admin/people/$sid/finances"] input[name="finances"]}, 'on a staff row' )
      ->element_exists_not( qq{form[action\$="/admin/people/$aid/finances"]}, 'not on an admin row' )
      ->text_like( 'label[for="finances-' . $sid . '"]', qr/Can see finances/ );

    app_as( $p->{staff} )->get_ok( '/user-creation' => $host )->status_is(200)
      ->element_exists_not( 'form[action$="/finances"]', 'staff are not shown it' );
};

subtest 'finance staff cannot grant or revoke' => sub {
    my $t = app_as( $p->{finance_staff} );
    for my $v ( 0, 1 ) {
        $t->post_ok( "/admin/people/@{[ $p->{staff}->id ]}/finances" => $host => form => { finances => $v } )->status_is(403);
    }
    is sees( $p->{staff} ), 0, 'nobody was granted';
    $t->post_ok( "/admin/people/@{[ $p->{finance_staff}->id ]}/finances" => $host => form => { finances => 0 } )->status_is(403);
    is sees( $p->{finance_staff} ), 1, 'nor revoked';
};

subtest 'an admin of another tenant is refused here' => sub {
    my $other = connector_tenant( $dao, 'finctl_b' );
    my $t = app_as( $other->{admin} );
    $t->post_ok( "/admin/people/@{[ $p->{staff}->id ]}/finances" => $host => form => { finances => 1 } )->status_is(403);
    is sees( $p->{staff} ), 0, 'nothing changed';
};

subtest 'an operator acting as the tenant is refused' => sub {
    # An operator is an admin of the platform tenant. Acting as a studio through
    # X-As-Tenant gives them no role in it, so the admin-only route refuses them.
    my $t = app_as( $p->{platform_admin} );
    $t->post_ok( "/admin/people/@{[ $p->{staff}->id ]}/finances" => { 'X-As-Tenant' => $slug } => form => { finances => 1 } )
      ->status_is(403);
    is sees( $p->{staff} ), 0, 'nothing changed';
};

done_testing;
