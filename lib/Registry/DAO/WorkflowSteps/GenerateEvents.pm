# ABOUTME: program-location-assignment's generate step: one session resource per configured location, with its days.
# ABOUTME: Writes no sessions or pricing plans; the complete page sends an admin to session-setup to price them.
use 5.42.0;

use Object::Pad;

class Registry::DAO::WorkflowSteps::GenerateEvents :isa(Registry::DAO::WorkflowStep) {
use constant CONNECTOR => 'open';

use Registry::DAO::Location;
use Registry::DAO::Resource;
use Registry::DAO::WorkflowSteps::GenerateOccurrences;
use DateTime;

my @SHORT_DAY = qw( Mon Tue Wed Thu Fri Sat Sun );

method process ($db, $form_data, $run) {
    my $data = $run->data;

    # Bracketed field names (generation_params[start_date],
    # teacher_assignments[<id>]) arrive flat.
    $form_data = $self->expand_form_params($form_data);

    # If form was submitted (confirmation)
    if ($form_data->{confirm_generation}) {
        # Sending it again once the sessions are made goes on; it makes none twice.
        return { next_step => 'complete' } if ref $data->{created_sessions} eq 'ARRAY' && $data->{created_sessions}->@*;

        my $generation_params = $form_data->{generation_params};
        
        # Validate required parameters
        # The start is a date (or epoch seconds) and the weeks 1 to 52, as the form allows.
        unless ( ref $generation_params eq 'HASH'
            && ( $generation_params->{start_date} // '' ) =~ /\A(?:[0-9]+|[0-9]{4}-[0-9]{2}-[0-9]{2})\z/
            && eval { $self->parse_start_date( $generation_params->{start_date} ) }
            && ( $generation_params->{duration_weeks} // '' ) =~ /\A[1-9][0-9]?\z/
            && $generation_params->{duration_weeks} <= 52 ) {
            return {
                next_step => $self->id,
                errors => ['Choose a start date and from 1 to 52 weeks'],
                data => $self->prepare_data($db, $run)
            };
        }
        
        # Whoever is chosen is of the tenant's staff or admins. A blank choice is none.
        my $teacher_assignments = $form_data->{teacher_assignments} || {};
        my %may_teach = map { $_->{id} => 1 } Registry::DAO::WorkflowSteps::GenerateOccurrences->teachers($db)->@*;
        if ( ref $teacher_assignments ne 'HASH' || grep { length && !$may_teach{$_} } values %$teacher_assignments ) {
            return {
                next_step => $self->id,
                errors => ['Choose a teacher from your staff and administrators'],
                data => $self->prepare_data($db, $run)
            };
        }
        my %is_here = map { $_->{id} => 1 } @{ $data->{configured_locations} // [] };
        if ( grep { length $teacher_assignments->{$_} && !$is_here{$_} } keys %$teacher_assignments ) {
            return {
                next_step => $self->id,
                errors => ['A teacher is chosen for a location that is not in this assignment. Choose the teachers again.'],
                data => $self->prepare_data($db, $run)
            };
        }

        # A tenant of one need not pick: the teacher select may be left at "Me",
        # or not render with no staff or admin among the tenant's users.
        # events.teacher_id is NOT NULL, so without a fallback a solo operator
        # could not schedule anything at all -- every location failed with a
        # generic "Failed to create session" (#401).
        #
        # The person driving the workflow is the honest default. For a solo
        # business they are the teacher, and the /:workflow guard means there
        # is always an authenticated user here. Anyone who wants somebody else
        # teaching assigns them on this same screen; this only fills the gap.
        # Over HTTP the controller keeps only `user` on the run; user_id
        # arrives in the form data, which no step saved.
        my $acting_user_id = $data->{user_id} // ( ref $data->{user} eq 'HASH' ? $data->{user}{id} : undef );

        # All the locations' sessions or none, so a refusal can be fixed and
        # sent again without making the earlier locations twice.
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my @created_sessions;
        for my $location (@{$data->{configured_locations}}) {
            my $location_teacher_id =
                 $teacher_assignments->{$location->{id}}
              || $acting_user_id;

            unless ($location_teacher_id) {
                return {
                    next_step => $self->id,
                    errors    => [
                        'No teacher for ' . $location->{name}
                          . ', and no signed-in user to fall back to.'
                    ],
                    data => $self->prepare_data($db, $run),
                };
            }
            my $session_data = $self->create_session_for_location(
                $db, $data, $location, $generation_params, $location_teacher_id
            );
            
            if ($session_data->{error}) {
                # Roll back first: a failed insert leaves the transaction
                # unable to run prepare_data's queries.
                undef $tx;
                return {
                    next_step => $self->id,
                    errors => [$session_data->{error}],
                    data => $self->prepare_data($db, $run)
                };
            }
            
            push @created_sessions, $session_data;
        }
        
        # Store results in workflow data
        $run->data->{created_sessions} = \@created_sessions;
        $run->save($db);
        $tx->commit if $tx;

        return { next_step => 'complete' };
    }
    
    return {
        next_step => $self->id,
        errors => ['Tick the box to have the sessions made.'],
        data => $self->prepare_data($db, $run)
    };
}

# One session resource for $location: its days are the schedule's weekdays
# from the start date for the given weeks, each at that weekday's time in the
# location's zone, taught by $teacher_id. Nothing is priced here; an admin
# prices the session in session-setup. Returns what the complete page shows,
# or { error }.
method create_session_for_location ($db, $project_data, $location, $params, $teacher_id = undef) {
    my $schedule = ref $location->{schedule} eq 'HASH' ? $location->{schedule} : {};
    my %start_on = map {
        my $offset = $self->day_name_to_offset($_);
        defined $offset ? ( $offset + 1 => $schedule->{$_} ) : ()
    } keys %$schedule;
    # A program type's standard times are { start, end } with no weekdays:
    # such a schedule runs every day of the weeks.
    %start_on = map { $_ => $schedule->{start} } 1 .. 7 if !%start_on && defined $schedule->{start};
    return { error => "$location->{name} has no weekly schedule to make its days from" } unless %start_on;

    for my $start ( values %start_on ) {
        return { error => "$location->{name}'s start time is not a local time like 15:30" }
            unless ( $start // '' ) =~ /\A(?:[01]?[0-9]|2[0-3]):[0-5][0-9]\z/;
    }

    my $first = $self->parse_start_date( $params->{start_date} );
    my @days  = grep { $start_on{ $_->day_of_week } }
        map { $first->clone->add( days => $_ ) } 0 .. 7 * $params->{duration_weeks} - 1;
    return { error => "None of $location->{name}'s weekdays falls in those weeks" } unless @days;

    # The name tells one season of a program at a place from the next: it has the first day and the last, and the week
    # too when a session has that name already. With those, no two that differ in a day or a time have one name. The
    # title is the same without the days, for where they stand beside it.
    my ( $from, $to ) = map { $_->ymd } @days[ 0, -1 ];
    my $range = Registry::DAO::Resource->range_words( $from, $to );
    my $title = "$project_data->{project_name} at $location->{name}";
    my %session = (
        capacity    => $location->{capacity},
        waitlist    => ref $location->{waitlist} eq 'HASH' ? $location->{waitlist} : { kind => 'none' },
        project_id  => $project_data->{project_id},
        location_id => $location->{id},
        teacher_id  => $teacher_id,
        days        => [ map { $_->ymd } @days ],
        start       => \%start_on,
        # Listed only when an admin publishes it, once priced.
        status      => 'draft',
        # The old generator's length for every day.
        minutes     => 60,
    );
    my $same;
    my ( $session, $shifted ) = eval {
        $same = Registry::DAO::Resource->same_session( $db, \%session ) and return;
        $title .= ' (' . join( ', ', map { sprintf '%s %02d:%02d', $SHORT_DAY[ $_ - 1 ], split /:/, $start_on{$_} } sort keys %start_on ) . ')'
            if Registry::DAO::Resource->find( $db, { name => "$title, $range" } );
        Registry::DAO::Resource->create_session( $db, { %session, name => "$title, $range", title => $title } );
    };
    if ($same) {
        my $status = $same->session_status($db);
        # The range of the dashboard's Program Overview that has it, by the day it is at the location.
        my $today = DateTime->now( time_zone => Registry::DAO::Location->find( $db, { id => $location->{id} } )->time_zone )->ymd;
        my $under = $from gt $today ? 'Upcoming' : $to ge $today ? 'Current' : 'All';
        return { error => "$project_data->{project_name} already has a session at $location->{name} on the same days at the same times: "
            . $same->name_with_days($db) . '. '
            . ( $status eq 'draft'
                ? 'It is a draft, so families do not see it. An administrator can price it in session setup and publish it on the '
                    . "admin dashboard, where Program Overview shows it under $under."
                : "It is $status. Choose other dates." ) };
    }
    # The error itself names rows, so it is not shown.
    return { error => "Could not add the session for $location->{name}" } unless $session;

    return {
        resource_id   => $session->id,
        session_name  => $session->name,
        location_id   => $location->{id},
        location_name => $location->{name},
        capacity      => $session->capacity,
        days          => scalar @days,
        shifted       => $shifted,
    };
}

method parse_start_date ($value) {
    # Epoch seconds
    return DateTime->from_epoch(epoch => $value) if $value =~ /\A\d+\z/;

    # ISO date YYYY-MM-DD
    my ($y, $mo, $d) = split /-/, $value;
    return DateTime->new(year => $y, month => $mo, day => $d);
}

method day_name_to_offset ($day_name) {
    my %day_offsets = (
        monday => 0,
        tuesday => 1,
        wednesday => 2,
        thursday => 3,
        friday => 4,
        saturday => 5,
        sunday => 6
    );
    
    return $day_offsets{lc($day_name)};
}

# Render contract: templates read stash('step_data'), so wrap prepare_data
# under that key for the controller's GET render path.
method prepare_template_data ($db, $run, $params = {}) {
    return { step_data => $self->prepare_data($db, $run) };
}

# What the form shows of $run, the run it is a page of.
method prepare_data ($db, $run) {
    my $data = $run->data;

    return {
        project_name => $data->{project_name},
        configured_locations => $data->{configured_locations},
        total_locations => scalar(@{$data->{configured_locations} || []}),
        available_teachers => Registry::DAO::WorkflowSteps::GenerateOccurrences->teachers($db),
    };
}

}