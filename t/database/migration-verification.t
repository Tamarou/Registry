#!/usr/bin/env perl
# ABOUTME: Tests database migration verification scripts to ensure they work correctly
# ABOUTME: Verifies that all Sqitch verify scripts execute without errors

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use App::Sqitch;
use Test::Registry::Postgres;

# Create a temporary test database
my $pgsql = test_postgresql() or plan skip_all => $Test::PostgreSQL::errstr;
my $target_uri = $pgsql->uri;
my $fresh_pgsql = test_postgresql() or plan skip_all => $Test::PostgreSQL::errstr;

# Use App::Sqitch with command-line style arguments
my $sqitch = App::Sqitch->new();

subtest 'Deploy all migrations' => sub {
    lives_ok {
        $sqitch->run('sqitch', 'deploy', '-t', $target_uri);
    } 'All migrations deploy successfully';
};

subtest 'Verify all migrations' => sub {
    lives_ok {
        $sqitch->run('sqitch', 'verify', '-t', $target_uri);
    } 'All verification scripts run successfully';

    # Test individual verification scripts that were problematic
    my @critical_verifications = qw(
        events-and-sessions
        summer-camp-module
        fix-tenant-workflows
        schema-based-multitennancy
        outcomes
        edit-template-workflow
    );

    for my $change (@critical_verifications) {
        lives_ok {
            $sqitch->run('sqitch', 'verify', '-t', $target_uri, $change);
        } "Verification for $change runs successfully";
    }
};

# Rollback is graded by t/database/revert-round-trip.t, which for each listed
# change deploys to its parent, deploys the change, reverts it, and diffs the
# schema dumps.  Asserting it again here would only duplicate a full deploy.

subtest 'Fresh database deployment' => sub {
    # Deploy from scratch into the second database made at the top
    my $fresh_uri = $fresh_pgsql->uri;

    my $fresh_sqitch = App::Sqitch->new();

    lives_ok {
        $fresh_sqitch->run('sqitch', 'deploy', '-t', $fresh_uri);
    } 'Fresh database deployment succeeds';

    lives_ok {
        $fresh_sqitch->run('sqitch', 'verify', '-t', $fresh_uri);
    } 'Fresh database verification succeeds';
};

done_testing;