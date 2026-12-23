use 5.42.0;

use Object::Pad;

class Registry::DAO::WorkflowSteps::CreateWorkflow :isa(Registry::DAO::WorkflowStep) {

use Registry::DAO::Workflow;
use Registry::DAO::Tenant;
use Carp qw(croak);

    method process ( $db, $form_data, $run = undef ) {
        $run //= do { my ($w) = $self->workflow($db); $w->latest_run($db) };

        # The review page may change the name and slug, the answers refused here for being taken.
        my $data = { $run->data->%* };
        length( $form_data->{$_} // '' ) and $data->{$_} = $form_data->{$_} for qw( name slug );

        # Validate required fields
        croak "Missing required field: name" unless $data->{name};
        croak "Missing required field: slug" unless $data->{slug};
        croak "Missing required field: steps"
          unless $data->{steps} && ref $data->{steps} eq 'ARRAY';

        # Every submitted class is checked before anything is written, so a
        # refused step anywhere in the list leaves no workflow and none of
        # the steps before it.
        Registry::DAO::WorkflowStep->refuse_unless_allowed(
            $_->{class} // 'Registry::DAO::WorkflowStep' )
          for $data->{steps}->@*;

        # The new workflow admits exactly whoever this authoring workflow's
        # own row admits. An inference that fails closed, not a ruling: ADR
        # 004(b) settles the tenant's entitlement to create workflows, not
        # per-user roles. Without an entry the gate would refuse it to all.
        my ($authoring) = $self->workflow($db);

        # The tenant authoring is the one whose schema this runs in. All of it
        # is one transaction (or the caller's), so a refused run right leaves
        # no workflow.
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my $author = $db->query('SELECT current_schema()')->array->[0];

        # A tenant's row under a slug Registry ships would run on the tenant's
        # own right and render the shipped pages, whether or not its plan
        # grants them (#569).
        return { stay => 1, errors => ["$data->{slug} is a slug Registry already uses. Choose another slug."] }
          if $author ne 'registry' && Registry::DAO::Workflow->shipped_slug( $db, $data->{slug} );
        my @taken = grep { Registry::DAO::Workflow->find( $db, { $_ => $data->{$_} } ) } qw( name slug );
        return { stay => 1, errors => [ map { "A workflow with the $_ $data->{$_} already exists. Choose another $_." } @taken ] }
          if @taken;

        # Create the new workflow
        my $new_workflow = Registry::DAO::Workflow->create(
            $db,
            {
                name        => $data->{name},
                slug        => $data->{slug},
                description => $data->{description} // '',
                roles       => $authoring->roles,
                authored_by => $author,
            }
        );

        # registry's own run right to what it authors is written by the
        # trigger on its workflows; a tenant's is its own, written here.
        if ( $author ne 'registry' ) {
            my $tenant = Registry::DAO::Tenant->find( $db, { slug => $author } )
              or croak "No tenant $author to hold the run right";
            Registry::DAO::Workflow->grant_own_run_right( $db, $tenant, $new_workflow );
        }

        # Handle steps
        my $steps = $data->{steps};

        # Normalize steps to array if it's not already
        $steps = [$steps] unless ref $steps eq 'ARRAY';

        # Add steps to the workflow
        my $first_step;
        my $previous_step;

        # Process steps in the order they appear in the array
        for my $step_data (@$steps) {

            # Validate required step fields
            croak "Missing required field: slug in step"
              unless $step_data->{slug};

            # Prepare step data
            my $step_create_data = {
                workflow_id => $new_workflow->id,
                slug        => $step_data->{slug},
                description => $step_data->{description} // '',
                template_id =>
                  $self->_get_template_id( $db, $step_data->{template} )
                  // undef,
                class => $step_data->{class} // 'Registry::DAO::WorkflowStep',
            };

            # Add dependency if we have a previous step
            if ($previous_step) {
                $step_create_data->{depends_on} = $previous_step->id;
            }

            # Create the step
            my $step =
              Registry::DAO::WorkflowStep->create( $db, $step_create_data );

            # Save first step reference
            $first_step //= $step;

            # Update previous step for the next iteration
            $previous_step = $step;
        }

        # Set the workflow's first_step field
        if ($first_step) {
            $db->update(
                'workflows',
                { first_step => $first_step->slug },
                { id         => $new_workflow->id }
            );
        }

        # Update the workflow run with the created workflow ID
        $run->update_data(
            $db,
            {
                workflow_id => $new_workflow->id,
                created     => 1,
            }
        );

        # Handle continuation if present
        if ( $run->has_continuation ) {
            my ($continuation) = $run->continuation($db);
            my $workflows = $continuation->data->{workflows} // [];
            push @$workflows, $new_workflow->id;
            $continuation->update_data( $db, { workflows => $workflows } );
        }

        $tx->commit if $tx;

        return {
            workflow => $new_workflow->id,
            created  => 1,
        };
    }

    # Helper method to find a template ID by slug
    method _get_template_id( $db, $template_slug ) {
        return unless $template_slug;

        my $result =
          $db->select( 'templates', ['id'], { slug => $template_slug } )->hash;

        return $result ? $result->{id} : undef;
    }

}