# ABOUTME: Test-only workflow step that is open to the connector and settles later, as no shipped open step does yet.
# ABOUTME: with_late_step puts it in the place of a stored step while some code runs, and says what it comes to.
use 5.42.0;
use Object::Pad;

class Test::Registry::LateOpenStep :isa(Registry::DAO::WorkflowStep) {
    use Mojo::Promise;
    use Registry::WorkflowStepClasses;

    use constant CONNECTOR => 'open';

    our $DOES;    # called once it settles, for what the step gives

    method process ( $db, $form_data, $run = undef ) {
        my $does = $DOES;
        return Mojo::Promise->timer(0.05)->then( sub (@) { return $does->( $form_data, $run ) } );
    }

    # Runs $code while the step $step of the workflow $slug is this one and gives what $does gives. The list of classes that
    # a row may name has this one besides, for as long: it holds the shipped ones alone.
    sub with_late_step ( $db, $slug, $step, $does, $code ) {
        my $of      = q{slug = ? AND workflow_id = (SELECT id FROM workflows WHERE slug = ?)};
        my $was     = $db->query( "SELECT class FROM workflow_steps WHERE $of", $step, $slug )->array->[0];
        my $shipped = \&Registry::WorkflowStepClasses::is_allowed;
        local $DOES = $does;
        no warnings 'redefine';
        local *Registry::WorkflowStepClasses::is_allowed = sub ($class) { return ( $class // '' ) eq __PACKAGE__ || $shipped->($class) };
        $db->query( "UPDATE workflow_steps SET class = ? WHERE $of", __PACKAGE__, $step, $slug );
        my @given = $code->();
        $db->query( "UPDATE workflow_steps SET class = ? WHERE $of", $was, $step, $slug );
        return @given;
    }
}

1;
