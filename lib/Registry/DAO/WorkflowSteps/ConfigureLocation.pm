use 5.42.0;

use Object::Pad;

class Registry::DAO::WorkflowSteps::ConfigureLocation :isa(Registry::DAO::WorkflowStep) {
use constant CONNECTOR => 'open';
method only_keeps_answers () { 1 }

use Registry::DAO::ProgramType;
use Registry::DAO::Resource;

method process ($db, $form_data, $run) {
    my $data = $run->data;

    # Bracketed field names (location_configs[<id>][capacity]) arrive flat.
    $form_data = $self->expand_form_params($form_data);

    # If form was submitted
    if ( exists $form_data->{location_configs} ) {
        # What was sent for each location of the run, by its id. Anything of another shape is nothing.
        my $sent = ref $form_data->{location_configs} eq 'HASH' ? $form_data->{location_configs} : {};
        my %configs = map { $_ => ref $sent->{$_} eq 'HASH' ? $sent->{$_} : {} } map { $_->{id} } @{ $data->{selected_locations} // [] };

        my @wrong = grep { !Registry::DAO::Resource->is_capacity( $configs{ $_->{id} }{capacity} ) } @{ $data->{selected_locations} // [] };
        if (@wrong) {
            my $shown = $self->prepare_data($db, $run);
            my $most  = Registry::DAO::Resource->MAX_CAPACITY;
            return {
                next_step => $self->id,
                errors => [ map {
                    # Nothing but too many is wrong with a whole number.
                    ( $configs{ $_->{id} }{capacity} // '' ) =~ /\A[1-9][0-9]*\z/
                        ? "Capacity can be at most $most for location: $_->{name}"
                        : "Capacity must be a whole number, at least 1, for location: $_->{name}"
                } @wrong ],
                data => $shown,
                typed => { step_data => { %$shown, typed => \%configs } },
            };
        }

        # Process location configurations
        my @configured_locations;
        for my $location (@{$data->{selected_locations}}) {
            my $config = $configs{ $location->{id} };

            # Apply program type defaults if not overridden
            my $program_type_config = $data->{program_type_config} || {};
            my $standard_times = $program_type_config->{standard_times} || {};
            
            push @configured_locations, {
                %$location,
                capacity => int($config->{capacity}),
                schedule => $config->{schedule} || $standard_times,
                notes => $config->{notes} || ''
            };
        }
        
        # Store configurations in workflow data
        $run->data->{configured_locations} = \@configured_locations;
        $run->save($db);
        
        return { next_step => 'generate-events' };
    }
    
    # Show configuration form
    return {
        next_step => $self->id,
        data => $self->prepare_data($db, $run)
    };
}

# Render contract: templates read stash('step_data'), so wrap prepare_data
# under that key for the controller's GET render path.
method prepare_template_data ($db, $run, $params = {}) {
    return { step_data => $self->prepare_data($db, $run) };
}

# What the form shows of $run, the run it is a page of.
method prepare_data ($db, $run) {
    my $data = $run->data;

    # Get program type defaults
    my $program_type_config = $data->{program_type_config} || {};
    my $standard_times = $program_type_config->{standard_times} || {};
    
    return {
        project_name => $data->{project_name},
        selected_locations => $data->{selected_locations},
        program_type_config => $program_type_config,
        standard_times => $standard_times,
        # What was answered here before, for whoever comes back.
        typed => { map { $_->{id} => { $_->%{qw( capacity schedule notes )} } } @{ $data->{configured_locations} // [] } },
        max_capacity => Registry::DAO::Resource->MAX_CAPACITY,
    };
}

}