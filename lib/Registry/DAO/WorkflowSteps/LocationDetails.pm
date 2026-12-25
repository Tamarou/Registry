use 5.42.0;
# ABOUTME: Workflow step that collects location details (name, address, capacity).
# ABOUTME: Stores the pending payload in run data; LocationContact finalises it.

use Object::Pad;

class Registry::DAO::WorkflowSteps::LocationDetails :isa(Registry::DAO::WorkflowStep) {

use Registry::DAO::Location;

# The parts of an address this step reads. A stored address may hold others, which it keeps.
# All but the unit say where the place is.
my @PLACE_PARTS   = qw(street_address city state postal_code country);
my @ADDRESS_PARTS = ( @PLACE_PARTS, 'unit' );

method process ($db, $form_data, $run = undef) {
    $run //= do { my $w = $self->workflow($db); $w->latest_run($db) };

    return { stay => 1 } unless exists $form_data->{name};

    my @errors;
    push @errors, 'Location name is required'
        unless defined $form_data->{name} && length $form_data->{name};

    if (defined $form_data->{capacity} && length $form_data->{capacity}) {
        unless ($form_data->{capacity} =~ /\A\d+\z/ && $form_data->{capacity} + 0 >= 1) {
            push @errors, 'Capacity must be a positive integer';
        }
    }

    push @errors, 'Choose the time zone this location is in'
        unless grep { $_ eq ( $form_data->{time_zone} // '' ) } Registry::DAO::Location->time_zones($db)->@*;

    return { errors => \@errors } if @errors;

    my %pending = (
        name         => $form_data->{name},
        address_info => $self->_address($db, $form_data, $run),
        time_zone    => $form_data->{time_zone},
    );
    $pending{capacity} = $form_data->{capacity} + 0
        if defined $form_data->{capacity} && length $form_data->{capacity};

    $run->update_data($db, { location_pending => \%pending });

    return { next_step => 'select-contact' };
}

# The location being edited, or undef for a new one.
method _editing ($db, $run) {
    my $id = $run->data->{editing_location_id} or return;
    return scalar Registry::DAO::Location->find($db, { id => $id });
}

# The address to store: the parts that were sent, and what the stored address holds beside the parts
# this step reads. Its coordinates go when the place changed; a part that was not sent is no change.
method _address ($db, $form_data, $run) {
    my $location = $self->_editing($db, $run);
    my %address  = $location ? $location->address_info->%* : ();
    my %stored   = map { $_ => trim( $address{$_}   // '' ) } @ADDRESS_PARTS;
    my %sent     = map { $_ => trim( $form_data->{$_} // '' ) } grep { exists $form_data->{$_} } @ADDRESS_PARTS;

    delete $address{coordinates} if grep { exists $sent{$_} && $sent{$_} ne $stored{$_} } @PLACE_PARTS;
    delete @address{@ADDRESS_PARTS};
    return { %address, map { $_ => $sent{$_} } grep { length $sent{$_} } keys %sent };
}

method prepare_template_data ($db, $run, $params = {}) {
    my $location = $self->_editing($db, $run);
    my $address  = $location ? $location->address_info : {};

    return {
        editing    => $location ? 1 : 0,
        name       => $location ? $location->name : '',
        capacity   => $location ? $location->capacity : '',
        time_zone  => $location ? $location->time_zone : '',
        time_zones => Registry::DAO::Location->time_zones($db),
        map { $_ => $address->{$_} // '' } @ADDRESS_PARTS,
    };
}

}
