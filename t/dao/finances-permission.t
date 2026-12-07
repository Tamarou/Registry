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

done_testing;
