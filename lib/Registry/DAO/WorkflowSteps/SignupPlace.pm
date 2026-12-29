# ABOUTME: Studio signup's first step: with today's places taken it takes a waitlist entry, with a mailed place token it lets the signup through.
# ABOUTME: Whether today is full is asked of the metering ledger and the waitlist, never of a plan or a number written here.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::SignupPlace :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'not yet';
    use Registry::DAO::MeteringEvent;
    use Registry::DAO::Resource;
    use Registry::DAO::WaitlistEntry;
    use Registry::Guard;

    use constant RESOURCE => 'new studio signup';

    # The resource whose places these are, and whether today's are spoken for:
    # none left, or someone already waiting for the next one.
    # Registry's, whichever schema $db is in: signups are recorded against registry,
    # so a tenant's old copy of this workflow cannot skip the daily limit.
    sub signup_resource ( $class, $db ) {
        my $row = $db->query( 'SELECT * FROM registry.resources WHERE name = ?', RESOURCE )->expand->hash;
        return $row && Registry::DAO::Resource->new(%$row);
    }

    sub is_full ( $class, $db, $resource ) {
        return 1 if Registry::DAO::WaitlistEntry->waiting_count( $db, $resource->id );
        my $left = Registry::DAO::MeteringEvent->remaining( $db, undef, RESOURCE, {} );
        return defined $left && $left == 0;
    }

    # Signup is the platform's: it makes a tenant against the platform's places.
    use constant AUTHORITY => 'request_on_platform';

    # Dies with a Registry::Refusal unless $db is the platform's schema: the
    # check this step and signup's later steps make before they read or write,
    # whichever workflow row composed them.
    sub refuse_off_platform ( $class, $db ) { Registry::Guard::refuse_in_schema( $db, AUTHORITY ) }

    # What the first page shows, from the request's params and what the run
    # has recorded (a person who has just joined or given a place up). Also
    # called without a run, by the page that starts one. Named: requester (see
    # Registry::Guard), run_data. A requester the platform's signup does not
    # serve, or none, gets a Registry::Refusal and nothing read.
    sub landing_data ( $class, $db, $params = {}, %opt ) {
        if ( my $refusal = Registry::Guard::step_refusal( $db, $opt{requester}, AUTHORITY ) ) { return $refusal }
        my $run_data = $opt{run_data} // {};
        my $data = { map { $_ => $run_data->{$_} } grep { $run_data->{$_} } qw( waitlist_joined waitlist_error place_declined ) };
        my $resource = $class->signup_resource($db) or return $data;
        if ( my $place = Registry::DAO::WaitlistEntry->signup_place( $db, $params->{place} ) ) {
            my $zone = ( $resource->limit_for('tenant_signups') // {} )->{period}{zone} // 'UTC';
            my ($expires) = $db->query( q{SELECT to_char(offer_expires_at AT TIME ZONE ?, 'FMDay, FMMonth FMDD "at" FMHH12:MI AM') || ' (New York time)'
                                            FROM waitlist_entries WHERE id = ?}, $zone, $place->id )->array->@*;
            return { %$data, place_held => 1, place => $params->{place}, expires => $expires };
        }
        if ( $class->is_full( $db, $resource ) ) {
            my $limit = $resource->limit_for('tenant_signups');
            return { %$data, waitlist => 1, hold_hours => $limit && $limit->{offer_hold_hours} };
        }
        return $data;
    }

    method prepare_template_data ( $db, $run, $params = {} ) {
        my $landing = $self->landing_data( $db, $params,
            run_data => $run->data || {}, requester => Registry::Guard::schema_requester($db) );
        die $landing if $landing isa Registry::Refusal;
        return { %{ $run->data || {} }, %$landing };
    }

    # The page shows $why from the run's data, so the record of processed steps is told that it is a refusal.
    my sub refused ($why) { return { stay => 1, step_outcome => 'refused', waitlist_error => $why } }

    method process ( $db, $form_data, $run = undef ) {
        $self->refuse_off_platform($db);
        my $WAIT = 'Registry::DAO::WaitlistEntry';

        # A mailed place: let the signup through with the place named, or give it up.
        if ( length( $form_data->{place} // '' ) ) {
            my $entry = $WAIT->signup_place( $db, $form_data->{place} );
            if ( $entry && $form_data->{decline} ) {
                $entry->decline_signup($db);
                return { stay => 1, place_declined => 1 };
            }
            return { waitlist_entry_id => $entry->id } if $entry;
        }

        my $resource = $self->signup_resource($db) or return {};
        return {} unless $self->is_full( $db, $resource );

        # Today is full: the page asks for a place in the line.
        my %given = map { $_ => $form_data->{"waitlist_$_"} } qw( name email tenant );
        my $ask = { name => 'Please enter your name.', email => 'Please enter your email address.', tenant => "Please enter your tenant's name." };
        for my $field (qw( name email tenant )) {
            $given{$field} = trim( $given{$field} // '' );
            return refused( $ask->{$field} ) unless length $given{$field};
        }
        require Registry::DAO::Notification;
        return refused('Please enter a valid email address.')
            unless Registry::DAO::Notification::plain_address( $given{email} );
        try {
            $WAIT->join_signup( $db, { resource_id => $resource->id, name => $given{name}, email => $given{email}, studio_name => $given{tenant} } );
        }
        catch ($e) {
            die $e unless $e isa Registry::DAO::Entitlement::Refused;
            return refused( $e->message =~ s/\s+\z//r );
        }
        return { stay => 1, waitlist_joined => 1, waitlist_error => undef };
    }
}

1;
