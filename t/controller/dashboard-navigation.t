#!/usr/bin/env perl
# ABOUTME: Tests that the dashboard renders in the shell with role-aware navigation: the viewer's home menu and Settings.
# ABOUTME: Validates admin and staff users see the links their roles admit, and no others.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw(done_testing ok subtest)];
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Helpers qw(authenticate_as import_all_workflows);
use Test::Registry::Helpers qw(join_tenant);

my $test_db = Test::Registry::DB->new;
my $dao = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

import_all_workflows($dao);

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper(dao => sub { $dao });

# Create users with different roles
my $admin = $dao->create(User => { username => 'nav_admin', user_type => 'admin', name => 'Admin User', email => 'admin@test.com' });
my $staff = $dao->create(User => { username => 'nav_teacher', user_type => 'staff', name => 'Teacher User', email => 'teacher@test.com' });

subtest 'admin sees full navigation on dashboard' => sub {
    join_tenant( $dao, $admin );
    authenticate_as($t, $admin);

    $t->get_ok('/admin/dashboard')
      ->status_is(200)
      ->element_exists('header.shell-bar', 'Dashboard has the shell bar')
      ->element_exists('a.shell-brand[href="/platform-dashboard"]', 'The brand links the admin home')
      ->element_exists('#shell-sheet a[data-menu-entry][href="/user-creation"]', 'The menu has people')
      ->element_exists('#shell-sheet a[data-menu-entry][href="/offer-publishing"]', 'The menu has payments')
      ->element_exists('#home-settings a[href="/admin/domains"]', 'Settings has domain management')
      ->element_exists('#home-settings a[href="/admin/brand"]', 'Settings has the brand');
};

subtest 'teacher sees limited navigation on their home' => sub {
    join_tenant( $dao, $staff );
    # Its own client: authenticate_as keeps the first user a client's session names.
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper(dao => sub { $dao });
    authenticate_as($t, $staff);

    $t->get_ok('/teacher/')->status_is( 302, 'the teacher page is their home now' )
      ->header_is( Location => '/admin-dashboard', 'the admin and staff home' );
    $t->get_ok('/admin-dashboard')
      ->status_is(200)
      ->element_exists('header.shell-bar', 'Dashboard has the shell bar')
      ->element_exists('a.shell-brand[href="/admin-dashboard"]', 'The brand links the staff home')
      ->element_exists_not('a[href="/admin/domains"]', 'No domain management link')
      ->element_exists_not('a[href="/admin/brand"]', 'No brand link');
};

subtest 'navigation shows current user context' => sub {
    join_tenant( $dao, $admin );
    authenticate_as($t, $admin);

    # The menu is the viewer's own home's: what the admin sees, staff are not offered.
    $t->get_ok('/admin/dashboard')
      ->status_is(200)
      ->element_exists('#shell-sheet a[data-menu-entry][href="/platform-tenants"]', "The admin's home menu");
};
