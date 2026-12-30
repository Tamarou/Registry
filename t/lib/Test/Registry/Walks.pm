# ABOUTME: Test helper that carries out every task of the Claude connector through /mcp, as the admin of a tenant and of the platform.
# ABOUTME: The answers to each step of each shipped workflow stand here. t/e2e/connector-walks-every-workflow.t fails for one without.
use 5.42.0;
use utf8;
use Object::Pad;

class Test::Registry::Walks {
    use List::Util ();
    use Mojo::JSON qw( encode_json true );
    use Test::More;
    use Test::Registry::Fixtures;
    use Registry::DAO::Offer;
    use Registry::DAO::Tenant;

    field $talks :param :reader;    # a Test::Registry::Conversation, which this gives "platform", the platform's admin
    field %db;
    field %twins;
    field $made = 0;

    ADJUST {
        $talks->connect( platform => Registry::DAO::Tenant->platform( $talks->dao->db )->primary_user( $talks->dao->db ), tenant => 'registry' );
        %db = ( admin => $talks->db, platform => $talks->dao->db );

        # Two places in each tenant whose names read alike: a page shows several spaces as one.
        for my $who ( keys %db ) {
            $twins{$who} = [ map { Test::Registry::Fixtures::create_location( $db{$who}, { name => join( ' ' x $_, qw( Twin Hall ) ), slug => "twin-hall-$_", time_zone => 'America/New_York' } )->id } 1, 2 ];
        }
    }

    method db ($who)    { return $db{$who} }
    method twins ($who) { return $twins{$who} }

    method id_of ( $who, $table, $name ) { return $db{$who}->query( "SELECT id FROM $table WHERE name = ?", $name )->array->[0] }
    method offer_state ( $who, $name ) { return Registry::DAO::Offer->find( $db{$who}, { id => $self->id_of( $who, 'offers', $name ) } )->state( $db{$who} ) }
    method newest_price ($who) { return $db{$who}->query(q{SELECT name FROM offers WHERE name LIKE 'Wheel price %' ORDER BY created_at DESC LIMIT 1})->array->[0] }

    my %PRICE = ( price_cents => 4000, currency => 'USD', units_per_acceptance => 1, per_booking_cap => 2 );
    sub _terms ($expiry) { return ( { refund => 'none' }, { change => 'none' }, { use => 'none' }, { expiry => $expiry }, {} ) }

    # How each task is carried out: what each step is answered, as a hash, or [ option, answers ], after which the run is
    # finished or stands at the step that list_workflows names. One may have several ways. Each is a sub, given who walks and a
    # number that no other walk has; "then" looks at what came of it.
    method walks () {
        return (
            [ 'program-type-management', 'a new type' => sub ( $who, $n ) {
                return [ 'Create New Program Type', {} ], { name => "Type $n", description => 'By the sea', session_pattern => 'daily', default_capacity => 8 };
            } ],
            [ 'location-management', 'a new place' => sub ( $who, $n ) { return [ 'Create New Location', {} ], { name => "Place $n", time_zone => 'America/New_York' } } ],
            [ 'user-creation', 'a teacher' => sub ( $who, $n ) { return { name => "Person $n", email => "person$n\@walk.test", user_type => 'staff' } } ],
            [ 'program-creation', 'a program' => sub ( $who, $n ) {
                return { program_type_slug => 'summer-camp' }, { name => "Program $n", description => 'We build.', materials_needed => 'Clay' },
                    { min_age => 5, max_age => 9, pattern_type => 'daily', duration_weeks => 2 }, { confirm => 1 };
            }, then => sub ( $who, $n, $at ) { ok $self->id_of( $who, 'projects', "Program $n" ), 'the program is there' } ],
            [ 'program-location-assignment', 'two places that read alike' => sub ( $who, $n ) {
                my $program = Test::Registry::Fixtures::create_project( $db{$who}, { name => "Assigned $n", slug => "assigned-$n", program_type_slug => 'afterschool' } );
                my @twins   = $twins{$who}->@*;
                return { project_id => $program->id }, { location_ids => \@twins },
                    { map { ( "location_configs[$twins[$_]][capacity]" => 11 + $_, "location_configs[$twins[$_]][notes]" => "Twin $_" ) } 0, 1 },
                    { confirm_generation => true, 'generation_params[start_date]' => '2027-06-07', 'generation_params[duration_weeks]' => 1, map { ( "teacher_assignments[$_]" => $talks->who($who)->{user}->id ) } @twins };
            }, then => sub ( $who, $n, $at ) {
                my $rows = $db{$who}->query( q{SELECT e.location_id, min(e.capacity) AS seats FROM events e JOIN projects p ON p.id = e.project_id WHERE p.name = ? GROUP BY 1}, "Assigned $n" )->hashes;
                is_deeply { map { $_->@{qw( location_id seats )} } @$rows }, { map { $twins{$who}[$_] => 11 + $_ } 0, 1 }, 'each place got what was said of it';
            } ],
            [ 'session-setup', 'a week' => sub ( $who, $n ) {
                my $week = "Week $n";
                return { program_mode => 'create', program_name => "Camp $n", location_id => $twins{$who}[0] },
                    { action => 'add', name => $week, first_day => '2027-06-07', last_day => '2027-06-11', weekdays => [ 1 .. 5 ], start => '09:00', minutes => 420,
                        capacity => 12, waitlist => 'none', teacher_id => $talks->who($who)->{user}->id },
                    { action => 'continue' }, sub { { offer_name => "Camp price $n", resource_ids => [ $self->id_of( $who, 'resources', $week ) ] } }, {%PRICE}, { sibling => 'none' },
                    { one_time => 'offered' }, { instalments => 'offered', count => 3, cadence => 'monthly' }, { missed_payment => 'keep_and_owe' }, _terms('end_of_occurrence');
            }, then => sub ( $who, $n, $at ) { is $self->offer_state( $who, "Camp price $n" ), 'on_sale', 'its price is on sale' } ],
            [ 'in-studio-class-setup', 'a class' => sub ( $who, $n ) {
                return { class_mode => 'create', class_name => "Class $n", location_id => $twins{$who}[0], seats_per_occurrence => 6 }, { offer_name => "Seat $n" }, {%PRICE}, { one_time => 'offered' }, _terms('end_of_occurrence');
            }, then => sub ( $who, $n, $at ) { is $self->offer_state( $who, "Seat $n" ), 'on_sale', 'a seat is on sale' } ],
            [ 'in-studio-schedule', 'its dates' => sub ( $who, $n ) {
                return { class_project_id => $db{$who}->query(q{SELECT id FROM projects WHERE name LIKE 'Class %' ORDER BY created_at DESC LIMIT 1})->array->[0], location_id => $twins{$who}[0],
                    teacher_id => $talks->who($who)->{user}->id, weekdays => ['monday'], start_time => '10:00', duration => 90, first_date => '2027-06-07', last_date => '2027-06-21' };
            } ],
            [ 'offer-publishing', 'a price' => sub ( $who, $n ) {
                return { resource_mode => 'create', resource_name => "Wheel $n", resource_kind => 'finite', capacity => 4 }, { offer_name => "Wheel price $n" }, {%PRICE}, { one_time => 'offered' },
                    { percentage_of_sales => 'declined' }, _terms('never');
            }, then => sub ( $who, $n, $at ) { is $self->offer_state( $who, "Wheel price $n" ), 'on_sale', 'the price is on sale' } ],
            [ 'offer-withdrawal', 'off sale, and removed' => sub ( $who, $n ) {
                return { offer => $self->id_of( $who, 'offers', $self->newest_price($who) ) }, { action => 'off_sale' };
            }, then => sub ( $who, $n, $at ) {
                my $name = $self->newest_price($who);
                is $self->offer_state( $who, $name ), 'off_sale', 'the price is off sale';
                like $at->{text}, qr/\Q$name\E/, 'the last page says which';
                $at = $talks->talk( $who => $talks->start( $who => 'offer-withdrawal' ), { offer => $self->id_of( $who, 'offers', $name ) } );
                like $at->{text}, qr/It goes out of your lists for good/, 'what removing it means is told before';
                is $talks->talk( $who => $at, { action => 'remove' } )->{outcome}, 'finished', 'then it is removed';
                ok defined Registry::DAO::Offer->find( $db{$who}, { id => $self->id_of( $who, 'offers', $name ) } )->removed_at, 'for good';
            } ],
            [ 'program-setup', 'a type, from the list of what is to do' => sub ( $who, $n ) {
                return [ 'program-type-management', {} ], [ 'Create New Program Type', {} ], { name => "Listed $n", session_pattern => 'daily' };
            }, then => sub ( $who, $n, $at ) { is $at->{goes_on}{workflow}, 'program-setup', 'it goes on in the list' } ],
        );
    }

    # Carries out the walk $walk as $who. $look is called at each step with what stands there, the answers and the option, and
    # $after with what came of it, and gives where the run stands then. Gives the last answer.
    method walk ( $who, $walk, %on ) {
        my ( $slug, $what, $answers, %more ) = @$walk;
        my $n  = ++$made;
        my $at = $talks->start( $who => $slug );
        for my $turn ( $answers->( $who, $n ) ) {
            my ( $option, $given ) = ref $turn eq 'ARRAY' ? @$turn : ( undef, ref $turn eq 'CODE' ? $turn->() : $turn );
            $on{look}->( $at, $given, $option ) if $on{look};
            my $next = $talks->submit( $who => $at, $given, defined $option ? ( option => $option ) : () );
            ok !$next->{errors}, "$slug, $what: $at->{step} takes it" or do { diag encode_json( { $next->%{qw( errors step fields options )} } ); return $next };
            $at = $on{after} ? $on{after}->( $at, $next ) : $next;
        }
        $more{then}->( $who, $n, $at ) if $more{then} && !%on;
        return $at;
    }

    # Has the run wait at the step of $at again.
    method back_to ( $who, $at ) {
        $db{$who}->query( q{UPDATE workflow_runs r SET latest_step_id = s.depends_on FROM workflow_steps s WHERE r.id = ? AND s.workflow_id = r.workflow_id AND s.slug = ?}, $at->@{qw( run step )} );
        return;
    }

    # Sends everything that the forms of $at take, with $text wherever a text may stand and up to four
    # choices of each field, each time to another run that stands there. $came gets each answer. Whether it is taken or refused, the run of $at stays as it is.
    method try_all ( $who, $at, $text, $came ) {
        for my $form ( $at->{options} ? $at->{options}->@* : $at ) {
            next if $form->{starts} || !$form->{fields};
            my @fields = $form->{fields}->@*;
            my $most   = List::Util::min( 4, List::Util::max( 1, map { $_->{type} eq 'choice' ? scalar $self->_choices( $_, \@fields )->@* : 1 } @fields ) );
            for my $nth ( 0 .. $most - 1 ) {
                my %answers;
                for my $field (@fields) {
                    my $type    = $field->{type};
                    my @choices = $self->_choices( $field, \@fields )->@*;
                    $answers{ $field->{name} }
                        = $type eq 'choice'  ? ( @choices ? $choices[ $nth % @choices ] : next )
                        : $type eq 'choices' ? \@choices
                        : $type eq 'yes_no'  ? true
                        : $type eq 'email'   ? 'admin@evil.test'
                        : $type eq 'number'  ? $field->{min} // 1
                        : $type eq 'date'    ? '2027-06-07'
                        : $type eq 'time'    ? '09:00'
                        : $type eq 'datetime' ? '2027-05-01T00:00' : $text;
                }
                $came->( $talks->submit( $who => $self->copy_of( $who, $at ), \%answers, defined $form->{option} ? ( option => $form->{option} ) : () ) );
            }
        }
        return;
    }
    method _choices ( $field, $fields ) {
        my ($same) = $field->{choices_of} ? grep { $_->{name} eq $field->{choices_of} } @$fields : $field;
        return [ map { $_->{value} } ( $same->{choices} // [] )->@* ];
    }

    # Another run that waits at the step of $at, with the data that the run of $at has now, to try something on.
    method copy_of ( $who, $at ) {
        my $id = $db{$who}->query( q{INSERT INTO workflow_runs (workflow_id, latest_step_id, data) SELECT r.workflow_id, s.depends_on, r.data
            FROM workflow_runs r JOIN workflow_steps s ON s.workflow_id = r.workflow_id WHERE r.id = ? AND s.slug = ? RETURNING id}, $at->@{qw( run step )} )->array->[0];
        return $talks->status( $who, $id );
    }
}

1;
