# ABOUTME: Recurring Minion sweep that tells Stripe of each metered use once, by the use's id, and alarms before Stripe will no longer take one.
# ABOUTME: A duplicate answer means Stripe has it; a failure that may have landed is retried for 20 hours only, then parked and alerted.
use 5.42.0;
use Object::Pad;

class Registry::Job::ReportMeterEvents {
    use Registry::Job::Recurring;
    use Registry::DAO::MeteringEvent;
    use Registry::DAO::Notification;
    use Registry::Service::Stripe;

    sub register ($class, $app) {
        Registry::Job::Recurring->add_task( $app, report_meter_events => sub ($job, @args) {
            $class->new->run($job);
        } );
    }

    # The ledger and every metered entitlement are registry's, so the platform account alone is asked.
    # Each use is posted on its own and judged on its own; nothing a use's failure does stops another.
    method run ($job) {
        my $app    = $job->app;
        my $db     = $app->dao('registry')->db;
        my $stripe = Registry::Service::Stripe->from_env;
        my %count  = ( reported => 0, refused => 0, ambiguous => 0, alerted => 0 );
        for my $use ( Registry::DAO::MeteringEvent->due_for_stripe($db)->@* ) {
            my $id = $use->{id};
            # Claimed per use, right before its post: a slow run cannot post one past the dedupe window.
            my $claim = Registry::DAO::MeteringEvent->mark_attempted( $db, $id ) or next;
            my $failed;
            try {
                $stripe->_await( $stripe->create_meter_event_async( {
                    event_name                  => $use->{meter_key},
                    identifier                  => $id,
                    timestamp                   => $use->{occurred_at_epoch},
                    'payload[stripe_customer_id]' => $use->{stripe_customer_id},
                    'payload[value]'            => $use->{quantity},
                } ) );
            }
            catch ($e) { $failed = "$e" }
            my $kind = defined $failed ? $self->classify( $id, $failed ) : 'reported';
            ( my $error = $failed // '' ) =~ s/\s+\z//;
            # Outside the try: a database failure here is the database's, not Stripe's, and dies loudly.
            # The claim stays, so the use is capped as if ambiguous, never forgotten.
            if ( $kind eq 'reported' ) { Registry::DAO::MeteringEvent->mark_reported( $db, $id ) }
            elsif ( $kind eq 'refused' ) { Registry::DAO::MeteringEvent->mark_refused( $db, $id, $error, $claim->{was_ambiguous} ) }
            else { Registry::DAO::MeteringEvent->mark_ambiguous( $db, $id, $error ) }
            $count{$kind}++;
        }
        $count{alerted} = $self->alert( $db );
        return $job->finish( \%count );
    }

    # reported: Stripe already holds this use (its exact duplicate answer). refused: Stripe plainly
    # declined it, so it did not land and can be tried again. ambiguous: it may have landed, so it is
    # tried again only inside Stripe's dedupe window. A reworded 400 that names this use is ambiguous
    # too, so a duplicate said another way is never posted after the window and billed twice.
    method classify ( $id, $error ) {
        return 'reported' if $error =~ /^Stripe invalid_request_error: An event already exists with identifier \Q$id\E\.(?: at |$)/;
        return 'ambiguous' if $error =~ /^Stripe invalid_request_error/ && index( $error, $id ) >= 0;
        return 'refused'   if $error =~ /^Stripe (?:invalid_request_error|card_error|idempotency_error)/;
        return 'ambiguous';
    }

    # One alert for everything newly in need of it, each use named once, ever.
    method alert ($db) {
        my $uses = Registry::DAO::MeteringEvent->needing_alert($db);
        return 0 unless @$uses;
        my $tx = $db->begin;
        Registry::DAO::Notification->alert_platform( $db,
            'Metered uses Stripe has not been told of',
            join( "\n", 'These uses are not reported to Stripe, and soon will not be, or never can be:',
                map { "$_->{holder_slug}: $_->{meter_key} at $_->{occurred_at} ($_->{why}), use $_->{id}" } @$uses ),
            { event_ids => [ map { $_->{id} } @$uses ] } );
        Registry::DAO::MeteringEvent->mark_alerted( $db, [ map { $_->{id} } @$uses ] );
        $tx->commit;
        return scalar @$uses;
    }
}
