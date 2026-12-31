use 5.42.0;

use Object::Pad;

class Registry::DAO::WorkflowSteps::ChooseLocations :isa(Registry::DAO::WorkflowStep) {
use constant CONNECTOR => 'open';
method only_keeps_answers () { 1 }

use Registry::DAO::Location;

method process ($db, $form_data, $run) {
    # If form was submitted. A single checked checkbox arrives as a scalar
    # from Mojo's param->to_hash; multiple arrive as an arrayref. Normalize.
    if ($form_data->{location_ids}) {
        my $ids = $form_data->{location_ids};
        my @location_ids = ref $ids eq 'ARRAY' ? @$ids : ($ids);
        
        # Each is one that the form lists. One that is sent twice counts once.
        my %is_listed = map { $_->id => $_ } Registry::DAO::Location->list($db)->@*;
        my ( @locations, %seen );
        for my $location_id (@location_ids) {
            my $location = $is_listed{$location_id};
            unless ($location) {
                return {
                    next_step => $self->id,
                    errors => ['Choose only from the locations listed here'],
                    data => $self->prepare_data($db, $run)
                };
            }
            next if $seen{ $location->id }++;
            push @locations, {
                id => $location->id,
                name => $location->name,
                address => Registry::DAO::Location->address_line( $location->address_info ),
                # What the page of a next step may show where the whole address may not be.
                city => $location->address_city,
                state => $location->address_state,
                capacity => $location->capacity
            };
        }
        
        # Store selections in workflow data
        $run->data->{selected_locations} = \@locations;
        $run->save($db);
        
        return { next_step => 'configure-location' };
    }
    
    # A form with nothing ticked sends nothing.
    return {
        next_step => $self->id,
        errors => ['Choose at least one location.'],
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
    # Get all available locations
    my $locations = Registry::DAO::Location->list($db);
    
    return {
        locations => $locations,
        chosen => { map { $_->{id} => 1 } @{ $run->data->{selected_locations} // [] } },
        project_name => $run->data->{project_name}
    };
}

}