use 5.42.0;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw( done_testing is ok like is_deeply subtest )];
defer { done_testing };

use Registry::DAO;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Mojo;
use Mojo::Transaction::HTTP;
use Registry::Controller::Workflows;
use Registry::WorkflowScreen;

# Set up test data
my $test_db = Test::Registry::DB->new();
my $dao = $test_db->db;
my $db  = $dao->db;
my $fixtures = Test::Registry::Fixtures->new( dao => $dao );

# The real Workflows controller on the real app, answering dao with the test DAO.
my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub ( $c, @ ) { $dao } );
my @txs;    # a controller holds its transaction weakly
sub controller () {
    push @txs, Mojo::Transaction::HTTP->new;
    Registry::Controller::Workflows->new( app => $t->app, tx => $txs[-1] );
}

# Test the workflow progress functionality
subtest 'Workflow Progress Data Generation' => sub {
    # Create a test workflow with multiple steps
    my $workflow = $dao->create( Workflow => {
        slug => 'test-progress-workflow',
        name => 'Test Progress Workflow',
        description => 'Test workflow for progress indicator'
    });
    
    # Create workflow steps in specific order
    my $step1 = $workflow->add_step( $db, {
        slug => 'landing',
        description => 'Welcome Step',
        class => 'Registry::DAO::WorkflowStep'
    });
    
    my $step2 = $workflow->add_step( $db, {
        slug => 'profile',
        description => 'Profile Information',
        class => 'Registry::DAO::WorkflowStep'
    });
    
    my $step3 = $workflow->add_step( $db, {
        slug => 'review',
        description => 'Review Details',
        class => 'Registry::DAO::WorkflowStep'
    });
    
    my $step4 = $workflow->add_step( $db, {
        slug => 'complete',
        description => 'Completion',
        class => 'Registry::DAO::WorkflowStep'
    });
    
    # Create a workflow run
    my $run = $dao->create( WorkflowRun => {
        workflow_id => $workflow->id,
        latest_step_id => $step2->id,  # Currently on step 2
        data => { test_data => 'value' }
    });
    
    # The real controller, whose routes the progress is told with
    my $controller = controller();
    
    # Test progress data for step 2 (current step)
    my $progress = Registry::WorkflowScreen::progress($controller, $run, $step2);
    
    is($progress->{current_step}, 2, 'Current step position is correct');
    is($progress->{total_steps}, 4, 'Total steps count is correct');
    
    my @step_names = split(',', $progress->{step_names});
    is_deeply(\@step_names, ['Welcome Step', 'Profile Information', 'Review Details', 'Completion'], 
        'Step names are correct');
    
    my @completed_steps = split(',', $progress->{completed_steps});
    is_deeply(\@completed_steps, ['1'], 'Completed steps are correct (only step 1)');
    
    # Test URLs are generated for completed steps only
    my @step_urls = split(',', $progress->{step_urls}, -1);
    ok($step_urls[0], 'URL generated for completed step 1');
    is($step_urls[1], '', 'No URL for current step 2');
    is($step_urls[2], '', 'No URL for future step 3');
    is($step_urls[3], '', 'No URL for future step 4');
};

subtest 'Step Name Generation' => sub {
    # Test slug to name conversion
    is(Registry::WorkflowScreen::step_name('profile-setup'), 'Profile Setup', 
        'Converts hyphenated slug to title case');
    is(Registry::WorkflowScreen::step_name('landing'), 'Landing', 
        'Converts single word slug to title case');
    is(Registry::WorkflowScreen::step_name('multi-word-step-name'), 'Multi Word Step Name', 
        'Converts multi-word slug correctly');
};

subtest 'Progress with Auto-generated Step Names' => sub {
    # Create workflow with steps that have auto-generated descriptions
    my $workflow = $dao->create( Workflow => {
        slug => 'auto-name-workflow',
        name => 'Auto Name Workflow',
        description => 'Workflow with auto-generated step names',
    });
    
    my $step1 = $workflow->add_step( $db, {
        slug => 'user-registration',
        description => undef,  # No description: the name comes from the slug
        
        class => 'Registry::DAO::WorkflowStep'
    });
    
    my $step2 = $workflow->add_step( $db, {
        slug => 'payment-info',
        description => undef,  # No description
        
        class => 'Registry::DAO::WorkflowStep'
    });
    
    my $run = $dao->create( WorkflowRun => {
        workflow_id => $workflow->id,
        latest_step_id => $step1->id,
        data => {}
    });
    
    my $controller = controller();
    my $progress = Registry::WorkflowScreen::progress($controller, $run, $step1);
    
    my @step_names = split(',', $progress->{step_names});
    is($step_names[0], 'User Registration', 'Auto-generated name from slug for step 1');
    is($step_names[1], 'Payment Info', 'Auto-generated name from slug for step 2');
};

subtest 'Progress with No Steps' => sub {
    # Create workflow with no steps
    my $workflow = $dao->create( Workflow => {
        slug => 'empty-workflow',
        name => 'Empty Workflow',
        description => 'Workflow with no steps',
    });
    
    my $run = $dao->create( WorkflowRun => {
        workflow_id => $workflow->id,
        latest_step_id => undef,
        data => {}
    });
    
    my $controller = controller();
    my $progress = Registry::WorkflowScreen::progress($controller, $run, undef);
    
    is_deeply($progress, {}, 'Returns empty hash for workflow with no steps');
};

subtest 'Progress with Different Current Step Positions' => sub {
    # Create workflow for position testing
    my $workflow = $dao->create( Workflow => {
        slug => 'position-test-workflow',
        name => 'Position Test Workflow',
        description => 'Test different step positions',
    });
    
    my @steps;
    for my $i (1..5) {
        push @steps, $workflow->add_step( $db, {
            slug => "step-$i",
            description => "Step $i",
            
            class => 'Registry::DAO::WorkflowStep'
        });
    }
    
    my $controller = controller();
    
    # Test being on first step
    my $run1 = $dao->create( WorkflowRun => {
        workflow_id => $workflow->id,
        latest_step_id => $steps[0]->id,
        data => {}
    });
    
    my $progress1 = Registry::WorkflowScreen::progress($controller, $run1, $steps[0]);
    is($progress1->{current_step}, 1, 'First step position correct');
    is($progress1->{completed_steps}, '', 'No completed steps when on first step');
    
    # Test being on middle step
    my $run3 = $dao->create( WorkflowRun => {
        workflow_id => $workflow->id,
        latest_step_id => $steps[2]->id,
        data => {}
    });
    
    my $progress3 = Registry::WorkflowScreen::progress($controller, $run3, $steps[2]);
    is($progress3->{current_step}, 3, 'Middle step position correct');
    is($progress3->{completed_steps}, '1,2', 'Previous steps marked as completed');
    
    # Test being on last step
    my $run5 = $dao->create( WorkflowRun => {
        workflow_id => $workflow->id,
        latest_step_id => $steps[4]->id,
        data => {}
    });
    
    my $progress5 = Registry::WorkflowScreen::progress($controller, $run5, $steps[4]);
    is($progress5->{current_step}, 5, 'Last step position correct');
    is($progress5->{completed_steps}, '1,2,3,4', 'All previous steps marked as completed');
};

subtest 'URL Generation for Navigation' => sub {
    # Test that URLs are generated correctly for backward navigation
    my $workflow = $dao->create( Workflow => {
        slug => 'url-test-workflow',
        name => 'URL Test Workflow',
        description => 'Test URL generation',
    });
    
    my $step1 = $workflow->add_step( $db, {
        slug => 'start',
        description => 'Start Step',
        
        class => 'Registry::DAO::WorkflowStep'
    });
    
    my $step2 = $workflow->add_step( $db, {
        slug => 'middle',
        description => 'Middle Step',
        
        class => 'Registry::DAO::WorkflowStep'
    });
    
    my $run = $dao->create( WorkflowRun => {
        workflow_id => $workflow->id,
        latest_step_id => $step2->id,
        data => {}
    });
    
    my $controller = controller();
    my $progress = Registry::WorkflowScreen::progress($controller, $run, $step2);
    
    my @urls = split(',', $progress->{step_urls}, -1);
    like($urls[0], qr/url-test-workflow.*start/, 'URL contains workflow slug and step slug');
    is($urls[1], '', 'Current step has no URL');
};
