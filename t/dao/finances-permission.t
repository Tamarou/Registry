#!/usr/bin/env perl
# ABOUTME: Tests who may see a tenant's money: admins always, staff only when an admin grants it, nobody else.
# ABOUTME: The flag lives on each studio's users table, so a staff member local to one studio can hold it.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant );
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Test::Registry::Helpers qw( join_tenant );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $slug    = 'fin_studio';
my $p       = connector_tenant( $dao, $slug );
my $tdb     = $dao->connect_schema($slug)->db;
my $Tenant  = 'Registry::DAO::Tenant';

subtest 'admins see finances without the flag' => sub {
    ok $Tenant->can_see_finances( $db, $slug, $p->{admin}->id );
};

subtest 'staff see finances only when granted' => sub {
    ok !$Tenant->can_see_finances( $db, $slug, $p->{staff}->id );
    ok  $Tenant->can_see_finances( $db, $slug, $p->{finance_staff}->id );
};

subtest 'parents and strangers never do, even with the flag set' => sub {
    $db->query( "UPDATE $slug.users SET finances = true WHERE id = ?", $p->{parent}->id );
    ok !$Tenant->can_see_finances( $db, $slug, $p->{parent}->id ), 'a parent with the flag';
    my $stranger = $db->query('SELECT gen_random_uuid()')->array->[0];
    ok !$Tenant->can_see_finances( $db, $slug, $stranger ), 'a stranger';
    ok !$Tenant->can_see_finances( $db, $slug, undef ), 'nobody';
    $db->query( "UPDATE $slug.users SET finances = false WHERE id = ?", $p->{parent}->id );
};

subtest 'only an admin can grant or revoke' => sub {
    throws_ok { $p->{staff}->set_finances( $tdb, 1, $p->{finance_staff} ) } qr/Only an administrator/;
    throws_ok { $p->{finance_staff}->set_finances( $tdb, 0, $p->{finance_staff} ) } qr/Only an administrator/;
    ok $Tenant->can_see_finances( $db, $slug, $p->{finance_staff}->id ), 'nothing changed';
};

subtest 'finances cannot be granted to a parent' => sub {
    throws_ok { $p->{parent}->set_finances( $tdb, 1, $p->{admin} ) } qr/permission for staff/;
    lives_ok  { $p->{parent}->set_finances( $tdb, 0, $p->{admin} ) } 'revoking is always allowed';
};

subtest 'a revoke takes effect on the next check' => sub {
    lives_ok { $p->{finance_staff}->set_finances( $tdb, 0, $p->{admin} ) };
    ok !$Tenant->can_see_finances( $db, $slug, $p->{finance_staff}->id );
    lives_ok { $p->{finance_staff}->set_finances( $tdb, 0, $p->{admin} ) } 'idempotent';
    $p->{finance_staff}->set_finances( $tdb, 1, $p->{admin} );
    ok $Tenant->can_see_finances( $db, $slug, $p->{finance_staff}->id ), 'and a grant likewise';
};

subtest 'a staff member local to the tenant schema can hold it' => sub {
    my $local = Registry::DAO::User->create( $tdb, {
        username => 'fin_local', name => 'Local', user_type => 'staff', email => 'fin-local@connector.test',
    } );
    is $db->query( 'SELECT COUNT(*) FROM registry.tenant_users WHERE user_id = ?', $local->id )->array->[0], 0,
        'no membership row';
    ok !$Tenant->can_see_finances( $db, $slug, $local->id );
    $local->set_finances( $tdb, 1, $p->{admin} );
    ok $Tenant->can_see_finances( $db, $slug, $local->id );
};

subtest 'a demotion takes the permission with it' => sub {
    my $u = $p->{finance_staff};
    $u->change_role( $tdb, 'parent', $p->{admin} );
    $u->change_role( $tdb, 'staff', $p->{staff} );    # plain staff promote them back
    ok !$Tenant->can_see_finances( $db, $slug, $u->id ), 'no re-grant, no money';
    is $db->query( "SELECT finances FROM $slug.users WHERE id = ?", $u->id )->array->[0], 0, 'the flag is cleared';
    $u->set_finances( $tdb, 1, $p->{admin} );    # restore for later subtests
};

subtest 'a copy into another tenant never inherits the flag' => sub {
    my $u = $p->{finance_staff};
    $db->query( 'UPDATE registry.users SET finances = true WHERE id = ?', $u->id );
    my $other = 'fin_copy';
    Registry::DAO::Tenant->provision( $db, { name => 'Copy', slug => $other, users => [ $u ] } );
    is $db->query( "SELECT finances FROM $other.users WHERE id = ?", $u->id )->array->[0], 0, 'provision';
    $db->query( "DELETE FROM $other.user_profiles WHERE user_id = ?", $u->id );
    $db->query( "DELETE FROM $other.users WHERE id = ?", $u->id );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $other, $u->id );
    is $db->query( "SELECT finances FROM $other.users WHERE id = ?", $u->id )->array->[0], 0, 'copy_user';
    $db->query( 'UPDATE registry.users SET finances = false WHERE id = ?', $u->id );
};

subtest 'a flag in one tenant grants nothing in another' => sub {
    my $b = connector_tenant( $dao, 'fin_b' );
    my $u = $p->{finance_staff};
    join_tenant( $db, $u, 'staff', 'fin_b' );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'fin_b', $u->id );
    ok  $Tenant->can_see_finances( $db, $slug,  $u->id ), 'here';
    ok !$Tenant->can_see_finances( $db, 'fin_b', $u->id ), 'not there';
    ok  $Tenant->can_see_finances( $db, 'fin_b', $b->{finance_staff}->id ), 'their own finance staff still do';
};

subtest 'connector_tenant takes a Registry::DAO or a database handle' => sub {
    for my $arg ( [ $dao, 'fin_arg_dao' ], [ $db, 'fin_arg_db' ] ) {
        my $m = connector_tenant( @$arg );
        ok $Tenant->can_see_finances( $db, $arg->[1], $m->{finance_staff}->id ), ref $arg->[0];
        ok !$Tenant->can_see_finances( $db, $arg->[1], $m->{staff}->id );
    }
};

done_testing;
