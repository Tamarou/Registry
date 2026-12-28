#!/usr/bin/env perl
# ABOUTME: The shell's rendered menu, for each persona, equals their home's metadata menu read from the database and filtered by the run gate.
# ABOUTME: No link list is written here: changing a home with set_home changes both sides, and roles see only the entries the gate admits.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $platform = Registry::DAO::Tenant->platform($db);
my $alex     = $platform->primary_user($db);

# A tenant holding Solo, with an admin, a member of staff, a parent and a student.
my $slug   = 'nav_tenant';
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Nav Tenant', slug => $slug, users => [] } );
accept_solo( $db, $tenant );
my %on_tenant;
for my $role (qw( admin staff parent student )) {
    $on_tenant{$role} = Registry::DAO::User->create( $db,
        { username => "nav_$role", name => "Nav \u$role", user_type => $role, email => "$role\@nav-tenant.test" } );
    $tenant->add_user( $db, $on_tenant{$role}, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $on_tenant{$role}->id );
}
my $tdb = Registry::DAO->new( url => $test_db->uri, schema => $slug )->db;

# Each persona: who they are, the host they work on, and the schema their home lives in.
my @PERSONAS = (
    { name => 'platform admin', user => $alex,              role => 'admin',  tenant => 'registry', host => 'localhost',       db => $db  },
    { name => 'tenant admin',   user => $on_tenant{admin},  role => 'admin',  tenant => $slug,      host => "$slug.localhost", db => $tdb },
    { name => 'staff',          user => $on_tenant{staff},  role => 'staff',  tenant => $slug,      host => "$slug.localhost", db => $tdb },
    { name => 'parent',         user => $on_tenant{parent}, role => 'parent', tenant => $slug,      host => "$slug.localhost", db => $tdb },
    { name => 'student',        user => $on_tenant{student}, role => 'student', tenant => $slug,    host => "$slug.localhost", db => $tdb },
);
my %persona = map { $_->{name} => $_ } @PERSONAS;

sub requester ($p) { { user => { id => $p->{user}->id }, role => $p->{role}, tenant => $p->{tenant} } }

# A fresh controller on the persona's host, for asking the app's own questions (home_for, the gate).
sub controller_for ($p) {
    my $c = Test::Registry::Mojo->new('Registry')->app->build_controller;
    $c->req->headers->host( $p->{host} );
    return $c;
}

# The persona's home, as the app resolves it.
sub home_slug ($p) {
    my $home = controller_for($p)->home_for( requester($p) );
    return $home && $home->slug;
}

# What the menu should be: the home's `menu` metadata as stored, each entry the gate admits, in order.
sub expected_menu ($p) {
    my $home = home_slug($p) // return [];
    my $meta = Registry::DAO::Workflow->home_of( $p->{db}, $home );
    my $c    = controller_for($p);
    return [ map {"/$_->{slug}"} grep { $c->may_start_workflow( $_->{slug}, requester($p) ) } ( $meta->{menu} // [] )->@* ];
}

# What the menu is: the shell's sheet on the persona's home page.
sub rendered_menu ($p) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $p->{user} );
    my $url = controller_for($p)->home_url( requester($p) );
    $t->get_ok( $url => { Host => $p->{host} } )->status_is( 200, "$p->{name}: the home at $url renders" )
      ->element_exists( 'header.shell-bar', "$p->{name}: in the shell" );
    return $t->tx->res->dom->find('#shell-nav a[data-menu-entry]')->map( attr => 'href' )->to_array;
}

subtest 'menu equals gated home menu' => sub {
    for my $p (@PERSONAS) {
        ok defined home_slug($p), "$p->{name}: has a home";
        my $expected = expected_menu($p);
        ok scalar @$expected, "$p->{name}: the home's gated menu has entries";
        is_deeply rendered_menu($p), $expected, "$p->{name}: the rendered menu is the home's menu the gate admits, in order";
    }
};

subtest 'menu follows set_home' => sub {
    my $staff  = $persona{staff};
    my $home   = home_slug($staff);
    my $before = Registry::DAO::Workflow->home_of( $tdb, $home );
    my $was    = expected_menu($staff);

    # Reversed, less its last entry: a different list, in a different order.
    my @menu = reverse $before->{menu}->@*;
    pop @menu;
    Registry::DAO::Workflow->set_home( $tdb, $home, { %$before, menu => \@menu } );

    my $now = expected_menu($staff);
    isnt "@$now", "@$was", 'the expectation changed with the stored home';
    is_deeply rendered_menu($staff), $now, 'and the rendered menu changed with it';

    Registry::DAO::Workflow->set_home( $tdb, $home, $before );
    is_deeply rendered_menu($staff), $was, 'restoring the home restores the menu';
};

subtest 'roles see only their entries' => sub {
    # The admin home's entries whose workflow rows do not admit staff, read from the database.
    my $admin_home   = home_slug( $persona{'tenant admin'} );
    my @entries      = map {"/$_->{slug}"} Registry::DAO::Workflow->home_of( $tdb, $admin_home )->{menu}->@*;
    my %admits_staff = map { ( "/$_->{slug}" => 1 ) }
        $tdb->query(q{SELECT slug FROM workflows WHERE public OR roles @> '{staff}'})->hashes->@*;
    my @admin_only = grep { !$admits_staff{$_} } @entries;
    ok scalar @admin_only, 'the admin home lists entries only admins may start';

    my %staff_sees = map { $_ => 1 } rendered_menu( $persona{staff} )->@*;
    ok !$staff_sees{$_}, "staff do not see $_" for @admin_only;
    ok $admits_staff{$_}, "staff see $_, which admits staff" for sort keys %staff_sees;

    my $staff_entries = expected_menu( $persona{staff} );
    ok scalar @$staff_entries, 'staff have entries of their own';
    my %parent_sees = map { $_ => 1 } rendered_menu( $persona{parent} )->@*;
    ok scalar %parent_sees, 'parents have entries of their own';
    ok !$parent_sees{$_}, "parents do not see $_" for @$staff_entries;

    # A student shares the family home and sees only the entries whose rows admit students:
    # refund and change admit parents, not students (the author's reading, D11, for perigrin).
    my %student_sees = map { $_ => 1 } rendered_menu( $persona{student} )->@*;
    ok scalar %student_sees, 'students have entries of their own';
    ok !$student_sees{$_}, "students do not see $_" for @$staff_entries, qw( /entitlement-change /entitlement-refund );
    ok $parent_sees{$_}, "and a parent does see $_" for qw( /entitlement-change /entitlement-refund );
};

done_testing;
