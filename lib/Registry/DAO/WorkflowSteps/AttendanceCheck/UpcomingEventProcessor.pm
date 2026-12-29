use 5.42.0;

use Object::Pad;

class Registry::DAO::WorkflowSteps::AttendanceCheck::UpcomingEventProcessor :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use Registry::Guard;
    use Registry::DAO::Event;
    use Registry::DAO::Notification;
    use Registry::DAO::UserPreference;

    method process($db, $continuation, $run = undef) {
        # Every tenant's schema is the platform's to sweep: a tenant's own row
        # composing this step sweeps nothing.
        Registry::Guard::refuse_in_schema( $db, 'request_on_platform' );
        $run //= do { my ($w) = $self->workflow($db); $w->latest_run($db) };
        my $data = $run->data || {};
        my $tenant_schemas = $data->{tenant_schemas} || [];
        
        my $processed_count = 0;
        my @skipped;
        my $notifications_sent = 0;

        # The loop points the search_path at each tenant schema in turn; a
        # tenant schema has its own workflow_runs, so restore the caller's
        # search_path before recording the result on this run.
        my $search_path = $db->query('SHOW search_path')->array->[0];
        
        for my $schema (@$tenant_schemas) {
            try {
                # Set schema search path. Quote the tenant schema so names
                # containing hyphens (e.g. "my-tenant") stay valid.
                my $quoted = $db->dbh->quote_identifier($schema);
                # No registry fallback: a tenant missing a table must fail, not reread registry.
                $db->query("SET search_path TO $quoted, public");
                
                my $result = $self->check_tenant_upcoming_events($db, $schema);
                $processed_count++;
                $notifications_sent += $result->{notifications_sent} || 0;
            }
            catch ($e) {
                ( my $reason = "$e" ) =~ s{\s+}{ }g;
                push @skipped, { slug => $schema, error => $reason };
            }
        }

        $db->query("SET search_path TO $search_path");
        
        $run->update_data($db, {
            upcoming_events_processed => $processed_count,
            upcoming_events_notifications => $notifications_sent,
            upcoming_events_skipped => \@skipped
        });
        
        return;
    }
    
    method check_tenant_upcoming_events($db, $schema) {
        my $events_starting_soon = Registry::DAO::Event->find_events_starting_soon($db);
        my $notifications_sent = 0;
        
        for my $event (@$events_starting_soon) {
            my $teacher_id = $event->{teacher_id};
            next unless $teacher_id;
            
            # Check if we already sent a reminder for this event
            next if Registry::DAO::Notification->has_existing_reminder(
                $db, $teacher_id, 'attendance_reminder', $event->{id}
            );
            
            # Check if teacher wants reminder notifications
            if (Registry::DAO::UserPreference->wants_notification(
                $db, $teacher_id, 'attendance_reminder', 'email'
            )) {
                Registry::DAO::Notification->send_attendance_reminder(
                    $db, $teacher_id, $event, channel => 'email'
                );
                $notifications_sent++;
            }
            
            if (Registry::DAO::UserPreference->wants_notification(
                $db, $teacher_id, 'attendance_reminder', 'in_app'
            )) {
                Registry::DAO::Notification->send_attendance_reminder(
                    $db, $teacher_id, $event, channel => 'in_app'
                );
                $notifications_sent++;
            }
        }
        
        return { notifications_sent => $notifications_sent };
    }
}