# ABOUTME: Minion jobs that create, and cancel, the Stripe schedule for one child's instalments after the first.
# ABOUTME: Run after checkout's COMMIT, keyed by entitlement and retried; the last failure alerts the studio's admins.
use 5.42.0;
use Object::Pad;

class Registry::Job::InstalmentSchedule {
    use Registry::DAO;
    use Registry::DAO::Entitlement;
    use Registry::DAO::Notification;
    use Registry::DAO::Payment;

    # What each task does to an entitlement's schedule, and what its admins
    # are told when the last attempt fails.
    my %TASK = (
        instalment_schedule => {
            act     => 'schedule_instalments_for',
            done    => 'scheduled as',
            none    => 'has no instalments to schedule',
            subject => 'Instalments could not be scheduled',
            told    => 'Registry could not set up the remaining instalments of entitlement %s '
                     . '(tenant %s) at Stripe%s, so the family has paid instalment one and will '
                     . 'not be charged the rest. Collect them by hand, or ask Registry support '
                     . 'to schedule them.',
            # When a schedule Stripe made could not be cancelled either.
            live    => 'Registry could not record the remaining instalments of entitlement %s '
                     . '(tenant %s), and could not cancel what Stripe had made (%s), so the '
                     . 'family may still be charged by Stripe for them. Cancel that schedule in '
                     . "the studio's Stripe dashboard before collecting anything by hand.",
        },
        cancel_instalment_schedule => {
            act     => 'cancel_instalment_schedule',
            done    => 'cancelled',
            none    => 'had no instalment schedule to cancel',
            subject => 'Instalments could not be cancelled',
            told    => 'Registry could not cancel the remaining instalments of entitlement %s '
                     . '(tenant %s) at Stripe%s, so the family may still be charged for them. '
                     . "Cancel the schedule in the studio's Stripe dashboard, or ask Registry "
                     . 'support to cancel it.',
        },
    );

    # The registering app's Minion, for the checkout step that queues these
    # after its COMMIT: a workflow step is handed a database, not the app.
    my $registered;

    sub register ($class, $app) {
        $registered = $app->minion;
        for my $task ( keys %TASK ) {
            $app->minion->add_task( $task => sub ($job, @args) {
                $class->new->run( $job, $task, @args );
            } );
        }
    }

    # The Minion the jobs were registered with; dies before any app has.
    sub minion ($class) { $registered // die "instalment jobs are not registered with any app\n" }

    # Queues $task for $entitlement_id in tenant $slug. Ten attempts on
    # Minion's default backoff (retries**4 + 15 seconds) is about two and a
    # half hours: past a Stripe outage or a deploy restart, and inside the
    # 24 hours Stripe keeps the job's Idempotency-Keys. One job per
    # entitlement and task: a second ask finds the first still waiting and
    # adds nothing. Two asks at the same instant can still queue two, which
    # is harmless: each run finds what the other did.
    sub enqueue ( $class, $minion, $task, $entitlement_id, $slug ) {
        return if $minion->jobs( {
            tasks  => [$task],
            notes  => [$entitlement_id],
            states => [ 'inactive', 'active' ],
        } )->total;
        return $minion->enqueue( $task => [ $entitlement_id, $slug ],
            { attempts => 10, notes => { $entitlement_id => 1 } } );
    }

    # Queues the cancel of entitlement $eid's instalment schedule. The entitlement
    # is already ended and committed, so a failure to queue cannot undo it: the
    # tenant's admins are told, since the schedule would keep billing.
    sub queue_cancel ($class, $app, $eid, $slug) {
        try { $class->enqueue( $class->minion,
                cancel_instalment_schedule => $eid, $slug ) }
        catch ($e) {
            $app->log->error("could not queue the schedule cancel for entitlement $eid (tenant $slug): $e");
            try {
                require Registry::DAO::Notification;
                Registry::DAO::Notification->alert_admins( $app->dao('registry')->connect_schema($slug)->db,
                    'Instalments were not cancelled',
                    "Registry ended entitlement $eid for a missed payment but could not queue the cancel of its "
                    . "Stripe schedule, so Stripe may keep billing the family. Cancel it in the studio's Stripe "
                    . "dashboard, or ask Registry support. ($e)", { entitlement_id => $eid } );
            }
            catch ($e2) { $app->log->error("could not alert the admins of tenant $slug about entitlement $eid: $e2") }
        }
    }

    # $entitlement_id was made by a paid cart charge. $slug is the tenant
    # schema it lives in -- a job has no request to infer the tenant from.
    method run ( $job, $task, $entitlement_id, $slug ) {
        unless ( $entitlement_id && $slug ) {
            return $job->fail("$task needs an entitlement id and a tenant slug");
        }

        my $dao = $job->app->dao($slug);
        my $entitlement = Registry::DAO::Entitlement->find( $dao->db, { id => $entitlement_id } );
        return $job->finish("entitlement $entitlement_id is gone") unless $entitlement;

        # Stripe is reached here, so a failure must be retried rather than
        # swallowed: dying fails the job, and Minion retries it on the attempts
        # enqueue gave it. Every run looks for what an earlier one did first,
        # and never changes the key.
        my $schedule_id;
        try { $schedule_id = $self->act_on( $dao->db, $entitlement, $TASK{$task}{act} ) }
        catch ($e) {
            # Minion counts attempts down on each retry: one left is the last.
            $self->_alert( $job, $dao->db, $task, $entitlement, $slug, $e )
                if $job->info->{attempts} <= 1;
            die $e;
        }

        return $job->finish(
            $schedule_id
                ? "entitlement $entitlement_id $TASK{$task}{done} $schedule_id"
                : "entitlement $entitlement_id $TASK{$task}{none}"
        );
    }

    # Separated so it can be tested without a Minion context, as
    # DomainVerification::check_pending_domains is.
    method create_for ( $db, $entitlement ) {
        return $self->act_on( $db, $entitlement, 'schedule_instalments_for' );
    }

    method act_on ( $db, $entitlement, $act ) {
        # A place that changed offers has no payment of its own: its schedule is the checkout
        # payment's, recorded against the entitlement that payment made.
        my $owner   = Registry::DAO::Payment->schedule_owner( $db, $entitlement )
            or die 'entitlement ' . $entitlement->id . " was made by no payment\n";
        my $payment = $owner->payment($db);
        my $schedule = $payment->$act( $db, $owner );
        # A place ended for a missed payment leaves its invoice payable: void it.
        $payment->void_missed_invoice( $db, $entitlement ) if $act eq 'cancel_instalment_schedule';
        return $schedule;
    }

    # Both who can act: the tenant's admins, whose family it is, and the
    # platform's operators, who can re-run the job once Stripe recovers.
    method _alert ( $job, $db, $task, $entitlement, $slug, $err ) {
        my $entitlement_id = $entitlement->id;

        # A schedule an attempt made at Stripe but never recorded would bill
        # on unseen: cancelled before the admins are told the family will not
        # be charged, and if it cannot be, they are told it may be.
        my ( $message, $cancelled ) = ( $TASK{$task}{told}, '' );
        if ( $task eq 'instalment_schedule' ) {
            try {
                my $payment = $entitlement->payment($db);
                my $ids = $payment ? $payment->cancel_unrecorded_schedules( $db, $entitlement ) : [];
                $cancelled = " (it cancelled the schedule Stripe had made, @$ids)" if @$ids;
            }
            catch ($e) {
                ( $cancelled = "$e" ) =~ s/\s+\z//;
                $message = $TASK{$task}{live};
            }
        }
        Registry::DAO::Notification->alert_admins( $db, $TASK{$task}{subject},
            sprintf( $message, $entitlement_id, $slug, $cancelled ),
            { entitlement_id => $entitlement_id } );
        $job->app->log->error( "$task for entitlement $entitlement_id (tenant $slug) "
              . 'failed its last attempt: '
              . ( "$err" =~ s/([^\x20-\x7e])/sprintf '\\x{%x}', ord $1/ger ) );
    }
}
