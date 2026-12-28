# ABOUTME: Test-only workflow step that makes a location while it prepares its page, which no step should.
# ABOUTME: Used to prove that nothing can be stored while a page is written for the Claude connector.
use 5.42.0;
use Object::Pad;

class Test::Registry::WritingStep :isa(Registry::DAO::WorkflowStep) {
    use Registry::DAO::Location;

    use constant CONNECTOR => 'open';

    method prepare_template_data ( $db, $run, $params = {} ) {
        Registry::DAO::Location->create( $db, { name => 'Made while reading', slug => 'made-while-reading', time_zone => 'UTC' } );
        return {};
    }
}

1;
