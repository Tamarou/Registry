# ABOUTME: Minion job that refunds an instalment Stripe charged after its place was dropped and its refund requested.
# ABOUTME: Queued with the webhook's own transaction, retried on its attempts; the last failed attempt tells the studio's admins.
use 5.42.0;
use Object::Pad;

class Registry::Job::RefundPaidInstalment {
    use Mojo::Promise;
    use Registry::DAO::Notification;
    use Registry::DAO::Payment;
    use Registry::DAO::WorkflowSteps::ApplyRefundPolicy;

    # The registering app's Minion, for the webhook that queues the job inside
    # its transaction: a handler's DAO is a database, not the app.
    my $registered;

    sub register ($class, $app) {
        $registered = $app->minion;
        $app->minion->add_task( refund_paid_after_drop => sub ($job, @args) {
            $class->new->run( $job, @args );
        } );
    }

    sub minion ($class) { $registered // die "refund jobs are not registered with any app\n" }

    # One job per instalment row: a second ask finds the first still waiting.
    # The refund itself is idempotent on its key, so two jobs would still be one refund.
    sub enqueue ( $class, $minion, $row_id, $slug ) {
        return if $minion->jobs( {
            tasks  => ['refund_paid_after_drop'],
            notes  => [$row_id],
            states => [ 'inactive', 'active' ],
        } )->total;
        return $minion->enqueue( refund_paid_after_drop => [ $row_id, $slug ],
            { attempts => 10, notes => { $row_id => 1 } } );
    }

    method run ( $job, $row_id, $slug ) {
        my $db  = $job->app->dao('registry')->connect_schema($slug)->db;
        my $row = Registry::DAO::Payment->find( $db, { id => $row_id } )
            or return $job->finish("instalment $row_id is gone");

        # Queued in the webhook's transaction, so the job may run before it commits.
        if ( $row->status !~ /\A(?:completed|refund_pending)\z/ ) {
            return $job->finish("instalment $row_id was never paid: nothing to refund") if $job->info->{attempts} <= 1;
            die "instalment $row_id is not recorded as paid yet\n";
        }

        my ( $sent, $error, $failed );
        Registry::DAO::WorkflowSteps::ApplyRefundPolicy->refund_after_drop( $db, $row_id )
            ->then( sub ($s = undef) { $sent = $s }, sub ($e) { ( $error, $failed ) = ( $e, 1 ) } )->wait;
        if ($failed) {
            Registry::DAO::Notification->alert_admins( $db, 'An instalment paid after a drop was not refunded',
                "Registry could not refund instalment payment $row_id, paid after the booking was dropped. "
                . "Refund it by hand in the studio's Stripe dashboard. ($error)", { payment_id => $row_id } )
                if $job->info->{attempts} <= 1;
            die "refund of instalment $row_id failed: $error";
        }
        return $job->finish( $sent ? "instalment $row_id refunded as $sent->{refund_id}" : "instalment $row_id had nothing left to refund" );
    }
}
