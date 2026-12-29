# ABOUTME: The step class for a home with no class of its own: its landing_data is the menu its metadata carries.
# ABOUTME: A page only: it processes no input and no run of it starts. Who may reach it is the run gate's question.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::Home :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'open';

    # The page is its GET: the workflow controller starts no run of a
    # workflow whose first step says this.
    sub page_only ($class) { 1 }

    # The menu from this step's metadata, for the home's template; a menu
    # that is not a list is an empty one. The run gate (may_start_workflow)
    # has admitted the requester before a landing page is asked for.
    method landing_data ( $db, $params = {}, %opt ) {
        my $menu = $self->metadata->{menu};
        return { menu => ref $menu eq 'ARRAY' ? $menu : [] };
    }

    method process ( $db, $form_data, $run = undef ) { return {} }
}

1;
