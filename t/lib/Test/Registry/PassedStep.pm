# ABOUTME: Test-only workflow step that is open to the connector and has nothing to ask, so that it is passed over.
# ABOUTME: It gives what $DOES gives, because no shipped open step refuses or dies when it is passed over.
use 5.42.0;
use Object::Pad;

class Test::Registry::PassedStep :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'open';
    our $DOES;
    method nothing_to_ask ( $db, $run ) { return 1 }
    method process ( $db, $form_data, $run = undef ) { return $DOES->() }
}

1;
