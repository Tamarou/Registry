# ABOUTME: Minion job that settles paid instalment invoices no webhook recorded, as the Connect webhook would have.
# ABOUTME: Per tenant with a Stripe account, lists each live schedule's paid invoices and flags any it cannot place.
use 5.42.0;
use Object::Pad;

class Registry::Job::InstalmentReconcile {
    use Registry::Job::Recurring;
    use Registry::Job::InstalmentSchedule;
    use Registry::Service::Stripe;
    use Registry::DAO::Payment;
    use Registry::DAO::Tenant;

    sub register ($class, $app) {
        Registry::Job::Recurring->add_task( $app, instalment_reconcile => sub ($job, @args) {
            $class->new->run( $job, @args );
        } );
    }

    # An invoice billed before its schedule was recorded is dropped by the
    # webhook after a day (_settle_connect_event), so the family shows as owing
    # what Stripe collected. Stripe's list is the record: every paid invoice on
    # a schedule is settled here, on its bound row or the next owed one, and one no row
    # can take (also on a fully paid set) is flagged.
    method run ($job) {
        my $app = $job->app;
        my $tenants = Registry::DAO::Tenant->with_connect_account( $app->dao('registry')->db );
        # One broken tenant must not hold up the rest; it is reported by slug, as the other sweeps do.
        my ( @covered, @skipped );
        for my $tenant (@$tenants) {
            try {
                $self->reconcile_tenant( $app, $tenant );
                push @covered, $tenant->{slug};
            }
            catch ($e) {
                ( my $reason = "$e" ) =~ s/\s+/ /g;
                $app->log->error("instalment_reconcile: tenant $tenant->{slug} failed: $reason");
                push @skipped, { slug => $tenant->{slug}, error => $reason };
            }
        }
        return $job->finish( { tenants_covered => \@covered, tenants_skipped => \@skipped } );
    }

    method reconcile_tenant ($app, $tenant) {
        my $db = $app->dao( $tenant->{slug} )->db;
        # Every set with a row owed, and settled ones for 60 days after their last row changed:
        # Stripe retries an unpaid invoice for at most that long, so a set settled for longer
        # (completed or cancelled) can receive nothing more, and it is not asked about.
        my $schedules = Registry::DAO::Payment->schedules_with_instalments($db);

        my $stripe = Registry::Service::Stripe->from_env->for_account( $tenant->{account} );
        for my $schedule (@$schedules) {
            try { $self->reconcile_schedule( $app, $db, $stripe, $tenant, $schedule ) }
            catch ($e) {
                # One unreachable schedule must not hold up the rest; the next run retries it.
                $app->log->error( "instalment_reconcile: schedule "
                      . _printable($schedule) . " (tenant $tenant->{slug}) failed: "
                      . _printable($e) );
            }
        }
    }

    method reconcile_schedule ($app, $db, $stripe, $tenant, $schedule) {
        my $sub_id = $stripe->retrieve_subscription_schedule($schedule)->{subscription};
        $sub_id = $sub_id->{id} if ref $sub_id eq 'HASH';
        return unless defined $sub_id && !ref $sub_id;    # not started: nothing billed

        # shortcut: first page only (100 invoices, well past any plan's length);
        # page with starting_after if a schedule ever bills more.
        my $invoices = $stripe->list_invoices(
            { subscription => $sub_id, status => 'paid', limit => 100 } )->{data} // [];

        # Oldest first, so each takes the earliest owed row as it would have live.
        for my $invoice ( sort { ( $a->{created} // 0 ) <=> ( $b->{created} // 0 ) } @$invoices ) {
            my $invoice_id = $invoice->{id};
            next unless defined $invoice_id && !ref $invoice_id;
            # Only what the schedule billed, as the webhook decides.
            next unless ( $invoice->{billing_reason} // '' )
                =~ /\Asubscription_(?:create|cycle|update)\z/;

            # Bound invoices too: payment_failed binds a row before the retry
            # pays, and settling is idempotent (a completed row is not touched).
            my $tx = $db->begin;
            Registry::DAO::Payment->settle_instalment_invoice(
                $db, { type => 'invoice.paid', data => { object => $invoice } }, $schedule, $app->log );
            $tx->commit;

            next if Registry::DAO::Payment->instalment_invoice_bound( $db, $schedule, $invoice_id );
            $app->log->error( "instalment_reconcile: tenant $tenant->{slug} schedule "
                  . _printable($schedule) . ': paid invoice ' . _printable($invoice_id)
                  . ' matches no owed row; Stripe collected it but no payment records it' );
        }

        # An open invoice Stripe has stopped retrying is a final failure whose
        # webhook was dropped: applied as the webhook would, so the version's
        # missed_payment policy is not lost with it. Idempotent per invoice.
        my $open = $stripe->list_invoices(
            { subscription => $sub_id, status => 'open', limit => 100, 'expand[]' => 'data.charge' } )->{data} // [];
        # "No next attempt" also follows a subscription cancelled by hand, when
        # Stripe turns off collection on its open invoices: that is not a missed
        # payment. Only a subscription still billing, or one Stripe itself
        # cancelled for non-payment, has a final failure. Asked only when an
        # invoice looks final.
        my $billing;
        for my $invoice ( sort { ( $a->{created} // 0 ) <=> ( $b->{created} // 0 ) } @$open ) {
            next unless defined $invoice->{id} && !ref $invoice->{id};
            next unless ( $invoice->{billing_reason} // '' ) =~ /\Asubscription_(?:create|cycle|update)\z/;
            next if $invoice->{next_payment_attempt} || !( $invoice->{attempt_count} // 0 );
            $billing //= do {
                my $subscription = $stripe->retrieve_subscription($sub_id);
                my $status = $subscription->{status} // '';
                $status =~ /\A(?:active|past_due|unpaid)\z/
                    || ( $status eq 'canceled' && ( $subscription->{cancellation_details}{reason} // '' ) eq 'payment_failed' )
                    ? 1 : 0;
            };
            next unless $billing;

            my $tx = $db->begin;
            my $cancel = Registry::DAO::Payment->settle_instalment_invoice(
                $db, { type => 'invoice.payment_failed', data => { object => $invoice },
                    # When the last attempt failed, as Stripe records it: the charge it made.
                    created => ref $invoice->{charge} eq 'HASH' ? $invoice->{charge}{created} : undef }, $schedule, $app->log );
            $tx->commit;
            Registry::Job::InstalmentSchedule->queue_cancel( $app, $cancel, $tenant->{slug} ) if $cancel;
        }
    }

    sub _printable ($v) { "$v" =~ s/([^\x20-\x7e])/sprintf '\\x{%x}', ord $1/ger }
}
