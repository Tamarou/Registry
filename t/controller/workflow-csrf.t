#!/usr/bin/env perl
# ABOUTME: Tests that a workflow page loads csrf.js, which puts the CSRF token in forms and HTMX requests.
# ABOUTME: The shell loads it once for every page; app-layout.t checks what the file holds.

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;

use Registry;

# Setup test database
my $t_db = Test::Registry::DB->new;
my $db = $t_db->db;

# Import tenant-signup workflow
$db->import_workflows(['workflows/tenant-signup.yml']);

# Create test app
my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper(dao => sub { $db });

subtest 'a workflow page loads csrf.js' => sub {
    $t->get_ok('/tenant-signup')
      ->status_is(200)
      ->element_exists( 'body[data-layout="workflow"]', 'the page is on the workflow layout' )
      ->element_count_is( 'script[src$="/js/csrf.js"]', 1, 'and loads the file once' );
};

done_testing;
