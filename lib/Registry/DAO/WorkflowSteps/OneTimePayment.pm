# ABOUTME: Workflow step charging a one-time payment for what a prior step owes under a stamped offer version.
# ABOUTME: A direct charge on the seller's account with the revenue-share fee; hands the run on once it is paid.
use 5.42.0;

use Object::Pad;

class Registry::DAO::WorkflowSteps::OneTimePayment :isa(Registry::DAO::WorkflowStep) {

use Registry::DAO::Payment;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::PriceOps::Hold;

my $UUID = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;

my $UNAVAILABLE = 'This payment cannot be taken right now. Nothing has been charged.';
my $STILL_PROCESSING = 'Your earlier payment is still being processed. Nothing more has been charged.';
my $NOT_STOPPED      = 'Your earlier payment could not be stopped just now; try again shortly.';
my $OTHER_AMOUNT     = 'Your earlier payment went through, but not for what is owed now. Nothing more has been charged. Please get in touch.';

# What the payer reads when Stripe did not do what was asked.
my $BEING_SET_UP     = 'Your payment is still being set up. Nothing has been charged. Wait a moment, then press Pay again.';
my $NOT_STARTED      = 'Your payment could not be started just now. Nothing has been charged. Wait a moment, then press Pay again.';
my $NOT_TODAY        = 'Your payment could not be started, and pressing Pay again here will not help today. Nothing has been charged. Please start again from the beginning.';
my $NOT_CHECKED      = 'Your payment could not be checked just now. Wait a moment, then press Pay again: a payment that went through is not taken twice.';

# What is owed is read from the run's owed_payment, which the step before this
# one writes and the controller never accepts from a request: { offer_version_id,
# payment_plan, amount_cents, description, purpose }. The form is never read
# for any of it. The payment this step started is owed_payment_id, also
# server-owned. Nothing here knows what the payment is for: the next step does.
#
# Like the shared Payment step, the Stripe-touching branches return a promise.
method process ( $db, $form_data, $run = undef ) {
    $run //= $self->workflow($db)->latest_run($db);
    $db = $db->db if $db isa Registry::DAO;
    if ( my $moved = $self->moved_on( $db, $run ) ) { return $moved }

    # Paid, whether the webhook settled it with nobody present or the person
    # came back first: hand the run on. Both arriving is harmless.
    return {} if $self->_paid( $db, $run );

    if ( defined( my $intent_id = $form_data->{payment_intent_id} ) ) {
        return $self->_returned( $db, $run, $intent_id );
    }

    if ( my $refusal = $self->hold_for_charge( $db, $run ) ) {
        return $self->_stay( errors => [$refusal] );
    }

    return $self->_charge( $db, $run );
}

# A sentence for the payer about the failure $why: its own when this step wrote
# it, else $says. Stripe's words and Perl's are for the log.
method _in_plain_words ( $run, $why, $says ) {
    $why =~ s/\s+\z//;
    return $why if grep { $why eq $_ } $STILL_PROCESSING, $NOT_STOPPED, $OTHER_AMOUNT;
    warn 'a payment of run ' . $run->id . " could not be started or checked: $why\n";
    return $BEING_SET_UP if $why =~ /\(idempotency_key_in_use\)/;
    return $NOT_TODAY    if $why =~ /Stripe idempotency_error:/;
    return $says;
}

# _retire_intent($db, $run, $payment) -> Promise(paid?)
#
# Cancels $payment's intent on the seller's account, under one key per
# intent. Stripe refuses to cancel one that succeeded or is settling; then
# its status decides: a succeeded intent settles $payment (paid, so nothing
# new is charged), a processing or authorised one is waited on, and any
# other (already cancelled) is replaced.
method _retire_intent ( $db, $run, $payment, $strict = 0 ) {
    my $client    = $payment->stripe_client;
    my $intent_id = $payment->stripe_payment_intent_id;
    return $client->cancel_payment_intent_async( $intent_id, { _idempotency_key => "pi-cancel:$intent_id" } )->then(
        sub (@) { 0 },
        sub (@) {
            $client->retrieve_payment_intent_async($intent_id)->then( sub ($intent) {
                my $status = $intent->{status} // '';
                return $payment->process_payment_async( $db, $intent_id )->then( sub (@) {
                    $self->_paid( $db, $run ) ? 1 : do {
                        warn "payment intent $intent_id succeeded but is not for what run @{[ $run->id ]} owes\n";
                        die "$OTHER_AMOUNT\n";
                    };
                } ) if $status eq 'succeeded';
                die "$STILL_PROCESSING\n" if $status eq 'processing' || $status eq 'requires_capture';
                # Strict: the charge is only given up once Stripe says it is cancelled, never on a failed call.
                die "$NOT_STOPPED\n" if $strict && $status ne 'canceled';
                return 0;
            } );
        },
    );
}

# The charge: what is owed, as a pending payment, and its intent. A declined one
# is replaced by a new one, once its intent is cancelled ($retired is its payment's
# id), so a second tab cannot confirm it beside the new one.
method _charge ( $db, $run, $retired = undef ) {
    my $owed = $self->owed_payment( $db, $run, $retired );
    return $self->_stay( errors => $owed->{errors} ) if $owed->{errors};
    my $payment = $owed->{payment};
    return {} if $owed->{is_paid};
    return $self->_retire_intent( $db, $run, $payment )->then(
        sub ($paid) { $paid ? {} : $self->_charge( $db, $run, $payment->id ) },
        sub ($why)  { $self->_stay( errors => [ $self->_in_plain_words( $run, $why, $NOT_CHECKED ) ] ) },
    ) if $owed->{is_declined};

    my $user = Registry::DAO::User->find( $db, { id => $payment->user_id } );
    return $payment->create_payment_intent_async( $db, {
        description   => $payment->metadata->{description},
        receipt_email => $user ? $user->email : undef,
    } )->then(
        sub ($intent) {
            $self->_stay(
                payment_id       => $payment->id,
                client_secret    => $intent->{client_secret},
                stripe_account   => $payment->metadata->{stripe_account_id},
                show_stripe_form => 1 );
        },
        sub ($error) { $self->_stay( errors => [ $self->_in_plain_words( $run, $error, $NOT_STARTED ) ] ) },
    );
}

# The person's return from Stripe can land after the driver moved the run on;
# processing this step again would wind it back, so they are sent to where
# the run is: a redirect, or undef while the run is at this step.
method moved_on ( $db, $run ) {
    my $at = $run->next_step($db) // $run->latest_step($db);
    return undef if $at->id eq $self->id;
    return { redirect => join '/', '', $self->workflow($db)->slug, $run->id, $at->slug };
}

# Stripe's return leg arrives as a GET carrying payment_intent; the
# controller hands it to process only for a step that has this.
method handle_payment_callback ( $db, $run, $form_data ) { $self->process( $db, $form_data, $run ) }

# owed_payment($db, $run, $retired) -> { payment => Payment, is_paid?, is_declined? } | { errors => [...] }
#
# The payment for what the run owes: this run's own still-open row when there
# is one, otherwise a new row stamped with the offer version and the seller's
# platform terms (Payment->create). One that was paid meanwhile says so, and so
# does a declined one whose intent is still to be cancelled, unless it is $retired.
#
# Looking it up and making it are one, under the lock of the run's row: of two
# requests at once the second waits, reads the run again, and gets the first
# one's payment. The lock is let go before Stripe is asked.
method owed_payment ( $db, $run, $retired = undef ) {
    $db = $db->db if $db isa Registry::DAO;
    my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
    $run->update_data( $db, {} );    # takes the lock and reads the data again
    my $owed;
    my $now = $self->_run_payment( $db, $run );
    if ( $self->_paid( $db, $run ) ) {
        $owed = { payment => $now, is_paid => 1 };
    }
    elsif ( $ENV{STRIPE_SECRET_KEY} && $now && $now->status eq 'failed' && $now->stripe_payment_intent_id
        && $now->id ne ( $retired // '' ) ) {
        $owed = { payment => $now, is_declined => 1 };
    }
    else {
        $owed = $self->owed_row( $db, $run );
        $owed = $self->open_or_create_payment( $db, $run, $owed ) unless $owed->{errors};
    }
    $tx->commit if $tx;
    return $owed;
}

# owed_row($db, $run) -> { amount_cents, offer_version_id, metadata } | { errors => [...] }
#
# What the payment is to say. Refused, with no row written, for anything that
# would charge the wrong amount, nothing, or the wrong account.
method owed_row ( $db, $run ) {
    my sub refuse ($why) { return { errors => [$why] } }

    my $owed = $run->data->{owed_payment};
    return refuse('Nothing is owed on this run.') unless ref $owed eq 'HASH';
    my ( $version, $plan, $amount ) = $owed->@{qw( offer_version_id payment_plan amount_cents )};
    return refuse('Nothing is owed on this run: it names no offer version.')
        unless defined $version && !ref $version && $version =~ $UUID;
    return refuse('Nothing is owed on this run: it names no payment plan.')
        unless defined $plan && !ref $plan && length $plan;
    # Whole cents above zero, never a $0 charge; eight digits is Stripe's ceiling.
    return refuse('The amount owed must be a whole number of cents above zero.')
        unless defined $amount && !ref $amount && $amount =~ /\A[1-9][0-9]{0,7}\z/;

    if ( my $why = $self->payer_and_seller_refusal( $db, $run ) ) { return refuse($why) }

    # One of the version's own plans, published, in this schema.
    return refuse('The offer this payment is for cannot be sold.')
        unless $db->query( q{
            SELECT 1 FROM offer_version_payment_plans p
              JOIN offer_versions v ON v.id = p.offer_version_id
             WHERE v.id = ? AND p.id = ? AND v.published_at IS NOT NULL
        }, $version, $plan )->rows;

    return {
        amount_cents     => $amount,
        offer_version_id => $version,
        metadata         => { payment_plan_id => $plan },
    };
}

# payer_id($run) -> the user the payment is made for: the one a step named
# (payment_user_id, server-owned: a change staff run is the family's to pay),
# else the signed-in user who is paying.
method payer_id ($run) { $run->data->{payment_user_id} // $run->data->{user_id} }

# payer_and_seller_refusal($db, $run) -> refusal | undef
#
# A signed-in payer, the platform's key, and a seller ready to be charged.
# The seller is the tenant the run is in, and the charge is made on its own
# account; there is no fallback to the platform's. Without the platform's
# key (unset or empty) nothing can be charged, so no row is written either.
method payer_and_seller_refusal ( $db, $run ) {
    my $user_id = $self->payer_id($run);
    return 'Nobody is signed in to pay.'
        unless defined $user_id && !ref $user_id && $user_id =~ $UUID;
    unless ( $ENV{STRIPE_SECRET_KEY} ) {
        warn "one-time payment refused: STRIPE_SECRET_KEY is not set\n";
        return $UNAVAILABLE;
    }
    my $slug = $run->data->{__tenant_slug};
    my $row  = defined $slug && !ref $slug
        ? $db->query( 'SELECT * FROM registry.tenants WHERE slug = ?', $slug )->hash
        : undef;
    unless ( $row && Registry::DAO::Tenant->new(%$row)->stripe_connect_ready ) {
        warn sprintf "one-time payment refused: tenant '%s' is not Stripe Connect ready\n",
            $slug // '(unknown)';
        return $UNAVAILABLE;
    }
    return undef;
}

# open_or_create_payment($db, $run, { amount_cents, offer_version_id, metadata })
#   -> { payment => Payment } | { errors => [...] }
#
# Called by owed_payment, which holds the run's lock. This run's open payment is reused, so a second submit sends the same
# idempotency key and Stripe makes one intent. One that no longer matches
# what is owed is refused rather than re-priced under the same key.
# shortcut: a changed amount dead-ends the run; cancel and rotate as the
# cart step does if a prior step ever re-prices an owed payment.
method open_or_create_payment ( $db, $run, $row ) {
    my $owed = $run->data->{owed_payment};
    if ( my $open = $self->_run_payment( $db, $run ) ) {
        if ( $open->status eq 'pending' || $open->status eq 'processing' ) {
            return { errors => ['What is owed changed after this payment was started.'] }
                unless $self->_matches( $open, $owed );
            return { payment => $open };
        }
    }

    my $description = $owed->{description};
    my $purpose     = $owed->{purpose};
    my $payment = eval {
        Registry::DAO::Payment->create( $db, {
            user_id      => $self->payer_id($run),
            amount_cents => $row->{amount_cents},
            offer_version_id => $row->{offer_version_id},
            metadata     => {
                workflow_id     => $run->workflow_id,
                workflow_run_id => $run->id,
                tenant_slug     => $run->data->{__tenant_slug},
                description     => ( defined $description && !ref $description && length $description )
                    ? $description : 'Payment',
                ( defined $purpose && !ref $purpose ? ( purpose => $purpose ) : () ),
                $row->{metadata}->%*,
            },
        } );
    };
    unless ($payment) {
        # A seller with no platform entitlement dies in create, before any row.
        warn "one-time payment refused for run @{[ $run->id ]}: " . ( $@ =~ s/\s+\z//r ) . "\n";
        return { errors => [$UNAVAILABLE] };
    }

    $run->update_data( $db, { owed_payment_id => $payment->id } );
    return { payment => $payment };
}

# hold_for_charge($db, $run) -> refusal | undef
#
# What is owed may be for seats a prior step holds (owed_payment.hold_id): the
# charge is taken only while that hold is live. A lapsed or gone hold is
# released and refused before anything is charged. When the charge starts
# (the run has no payment yet) a live hold is extended by its own length, once:
# never past placed_at + 2 x lifetime, so it does not lapse under a card check
# in flight and no number of posts holds the seats longer.
method hold_for_charge ( $db, $run ) {
    $db = $db->db if $db isa Registry::DAO;
    my $owed     = $run->data->{owed_payment};
    my @hold_ids = ref $owed eq 'HASH' ? $self->held_for( $owed ) : ();
    return undef unless @hold_ids;
    my $lapsed = 'The seats held for this payment were let go. Nothing has been charged.';
    return $lapsed if grep { !defined || ref || !/$UUID/ } @hold_ids;

    my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
    # The run's row first, as the change steps lock it: whether a payment
    # started is read under it, never from a copy loaded before.
    my $started = $db->query( q{SELECT data->>'owed_payment_id' FROM workflow_runs WHERE id = ? FOR UPDATE},
        $run->id )->array->[0];
    my $live = Registry::PriceOps::Hold->live_sql('holds');
    my $refusal;
    for my $hold_id ( sort @hold_ids ) {
        my $hold = $db->query( "SELECT $live AS live FROM holds WHERE id = ? AND workflow_run_id = ? FOR UPDATE",
            $hold_id, $run->id )->hash;
        next if $hold && $hold->{live};
        $db->query( q{UPDATE holds SET state = 'released' WHERE id = ? AND state = 'held'}, $hold_id ) if $hold;
        $refusal //= $hold ? 'The seats held for this payment lapsed. Nothing has been charged.' : $lapsed;
    }
    # Never past twice the lifetime it was placed with, however often this runs.
    $db->query( q{UPDATE holds SET expires_at = greatest(expires_at, placed_at + 2 * lifetime)
                   WHERE id = ANY(?::uuid[]) AND lifetime IS NOT NULL}, \@hold_ids )
        unless defined $started || defined $refusal;
    $tx->commit if $tx;
    return $refusal;
}

# The holds what is owed is for: the one a prior step names, if any.
method held_for ($owed) { defined $owed->{hold_id} ? ( $owed->{hold_id} ) : () }

# The person's return from Stripe. The intent must be the one stored on this
# run's payment, for its amount (Payment::_apply_intent).
method _returned ( $db, $run, $intent_id ) {
    my $payment = !ref $intent_id && $self->_run_payment( $db, $run )
        or return $self->_stay( errors => ['No payment was started here.'] );

    return $payment->process_payment_async( $db, $intent_id )->then( sub ($result) {
        return {} if $self->_paid( $db, $run );
        return $self->_stay( message => 'Payment is being processed. Please wait...' )
            if $result->{processing};
        return $self->_stay( errors => [ $self->_in_plain_words( $run, $result->{error}, $NOT_CHECKED ) ] ) if $result->{is_unreachable};
        # A decline is in the words that Stripe writes for the payer.
        return $self->_stay( errors => [ $result->{error} // 'The payment was not completed.' ] );
    } );
}

# Completed, by this run, for exactly what the run owes.
method _paid ( $db, $run ) {
    my $payment = $self->_run_payment( $db, $run ) or return 0;
    my $owed    = $run->data->{owed_payment};
    return ref $owed eq 'HASH' && $payment->status eq 'completed' && $self->_matches( $payment, $owed );
}

method _matches ( $payment, $owed ) {
    return ( $payment->amount_cents // '' ) eq ( $owed->{amount_cents} // "\0" )
        && ( $payment->offer_version_id // '' ) eq ( $owed->{offer_version_id} // "\0" )
        && ( $payment->metadata->{payment_plan_id} // '' ) eq ( $owed->{payment_plan} // "\0" );
}

# The payment this step started for this run, or undef. The id is bound into
# a WHERE clause, so only a plain UUID is looked up.
method _run_payment ( $db, $run ) {
    my $id = $run->data->{owed_payment_id};
    return undef unless defined $id && !ref $id && $id =~ $UUID;
    my $payment = Registry::DAO::Payment->find( $db, { id => $id } ) or return undef;
    return ( ( $payment->metadata // {} )->{workflow_run_id} // '' ) eq $run->id ? $payment : undef;
}

method _stay (%data) {
    my $errors = delete $data{errors};
    return {
        next_step => $self->id,
        ( $errors ? ( errors => $errors ) : () ),
        data => { step_data => \%data },
    };
}

}

1;
