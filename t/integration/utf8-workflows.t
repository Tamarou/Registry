#!/usr/bin/env perl
# ABOUTME: Test UTF-8 handling in Registry workflow system
# ABOUTME: Ensures proper encoding in workflows and database storage

use 5.42.0;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More;
use Test2::Plugin::UTF8;    # test names here are non-ASCII; give TAP a UTF-8 layer
use Test::Mojo;
use Test::Registry::DB;


# Set up test database
my $test_db = Test::Registry::DB->new();
my $dao = $test_db->db;

# Initialize test app with the test database
$ENV{DB_URL} = $test_db->uri;
my $t = Test::Mojo->new('Registry');

subtest 'Workflow with UTF-8 data' => sub {
    # Create workflow with UTF-8 name and description
    my $workflow = $dao->create('Registry::DAO::Workflow' => {
        name => 'Café Registration - 咖啡注册',
        slug => 'test-utf8-workflow',
        description => 'Test workflow for UTF-8: niño, café, 测试',
    });

    ok($workflow, 'Workflow created');
    is($workflow->name, 'Café Registration - 咖啡注册', 'UTF-8 name preserved');
    like($workflow->description, qr/niño, café, 测试/, 'UTF-8 description preserved');

    # Create workflow step with UTF-8 description
    my $step = Registry::DAO::WorkflowStep->create($dao->db, {
        workflow_id => $workflow->id,
        slug        => 'input',
        description => 'Entrée des données - 数据输入',
        class       => 'Registry::DAO::WorkflowStep',
    });

    ok($step, 'Step created');
    is($step->description, 'Entrée des données - 数据输入', 'UTF-8 step description preserved');

    # Update workflow with first step
    $dao->db->update(
        'workflows',
        { first_step => 'input' },
        { id => $workflow->id }
    );

    # Create and process run with UTF-8 data
    my $run = $workflow->new_run($dao->db);
    ok($run, 'Run created');

    my $utf8_data = {
        name => 'José García',
        café => 'Café Société',
        notes => '注意事項: テスト',
        emoji => '🎉🚀',
    };

    $run->process($dao->db, $step, $utf8_data);

    # Check data is preserved
    my $stored_data = $run->data;
    is($stored_data->{name}, 'José García', 'UTF-8 name in run data');
    is($stored_data->{café}, 'Café Société', 'UTF-8 café in run data');
    is($stored_data->{notes}, '注意事項: テスト', 'Japanese notes in run data');
    is($stored_data->{emoji}, '🎉🚀', 'Emoji in run data');
};

# Note: Additional integration tests for workflow rendering would require
# full workflow controller setup, which is beyond the scope of UTF-8 testing.
# The database storage and retrieval tests above verify that UTF-8 works
# correctly in the core workflow data handling.

done_testing;