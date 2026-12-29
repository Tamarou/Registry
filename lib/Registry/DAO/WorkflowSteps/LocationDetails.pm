use 5.42.0;
# ABOUTME: Workflow step that collects location details (name, address, capacity).
# ABOUTME: Stores the pending payload in run data; LocationContact finalises it.

use Object::Pad;

class Registry::DAO::WorkflowSteps::LocationDetails :isa(Registry::DAO::WorkflowStep) {
use constant CONNECTOR => 'open';

use Registry::DAO::Location;

# The parts of an address this step reads. A stored address may hold others, which it keeps.
# All but the unit say where the place is.
my @PLACE_PARTS   = qw(street_address city state postal_code country);
my @ADDRESS_PARTS = ( @PLACE_PARTS, 'unit' );

# The largest number locations.capacity, an integer, holds.
my $MAX_CAPACITY = 2_147_483_647;

method process ($db, $form_data, $run = undef) {
    $run //= do { my $w = $self->workflow($db); $w->latest_run($db) };

    return { stay => 1 } unless exists $form_data->{name};

    # Of a field that was sent twice, the last one counts.
    $form_data = { map { $_ => ref $form_data->{$_} eq 'ARRAY' ? $form_data->{$_}[-1] : $form_data->{$_} } keys %$form_data };

    my $location = $self->_editing($db, $run);
    my $name     = $form_data->{name} // '';
    my $capacity = trim( $form_data->{capacity} // '' );

    # [ field, what is wrong with it ], in the order of the form's list of errors.
    my @wrong;
    push @wrong, [ name => 'Location name is required' ]
        unless length trim($name);
    push @wrong, [ name => 'Another location has this name. Give this one its own.' ]
        if !@wrong && Registry::DAO::Location->name_taken( $db, $name, $location );
    push @wrong, [ capacity => 'Capacity must be a positive integer' ]
        if length $capacity
        && !( $capacity =~ /\A[0-9]+\z/ && $capacity >= 1 && $capacity <= $MAX_CAPACITY );
    push @wrong, [ time_zone => 'Choose the time zone this location is in' ]
        unless grep { $_ eq ( $form_data->{time_zone} // '' ) } Registry::DAO::Location->time_zones($db)->@*;

    return { errors => [ map { $_->[1] } @wrong ], field_errors => { map { @$_ } @wrong } } if @wrong;

    my %pending = (
        name         => $name,
        address_info => $self->_address($form_data, $location),
        time_zone    => $form_data->{time_zone},
    );
    # Sent blank, it clears the stored capacity; not sent, it leaves it alone.
    $pending{capacity} = length $capacity ? $capacity + 0 : undef
        if exists $form_data->{capacity};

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
method _address ($form_data, $location) {
    my %address = $location ? $location->address_info->%* : ();
    my %stored  = map { $_ => trim( $address{$_} // '' ) } @ADDRESS_PARTS;
    my %sent    = map { $_ => trim( $form_data->{$_} // '' ) } grep { exists $form_data->{$_} } @ADDRESS_PARTS;

    delete $address{coordinates} if grep { exists $sent{$_} && $sent{$_} ne $stored{$_} } @PLACE_PARTS;
    delete @address{@ADDRESS_PARTS};
    return { %address, map { $_ => $sent{$_} } grep { length $sent{$_} } keys %sent };
}

# What the form shows: what was answered in this run, when someone comes back to change it, and else
# what is stored.
method prepare_template_data ($db, $run, $params = {}) {
    my $location = $self->_editing($db, $run);
    my %shown    = (
        ( map { $_ => $location ? $location->$_ : '' } qw(name capacity time_zone) ),
        address_info => $location ? $location->address_info : {},
        ( $run->data->{location_pending} // {} )->%*,
    );

    return {
        editing    => $location ? 1 : 0,
        time_zones => Registry::DAO::Location->time_zones($db),
        %shown{qw(name capacity time_zone)},
        map { $_ => $shown{address_info}{$_} // '' } @ADDRESS_PARTS,
    };
}

}
