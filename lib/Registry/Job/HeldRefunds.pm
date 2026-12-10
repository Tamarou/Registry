# ABOUTME: Minion job that settles refunds held as pending whose refund.updated never settled them.
# ABOUTME: Per tenant with a Stripe account: stored refund events whose refund is now held, then held refunds asked of Stripe.
use 5.42.0;
use Object::Pad;

class Registry::Job::HeldRefunds {
    use Registry::Job::Recurring;
    use Registry::Service::Stripe;
    use Registry::DAO::Payment;
    use Registry::DAO::Tenant;
    use Registry::DAO::WebhookEvent;

    # A refund held longer than this is asked of Stripe: Stripe's retries of a
    # refund.updated last days, but one that arrived before the hold was written
    # is stored unsettled, and one that never arrived is lost for good.
    use constant HELD_HOURS => 6;

    # A refund.updated that beat the hold arrives within seconds of it, so a
    # stored event older than this cannot be that one; the held-refund read below
    # covers whatever it left.
    use constant EVENT_DAYS => 3;

    sub register ($class, $app) {
        Registry::Job::Recurring->add_task( $app, held_refunds => sub ($job, @args) {
            $class->new->run( $job, @args );
        } );
    }

    method run ($job) {
        my $app     = $job->app;
        my $tenants = Registry::DAO::Tenant->with_connect_account( $app->dao('registry')->db );
        # One broken tenant must not hold up the rest; it is reported by slug, as the other sweeps do.
        my ( @covered, @skipped );
        for my $tenant (@$tenants) {
            try {
                $self->sweep_tenant( $app, $tenant );
                push @covered, $tenant->{slug};
            }
            catch ($e) {
                ( my $reason = "$e" ) =~ s/\s+/ /g;
                $app->log->error("held_refunds: tenant $tenant->{slug} failed: $reason");
                push @skipped, { slug => $tenant->{slug}, error => $reason };
            }
        }
        return $job->finish( { tenants_covered => \@covered, tenants_skipped => \@skipped } );
    }

    method sweep_tenant ($app, $tenant) {
        my $db = $app->dao( $tenant->{slug} )->db;

        # What Stripe already told us. Settling releases the hold, so an event
        # for a refund that is not held (or no longer is) does nothing.
        for my $refund ( @{ Registry::DAO::WebhookEvent->stored_refunds(
                $app->dao('registry')->db, $tenant->{slug}, EVENT_DAYS ) } ) {
            # One event that cannot be settled must not hold up the rest.
            try { $self->settle( $app, $db, $tenant, $refund ) }
            catch ($e) {
                $app->log->error( "held_refunds: stored refund " . _printable( $refund->{id} )
                      . " (tenant $tenant->{slug}) failed: " . _printable($e) );
            }
        }

        # What Stripe never told us. Asked of the account the payment was
        # charged on, which is not necessarily the tenant's current one.
        # shortcut: a refund still pending is asked again on every run until it
        # settles; record when it was last asked if bank refunds ever pile up.
        for my $held ( @{ Registry::DAO::Payment->held_refunds_older_than( $db, HELD_HOURS ) } ) {
            try {
                my $stripe = Registry::Service::Stripe->from_env;
                $stripe = $stripe->for_account( $held->{account} ) if defined $held->{account};
                $self->settle( $app, $db, $tenant, $stripe->retrieve_refund( $held->{refund_id} ) );
            }
            catch ($e) {
                # One unreachable refund must not hold up the rest; the next run asks again.
                $app->log->error( "held_refunds: refund " . _printable( $held->{refund_id} )
                      . " (tenant $tenant->{slug}) failed: " . _printable($e) );
            }
        }
    }

    method settle ($app, $db, $tenant, $refund) {
        return unless ref $refund eq 'HASH' && defined $refund->{id} && !ref $refund->{id};
        my $tx = $db->begin;
        my $outcome = Registry::DAO::Payment->settle_held_refund( $db, $refund ) // return;
        $tx->commit;
        $app->log->info( "held_refunds: tenant $tenant->{slug} refund " . _printable( $refund->{id} )
              . ' settled as ' . _printable($outcome) );
    }

    sub _printable ($v) { "$v" =~ s/([^\x20-\x7e])/sprintf '\\x{%x}', ord $1/ger }
}
