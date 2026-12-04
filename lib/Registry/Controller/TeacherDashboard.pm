# ABOUTME: Controller for teacher-facing dashboard pages and attendance management
# ABOUTME: Route-level authentication is handled by under() guards in Registry.pm
use 5.42.0;
use Object::Pad;
use DateTime;

class Registry::Controller::TeacherDashboard :isa(Registry::Controller) {
    use Registry::DAO::Event;
    use Registry::DAO::Entitlement;
    use Registry::DAO::Location;
    use Registry::DAO::Project;

    # The event if it exists and this user may take its register (its teacher
    # or an admin); otherwise the 404 or 403 is already rendered.
    method _register_event {
        my $dao   = $self->dao;
        my $event = Registry::DAO::Event->find( $dao, { id => $self->param('event_id') } );
        unless ($event) {
            $self->render( text => 'Event not found', status => 404 );
            return;
        }

        my $user = $self->stash('current_user');
        unless ( ( $self->tenant_role // '' ) eq 'admin' || ( $event->teacher_id // '' ) eq ( $user ? $user->{id} : '' ) ) {
            $self->render( text => 'Forbidden', status => 403 );
            return;
        }
        return $event;
    }

    method _render_register ( $event, $results = [] ) {
        my $db       = $self->dao->db;
        my $location = $event->location_id ? Registry::DAO::Location->find( $db, { id => $event->location_id } ) : undef;
        my $program  = $event->project_id  ? Registry::DAO::Project->find( $db, { id => $event->project_id } )   : undef;

        $self->render(
            template => 'teacher/attendance',
            event    => {
                id            => $event->id,
                start         => $event->local_start($db),
                duration      => $event->duration,
                metadata      => $event->metadata || {},
                location_name => $location ? $location->name : undef,
                program_name  => $program ? $program->name : undef,
            },
            roster  => $event->roster($db),
            results => $results,
        );
    }

    method attendance {
        my $event = $self->_register_event or return;
        $self->_render_register($event);
    }

    # Takes marks[<entitlement_id>] = present|absent and marks each child's
    # day. Each child's mark is its own transaction (mark_day's own), so a
    # refusal for one child -- say a correction whose make-up credit is
    # booked -- is shown for that child and leaves the others' marks saved.
    method mark_attendance {
        my $event = $self->_register_event or return;
        my $db    = $self->dao->db;
        my $user  = $self->stash('current_user');

        my %on_register = map { $_->{entitlement_id} => $_ } $event->roster($db)->@*;
        my $params      = $self->req->body_params;
        my @results;
        for my $name ( sort $params->names->@* ) {
            my ($entitlement_id) = $name =~ /\Amarks\[(.+)\]\z/s or next;
            my $mark = $params->param($name);
            my $child = $on_register{$entitlement_id};
            unless ($child) {
                push @results, { error => 1, text => 'That child is not on this register.' };
                next;
            }
            my $entitlement = Registry::DAO::Entitlement->find( $db, { id => $entitlement_id } );
            try {
                $entitlement->mark_day( $db, $event->id, $mark, $user->{id} );
                push @results, { text => "$child->{child_name} marked $mark." };
            }
            catch ($e) {
                die $e unless ref $e && $e isa Registry::DAO::Entitlement::Refused;
                push @results, { error => 1, text => "$child->{child_name}: " . ( $e->message =~ s/\s+\z//r ) };
            }
        }
        push @results, { error => 1, text => 'No marks were sent.' } unless @results;

        $self->_render_register( $event, \@results );
    }

    method dashboard {
        my $current_user = $self->stash('current_user');
        my $user_id      = $current_user ? $current_user->{id} : $self->session('user_id');
        my $dao = $self->dao;

        # Get today's events for this teacher - use class method
        my $today_events = Registry::DAO::Event->get_teacher_events_for_date(
            $dao->db,
            $user_id,
            DateTime->today->ymd,
            tenant => $self->stash('tenant')
        );

        # Get upcoming events (next 7 days) - use class method
        my $upcoming_events = Registry::DAO::Event->get_teacher_upcoming_events(
            $dao->db,
            $user_id,
            7,
            tenant => $self->stash('tenant')
        );

        $self->render(
            template        => 'teacher/dashboard',
            today_events    => $today_events,
            upcoming_events => $upcoming_events,
        );
    }
}

1;
