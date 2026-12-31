use 5.42.0;
# ABOUTME: Workflow step for setting age/grade requirements and schedule patterns.
# ABOUTME: Validates age ranges and stores requirements + schedule config in run data.

use Object::Pad;

class Registry::DAO::WorkflowSteps::RequirementsAndPatterns :isa(Registry::DAO::WorkflowStep) {
use constant CONNECTOR => 'open';
method only_keeps_answers () { 1 }

# The numbers that the form asks for: what each is called, and the least and the most it may be.
my @NUMBERS = (
    [ min_age                  => 'Minimum age',              0,  99 ],
    [ max_age                  => 'Maximum age',              0,  99 ],
    [ duration_weeks           => 'Duration in weeks',        1,  999 ],
    [ sessions_per_week        => 'Sessions per week',        1,  7 ],
    [ session_duration_minutes => 'Session duration in minutes', 15, 1440 ],
);

method process ($db, $form_data, $run = undef) {
    $run //= do { my $w = $self->workflow($db); $w->latest_run($db) };

    # No form submission -- stay on this step to show the form
    return { stay => 1 } unless exists $form_data->{min_age};

    # A browser sends numbers and times where the form asks for them, and an app may send anything.
    my ( @errors, %number );
    for (@NUMBERS) {
        my ( $field, $called, $least, $most ) = @$_;
        my $sent = $form_data->{$field} // '';
        next unless length $sent;
        if ( !ref $sent && $sent =~ /\A[0-9]{1,4}\z/ && $sent >= $least && $sent <= $most ) { $number{$field} = $sent + 0 }
        else { push @errors, { field => $field, message => "$called must be a whole number from $least to $most" } }
    }
    my $start = $form_data->{default_start_time} // '';
    push @errors, { field => 'default_start_time', message => 'Default start time must be a time like 15:30' }
        if length $start && $start !~ /\A(?:[01][0-9]|2[0-3]):[0-5][0-9]\z/;

    my ( $min_age, $max_age ) = @number{qw( min_age max_age )};
    if (defined $min_age && defined $max_age && $min_age > $max_age) {
        push @errors, { field => 'min_age', message => 'Minimum age cannot be greater than maximum age' };
    }

    return { errors => \@errors, typed => { $form_data->%{ ( map { $_->[0] } @NUMBERS ), qw( min_grade max_grade staff_ratio pattern_type default_start_time ) } } }
        if @errors;

    return {
        requirements => {
            min_age              => $min_age,
            max_age              => $max_age,
            min_grade            => $form_data->{min_grade}            || undef,
            max_grade            => $form_data->{max_grade}            || undef,
            staff_ratio          => $form_data->{staff_ratio}          || '1:10',
            staff_qualifications => $form_data->{staff_qualifications} || '',
            equipment_needed     => $form_data->{equipment_needed}     || '',
        },
        schedule_pattern => {
            type                     => $form_data->{pattern_type}             || 'weekly',
            duration_weeks           => $number{duration_weeks}                // 1,
            sessions_per_week        => $number{sessions_per_week}             // 1,
            session_duration_minutes => $number{session_duration_minutes}      // 60,
            default_start_time       => $start                                 || '15:00',
        },
    };
}

method prepare_template_data ($db, $run, $params = {}) {
    my $requirements    = $run->data->{requirements}       || {};
    my $schedule        = $run->data->{schedule_pattern}   || {};
    my $type_config     = $run->data->{program_type_config} || {};
    my $defaults        = $type_config->{default_requirements} || {};

    return {
        program_type_name        => $run->data->{program_type_name} || 'Unknown',
        curriculum_name          => ($run->data->{curriculum} || {})->{name} || 'Untitled',
        min_age                  => $requirements->{min_age}   // $defaults->{min_age},
        max_age                  => $requirements->{max_age}   // $defaults->{max_age},
        min_grade                => $requirements->{min_grade} // $defaults->{min_grade},
        max_grade                => $requirements->{max_grade} // $defaults->{max_grade},
        staff_ratio              => $requirements->{staff_ratio}          || '1:10',
        staff_qualifications     => $requirements->{staff_qualifications} || '',
        equipment_needed         => $requirements->{equipment_needed}     || '',
        pattern_type             => $schedule->{type}                     || 'weekly',
        duration_weeks           => $schedule->{duration_weeks}           || 1,
        sessions_per_week        => $schedule->{sessions_per_week}        || 1,
        session_duration_minutes => $schedule->{session_duration_minutes} || 60,
        default_start_time       => $schedule->{default_start_time}       || '15:00',
    };
}

}
