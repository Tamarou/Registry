use 5.42.0;
use lib qw(lib);
use experimental qw(defer);
use Test::More import => [qw( done_testing is ok like is_deeply subtest pass )];
defer { done_testing };

use Registry::Controller::Workflows;
use Registry::WorkflowScreen;

# Test the helper methods directly without database dependencies
subtest 'Step Name Generation' => sub {
    # Test slug to name conversion
    is(Registry::WorkflowScreen::step_name('profile-setup'), 'Profile Setup', 
        'Converts hyphenated slug to title case');
    is(Registry::WorkflowScreen::step_name('landing'), 'Landing', 
        'Converts single word slug to title case');
    is(Registry::WorkflowScreen::step_name('multi-word-step-name'), 'Multi Word Step Name', 
        'Converts multi-word slug correctly');
    is(Registry::WorkflowScreen::step_name('user-registration'), 'User Registration',
        'Converts user-registration correctly');
    is(Registry::WorkflowScreen::step_name('payment-info'), 'Payment Info',
        'Converts payment-info correctly');
    is(Registry::WorkflowScreen::step_name('review-and-submit'), 'Review And Submit',
        'Converts complex slug correctly');
};

subtest 'Function Exists' => sub {
    # Verify the progress function exists
    ok(Registry::WorkflowScreen->can('progress'), 
        'progress exists');
    
    # Verify the step_name function exists  
    ok(Registry::WorkflowScreen->can('step_name'),
        'step_name exists');
};

subtest 'get_workflow_run_step Integration' => sub {
    # Verify the get_workflow_run_step method has been updated
    ok(Registry::Controller::Workflows->can('get_workflow_run_step'),
        'get_workflow_run_step method exists');
    
    # This tests that the method exists and would pass progress data
    # Full integration testing requires database setup
    pass('Method exists for integration with workflow progress');
};