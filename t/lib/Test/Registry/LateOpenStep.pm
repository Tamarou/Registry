# ABOUTME: Test-only workflow step that is open to the connector and settles later, as no shipped open step does yet.
# ABOUTME: with_late_step puts it in the place of a stored step while some code runs, and with_class puts another.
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

    # Runs $code while the step $step of the workflow $slug is of $class, a shipped one or one of these tests. The list of
    # classes that a row may name has those of the tests besides, for as long: it holds the shipped ones alone.
    sub with_class ( $db, $slug, $step, $class, $code ) {
        my $of      = q{slug = ? AND workflow_id = (SELECT id FROM workflows WHERE slug = ?)};
        my $was     = $db->query( "SELECT class FROM workflow_steps WHERE $of", $step, $slug )->array->[0];
        my $shipped = \&Registry::WorkflowStepClasses::is_allowed;
        no warnings 'redefine';
        local *Registry::WorkflowStepClasses::is_allowed = sub ($named) { return ( $named // '' ) =~ /\ATest::Registry::\w+\z/ || $shipped->($named) };
        $db->query( "UPDATE workflow_steps SET class = ? WHERE $of", $class, $step, $slug );
        my @given = $code->();
        $db->query( "UPDATE workflow_steps SET class = ? WHERE $of", $was, $step, $slug );
        return @given;
    }

    # The same with this class, which gives what $does gives.
    sub with_late_step ( $db, $slug, $step, $does, $code ) {
        local $DOES = $does;
        return with_class( $db, $slug, $step, __PACKAGE__, $code );
    }
}

1;
