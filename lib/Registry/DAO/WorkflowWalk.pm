# ABOUTME: Walks the steps of many workflows of one schema, which it reads in a single query.
# ABOUTME: It gives what Workflow->first_step and WorkflowStep->next_step give, each step made only when it is come to.
use 5.42.0;
use Object::Pad;

class Registry::DAO::WorkflowWalk {
    use Registry::DAO::WorkflowStep;

    field $db :param;
    field %named;    # by workflow and slug, the row of a step
    field %after;    # by the step before it

    ADJUST {
        $db = $db->db if $db isa Registry::DAO;

        # Of several the newest counts, as where one is looked for.
        for my $row ( $db->select( Registry::DAO::WorkflowStep->table, '*', {}, { -asc => 'created_at' } )->expand->hashes->each ) {
            $named{ $row->{workflow_id} }{ $row->{slug} } = $row;
            $after{ $row->{depends_on} } = $row if defined $row->{depends_on};
        }
    }

    # Dies for a class that is no step's, as the row is not trusted.
    my sub made ($row) { return $row && Registry::DAO::WorkflowStep->from_row($row) }

    method first ($workflow) { return made( $named{ $workflow->id }{ $workflow->first_step_slug($db) // '' } ) }
    method next  ($step)     { return made( $after{ $step->id } ) }
}

1;
