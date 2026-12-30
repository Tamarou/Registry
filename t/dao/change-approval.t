#!/usr/bin/env perl
# ABOUTME: A change whose policy needs approval waits for an admin, then holds its seat and goes on by itself or stops at pay.
# ABOUTME: Real entitlement-change runs, a real admin decision and the real continue_workflow_run job; Stripe's answers are swapped in place.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::Promise;
use Test::Registry::DB;
use Test::Registry::Helpers qw( own_run_right );
use Test::Registry::Change qw( paid_for );
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::Mojo;
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::Offers qw( instalment_plan );
use Test::Registry::StripeSchedule qw( phases_of );
use Test::Registry::Async qw( settle promised );

use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::EntitlementRequest;
use Registry::DAO::Payment;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::PriceOps::Hold;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
my $minion = Test::Registry::Mojo->new('Registry')->app->minion;

my $SLUG    = "cap_$$";
my $ACCOUNT = "acct_cap_$$";
my $admin   = Registry::DAO::User->create( $db, {
    username => "cap_admin_$$", email => "cap_admin_$$\@test.example", name => 'CAP Admin', user_type => 'admin' } );
Registry::DAO::Tenant->provision( $db, {
    name => "CAP $$", slug => $SLUG, users => [$admin],
    stripe_connect_account_id => $ACCOUNT, stripe_charges_enabled => 1, stripe_details_submitted => 1 } );
give_tenant_terms( $db, $SLUG, { rate => '0.025' } );
my $studio = $dao->connect_schema($SLUG)->db;

# Stripe's side, answering in its object shapes: a schedule that can be updated, a charge that is whole.
my ( %SCHEDULE, $INTENTS, @CANCELS, @REFUNDS, $CANCEL_REFUSED, $REFUND_FAILS );
{
    no warnings 'redefine';
    *Registry::Service::Stripe::list_subscription_schedules_async = promised sub ( $s, $p ) { { data => [] } };
    *Registry::Service::Stripe::create_product_async = promised sub ( $s, $p ) { { id => 'prod_cap' } };
    *Registry::Service::Stripe::create_subscription_schedule_async = promised sub ( $s, $p ) {
        my $id = 'sub_sched_cap_' . ( keys(%SCHEDULE) + 1 ) . "_$$";
        $SCHEDULE{$id} = { id => $id, object => 'subscription_schedule', status => 'not_started',
            metadata => { entitlement_id => $p->{'metadata[entitlement_id]'} },
            current_phase => undef, phases => phases_of($p) };
        return $SCHEDULE{$id};
    };
    *Registry::Service::Stripe::retrieve_subscription_schedule_async = sub ( $s, $id, $p = {} ) { Mojo::Promise->resolve( $SCHEDULE{$id} ) };
    *Registry::Service::Stripe::update_subscription_schedule_async = sub ( $s, $id, $p ) {
        my $now = $SCHEDULE{$id};
        $now->{metadata}{entitlement_id} = $p->{'metadata[entitlement_id]'} if $p->{'metadata[entitlement_id]'};
        $now->{phases} = phases_of( { %$p, start_date => $p->{'phases[0][start_date]'} } ) if $p->{'phases[0][iterations]'};
        Mojo::Promise->resolve($now);
    };
    *Registry::Service::Stripe::list_refunds_async = sub ( $s, $p ) { Mojo::Promise->resolve( { data => [] } ) };
    *Registry::Service::Stripe::retrieve_payment_intent_async = sub ( $s, $id, $p = {} ) {
        my ( $amount, $settling ) = $studio->query( q{SELECT amount_cents, status = 'processing' FROM payments WHERE stripe_payment_intent_id = ?
            ORDER BY created_at DESC LIMIT 1}, $id )->array->@*;
        Mojo::Promise->resolve( { id => $id, object => 'payment_intent', customer => 'cus_cap', payment_method => 'pm_cap', client_secret => 'pi_cap_secret', amount => $amount,
            status => ( $CANCEL_REFUSED // '' ) eq '1' ? 'succeeded' : $settling ? 'processing' : 'requires_payment_method', latest_charge => {
            id => "ch_$id", object => 'charge', amount => $amount, amount_refunded => 0 } } );
    };
    # What is asked of Stripe about a charge that was not paid: its cancels (which can be refused as Stripe
    # refuses one that succeeded), and its refunds.
    *Registry::Service::Stripe::cancel_payment_intent_async = sub ( $s, $id, $p = {} ) {
        push @CANCELS, $id;
        return ( $CANCEL_REFUSED // '' ) eq 'network' ? Mojo::Promise->reject('Could not connect to Stripe')
            : $CANCEL_REFUSED ? Mojo::Promise->reject('This PaymentIntent could not be canceled because it has a status of succeeded.')
            : Mojo::Promise->resolve( { id => $id, object => 'payment_intent', status => 'canceled' } );
    };
    *Registry::Service::Stripe::create_refund_async = sub ( $s, $p ) {
        push @REFUNDS, {%$p};
        return Mojo::Promise->reject('Stripe is down') if $REFUND_FAILS;
        Mojo::Promise->resolve( { id => 're_cap_' . @REFUNDS, object => 'refund', amount => $p->{amount}, currency => 'usd',
            payment_intent => $p->{payment_intent}, status => 'succeeded' } );
    };
    *Registry::Service::Stripe::create_payment_intent_async = sub ( $s, $p ) {
        Mojo::Promise->resolve( { id => 'pi_cap_' . ++$INTENTS, object => 'payment_intent',
            client_secret => 'pi_cap_secret', status => 'requires_payment_method', amount => $p->{amount} } );
    };
}

# The change workflow as entitlement-change.yml orders it, and the admin's decision workflow, in the studio.
sub make_workflow ( $slug, @steps ) {
    my $wf = Registry::DAO::Workflow->create( $studio, { slug => $slug, name => $slug, description => "$slug under test" } );
    own_run_right( $studio, $wf );
    $wf->add_step( $studio, { slug => $_->[0], class => $_->[1] eq 'WorkflowStep' ? 'Registry::DAO::WorkflowStep' : "Registry::DAO::WorkflowSteps::$_->[1]" } ) for @steps;
    return $wf;
}
my $change = make_workflow( 'entitlement-change',
    [ 'choose-target' => 'ChooseChangeTarget' ], [ 'choose-destination' => 'ChooseChangeDestination' ],
    [ 'decide' => 'DecideChange' ], [ 'await-approval' => 'AwaitApproval' ], [ 'hold-target' => 'HoldChangeTarget' ],
    [ 'pay' => 'PayChangeDifference' ], [ 'complete-change' => 'CompleteChange' ], [ 'done' => 'WorkflowStep' ] );
my $decision = make_workflow( 'entitlement-decision',
    [ 'open' => 'SelectRequest' ], [ 'decide' => 'DecideRequest' ], [ 'done' => 'WorkflowStep' ] );

sub reload ($run) { Registry::DAO::WorkflowRun->find( $studio, { id => $run->id } ) }
sub waiting_at ($run) { my $next = reload($run)->next_step($studio); $next && $next->slug }
sub moved_to ($e) { Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $e->id } ) }

my $made = 0;
sub person () { $studio->insert( 'users', { username => "cap-p-$$-" . ++$made }, { returning => 'id' } )->hash->{id} }

# What the policy of a booking that may move to $to_version's offer says.
sub policy ( $to, %o ) {
    return { kind => 'window', window_hours => 48, fee_cents => $o{fee} // 0, targets => { offer_ids => [ $to->offer_id ] },
        price_difference => 'charge_and_refund', ( $o{approval} ? ( approval => $o{approval} ) : () ) };
}

# A child paying a $price session in three monthly parts, with its schedule made, and a same-priced
# session it may move to under approval $approval: an instalment transfer that owes nothing now.
sub instalment_booking ( $approval ) {
    my $session = make_session($studio);
    my $to = session_offer( $studio, $session, price_cents => 30000, payment_plans => [ instalment_plan( count => 3 ) ],
        policies => { refund => { kind => 'none' }, missed_payment => { kind => 'keep_and_owe' } } );
    my $c = instalment_checkout( $studio, slug => $SLUG, price_cents => 27000, count => 3, change => policy( $to, approval => $approval ) );
    $c->{schedule} = $c->{payment}->schedule_instalments_for( $studio, $c->{entitlement} );
    ( $c->{target} ) = $to->covered_resources($studio)->@*;
    $c->{who} = $c->{parent};
    return $c;
}

# A holder paying $price once for a session, who may move to a dearer one under a $fee fee: a change that charges.
sub one_time_booking ( $approval, $fee = 1000, %o ) {
    my $dearer = make_session($studio);
    my $to = session_offer( $studio, $dearer, price_cents => 33000,
        policies => { refund => { kind => 'none' }, missed_payment => { kind => 'end' } } );
    my $session = make_session($studio);
    my $from = session_offer( $studio, $session, price_cents => 30000, policies => {
        refund => { kind => 'none' }, missed_payment => { kind => 'end' }, change => policy( $to, approval => $approval, fee => $fee ) } );
    my $holder = person();
    my $payer = $o{payer} ? person() : undef;
    my $e = Registry::DAO::Entitlement->grant( $studio, {
        holder_user_id => $holder, offer_version_id => $from->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $session->id, units => 1,
        ( $payer ? ( payer_user_id => $payer ) : () ),
        paid_for( $studio, $SLUG, $holder, 30000 ) } );
    return { entitlement => $e, who => $holder, payer => $payer, target => ( $to->covered_resources($studio)->@* )[0] };
}

# A run of $c's person, asked as the walk asks it through choose-target, choose-destination and decide.
sub asked ($c) {
    my $run = $change->new_run($studio);
    $run->update_data( $studio, { user_id => $c->{who}, __tenant_slug => $SLUG, user => { id => $c->{who} } } );
    for my $pair ( [ 'choose-target', { entitlement_id => $c->{entitlement}->id } ],
        [ 'choose-destination', { target_occurrence_id => $c->{target}->id } ], [ 'decide', {} ] ) {
        my $r = $run->process( $studio, $run->next_step($studio), $pair->[1] );
        die "$pair->[0] refused: @{ $r->{errors} }" if $r->{errors};
    }
    return reload($run);
}

# The run's driver, as the queue runs it with nobody present; what the job answered.
sub driven ($run) {
    my $id = $minion->enqueue( continue_workflow_run => [ { tenant => $SLUG, run_id => $run->id } ], { attempts => 1 } );
    $minion->perform_jobs;
    return $minion->job($id)->info;
}

# An admin decides the request of $run through the entitlement-decision workflow; returns that step's answer.
sub decided ( $run, $how, $note = undef ) {
    my $request = Registry::DAO::EntitlementRequest->for_run( $studio, $run->id ) or die 'no request';
    my $d = $decision->new_run($studio);
    $d->update_data( $studio, { user => { id => $admin->id, role => 'admin' } } );
    $d->process( $studio, $d->next_step($studio), {} );
    return $d->process( $studio, $d->next_step($studio), { request_id => $request->id, decision => $how, note => $note } );
}

sub request_of ($run) { Registry::DAO::EntitlementRequest->for_run( $studio, $run->id ) }
sub mail_to ($user_id) { $studio->select( 'notifications', 'message', { user_id => $user_id }, { -desc => 'created_at' } )->arrays->flatten->to_array->@* }

subtest 'a change without approval behaves as today' => sub {
    my $c   = instalment_booking(undef);
    my $run = asked($c);
    ok !request_of($run), 'no request is opened';
    ok reload($run)->data->{change_approved}, 'the run is approved by its policy';
    my $result = driven($run);
    is $result->{state}, 'finished', 'the driver finishes' or diag explain $result;
    ok reload($run)->completed($studio), 'the run reaches done without anyone deciding';
    ok moved_to( $c->{entitlement} ), 'and the booking moved';
};

subtest 'approval required parks the change' => sub {
    my $c   = instalment_booking('required');
    my $run = asked($c);
    my $request = request_of($run) or return fail 'no request opened';
    is $request->state, 'pending', 'a request is pending';
    is $request->kind, 'change', 'a change request';
    is $request->entitlement_id, $c->{entitlement}->id, 'for this booking';
    is $request->outcome->{target_occurrence_id}, $c->{target}->id, 'whose outcome names the place asked for';
    my $result = driven($run);
    is waiting_at($run), 'await-approval', 'the run waits at await-approval';
    is $result->{result}{stopped_at}, 'await-approval', 'the driver stopped there for a person' or diag explain $result;
    is $studio->select( 'holds', 'count(*)', { workflow_run_id => $run->id } )->array->[0], 0, 'no seat is held while it waits';
    ok !moved_to( $c->{entitlement} ), 'and nothing moved';
};

subtest 'an approved zero-charge transfer completes on its own' => sub {
    my $c   = instalment_booking('required');
    my $run = asked($c);
    driven($run);
    my $answer = decided( $run, 'approve' );
    is $answer->{decision_state}, 'approved', 'the admin approves';
    is $answer->{decision_run_id}, $run->id, 'naming the run to continue';
    my $result = driven($run);
    is $result->{state}, 'finished', 'the driver finishes' or diag explain $result;
    ok reload($run)->completed($studio), 'the run reaches done';
    my $new = moved_to( $c->{entitlement} ) or return fail 'the booking did not move';
    ok $new, 'it made a transfer';
    like( ( mail_to( $c->{parent} ) )[0], qr/approved/, 'the payer is told' );
};

subtest 'an approved transfer with a charge stops at pay' => sub {
    my $c   = one_time_booking('required');
    my $run = asked($c);
    is request_of($run)->outcome->{charge_cents}, 4000, 'the request carries the $40 charge: the $30 difference and the $10 fee';
    driven($run);
    decided( $run, 'approve' );
    my $result = driven($run);
    is $result->{result}{stopped_at}, 'pay', 'the driver stops at pay' or diag explain $result;
    is $result->{result}{reason}, 'needs_person', 'for a person';
    is waiting_at($run), 'pay', 'the run waits at pay';
    is $studio->select( 'holds', 'count(*)', { workflow_run_id => $run->id } )->array->[0], 1, 'holding its seat';
    my $link = '/entitlement-change/' . $run->id . '/pay';
    like( ( mail_to( $c->{who} ) )[0], qr/\Q$link\E/, 'and the payer\'s email links the run at pay' );
    ok !moved_to( $c->{entitlement} ), 'nothing moved before it is paid';
};

subtest 'a declined change ends at done' => sub {
    my $c   = one_time_booking('required');
    my $run = asked($c);
    driven($run);
    decided( $run, 'decline', 'Too close to the start' );
    my $result = driven($run);
    is $result->{state}, 'finished', 'the driver finishes' or diag explain $result;
    my $after = reload($run);
    ok $after->completed($studio), 'the run reaches done';
    is $after->data->{change_declined}, 'Too close to the start', 'with the admin\'s note';
    ok !$after->data->{change_hold}, 'no seat was held';
    ok !moved_to( $c->{entitlement} ), 'and the booking has not moved';
    is $studio->query( q{SELECT count(*) FROM payments WHERE metadata->>'workflow_run_id' = ?}, $run->id )->array->[0], 0, 'nothing was charged';
};

subtest 'a destination filled while pending stays at hold-target' => sub {
    my $c   = one_time_booking('required');
    my $run = asked($c);
    driven($run);
    decided( $run, 'approve' );
    # Somebody else takes every seat left there while the request waited.
    my $other = $change->new_run($studio);
    Registry::PriceOps::Hold->place( $studio, { resource_id => $c->{target}->id, units => $c->{target}->free_units($studio),
        workflow_run_id => $other->id, expires_at => \"clock_timestamp() + interval '1 hour'" } );
    my $result = driven($run);
    is $result->{state}, 'finished', 'the driver finishes: there is no step left to choose again at';
    my $after = reload($run);
    ok $after->completed($studio), 'the run ends at done';
    is $after->data->{change_refused}, 'That session has no room now; choose another', 'refused, with the reason';
    ok !$after->data->{change_hold}, 'no seat is held';
    ok !moved_to( $c->{entitlement} ), 'and the booking has not moved';
};

# The approval email is read later than the driver's hold lasts.
sub lapsed ($run) {
    $studio->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 minute' WHERE workflow_run_id = ?}, $run->id );
}
sub live_holds ($run) {
    my $live = Registry::PriceOps::Hold->live_sql('holds');
    $studio->query( "SELECT count(*) FROM holds WHERE workflow_run_id = ? AND $live", $run->id )->array->[0];
}

subtest 'pay takes a fresh hold for an approved change whose hold lapsed' => sub {
    my $c   = one_time_booking('required');
    my $run = asked($c);
    driven($run);
    decided( $run, 'approve' );
    is driven($run)->{result}{stopped_at}, 'pay', 'the driver stops at pay';
    lapsed($run);
    is live_holds($run), 0, 'the hold has run out';
    my $r = settle( reload($run)->process( $studio, reload($run)->next_step($studio), {} ) );
    ok !$r->{errors}, 'posting pay is not refused' or diag explain $r;
    is live_holds($run), 1, 'a fresh hold is taken, under the lock';
    is reload($run)->data->{owed_payment}{hold_id}, reload($run)->data->{change_hold}{hold_id}, 'the charge names it';
    my $payment = $c->{entitlement} && $studio->query( q{SELECT id FROM payments WHERE metadata->>'workflow_run_id' = ?}, $run->id )->hash;
    ok $payment, 'and the charge is started';
    is $studio->query( q{SELECT amount_cents FROM payments WHERE metadata->>'workflow_run_id' = ?}, $run->id )->array->[0], 4000,
        'for the amount quoted';
};

subtest 'pay with the target full finds no room and charges nothing' => sub {
    my $c   = one_time_booking('required');
    my $run = asked($c);
    driven($run);
    decided( $run, 'approve' );
    driven($run);
    lapsed($run);
    my $other = $change->new_run($studio);
    Registry::PriceOps::Hold->place( $studio, { resource_id => $c->{target}->id, units => $c->{target}->free_units($studio),
        workflow_run_id => $other->id, expires_at => \"clock_timestamp() + interval '1 hour'" } );
    my $r = settle( reload($run)->process( $studio, reload($run)->next_step($studio), {} ) );
    is $r->{change_refused}, 'That session has no room now; choose another', 'the change is refused with the no-room message';
    is live_holds($run), 0, 'no seat is held';
    ok !moved_to( $c->{entitlement} ), 'and nothing moved';
    is $studio->query( q{SELECT count(*) FROM payments WHERE metadata->>'workflow_run_id' = ? AND status = 'completed'}, $run->id )->array->[0], 0, 'nothing was charged';
    driven($run);
    ok reload($run)->completed($studio), 'and the run ends at done';
};

subtest 'the decision is emailed to whoever asked, not the payer' => sub {
    my $c   = one_time_booking( 'required', 1000, payer => 1 );
    my $run = asked($c);
    driven($run);
    decided( $run, 'approve' );
    my $link = '/entitlement-change/' . $run->id . '/pay';
    like( ( mail_to( $c->{who} ) )[0], qr/\Q$link\E/, 'the one who asked, whose run it is, gets the link' );
    is scalar( mail_to( $c->{payer} ) ), 0, 'and the payer, who has no way into that run, gets nothing';
};

# An approved change whose payer was shown the card form, whose hold then lapsed and whose place then filled.
sub shown_then_filled ($c) {
    my $run = asked($c);
    driven($run);
    decided( $run, 'approve' );
    driven($run);
    my $shown = settle( reload($run)->process( $studio, reload($run)->next_step($studio), {} ) );
    ok $shown->{template_data}{step_data}{client_secret}, 'the payer is shown the card form' or diag explain $shown;
    lapsed($run);
    my $other = $change->new_run($studio);
    Registry::PriceOps::Hold->place( $studio, { resource_id => $c->{target}->id, units => $c->{target}->free_units($studio),
        workflow_run_id => $other->id, expires_at => \"clock_timestamp() + interval '1 hour'" } );
    return $run;
}
sub owed_of ($run) { Registry::DAO::Payment->find( $studio, { id => reload($run)->data->{owed_payment_id} } ) }

subtest 'a change refused at pay cancels the charge it had open' => sub {
    my $c   = one_time_booking('required');
    my $run = shown_then_filled($c);
    my $payment = owed_of($run);
    @CANCELS = ();
    my $r = settle( reload($run)->process( $studio, reload($run)->next_step($studio), {} ) );
    is $r->{change_refused}, 'That session has no room now; choose another', 'refused';
    is_deeply \@CANCELS, [ $payment->stripe_payment_intent_id ], 'its intent was cancelled at Stripe first, so the old form cannot charge';
};

subtest 'a charge that already succeeded is settled, not refused over' => sub {
    my $c   = one_time_booking('required');
    my $run = shown_then_filled($c);
    my $payment = owed_of($run);
    $CANCEL_REFUSED = 1;
    my $r = settle( reload($run)->process( $studio, reload($run)->next_step($studio), {} ) );
    $CANCEL_REFUSED = 0;
    ok !$r->{change_refused}, 'the run is not refused';
    is owed_of($run)->status, 'completed', 'the payment is settled';
    driven($run);
    ok !moved_to( $c->{entitlement} ), 'the booking could not move, the place being full';
    ok reload($run)->data->{change_needs_admin}, 'the paid change goes before the admins';
};

subtest 'a charge that was paid, whose return could not ask Stripe, is settled, not refused over' => sub {
    my $c   = one_time_booking('required');
    my $run = shown_then_filled($c);
    my $payment = owed_of($run);
    $studio->query( q{UPDATE payments SET status = 'failed', error_message = 'Could not connect to Stripe' WHERE id = ?}, $payment->id );
    $CANCEL_REFUSED = 1;
    my $r = settle( reload($run)->process( $studio, reload($run)->next_step($studio), {} ) );
    $CANCEL_REFUSED = 0;
    ok !$r->{change_refused}, 'the run is not refused' or diag $r->{change_refused};
    is owed_of($run)->status, 'completed', 'the payment is settled';
    driven($run);
    ok reload($run)->data->{change_needs_admin}, 'the paid change goes before the admins, the place being full';
};

subtest 'a payment still processing at a re-post is not refused' => sub {
    my $c   = one_time_booking('required');
    my $run = shown_then_filled($c);
    $studio->query( q{UPDATE payments SET status = 'processing' WHERE id = ?}, owed_of($run)->id );
    @CANCELS = ();
    my $r = settle( reload($run)->process( $studio, reload($run)->next_step($studio), {} ) );
    ok !$r->{change_refused}, 'the run is not refused';
    is_deeply \@CANCELS, [], 'and nothing was cancelled';
    is waiting_at($run), 'pay', 'it stays at pay for the payment to settle';
};

subtest 'a payment completed on a refused run is refunded and the admins told, once' => sub {
    my $c   = one_time_booking('required');
    my $run = shown_then_filled($c);
    settle( reload($run)->process( $studio, reload($run)->next_step($studio), {} ) );
    ok reload($run)->data->{change_refused}, 'the run was refused';
    my $payment = owed_of($run);
    # The old tab's confirmation lands anyway (a webhook for the intent).
    $payment->mark_completed( $studio, $payment->stripe_payment_intent_id );
    driven($run) for 1 .. 2;    # the job forks, so what Stripe was asked is read from what the payment recorded
    my $recorded = Registry::DAO::Payment->find( $studio, { id => $payment->id } )->metadata;
    is scalar( keys %{ $recorded->{recorded_refunds} } ), 1, 'one refund was asked of Stripe and recorded';
    is $recorded->{refund_amount_cents}, 4000, 'of the whole charge';
    my $alerts = $studio->query( q{SELECT count(*) FROM notifications WHERE metadata->>'payment_id' = ?}, $payment->id )->array->[0];
    is $alerts, 1, 'and the admins are told once, however often it is driven';
    ok !moved_to( $c->{entitlement} ), 'the booking did not move';
};

# A refused run whose old card form was confirmed: the payment completes, as Stripe's webhook completes it.
sub refused_and_paid ($c) {
    my $run = shown_then_filled($c);
    settle( reload($run)->process( $studio, reload($run)->next_step($studio), {} ) );
    driven($run);
    ok reload($run)->completed($studio), 'the run is refused and finished';
    return ( $run, owed_of($run) );
}
sub alerts_for ($payment) { $studio->query( q{SELECT count(*) FROM notifications WHERE metadata->>'payment_id' = ?}, $payment->id )->array->[0] }
sub refunds_of ($payment) { scalar keys %{ Registry::DAO::Payment->find( $studio, { id => $payment->id } )->metadata->{recorded_refunds} // {} } }

subtest 'a return from Stripe to a refused run does not rewind it, and the late payment is refunded once' => sub {
    my $c = one_time_booking('required');
    my $paid = $c->{entitlement}->paid_cents($studio);
    my ( $run, $payment ) = refused_and_paid($c);
    my $pi = $payment->stripe_payment_intent_id;
    # Stripe's return GET names the pay step and the intent; the person is usually back before the webhook.
    settle( reload($run)->process( $studio, $change->get_step( $studio, { slug => 'pay' } ), { payment_intent_id => $pi } ) );
    ok reload($run)->completed($studio), 'the run is still finished after the return' or diag 'rewound to ' . waiting_at($run);
    $payment->mark_completed( $studio, $pi );
    driven($run);
    is refunds_of($payment), 1, 'the late payment is refunded';
    is alerts_for($payment), 1, 'and the admins are told once';
    ok reload($run)->completed($studio), 'and the run is still finished';
    is Registry::DAO::Payment->find( $studio, { id => $payment->id } )->entitlement_id, $c->{entitlement}->id,
        'the late payment is the booking\'s own, as the refund against it is';
    is $c->{entitlement}->paid_cents($studio), $paid, 'so what the booking has paid is unchanged by a charge refunded in full';
};

subtest 'a late refund that keeps failing reaches the admins on the last attempt' => sub {
    my ( $run, $payment ) = refused_and_paid( one_time_booking('required') );
    $payment->mark_completed( $studio, $payment->stripe_payment_intent_id );
    $REFUND_FAILS = 1;
    driven($run);
    $REFUND_FAILS = 0;
    is $studio->query( q{SELECT count(*) FROM notifications WHERE subject LIKE 'A refund of % was not made%' AND metadata->>'workflow_run_id' = ?}, $run->id )->array->[0],
        1, 'a stopped-task alert names the run';
};

subtest 'a cancel that fails for another reason does not refuse the run with its charge open' => sub {
    my $c   = one_time_booking('required');
    my $run = shown_then_filled($c);
    $CANCEL_REFUSED = 'network';
    my $r = settle( reload($run)->process( $studio, reload($run)->next_step($studio), {} ) );
    $CANCEL_REFUSED = 0;
    ok !$r->{change_refused}, 'the run is not refused';
    ok $r->{errors}, 'the person is told to try again';
    is waiting_at($run), 'pay', 'and it stays at pay';
};

subtest 'a refund owed and the alert for it are written together' => sub {
    my ( $run, $payment ) = refused_and_paid( one_time_booking('required') );
    $payment->mark_completed( $studio, $payment->stripe_payment_intent_id );
    # The alert cannot be written: nothing of the refund may be left recorded, or the admins would never be told.
    $studio->query( q{CREATE FUNCTION cap_no_alert() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'no alert'; END $$} );
    $studio->query( q{CREATE TRIGGER cap_no_alert BEFORE INSERT ON notifications FOR EACH ROW
        WHEN (NEW.subject LIKE 'A payment was taken for a change%') EXECUTE FUNCTION cap_no_alert()} );
    my $step = $change->get_step( $studio, { slug => 'complete-change' } );
    eval { settle( $step->settle_late_payment( $studio, reload($run) ) ) };
    ok $@, 'the attempt fails';
    ok !reload($run)->data->{change_refund}, 'and records no refund';
    $studio->query('DROP TRIGGER cap_no_alert ON notifications');
    $studio->query('DROP FUNCTION cap_no_alert()');
    settle( $step->settle_late_payment( $studio, reload($run) ) );
    is alerts_for($payment), 1, 'the next attempt tells the admins';
    is refunds_of($payment), 1, 'and refunds it';
};

subtest 'an approved run whose person is no longer allowed ends refused, not stuck' => sub {
    my $c   = one_time_booking('required');
    my $run = asked($c);
    driven($run);
    decided( $run, 'approve' );
    $run->update_data( $studio, { user => { id => person() } } );
    driven($run);
    my $after = reload($run);
    ok $after->completed($studio), 'the run ends';
    like $after->data->{change_refused}, qr/not yours/, 'refused, with the reason';
};

subtest 'a payment that falls outstanding while pending refuses the change' => sub {
    my $c   = instalment_booking('required');
    my $run = asked($c);
    driven($run);
    decided( $run, 'approve' );
    $c->{entitlement}->mark_past_due( $studio, 'in_past_due' );
    driven($run);
    my $after = reload($run);
    ok $after->completed($studio), 'the run ends';
    like $after->data->{change_refused}, qr/payment outstanding/, 'refused for the payment';
    ok !moved_to( $c->{entitlement} ), 'and the booking has not moved';
};

subtest 'a booking that ends while pending leaves the run refused' => sub {
    my $c   = instalment_booking('required');
    my $run = asked($c);
    driven($run);
    $c->{entitlement}->end( $studio, 'refunded', 'dropped' );
    driven($run);
    my $after = reload($run);
    ok $after->completed($studio), 'the run ends';
    like $after->data->{change_refused}, qr/ended before the tenant decided/, 'refused, with the reason';
    is request_of($run)->state, 'moot', 'and its request is moot';
};

subtest 'a booking that ended after approval leaves the run refused' => sub {
    my $c   = instalment_booking('required');
    my $run = asked($c);
    driven($run);
    request_of($run)->decide( $studio, 'approved', $admin->id );
    $c->{entitlement}->end( $studio, 'refunded', 'dropped' );
    driven($run);
    my $after = reload($run);
    ok $after->completed($studio), 'the run ends';
    like $after->data->{change_refused}, qr/has ended/, 'refused, with the reason';
};

subtest 'a request for another booking does not resume the run' => sub {
    my $run   = asked( instalment_booking('required') );
    my $other = instalment_booking(undef);
    $studio->update( 'entitlement_requests', { entitlement_id => $other->{entitlement}->id }, { id => request_of($run)->id } );
    request_of($run)->decide( $studio, 'approved', $admin->id );
    my $result = $change->get_step( $studio, { slug => 'await-approval' } )->process( $studio, {}, $run );
    ok $result->{stay}, 'the step stays';
    like $result->{errors}[0], qr/not for this run's booking/, 'saying the request is not about this run\'s booking';
};

done_testing;
