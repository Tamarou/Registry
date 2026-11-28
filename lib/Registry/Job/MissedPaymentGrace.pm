# ABOUTME: Minion job that ends the places whose missed_payment grace ran out with the instalment still unpaid.
# ABOUTME: Per tenant with a Stripe account, asks Stripe whether each owed invoice is still open, then queues the schedule cancel.
use 5.42.0;
use Object::Pad;

class Registry::Job::MissedPaymentGrace {
    use Registry::Job::Recurring;
    use Registry::Controller::Webhooks;
    use Registry::Service::Stripe;
    use Registry::DAO::Entitlement;
    use Registry::DAO::Tenant;

    sub register ($class, $app) {
        Registry::Job::Recurring->add_task( $app, missed_payment_grace => sub ($job, @args) {
            $class->new->run( $job, @args );
        } );
    }

    method run ($job) {
        my $app = $job->app;
        my $tenants = Registry::DAO::Tenant->with_connect_account( $app->dao('registry')->db );
        # One broken tenant must not hold up the rest; it is reported by slug, as the other sweeps do.
        my ( @covered, @skipped, @ended );
        for my $tenant (@$tenants) {
            try {
                push @ended, $self->end_tenant( $app, $tenant )->@*;
                push @covered, $tenant->{slug};
            }
            catch ($e) {
                ( my $reason = "$e" ) =~ s/\s+/ /g;
                $app->log->error("missed_payment_grace: tenant $tenant->{slug} failed: $reason");
                push @skipped, { slug => $tenant->{slug}, error => $reason };
            }
        }
        return $job->finish( { tenants_covered => \@covered, tenants_skipped => \@skipped, ended => \@ended } );
    }

    # The places of $tenant whose grace ran out, ended and their schedules'
    # cancel queued as each ends, as the webhook does for an `end` policy;
    # then the cancel of any unpaid place whose schedule is still live, which
    # an earlier run may have ended and lost the queueing of.
    method end_tenant ($app, $tenant) {
        my $db       = $app->dao( $tenant->{slug} )->db;
        my $stripe   = Registry::Service::Stripe->from_env->for_account( $tenant->{account} );
        my $webhooks = Registry::Controller::Webhooks->new( app => $app );
        my $ids = Registry::DAO::Entitlement->end_lapsed_grace( $db, $stripe,
            sub ( $eid, $e ) {
                ( my $reason = "$e" ) =~ s/\s+/ /g;
                $app->log->error("missed_payment_grace: tenant $tenant->{slug} entitlement $eid failed: $reason");
            },
            sub ($eid) { $webhooks->_queue_schedule_cancel( $eid, $tenant->{slug} ) } );
        $webhooks->_queue_schedule_cancel( $_, $tenant->{slug} ) for Registry::DAO::Entitlement->unpaid_with_live_schedule($db)->@*;
        return [ map { "$tenant->{slug}:$_" } @$ids ];
    }
}
