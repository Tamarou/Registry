#!/usr/bin/env perl
# ABOUTME: Alex (platform owner) journey: /health probes the database for the monitor.
# ABOUTME: The sweeps that reach every tenant are covered in t/job/recurring-sweeps-cover-platform.t.
use 5.42.0;

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw( done_testing subtest )];
defer { done_testing };

use Test::Registry::Mojo;
use Test::Registry::DB;

my $test_db = Test::Registry::DB->new;
$ENV{DB_URL} = $test_db->uri;

subtest '/health: probes DB and returns ok' => sub {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->get_ok('/health')
      ->status_is(200)
      ->json_is('/status', 'ok')
      ->json_is('/db',     'ok');
};

$test_db->cleanup_test_database;
