# ABOUTME: Minion job that continues a parked workflow run, in its tenant's schema, from its latest step.
# ABOUTME: Runs each next step on the run's own data until the run completes or a step needs a person.
use 5.42.0;
use Object::Pad;

class Registry::Job::ContinueWorkflowRun {
    use Mojo::Date;
    use Mojo::Promise;
    use Registry::DAO::Notification;
    use Registry::DAO::Tenant;
    use Registry::DAO::UnfinishedChange;
    use Registry::DAO::WorkflowRun;
    use Registry::Service::Stripe::Error;

    use Registry::MCP::Stops;

    my $UUID = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;

    sub register ($class, $app) {
        # Only the run's arguments: options such as alert_admins are for code, never job args.
        $app->minion->add_task( continue_workflow_run => sub ($job, @args) {
            $job->finish( $class->new->run( $job, $args[0] ) );
        } );
    }

    # Queues the drive of run $run_id of tenant $slug. Ten attempts on Minion's backoff are about two and a half hours:
    # past an outage of Stripe, and inside the day that it keeps a key. One job waits per run. When one does already, or is
    # at work, nothing is added; with now => 1 something has changed that the run can go on with, so a job
    # that waits for its next attempt is brought forward, and one is added to one at work, which may have read the run before.
    # With client_id an app of the connector queues it: that job stops before a closed step, so for anybody else it does not
    # count, and a waiting one gives way to theirs. An app leaves the job of anybody else as it is.
    sub enqueue ( $class, $minion, $slug, $run_id, %opt ) {
        # An app has a guard of its own: one that queues at the same moment must not turn anybody else away.
        my $is_app = defined $opt{client_id};
        my $guard  = $minion->guard( "continue_workflow_run:$run_id" . ( $is_app ? ':app' : '' ), 30 );
        return if !$guard && !$opt{now};
        my $jobs = $minion->jobs( { tasks => ['continue_workflow_run'], notes => [$run_id],
            states => [ 'inactive', $opt{now} ? () : 'active' ] } );
        my ( @of_apps, @of_others );
        while ( my $info = $jobs->next ) { push @{ exists $info->{args}[0]{client_id} ? \@of_apps : \@of_others }, $info->{id} }
        if ( my $waiting = $of_others[0] // ( $is_app ? $of_apps[0] : undef ) ) {
            return $waiting if !$opt{now} || ( $is_app && @of_others );
            my $job = $minion->job($waiting);
            return $waiting if $job && $job->retry( { delay => 0, attempts => 10 } );
        }
        my $id = $minion->enqueue( continue_workflow_run => [ { tenant => $slug, run_id => $run_id, ( $is_app ? ( client_id => $opt{client_id} ) : () ) } ],
            { attempts => 10, notes => { $run_id => 1 } } );
        # Only now, so that the run is never without a job. One at work is not removed, and stops where it has to.
        if ( !$is_app ) { $_->remove for grep { defined } map { $minion->job($_) } @of_apps }
        return $id;
    }

    # Drives the run and returns where it stopped; the caller finishes the job,
    # so a job that drives a run as part of its work can report its own result.
    # A caller that owns the run's retries passes alert_admins => 0: a halt is
    # then logged, not put in front of the tenant's admins.
    # With client_id among the arguments an app queued it, and it takes no step that is closed to one.
    method run ( $job, $args, %opt ) {
        my ( $tenant, $run_id ) = ref $args eq 'HASH' ? $args->@{qw(tenant run_id)} : ();
        die "continue_workflow_run needs a tenant and a run_id\n"
            unless defined $tenant && defined $run_id && !ref $tenant && !ref $run_id;
        die "continue_workflow_run: run_id is not a UUID\n"
            unless $run_id =~ $UUID;
        # Never taken for a job of anybody else, which no step is closed to.
        die "continue_workflow_run: client_id is not a UUID\n"
            if exists $args->{client_id} && ( $args->{client_id} // '' ) !~ $UUID;
        # The slug becomes a search_path, so only a known tenant's is used.
        die "continue_workflow_run: tenant is not a registered tenant\n"
            unless Registry::DAO::Tenant->find( $job->app->dao->db, { slug => $tenant } );

        my $db = $job->app->dao->connect_schema($tenant)->db;

        # One driver per run: a second job for it waits here, then finds the
        # run where the first left it. Released however the drive ends.
        Registry::DAO::WorkflowRun->take_driver_lock( $db, $run_id );
        my $done;
        try { $done = $self->_drive( $job, $db, $tenant, $run_id, $opt{alert_admins} // 1, $args->{client_id} ) }
        catch ($e) {
            Registry::DAO::WorkflowRun->release_driver_lock( $db, $run_id );
            die $e;
        }
        Registry::DAO::WorkflowRun->release_driver_lock( $db, $run_id );
        return $done;
    }

    method _drive ( $job, $db, $tenant, $run_id, $alert_admins, $client_id ) {
        my $run = Registry::DAO::WorkflowRun->find( $db, { id => $run_id } )
            or die "continue_workflow_run: run not found: $run_id in tenant $tenant\n";

        # Whether an app queued this and may not take $at.
        my $is_closed = sub ($at) { defined $client_id && defined Registry::MCP::Stops->reason( $db, $run->workflow($db), $at, $run ) };

        # A change that ended refused or declined may still be paid by a card form left open: the
        # payment's webhook queues this drive, and the late payment is refunded (CompleteChange).
        my $is_late = $run->data->{change_refused} || defined $run->data->{change_declined};

        # Before the halt below is cleared: a job that may do nothing here must leave an admin's work in sight.
        if ( defined $client_id ) {
            my $first = $is_late ? $run->workflow($db)->get_step( $db, { slug => 'complete-change' } ) : $run->completed($db) ? undef : $run->next_step($db);
            return { run_id => $run->id, stopped_at => $first->slug, reason => 'needs_person' } if $first && $is_closed->($first);
        }

        # It is being driven again, so it is not halted now. A step takes a halted run for one that waits for an admin.
        $run->update_data( $db, { __driver => undef } ) if ref $run->data->{__driver} eq 'HASH' && $run->data->{__driver}{state};

        my $step;
        try {
            # Whether or not it is finished: the person's return may have come first. $step is set so that a
            # refund that keeps failing is put before the admins on the last attempt.
            if ($is_late) {
                $step = $run->workflow($db)->get_step( $db, { slug => 'complete-change' } );
                my $late = _settled( $step->settle_late_payment( $db, $run ) );
                die $late->{retry} if $late->{retry};
            }
            while ( !$run->completed($db) ) {
                $step = $run->next_step($db) or last;
                return _stopped( $db, $run, $step->slug, 'needs_person' ) if $is_closed->($step);

                # Nobody is there to agree to terms. An earlier release kept the word in the run.
                my %answers = $run->data->%*;
                delete $answers{terms_accepted};
                my $result = _settled( $run->process( $db, $step, \%answers, { job => 'continue_workflow_run', client => $client_id } ) );

                # A step that cannot go on yet but may later, with nobody present, is retried.
                die $result->{retry} if $result->{retry};

                # A step that did not advance the run is waiting on a person.
                return _stopped( $db, $run, $step->slug, 'needs_person' )
                    if $result->{stay} || $result->{errors} || $result->{_validation_errors};
            }
        }
        catch ($e) {
            my $state = $db->dbh->state;
            die $e unless $step;
            # Written down on the run so a run nobody is waiting on is not
            # silently stuck; the last attempt marks it halted for an admin.
            my $attempt = $job->retries + 1;
            # Minion counts attempts down on each retry: one left is the last.
            my $halted  = $job->info->{attempts} <= 1;
            $run->update_data( $db, { __driver => {
                step    => $step->slug,
                attempt => $attempt,
                error   => "$e",
                at      => Mojo::Date->new->to_datetime,
                ( $halted ? ( state => 'halted' ) : () ),
            } } );
            my $why = sprintf( 'Workflow run %s stopped at step %s after %d attempts: %s',
                $run->id, $step->slug, $attempt, _kind( $e, $state ) );
            # A step may say more than that, and what to do. When it cannot, the plain words are sent.
            my $alert;
            if ( $halted && $step->can('stopped_alert') ) {
                try { $alert = $step->stopped_alert( $db, $run ) }
                catch ($alert_error) { $job->app->log->error( "could not word the alert of run $run_id: " . _kind($alert_error) ) }
            }
            $alert //= { subject => 'A background task stopped: finish it by hand', message => sprintf(
                'Registry tried %d times to carry on with something a person began, at its step "%s", and gave up. %s%s Look at it and finish it by hand. '
                . 'If you need help, give Registry support this number: %s.', $attempt, $step->slug, Registry::DAO::UnfinishedChange->why("$e"),
                length( $run->data->{owed_payment_id} // '' ) ? ' It is about payment ' . $run->data->{owed_payment_id} . '.' : '', $run->id ) };
            # Nobody is waiting on the run, so its halt is put in front of
            # the tenant's admins rather than left on the run alone.
            if ( $halted && $alert_admins ) {
                # The step's error is what the job fails with: a failed alert is logged, never allowed to replace it.
                my $told;
                try {
                    $told = Registry::DAO::Notification->alert_admins( $db, $alert->{subject},
                        $alert->{message}, { workflow_run_id => $run->id, step => $step->slug } );
                }
                catch ($alert_error) {
                    $job->app->log->error( "could not alert the admins of tenant $tenant (" . _kind($alert_error) . "): $why" );
                    $told = -1;
                }
                $job->app->log->error("tenant $tenant has no active admin to tell: $why") unless $told;
            }
            $job->app->log->error($why) if $halted;
            die $e;
        }

        return _stopped( $db, $run, $run->latest_step($db)->slug, 'completed' );
    }

    # What the log may say of $error: its kind and its place. Its words can hold what somebody typed; those of the
    # step's error are on the run.
    sub _kind ( $error, $state = '' ) {
        return Registry::Service::Stripe::Error->for_log($error) if "$error" =~ /Stripe (?:\w+_error|API Error):/;
        my $kind = "$error" =~ /\bDBD::Pg\b/ ? 'an error of the database' . ( $state ? " (SQLSTATE $state)" : '' ) : 'an error';
        my ($where) = "$error" =~ /( at \S+\.(?:pm|pl|t) line [0-9]+)\b/;
        return "$kind, whose words are not logged" . ( $where // '' );
    }

    # A drive that ended without dying clears any failure an earlier one recorded. A halt is this drive's own: a step
    # that finds that only an admin can go on halts the run itself.
    sub _stopped ( $db, $run, $stopped_at, $reason ) {
        $run->update_data( $db, { __driver => undef } ) if $run->data->{__driver} && !$run->data->{__driver}{state};
        return { run_id => $run->id, stopped_at => $stopped_at, reason => $reason };
    }

    # A step that talks to Stripe returns a promise. The job runs outside the
    # daemon's loop, so waiting on it here settles it; a rejection dies.
    sub _settled ($result) {
        return $result unless $result isa Mojo::Promise;
        my ( $value, $error, $rejected );
        $result->then( sub ($v) { $value = $v },
                       sub ($e) { ( $error, $rejected ) = ( $e, 1 ) } )->wait;
        die $error if $rejected;
        # A promise that never settled (e.g. waited on inside a running loop)
        # leaves no result; going on would re-run the same step forever.
        die "continue_workflow_run: step did not settle\n" unless ref $value eq 'HASH';
        return $value;
    }
}
