# ABOUTME: Workflow step charging a one-time payment for what a prior step owes under a stamped offer version.
# ABOUTME: A direct charge on the seller's account with the revenue-share fee; hands the run on once it is paid.
use 5.42.0;

use Object::Pad;

class Registry::DAO::WorkflowSteps::OneTimePayment :isa(Registry::DAO::WorkflowStep) {
use constant CONNECTOR => 'people';

use Registry::DAO::Entitlement;
use Registry::DAO::Payment;
use Registry::DAO::WorkflowRun;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::PriceOps::Hold;
use Registry::Service::Stripe::Error;

my $UUID = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;

my $UNAVAILABLE = 'This payment cannot be taken right now. Nothing has been charged.';
my $NOT_STOPPED = 'Your earlier payment could not be stopped just now; try again shortly.';

# What the payer reads of a payment that Stripe was asked about.
my $NOT_CHECKED      = 'Your payment could not be checked just now. Wait a moment, then press Pay again: a payment that went through is not taken twice.';
my $STILL_PROCESSING = 'Your earlier payment is still being processed. Nothing more has been charged.';
my $OTHER_AMOUNT     = 'Your earlier payment went through, but it does not pay for what is owed now. Nothing more has been charged. Please get in touch.';

# And of one that was never started: Stripe gave nobody a card form for it.
my $BEING_SET_UP = 'Your payment is still being set up. Nothing has been charged. Wait a moment, then press Pay again.';
my $NOT_STARTED  = 'Your payment could not be started just now. Nothing has been charged. Wait a moment, then press Pay again.';
my $NOT_TODAY    = 'Your payment could not be started, and pressing Pay again here will not help today. Nothing has been charged. Please start again from the beginning.';

# The rule of this step and of those that extend it: nobody reads that nothing was charged, or is offered another
# way to pay, unless that is known. Either the payment has no intent, or Stripe was just asked and says that it
# is not paid, and where the run is refused the intent is cancelled first. When Stripe cannot be asked, the page says so.
#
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

    return $self->_pay( $db, $run );
}

# What the payment's page is told besides the run's data. It is read from the payment, so it is right after a reload too.
method prepare_template_data ( $db, $run, $params = {} ) {
    my $payment = $self->_run_payment( $db, $run );
    return { ( $run->data // {} )->%*,
        may_start_anew => $payment && ( $payment->has_open_intent || $payment->is_starting($db) ) ? 0 : 1,
        payment_made   => $self->_made_words( $db, $run, $payment ) };
}

# What became of $payment, in the payer's words, when it went through; undef when it did not.
method _made_words ( $db, $run, $payment ) {
    return undef unless $payment && $payment->status =~ /\A(?:completed|refunded|partially_refunded|refund_pending)\z/;
    my $data = $run->data;
    my $owes = ref $data->{booking_refund} eq 'HASH' || ref $data->{change_refund} eq 'HASH' && !$data->{change_refund}{made}
        || ref $data->{checkout_outcome} eq 'HASH' && ( $data->{checkout_outcome}{refunds} // [] )->@*;
    my $follow = $self->_following_words( $db, $run, $payment );
    return join ' ', sprintf( 'Your payment of $%.2f went through%s', $payment->amount_cents / 100,
          $payment->status eq 'refunded'           ? ' and has been refunded in full.'
        : $payment->status eq 'partially_refunded' ? ', and part of it has been refunded.'
        : $payment->status eq 'refund_pending' || $owes ? ', and a refund is being made.'
        : $follow                                  ? '.'
        :                                            '. There is nothing more to pay.' ), $follow // ();
}

# The instalments that are taken after $payment, on the places that it bought or that it changed, in the payer's words;
# undef when there are none. While the booking or the change is being made, how much and when is not known.
method _following_words ( $db, $run, $payment ) {
    my $on_dates = 'The other payments of your plan are taken on their dates.';
    my $data     = $run->data;
    my @places   = map { $_->id } Registry::DAO::Entitlement->created_by_payment( $db, $payment->id );
    return ( grep { ( $_->{kind} // '' ) eq 'instalments' } ( $payment->metadata->{lines} // [] )->@* ) ? $on_dates : undef
        if ref $data->{cart_holds} eq 'HASH' && ref $data->{checkout_outcome} ne 'HASH';

    my $change = ref $data->{change_hold} eq 'HASH' ? $data->{change_hold} : undef;
    push @places, $change->{entitlement_id} if $change;
    my $come = $payment->instalments_to_come( $db, @places );
    my @rows = $come->{rows}->@*;
    return $come->{is_known} ? undef : $on_dates unless @rows;
    return $on_dates if !$come->{is_known}
        || $change && ( !( $run->completed($db) || ref $data->{change_resettle} eq 'HASH' )
            || ref $data->{change_resettle} eq 'HASH' && !$data->{change_resettle}{done} );
    my $next = sprintf '$%.2f', $rows[0]{amount_cents} / 100;
    return "One more payment of your plan follows: $next is taken on $rows[0]{due_date}." if @rows == 1;
    my $all = 0;
    $all += $_->{amount_cents} for @rows;
    return sprintf '%d more payments of your plan follow, $%.2f in all. The next one, %s, is taken on %s.',
        scalar @rows, $all / 100, $next, $rows[0]{due_date};
}

# Pay was pressed. A payment that has an intent may be paid already, so Stripe is asked about it before anything else.
method _pay ( $db, $run ) {
    my $payment = $self->_run_payment( $db, $run );
    return $self->_charge( $db, $run ) unless $payment && defined $payment->stripe_payment_intent_id;
    return $self->_ask( $db, $run, $payment )->then(
        sub ($unpaid) { $unpaid ? $self->_charge( $db, $run, $payment, $unpaid ) : $self->_gone_on( $db, $run ) },
        sub ($why)    { $self->_not_known( $run, $why ) },
    );
}

# What a press answers whose payment is made: {}, with which the run goes on, or, when another press or the webhook has
# moved it on meanwhile, the way to where it is.
method _gone_on ( $db, $run ) { return $self->moved_on( $db, Registry::DAO::WorkflowRun->find( $db, { id => $run->id } ) ) // {} }

# Asks Stripe about $payment, which has an intent. A promise of undef when it is paid and the run goes on, or of the
# intent when it is not paid; rejected when Stripe did not answer, and with a sentence for the payer when it is neither.
method _ask ( $db, $run, $payment ) {
    return $payment->ask_stripe_async($db)->then( sub ($intent) {
        return undef if $self->_paid( $db, $run ) || $self->_gone_on( $db, $run )->{redirect};
        my $is = $intent->{status} // '';
        if ( $is eq 'succeeded' ) {
            # Paid as it should be, but that could not be written down: the next press tries again.
            my $now = Registry::DAO::Payment->find( $db, { id => $payment->id } );
            die "intent $intent->{id} succeeded, but its payment could not be completed\n"
                if $now->status =~ /\A(?:pending|processing|failed)\z/ && $now->amount_cents == ( $intent->{amount} // $now->amount_cents );
            warn "payment intent $intent->{id} succeeded but is not for what run @{[ $run->id ]} owes\n";
            die "$OTHER_AMOUNT\n";
        }
        die "$STILL_PROCESSING\n" if $is eq 'processing' || $is eq 'requires_capture';
        return $intent;
    } );
}

# Asking Stripe, or cancelling, ended in $why: a sentence of this step's own is shown, and anything else is for the log.
method _not_known ( $run, $why ) {
    $why = $why =~ s/\s+\z//r unless ref $why;
    return $self->_stay( errors => [$why] ) if grep { $why eq $_ } $STILL_PROCESSING, $NOT_STOPPED, $OTHER_AMOUNT;
    $self->_log( $run, checked => $why );
    return $self->_stay( errors => [$NOT_CHECKED] );
}

method _log ( $run, $what, $why ) {
    warn 'a payment of run ' . $run->id . " could not be $what: " . Registry::Service::Stripe::Error->for_log($why) . "\n";
}

# _retire_intent($db, $run, $payment) -> Promise(paid?)
#
# Cancels $payment's intent on the seller's account. No idempotency key is
# sent: a cancel does no more when it comes twice, and under a key Stripe
# would give an answer of an error again for a day. It gives false only once
# Stripe says that it is cancelled. On any other answer the intent is asked
# about: a succeeded one settles $payment (paid, so nothing new is charged),
# and any other that is not cancelled rejects the promise.
method _retire_intent ( $db, $run, $payment ) {
    my $intent_id = $payment->stripe_payment_intent_id;
    return $payment->stripe_client->cancel_payment_intent_async($intent_id)->catch( sub (@) { {} } )->then( sub ($intent) {
        if ( ( $intent->{status} // '' ) eq 'canceled' ) { $payment->record_cancelled($db); return 0 }
        return $self->_ask( $db, $run, $payment )->then( sub ($unpaid) {
            return 1 unless $unpaid;
            die "$NOT_STOPPED\n" if ( $unpaid->{status} // '' ) ne 'canceled';
            return 0;
        } );
    } );
}

# before_charge($db, $run) -> undef, or what the step answers instead of charging.
method before_charge ( $db, $run ) {
    my $refusal = $self->hold_for_charge( $db, $run ) // return undef;
    return $self->_stay( errors => [$refusal] );
}

# The charge: what is owed, as a pending payment, and its intent. $asked is the payment that Stripe has just said is not
# paid, and $intent its intent as Stripe has it. A declined one is replaced by a new one, once its intent is
# cancelled, so a second tab cannot confirm it beside the new one.
method _charge ( $db, $run, $asked = undef, $intent = undef ) {
    if ( my $instead = $self->before_charge( $db, $run ) ) { return $self->_refuse( $db, $run, $asked, $instead ) }
    my $owed = $self->owed_payment( $db, $run );
    return $self->_refuse( $db, $run, $asked, $self->_stay( errors => $owed->{errors} ) ) if $owed->{errors};
    return {} if $owed->{is_paid};

    my $payment  = $owed->{payment};
    my $is_asked = $asked && $asked->id eq $payment->id;
    # Another press started this one meanwhile.
    return $self->_pay( $db, $run ) if defined $payment->stripe_payment_intent_id && !$is_asked;
    return $self->_retire_intent( $db, $run, $payment )->then(
        sub ($paid) { $paid ? $self->_gone_on( $db, $run ) : $self->_charge( $db, $run ) },
        sub ($why)  { $self->_not_known( $run, $why ) },
    ) if $owed->{is_declined};
    return $self->_card_form( $payment, $intent ) if $is_asked;

    my $user = Registry::DAO::User->find( $db, { id => $payment->user_id } );
    my $mark = $payment->mark_starting($db);
    return $payment->create_payment_intent_async( $db, {
        description   => $payment->metadata->{description},
        receipt_email => $user ? $user->email : undef,
    } )->then(
        sub ($made) { $self->_card_form( $payment, $made ) },
        sub ($why) {
            $self->_log( $run, started => $why );
            $payment->unmark_starting( $db, $mark );
            # Another press may have started it while this one waited, and that card form be paid.
            my $started = $self->_payment_now( $db, $run );
            return $self->_pay( $db, $run ) if $started && defined $started->stripe_payment_intent_id;
            return $self->_stay( errors => [ $why =~ /\(idempotency_key_in_use\)/ || $started && $started->is_starting($db) ? $BEING_SET_UP
                : $why =~ /Stripe idempotency_error:/ ? $NOT_TODAY : $NOT_STARTED ] );
        },
    );
}

method _card_form ( $payment, $intent ) {
    return $self->_stay(
        payment_id       => $payment->id,
        client_secret    => $intent->{client_secret},
        stripe_account   => $payment->metadata->{stripe_account_id},
        show_stripe_form => 1 );
}

# The run is refused with $answer. Its card form may still be open, so its intent is cancelled first; one that was
# paid meanwhile goes on. $asked is the payment that Stripe was asked about, if any.
method _refuse ( $db, $run, $asked, $answer ) {
    my $payment = $self->_payment_now( $db, $run );
    # Another press is having a card form made, which the payer will get.
    return $self->_stay( errors => [$BEING_SET_UP] ) if $payment && $payment->is_starting($db);
    return $answer unless $payment && $payment->has_open_intent;
    return $self->_pay( $db, $run ) unless $asked && $asked->id eq $payment->id;
    return $self->_retire_intent( $db, $run, $payment )->then(
        sub ($paid) { $paid ? $self->_gone_on( $db, $run ) : $answer },
        sub ($why)  { $self->_not_known( $run, $why ) },
    );
}

# The run's payment, with the run read again: another request may have started one.
method _payment_now ( $db, $run ) {
    $run->update_data( $db, {} );
    return $self->_run_payment( $db, $run );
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

# owed_payment($db, $run) -> { payment => Payment, is_paid?, is_declined? } | { errors => [...] }
#
# The payment for what the run owes: this run's own still-open row when there
# is one, otherwise a new row stamped with the offer version and the seller's
# platform terms (Payment->create). One that was paid meanwhile says so, and so
# does a declined one whose intent is still to be cancelled.
#
# Looking it up and making it are one, under the lock of the run's row: of two
# requests at once the second waits, reads the run again, and gets the first
# one's payment. The lock is let go before Stripe is asked.
method owed_payment ( $db, $run ) {
    $db = $db->db if $db isa Registry::DAO;
    my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
    $run->update_data( $db, {} );    # takes the lock and reads the data again
    my $owed;
    my $now = $self->_run_payment( $db, $run );
    if ( $self->_paid( $db, $run ) ) {
        $owed = { payment => $now, is_paid => 1 };
    }
    elsif ( $ENV{STRIPE_SECRET_KEY} && $now && $now->status eq 'failed' && $now->has_open_intent ) {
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
        Registry::PriceOps::Hold->let_go( $db, $hold_id );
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

# The person's return from Stripe, which is asked about the run's own payment, whichever intent the address names.
method _returned ( $db, $run, $intent_id ) {
    my $payment = !ref $intent_id && $self->_run_payment( $db, $run );
    return $self->_stay( errors => ['No payment was started here.'] )
        unless $payment && defined $payment->stripe_payment_intent_id;

    return $self->_ask( $db, $run, $payment )->then(
        sub ($unpaid) {
            return $self->_gone_on( $db, $run ) unless $unpaid;
            # A decline is in the words that Stripe writes for the payer.
            my $declined = ( $unpaid->{last_payment_error} // {} )->{message};
            $payment->record_decline( $db, $declined ) if defined $declined;
            return $self->_stay( errors => [ $declined // 'The payment was not completed.' ] );
        },
        sub ($why) {
            return $self->_stay( message => 'Payment is being processed. Please wait...' ) if $why eq "$STILL_PROCESSING\n";
            return $self->_not_known( $run, $why );
        },
    );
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
