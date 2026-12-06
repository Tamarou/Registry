# ABOUTME: Sends queued email notifications. Nothing drained the queue, so none had ever been sent.
# ABOUTME: Tenant-aware, like every other sweep: notifications live in per-tenant schemas.
use 5.42.0;
use utf8;

use Object::Pad;
use JSON::PP ();

class Registry::Job::SendNotifications {
    use Registry::Job::Recurring;

    sub register ($class, $app) {
        Registry::Job::Recurring->add_task( $app, send_notifications => sub ($job, @args) {
            $class->perform( $job, @args );
        } );
    }

    # Notification->create writes a row and returns; this sweep sends them.
    # A job rather than an inline send, because what queues them -- the
    # session checkout's confirmation and the waitlist's offers -- is reached
    # from payment settlement, and a blocking network call there is #284:
    # inside a running IOLoop it can never settle. Minion also gives the
    # retries.
    sub perform ( $class, $job, $slug = undef ) {
        my $app = $job->app;
        my $log = $app->log;

        try {
            my $dao = $app->dao;

            my $result = $slug
                ? { scope => 'tenant', slug => $slug,
                    %{ $class->send_for_tenant( $dao, $slug, $log ) } }
                : { scope => 'all_tenants',
                    %{ $class->send_all_tenants( $dao, $log ) } };

            $job->finish($result);
        }
        catch ($e) {
            $log->error("SendNotifications job failed: $e");
            $job->fail("Sending notifications failed: $e");
        }
    }

    # One query per tenant schema, the same shape as the other sweeps:
    # notifications are unqualified in Registry::DAO::Notification, so they
    # resolve through the tenant search_path and live per tenant.
    sub send_all_tenants ( $class, $dao, $log ) {
        require Registry::DAO::Tenant;

        my $tenants = Registry::DAO::Tenant->get_all_tenant_schemas( $dao->db );

        # Declared separately: in a list assignment the first array slurps
        # the whole right-hand side.
        my @covered;
        my @skipped;
        my $sent   = 0;
        my $failed = 0;
        my $held   = 0;
        my %scheduled = ( sent => 0, held => 0 );
        for my $tenant (@$tenants) {
            my $slug = $tenant->{slug};

            try {
                my $counts = $class->send_for_tenant( $dao, $slug, $log );
                $sent   += $counts->{sent};
                $failed += $counts->{failed};
                $held   += $counts->{held} // 0;
                $scheduled{$_} += $counts->{"scheduled_$_"} // 0 for keys %scheduled;
                push @covered, $slug;
            }
            catch ($e) {
                # Carried out with the slug, not just logged. A sweep built to
                # survive a bad tenant reports success identically whether it
                # skipped none or half the fleet unless it says which (#470).
                my $reason = "$e";
                $reason =~ s/\s+/ /g;
                $log->error("SendNotifications failed for tenant $slug: $reason");
                push @skipped, { slug => $slug, error => $reason };
            }
        }

        return {
            tenants_covered => \@covered,
            tenants_skipped => \@skipped,
            sent            => $sent,
            failed          => $failed,
            # Held rather than sent or failed: a third outcome, and one an
            # operator needs to see rather than infer from a shortfall.
            held            => $held,
            scheduled_sent  => $scheduled{sent},
            scheduled_held  => $scheduled{held},
        };
    }

    # How many more bulk emails tenant $slug may send, or undef for no limit
    # (a verified domain lifts it, or its version carries no allowance).
    #
    # A BACKSTOP: compose will refuse past the allowance (Task 11), so once it
    # does this holds mail only when a race slipped past compose. A tenant with no entitlement granting
    # `email sending` gets 0 -- absence is not zero, but it has no bulk mail
    # to send. Sign-in links and transactional mail are not bulk and never reach it.
    sub send_allowance ( $class, $db, $slug ) {
        require Registry::DAO::Tenant;
        require Registry::DAO::MeteringEvent;
        my $tenant = Registry::DAO::Tenant->find( $db, { slug => $slug } ) // return 0;
        my $grant  = Registry::DAO::MeteringEvent->entitlement_for( $db, $tenant->id, 'email sending', 'email_sends' )
            // return 0;
        return Registry::DAO::MeteringEvent->remaining( $db, $grant, 'email sending',
            { bulk => JSON::PP::true }, pending => 0 );
    }

    sub send_for_tenant ( $class, $dao, $slug, $log ) {
        require Registry::DAO::Notification;
        require Registry::DAO::Message;

        # registry carries the platform's own notifications -- a tenant signing
        # up gets email verification and magic links there -- so unlike the
        # waitlist sweeps it is NOT skipped.
        my $tenant_dao = $slug eq 'registry' ? $dao : $dao->connect_schema($slug);
        my $db         = $tenant_dao->db;

        # Due scheduled messages are sent inline here, before the drain; the drain below only retries email that failed.
        my $scheduled = Registry::DAO::Message->send_due_scheduled($db);

        # Oldest first, so a backlog drains in the order it was promised.
        # Bounded per run: a first run against a long-accumulated queue should
        # not hold a worker for an unbounded time, and the next run takes the
        # rest.
        #
        # send_email stamps failed_at and a reason rather than throwing, and
        # leaves sent_at NULL -- so a bare `sent_at IS NULL` would retry a
        # permanently bad address on every run, for ever, warning each time.
        # Retried after an hour so a Postmark blip or a transport outage
        # recovers on its own, and abandoned after three days so a dead address
        # stops costing anything. An abandoned row keeps failed_at and
        # failure_reason, so it is still answerable rather than merely quiet.
        my $rows = $db->query( <<~'SQL' )->expand->hashes->to_array;
            SELECT * FROM notifications
             WHERE channel = 'email'
               AND sent_at IS NULL
               AND created_at > now() - interval '3 days'
               AND ( failed_at IS NULL
                     OR failed_at < now() - interval '1 hour' )
             ORDER BY created_at
             LIMIT 200
            SQL

        # Read once per run, not per message, and counted down locally.
        my $allowance = $class->send_allowance( $db, $slug );

        my ( $sent, $failed, $held ) = ( 0, 0, 0 );
        for my $row (@$rows) {
            # Over the allowance: HELD, not dropped. The row keeps sent_at NULL and no
            # failed_at, so it is still queued, still findable, and goes out on a
            # later run once the allowance grows (a verified domain, a new version). Deleting it, or
            # stamping it failed, would lose a message a tenant believes it sent.
            #
            # It does eventually expire: the query above ignores anything older
            # than three days, so a tenant that stays over the allowance that long
            # loses the backlog -- which is the right outcome for a
            # three-day-old announcement, and the wrong one to discover by
            # surprise. Named in the result so it is visible in Minion::Admin.
            if ( defined $allowance && Registry::DAO::Notification->is_bulk_type( $row->{type} ) ) {
                if ( $allowance <= 0 ) {
                    $held++;
                    next;
                }
                $allowance--;
            }

            my $notification = Registry::DAO::Notification->new(%$row);

            # Per notification, not per tenant. One address that bounces must
            # not strand every other parent's mail behind it.
            #
            # send_email RETURNS 0 on failure rather than throwing -- it records
            # failed_at itself and warns -- so the count turns on the return
            # value. The try is a backstop for anything that escapes it.
            try {
                $notification->send_email($db) ? $sent++ : $failed++;
            }
            catch ($e) {
                my $reason = "$e";
                $reason =~ s/\s+/ /g;
                $log->error( "SendNotifications: notification $row->{id} "
                           . "for tenant $slug failed: $reason" );
                $failed++;
            }
        }

        $log->warn( "SendNotifications: tenant $slug reached its bulk allowance at send; "
                  . "$held held (compose should have refused)" ) if $held;

        return { sent => $sent, failed => $failed, held => $held,
                 scheduled_sent => $scheduled->{sent}, scheduled_held => $scheduled->{held} };
    }
}
