# ABOUTME: entitlement-decision's first step: opening the page, by link or not, only moves the run on to decide.
# ABOUTME: It reads nothing from the request, so no link can decide anything; only a posted form at decide does.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::SelectRequest :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    method process ( $db, $form_data, $run = undef ) { return {} }
}

1;
