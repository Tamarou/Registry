#!/usr/bin/env perl
# ABOUTME: A transfer of an instalment-paid entitlement settles its price difference against the instalments still to come.
# ABOUTME: Walks real change runs; the Stripe schedule calls are swapped in place and answer with Stripe's object shapes.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::Promise;
use DateTime;
use Test::Registry::DB;
use Test::Registry::Helpers qw( own_run_right );
use Test::Registry::Offers qw( instalment_plan );
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::StripeSchedule qw( phases_of );
use Test::Registry::Async qw( settle promised );

use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::Payment;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowSteps::ApplyRefundPolicy;
use Registry::Job::InstalmentSchedule;

# Every warning is kept, so the output stays clean: a test that expects one takes it.
my @warned;
$SIG{__WARN__} = sub { push @warned, @_ };
sub take_warnings () { my @w = @warned; @warned = (); return @w }

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $SLUG    = "cid_$$";
my $ACCOUNT = "acct_cid_$$";
my $admin   = Registry::DAO::User->create( $db, {
    username => "cid_admin_$$", email => "cid_admin_$$\@test.example", name => 'CID Admin', user_type => 'admin' } );
Registry::DAO::Tenant->provision( $db, {
    name => "CID $$", slug => $SLUG, users => [$admin],
    stripe_connect_account_id => $ACCOUNT, stripe_charges_enabled => 1, stripe_details_submitted => 1 } );
give_tenant_terms( $db, $SLUG, { rate => '0.025' } );
my $studio = $dao->connect_schema($SLUG)->db;

# Stripe's side of the schedule. Every call is recorded; each answers as Stripe's object does.
my ( %SCHEDULE, @updates, @refunds, @cancels );
{
    no warnings 'redefine';
    *Registry::Service::Stripe::list_subscription_schedules_async = promised sub ( $s, $p ) { { data => [] } };
    *Registry::Service::Stripe::create_product_async = sub ( $s, $p ) { Mojo::Promise->resolve( { id => 'prod_cid' } ) };
    *Registry::Service::Stripe::create_subscription_schedule_async = promised sub ( $s, $p ) {
        my $id = 'sub_sched_cid_' . ( keys(%SCHEDULE) + 1 ) . "_$$";
        $SCHEDULE{$id} = { id => $id, object => 'subscription_schedule', status => 'not_started',
            metadata => { entitlement_id => $p->{'metadata[entitlement_id]'} },
            current_phase => undef, phases => phases_of($p) };
        return $SCHEDULE{$id};
    };
    *Registry::Service::Stripe::cancel_subscription_schedule_async = sub ( $s, $id, $p = {} ) {
        push @cancels, { id => $id, %$p };
        Mojo::Promise->resolve( $SCHEDULE{$id} = { %{ $SCHEDULE{$id} }, status => 'canceled' } );
    };
    *Registry::Service::Stripe::retrieve_subscription_schedule_async = sub ( $s, $id, $p = {} ) {
        Mojo::Promise->resolve( $SCHEDULE{$id} );
    };
    # An update names phases from the first one's start_date, as a not-started schedule's does.
    *Registry::Service::Stripe::update_subscription_schedule_async = sub ( $s, $id, $p ) {
        push @updates, { id => $id, %$p };
        my $now = $SCHEDULE{$id};
        $now->{metadata}{entitlement_id} = $p->{'metadata[entitlement_id]'} if $p->{'metadata[entitlement_id]'};
        $now->{phases} = phases_of( { %$p, start_date => $p->{'phases[0][start_date]'} } ) if $p->{'phases[0][iterations]'};
        Mojo::Promise->resolve($now);
    };
    *Registry::Service::Stripe::create_refund_async = sub ( $s, $p ) {
        push @refunds, {%$p};
        Mojo::Promise->resolve( { id => 're_cid_' . @refunds, object => 'refund', amount => $p->{amount}, currency => 'usd',
            payment_intent => $p->{payment_intent}, status => 'succeeded' } );
    };
    *Registry::Service::Stripe::list_refunds_async = sub ( $s, $p ) { Mojo::Promise->resolve( { data => [] } ) };
    *Registry::Service::Stripe::retrieve_payment_intent_async = sub ( $s, $id, $p = {} ) {
        my ($amount) = $studio->query( 'SELECT amount_cents FROM payments WHERE stripe_payment_intent_id = ?', $id )->array->@*;
        Mojo::Promise->resolve( { id => $id, object => 'payment_intent', customer => 'cus_cid', payment_method => 'pm_cid', latest_charge => {
            id => "ch_$id", object => 'charge', amount => $amount, amount_refunded => 0 } } );
    };
}

my $workflow = Registry::DAO::Workflow->create( $studio,
    { slug => 'change-instalment-test', name => 'Change instalments test', description => 'instalment differences under test' } );
own_run_right( $studio, $workflow );
$workflow->add_step( $studio, { slug => $_->[0], class => $_->[1] } ) for
    [ 'choose-target'      => 'Registry::DAO::WorkflowSteps::ChooseChangeTarget' ],
    [ 'choose-destination' => 'Registry::DAO::WorkflowSteps::ChooseChangeDestination' ],
    [ 'decide'             => 'Registry::DAO::WorkflowSteps::DecideChange' ],
    [ 'hold-target'        => 'Registry::DAO::WorkflowSteps::HoldChangeTarget' ],
    [ 'pay'                => 'Registry::DAO::WorkflowSteps::PayChangeDifference' ],
    [ 'complete-change'    => 'Registry::DAO::WorkflowSteps::CompleteChange' ];

sub step ($slug) { $workflow->get_step( $studio, { slug => $slug } ) }
sub reload ($run) { Registry::DAO::WorkflowRun->find( $studio, { id => $run->id } ) }

# A child paying a $price session in three monthly parts, with its schedule made at Stripe, and the
# $target_price session it may move to, sold on the same plan. %o: mode (price_difference), fee.
sub booking ( $price, $target_price, %o ) {
    my $session = make_session($studio);
    my $to = session_offer( $studio, $session, price_cents => $target_price,
        payment_plans => [ instalment_plan( count => $o{count} // 3 ) ],
        policies => { refund => { kind => 'none' }, missed_payment => { kind => 'keep_and_owe' } } );
    my $c = instalment_checkout( $studio, slug => $SLUG, price_cents => $price, count => $o{count} // 3, change => {
        kind => 'window', window_hours => 48, fee_cents => $o{fee} // 0,
        targets => { offer_ids => [ $to->offer_id ] }, price_difference => $o{mode} // 'charge_and_refund' } );
    $c->{schedule} = $c->{payment}->schedule_instalments_for( $studio, $c->{entitlement} ) if $o{schedule} // 1;
    ( $c->{target} ) = $to->covered_resources($studio)->@*;
    $c->{to} = $to;
    return $c;
}

# The run that moves $c's child to its target, through to decide; and what decide answered.
sub decided ($c) {
    my $run = $workflow->new_run($studio);
    $run->update_data( $studio, { user_id => $c->{parent}, __tenant_slug => $SLUG, user => { id => $c->{parent} } } );
    for my $pair ( [ 'choose-target', { entitlement_id => $c->{entitlement}->id } ],
        [ 'choose-destination', { target_occurrence_id => $c->{target}->id } ] ) {
        my $r = $run->process( $studio, step( $pair->[0] ), $pair->[1] );
        die "$pair->[0] refused: @{ $r->{errors} }" if $r->{errors};
    }
    my $result = $run->process( $studio, step('decide'), {} );
    return ( reload($run), $result );
}

# The run held at the target, charged if it owes anything, and completed; what completing answered.
sub through ($run) {
    my $held = $run->process( $studio, step('hold-target'), {} );
    die "hold refused: @{ $held->{errors} }" if $held->{errors};
    $run = reload($run);
    if ( $run->data->{owed_payment} ) {
        my $payment = step('pay')->owed_payment( $studio, $run )->{payment};
        $payment->_record_intent( $studio, { id => 'pi_cid_' . $payment->id, client_secret => 'x_secret' } );
        Registry::DAO::Payment->find( $studio, { id => $payment->id } )->mark_completed( $studio, 'pi_cid_' . $payment->id );
    }
    return settle( $run->process( $studio, step('complete-change'), {} ) );
}

sub moved_to ($c) { Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $c->{entitlement}->id } ) }

# What the schedule's rows are owed, by part.
sub owed ($c) {
    return [ map { $_->[0] } $studio->query( q{
        SELECT amount_cents FROM payments WHERE stripe_schedule_id = ? ORDER BY instalment_seq }, $c->{schedule} )->arrays->each ];
}

subtest 'a dearer target raises the pending rows' => sub {
    my $c = booking( 27000, 30000 );
    is_deeply owed($c), [ 9000, 9000 ], 'two parts are still to come, of $90 each';
    my ( $run, $decision ) = decided($c);
    ok !$decision->{errors}, 'decide accepts the move' or diag explain $decision;
    my $outcome = $run->data->{change_outcome};
    is $outcome->{difference_cents}, 3000, 'a $270 booking moving to $300 is $30 dearer';
    is $outcome->{schedule_delta_cents}, 3000, 'which is settled against the schedule';
    is $outcome->{charge_cents}, 0, 'and charges nothing now';
    @updates = ();
    my $done = through($run);
    ok !$done->{errors}, 'the change completes' or diag explain $done;
    is_deeply owed($c), [ 10500, 10500 ], 'each pending row carries half of it';
    my $new = moved_to($c) or return fail 'no transfer';
    is $studio->select( 'payments', 'count(*)', { stripe_schedule_id => $c->{schedule}, entitlement_id => $new->id } )->array->[0], 2,
        'both rows are the new entitlement\'s';
};

subtest 'a cheaper target lowers the pending rows' => sub {
    my $c = booking( 27000, 18000 );
    my ( $run, $decision ) = decided($c);
    ok !$decision->{errors}, 'decide accepts the move' or diag explain $decision;
    my $outcome = $run->data->{change_outcome};
    is $outcome->{schedule_delta_cents}, -9000, 'a $270 booking moving to $180 is $90 cheaper';
    is $outcome->{refund_cents}, 0, 'and all of it comes off the instalments, so nothing is refunded';
    @refunds = ();
    my $done = through($run);
    ok !$done->{errors}, 'the change completes' or diag explain $done;
    is_deeply owed($c), [ 4500, 4500 ], 'each pending row is lowered by half of it';
    is_deeply \@refunds, [], 'Stripe is asked for no refund';
};

subtest 'the page of a change that was paid names the instalments that follow' => sub {
    my $c = booking( 27000, 30000, fee => 1000 );
    my ($run) = decided($c);
    my $made = sub { step('pay')->prepare_template_data( $studio, reload($run) )->{payment_made} };
    my $done = through($run);
    ok !$done->{errors}, 'the change completes' or diag explain $done;
    my $next = $studio->query( 'SELECT min(due_date)::text FROM payments WHERE stripe_schedule_id = ?', $c->{schedule} )->array->[0];
    is $made->(), "Your payment of \$10.00 went through. 2 more payments of your plan follow, \$210.00 in all. The next one, \$105.00, is taken on $next.",
        'at their new amounts';
    $run = reload($run);
    $run->update_data( $studio, { change_resettle => { %{ $run->data->{change_resettle} }, done => 0 } } );
    is $made->(), 'Your payment of $10.00 went through. The other payments of your plan are taken on their dates.', 'and not while Stripe has still to be told';
};

subtest 'schedule params carry proration_behavior none' => sub {
    my $c = booking( 27000, 30000 );
    my ( $run ) = decided($c);
    @updates = ();
    through($run);
    is scalar @updates, 1, 'the schedule is updated once' or return diag explain \@updates;
    my ($u) = @updates;
    is $u->{id}, $c->{schedule}, 'the child\'s own schedule';
    is $u->{proration_behavior}, 'none', 'with no proration';
    my @phase_keys = grep { /\Aphases\[\d+\]\[proration_behavior\]\z/ } keys %$u;
    ok @phase_keys && !grep( { $u->{$_} ne 'none' } @phase_keys ), 'and none on any phase';
    is $u->{_idempotency_key}, 'resettle:' . $run->id, 'under a key named for the run';
    is $u->{'metadata[entitlement_id]'}, moved_to($c)->id, 'naming the new entitlement';
    is $u->{'phases[0][items][0][price_data][unit_amount]'}, 10500, 'and the new part';
    is $u->{'phases[0][iterations]'}, 2, 'for both parts still to come';
};

subtest 'a delta beyond the pending total refunds the excess' => sub {
    @cancels = ();
    my $c = booking( 27000, 7000 );
    my ( $run, $decision ) = decided($c);
    ok !$decision->{errors}, 'decide accepts the move' or diag explain $decision;
    my $outcome = $run->data->{change_outcome};
    is $outcome->{schedule_delta_cents}, -20000, 'a $270 booking moving to $70 is $200 cheaper';
    is $outcome->{refund_cents}, 2000, 'the $180 still to come is not enough, so $20 is refunded';
    @refunds = ();
    my $done = through($run);
    ok !$done->{errors}, 'the change completes' or diag explain $done;
    is_deeply owed($c), [ 0, 0 ], 'the pending rows are zero';
    is_deeply [ map { $_->{id} } @cancels ], [ $c->{schedule} ], 'and, with nothing left to bill, the schedule is cancelled' or diag explain \@cancels;
    ok Registry::DAO::Payment->schedule_cancel_requested( $studio, moved_to($c)->id, $c->{schedule} ), 'as Registry\'s own cancel, which Stripe\'s report of it is not news';
    is_deeply $studio->query( q{SELECT status FROM payments WHERE stripe_schedule_id = ? ORDER BY instalment_seq}, $c->{schedule} )->arrays->flatten->to_array,
        [ 'cancelled', 'cancelled' ], 'and the parts that will never bill are owed by no one';
    is scalar @refunds, 1, 'one refund is asked of Stripe' or return;
    is $refunds[0]{amount}, 2000, 'of the excess';
    is $refunds[0]{payment_intent}, $c->{payment}->stripe_payment_intent_id, 'on the payment that took the first part';
};

subtest 'under charge_only the excess is kept' => sub {
    my $c = booking( 27000, 7000, mode => 'charge_only' );
    my ( $run, $decision ) = decided($c);
    ok !$decision->{errors}, 'decide accepts the move' or diag explain $decision;
    is $run->data->{change_outcome}{refund_cents}, 0, 'nothing is owed back';
    @refunds = ();
    my $done = through($run);
    ok !$done->{errors}, 'the change completes' or diag explain $done;
    is_deeply owed($c), [ 0, 0 ], 'the pending rows are still zero';
    is_deeply \@refunds, [], 'and Stripe is asked for no refund';
};

# $c's first owed row, paid by an invoice Stripe reports, before any change.
sub paid_part ($c) {
    my ($row) = $studio->query( q{SELECT id FROM payments WHERE stripe_schedule_id = ? AND status = 'pending' ORDER BY instalment_seq LIMIT 1},
        $c->{schedule} )->array->@*;
    Registry::DAO::Payment->complete_instalment( $studio, $row, "pi_part_$row", "in_part_$row" );
    return $row;
}

subtest 'the schedule follows the transfer to the new entitlement' => sub {
    my $c = booking( 27000, 27000 );
    is $SCHEDULE{ $c->{schedule} }{metadata}{entitlement_id}, $c->{entitlement}->id, 'Stripe\'s schedule names the entitlement it was made for';
    my ( $run, $decision ) = decided($c);
    is $run->data->{change_outcome}{schedule_delta_cents}, 0, 'the same price owes nothing';
    @updates = ();
    through($run);
    my $new = moved_to($c) or return fail 'no transfer';
    is scalar @updates, 1, 'Stripe is told once' or return diag explain \@updates;
    is_deeply [ sort grep { !/\A_/ } keys $updates[0]->%* ], [ qw( id metadata[entitlement_id] proration_behavior ) ],
        'by a change of its metadata alone, with no proration';
    is $SCHEDULE{ $c->{schedule} }{metadata}{entitlement_id}, $new->id, 'which now names the new entitlement';
    is Registry::DAO::Payment->instalment_schedule_of( $studio, $new->id ), $c->{schedule}, 'the new entitlement finds its schedule';
    is Registry::DAO::Payment->entitlement_for_schedule( $studio, $c->{schedule} ), $new->id, 'and the schedule finds the new entitlement';
    my $again = settle( reload($run)->process( $studio, step('complete-change'), {} ) );
    ok !$again->{errors}, 'completing again is not refused' or diag explain $again;
    is scalar @updates, 1, 'and tells Stripe nothing more';
};

subtest 'a schedule with rows on both entitlements belongs to the head' => sub {
    my $c = booking( 27000, 27000 );
    my $row = paid_part($c);
    my ($run) = decided($c);
    through($run);
    my $new = moved_to($c) or return fail 'no transfer';
    is $studio->select( 'payments', 'entitlement_id', { id => $row } )->array->[0], $c->{entitlement}->id, 'the paid part stays on the old entitlement';
    is Registry::DAO::Payment->entitlement_for_schedule( $studio, $c->{schedule} ), $new->id, 'but the schedule is the new one\'s';
    is Registry::DAO::Payment->schedule_owner( $studio, $new )->id, $c->{entitlement}->id, 'and the checkout that made it is the old one\'s';
};

subtest 'an invoice Stripe raises after the transfer binds to the new entitlement' => sub {
    my $c = booking( 27000, 27000 );
    my ($run) = decided($c);
    through($run);
    my $new = moved_to($c) or return fail 'no transfer';
    my $due = Registry::DAO::Payment->next_unbound_instalment( $studio, $c->{schedule} ) or return fail 'no row owed';
    Registry::DAO::Payment->complete_instalment( $studio, $due->{id}, 'pi_after_transfer', 'in_after_transfer' );
    is $studio->select( 'payments', 'entitlement_id', { id => $due->{id} } )->array->[0], $new->id, 'the row it paid is the new entitlement\'s';
    is $new->paid_cents($studio), 18000, 'which has paid the part one and the part Stripe took';
};

subtest 'a drop after a transfer cancels the schedule and refunds what was paid across the chain' => sub {
    my $c = booking( 27000, 27000 );
    paid_part($c);
    my ($run) = decided($c);
    through($run);
    my $new = moved_to($c) or return fail 'no transfer';
    my $step = 'Registry::DAO::WorkflowSteps::ApplyRefundPolicy';
    my $requests = $step->request( $studio, $new );
    is_deeply [ sort map { $_->{amount_cents} } @$requests ], [ 9000, 9000 ], 'the part one and the part two are each refunded';

    @cancels = ();
    # The cancel job, as a missed payment or a drop queues it for the entitlement it knows.
    Registry::Job::InstalmentSchedule->new->act_on( $studio, $new, 'cancel_instalment_schedule' );
    is scalar @cancels, 1, 'Stripe is asked to cancel the schedule' or return;
    is $cancels[0]{id}, $c->{schedule}, 'the child\'s own';
    is $cancels[0]{_idempotency_key}, "cancel_schedule:@{[ $c->{entitlement}->id ]}:$c->{schedule}",
        'under the key of the entitlement the checkout made';
    is $studio->select( 'payments', 'status', { stripe_schedule_id => $c->{schedule}, instalment_seq => 3 } )->array->[0], 'cancelled',
        'and the part still to come is owed by no one';
    ok Registry::DAO::Payment->schedule_cancel_requested( $studio, $new->id, $c->{schedule} ), 'the cancel is recorded as Registry\'s own';
};

subtest 'a schedule Stripe cancels is told once, and not when Registry did' => sub {
    my $c = booking( 27000, 27000 );
    my ($run) = decided($c);
    through($run);
    ok Registry::DAO::Entitlement->schedule_cancelled_at_stripe( $studio, $c->{schedule} ), 'a cancel Registry never asked for is news to the admins';
    my $d = booking( 27000, 27000 );
    my ($run2) = decided($d);
    through($run2);
    Registry::Job::InstalmentSchedule->new->act_on( $studio, moved_to($d), 'cancel_instalment_schedule' );
    ok !Registry::DAO::Entitlement->schedule_cancelled_at_stripe( $studio, $d->{schedule} ), 'one it asked for is not';
};

# The end of a running three-month phase that began at $start: Stripe anchors on the start's day and clamps it
# to a short month, as Registry::PriceOps::Instalments::cadence_dates does (DateTime's default would wrap
# Nov 29 into Mar 1, a fourth part Stripe never bills).
sub phase_end ($start) { $start->clone->add( months => 3, end_of_month => 'limit' ) }

subtest 'a three-month running phase holds three parts whatever day it began on (pinned dates)' => sub {
    for my $ymd (qw( 2026-11-29 2026-11-30 2027-01-31 2026-12-09 )) {
        my ( $y, $m, $d ) = split /-/, $ymd;
        my $start = DateTime->new( year => $y, month => $m, day => $d, hour => 12, time_zone => 'UTC' );
        my $dates = Registry::DAO::Payment::schedule_charge_dates( monthly =>
            { phases => [ { start_date => $start->epoch, end_date => phase_end($start)->epoch } ] }, 3 );
        is scalar( @{ $dates // [] } ), 3, "three parts from $ymd";
    }
};

subtest 'an active schedule keeps the phase running and re-prices what follows' => sub {
    my $c = booking( 24000, 30000, count => 4 );
    is_deeply owed($c), [ 6000, 6000, 6000 ], 'three parts after the first, of $60';
    # Part two was charged ten days ago; part three is due in twenty and part four in fifty (Stripe's dates, as stored).
    my $noon = sub ($days) { DateTime->today( time_zone => 'UTC' )->add( days => $days )->add( hours => 12 ) };
    my @at = map { $noon->($_) } -10, 20, 50;
    $studio->query( 'UPDATE payments SET due_date = ? WHERE stripe_schedule_id = ? AND instalment_seq = ?', $at[ $_ - 2 ]->ymd, $c->{schedule}, $_ ) for 2 .. 4;
    paid_part($c);
    # One phase of three months from part two: Stripe's schedule is active, part two billed.
    $SCHEDULE{ $c->{schedule} } = { %{ $SCHEDULE{ $c->{schedule} } }, status => 'active',
        current_phase => { start_date => $at[0]->epoch, end_date => phase_end( $at[0] )->epoch },
        phases => [ { start_date => $at[0]->epoch, end_date => phase_end( $at[0] )->epoch,
            items => [ { price => 'price_running', quantity => 1 } ] } ] };
    my ( $run, $decision ) = decided($c);
    ok !$decision->{errors}, 'decide accepts the move' or diag explain $decision;
    is $run->data->{change_outcome}{schedule_delta_cents}, 6000, 'a $240 booking moving to $300 is $60 dearer';
    @updates = ();
    through($run);
    my ($u) = @updates or return fail 'Stripe was not told';
    my @w = take_warnings();
    like $w[0], qr/\AStripe will charge schedule \Q$c->{schedule}\E's instalments on /, 'the dates Stripe will charge differ from the ones stored, and that is said' or diag explain \@w;
    my $charged = Registry::DAO::Payment::schedule_charge_dates( monthly => $SCHEDULE{ $c->{schedule} }, undef );
    is_deeply $studio->query( q{SELECT due_date::text FROM payments WHERE stripe_schedule_id = ? AND instalment_seq > 2 ORDER BY instalment_seq}, $c->{schedule} )->arrays->flatten->to_array,
        [ @$charged[ 1, 2 ] ], 'the rows still to come now carry Stripe\'s dates, not the ones they had';
    is_deeply { map { $_ => $u->{$_} } grep { /\Aphases\[0\]/ } keys %$u },
        { 'phases[0][start_date]' => $at[0]->epoch, 'phases[0][end_date]' => $at[1]->epoch,
          'phases[0][proration_behavior]' => 'none', 'phases[0][items][0][price]' => 'price_running' },
        'the running phase is kept as it is and ends where part three begins';
    is $u->{'phases[1][start_date]'}, $at[1]->epoch, 'the new phase starts there, not before';
    is $u->{'phases[1][iterations]'}, 2, 'for the two parts that are left';
    is $u->{'phases[1][items][0][price_data][unit_amount]'}, 9000, 'each $30 dearer';
    is $u->{'phases[1][proration_behavior]'}, 'none', 'with no proration';
    ok !exists $u->{'phases[2][start_date]'}, 'and no phase after it';
    is_deeply owed($c), [ 6000, 9000, 9000 ], 'the part Stripe has billed keeps its price';
};

subtest 'an update Stripe refuses leaves the rows as Stripe has them, and is asked again' => sub {
    my $c = booking( 27000, 30000 );
    my ($run) = decided($c);
    my $refuse = 1;
    my $real   = \&Registry::Service::Stripe::update_subscription_schedule_async;
    my $done;
    {
        no warnings 'redefine';
        local *Registry::Service::Stripe::update_subscription_schedule_async = sub ( $s, $id, $p ) {
            return Mojo::Promise->reject("Stripe api_error: try again\n") if $refuse--;
            return $real->( $s, $id, $p );
        };
        my $held = $run->process( $studio, step('hold-target'), {} );
        die "hold refused: @{ $held->{errors} }" if $held->{errors};
        # Through the run, as the driver does it.
        $run  = reload($run);
        $done = settle( $run->process( $studio, step('complete-change'), {} ) );
    }
    like $done->{retry}, qr/resettle on run \Q@{[ $run->id ]}\E failed/, 'the driver is asked to retry';
    is_deeply owed($c), [ 9000, 9000 ], 'and the rows still hold what Stripe will charge';
    is moved_to($c)->state, 'active', 'though the place has moved';
    ok !reload($run)->completed($studio), 'and the run is not finished';
    @updates = ();
    $run = reload($run);
    my $again = settle( $run->process( $studio, step('complete-change'), {} ) );
    ok !$again->{retry} && !$again->{errors}, 'the next return settles' or diag explain $again;
    is_deeply owed($c), [ 10500, 10500 ], 'the rows follow once Stripe has the update';
    is scalar @updates, 1, 'which is asked once';
    ok reload($run)->completed($studio), 'and the run is finished';
    my $final = settle( reload($run)->process( $studio, step('complete-change'), {} ) );
    is_deeply owed($c), [ 10500, 10500 ], 'a further return settles nothing twice';
    is scalar @updates, 1, 'and asks nothing';
};

subtest 'a dearer price with no instalment left to settle against is refused' => sub {
    my $c = booking( 27000, 30000 );
    # Both parts to come are due today or before: Stripe may already have invoiced them.
    $studio->query( q{UPDATE payments SET due_date = (now() AT TIME ZONE 'UTC')::date WHERE stripe_schedule_id = ?}, $c->{schedule} );
    my ( $run, $decision ) = decided($c);
    like $decision->{errors}[0], qr/no instalments left to settle/, 'decide says so';
    ok !$run->data->{change_outcome}, 'and decides nothing';
};

subtest 'instalments that fall due between decide and complete leave the booking where it was' => sub {
    my $c = booking( 27000, 30000 );
    my ($run) = decided($c);
    my $held = $run->process( $studio, step('hold-target'), {} );
    ok !$held->{errors}, 'the place is held' or diag explain $held;
    $studio->query( q{UPDATE payments SET due_date = (now() AT TIME ZONE 'UTC')::date WHERE stripe_schedule_id = ?}, $c->{schedule} );
    @updates = ();
    my $done = settle( step('complete-change')->process( $studio, {}, reload($run) ) );
    like $done->{errors}[0], qr/billed/, 'the person is told why';
    ok !moved_to($c), 'the booking has not moved';
    is_deeply \@updates, [], 'and Stripe was told nothing';
};

# A payment outstanding: the debt would otherwise follow the family onto an entitlement that ended.
my %OUTSTANDING = (
    'it is past due'   => sub ($c) { $c->{entitlement}->mark_past_due( $studio, 'in_past_due' ) },
    'a row has failed' => sub ($c) { $studio->query( q{UPDATE payments SET status = 'failed' WHERE stripe_schedule_id = ? AND instalment_seq = 2}, $c->{schedule} ) },
    'an invoice is open' => sub ($c) { $studio->query( q{UPDATE payments SET metadata = metadata || '{"stripe_invoice_id":"in_open"}' WHERE stripe_schedule_id = ? AND instalment_seq = 2}, $c->{schedule} ) },
);
my $OUTSTANDING = qr/\AInstalment child \d+'s booking has a payment outstanding; pay it before changing\z/;

sub chosen ($c) {
    my $run = $workflow->new_run($studio);
    $run->update_data( $studio, { user_id => $c->{parent}, __tenant_slug => $SLUG, user => { id => $c->{parent} } } );
    return $run->process( $studio, step('choose-target'), { entitlement_id => $c->{entitlement}->id } );
}

for my $case ( sort keys %OUTSTANDING ) {
    subtest "a booking cannot be changed while $case" => sub {
        my $c = booking( 27000, 30000 );
        $OUTSTANDING{$case}->($c);
        my $r = chosen($c);
        like $r->{errors}[0], $OUTSTANDING, 'choosing it is refused, naming the child';
        ok !moved_to($c), 'and nothing moves';
    };
}

subtest 'a payment that falls outstanding after decide stops the change at decide, hold and complete' => sub {
    for my $case ( sort keys %OUTSTANDING ) {
        my $c = booking( 27000, 30000 );
        my ($run) = decided($c);
        $OUTSTANDING{$case}->($c);
        like $run->process( $studio, step('decide'), {} )->{errors}[0], $OUTSTANDING, "decide refuses it while $case";
        like $run->process( $studio, step('hold-target'), {} )->{errors}[0], $OUTSTANDING, "and so does hold";
    }
    for my $case ( sort keys %OUTSTANDING ) {
        my $c = booking( 27000, 30000 );
        my ($run) = decided($c);
        my $held = $run->process( $studio, step('hold-target'), {} );
        ok !$held->{errors}, "$case: the place is held" or diag explain $held;
        $OUTSTANDING{$case}->($c);
        @updates = @refunds = ();
        my $done = settle( step('complete-change')->process( $studio, {}, reload($run) ) );
        like $done->{errors}[0], qr/payment outstanding; pay it before changing/, "$case: complete refuses it under the lock";
        ok !moved_to($c), 'and the booking has not moved';
        is_deeply [ \@updates, \@refunds ], [ [], [] ], 'with nothing asked of Stripe';
    }
};

subtest 'a fee paid for a change that then cannot be made goes to the admins, not lost' => sub {
    my $c = booking( 27000, 30000, fee => 1000 );
    my ($run) = decided($c);
    $run->process( $studio, step('hold-target'), {} );
    $run = reload($run);
    my $payment = step('pay')->owed_payment( $studio, $run )->{payment};
    $payment->_record_intent( $studio, { id => 'pi_cid_' . $payment->id, client_secret => 'x_secret' } );
    Registry::DAO::Payment->find( $studio, { id => $payment->id } )->mark_completed( $studio, 'pi_cid_' . $payment->id );
    $OUTSTANDING{'a row has failed'}->($c);
    my $done = settle( step('complete-change')->process( $studio, {}, reload($run) ) );
    ok !$done->{retry}, 'nothing is tried again behind the admins' or diag explain $done;
    ok !moved_to($c), 'the booking has not moved';
    ok $studio->select( 'notifications', 'count(*)', { subject => 'A paid change could not be made: it needs an admin' } )->array->[0],
        'and the admins are told';
};

sub told ($subject) { $studio->select( 'notifications', 'message', { subject => $subject }, { -asc => 'created_at' } )->arrays->flatten->to_array }

subtest 'a retry sends the update the first attempt sent, not one settled again' => sub {
    my $c = booking( 27000, 30000 );
    my ($run) = decided($c);
    $run->process( $studio, step('hold-target'), {} );
    my @sent;
    my $refuse = 1;
    my $real   = \&Registry::Service::Stripe::update_subscription_schedule_async;
    {
        no warnings 'redefine';
        local *Registry::Service::Stripe::update_subscription_schedule_async = sub ( $s, $id, $p ) {
            push @sent, {%$p};
            return Mojo::Promise->reject("Stripe api_error: try again\n") if $refuse--;
            return $real->( $s, $id, $p );
        };
        my $first = settle( step('complete-change')->process( $studio, {}, reload($run) ) );
        ok $first->{retry}, 'the first attempt is refused';
        # What a retry that settled again would count twice: a row already carrying the new price.
        $studio->query( q{UPDATE payments SET amount_cents = 10500 WHERE stripe_schedule_id = ? AND status = 'pending'}, $c->{schedule} );
        my $again = settle( step('complete-change')->process( $studio, {}, reload($run) ) );
        ok !$again->{retry}, 'the next one is accepted' or diag explain $again;
    }
    is scalar @sent, 2, 'Stripe was asked twice' or return;
    is_deeply $sent[1], $sent[0], 'with the same request, key and all';
    is $sent[1]{'phases[0][items][0][price_data][unit_amount]'}, 10500, 'at the price first settled';
    is_deeply owed($c), [ 10500, 10500 ], 'and the rows hold it once';
};

subtest 'a schedule Stripe has ended is left alone and the admins are told, once' => sub {
    my $c = booking( 27000, 30000 );
    my ($run) = decided($c);
    $run->process( $studio, step('hold-target'), {} );
    $SCHEDULE{ $c->{schedule} }{status} = 'completed';
    @updates = ();
    my $before = told('A change could not re-price instalments')->@*;
    my $done = settle( step('complete-change')->process( $studio, {}, reload($run) ) );
    ok !$done->{retry} && !$done->{errors}, 'the change completes' or diag explain $done;
    is_deeply owed($c), [ 9000, 9000 ], 'the rows stay as Stripe holds them';
    is_deeply \@updates, [], 'and Stripe is asked nothing';
    my @told = told('A change could not re-price instalments')->@*;
    is scalar @told - $before, 1, 'the admins are told';
    like $told[-1], qr/completed/, 'what state Stripe\'s schedule is in';
    settle( step('complete-change')->process( $studio, {}, reload($run) ) );
    is scalar told('A change could not re-price instalments')->@*, scalar @told, 'and not again on a return';
};

subtest 'instalments that cannot be settled against are put to the admins, not dropped' => sub {
    my $subject = 'A change left instalments unsettled';
    my $c = booking( 27000, 18000 );
    $studio->query( q{UPDATE payments SET due_date = (now() AT TIME ZONE 'UTC')::date WHERE stripe_schedule_id = ?}, $c->{schedule} );
    my ( $run, $decision ) = decided($c);
    is $run->data->{change_outcome}{refund_cents}, 9000, 'with nothing to come, the whole difference is refunded';
    my $before = told($subject)->@*;
    through($run);
    my @told = told($subject)->@*;
    is scalar @told - $before, 1, 'and the admins hear there was nothing to settle against';
    like $told[-1], qr/no instalments left/, 'in those words';
    like( ( take_warnings() )[0], qr/\AStripe will charge schedule /, 'the stale due dates it was given are replaced by Stripe\'s, and that is said' );

    my $d = booking( 27000, 18000 );
    my ($run2) = decided($d);
    $run2->process( $studio, step('hold-target'), {} );
    $studio->query( q{UPDATE payments SET due_date = (now() AT TIME ZONE 'UTC')::date WHERE stripe_schedule_id = ?}, $d->{schedule} );
    $before = told($subject)->@*;
    settle( step('complete-change')->process( $studio, {}, reload($run2) ) );
    @told = told($subject)->@*;
    is scalar @told - $before, 2, 'a settlement that takes more off than the refund decided is told as well';
    ok +( grep { /more off than the refund decided \(0 cents\)/ } @told ), 'saying so';
    take_warnings();
};

sub bigger ( $price, $target, %o ) { booking( $price, $target, count => 11, %o ) }

subtest 'a cheaper move leaves no part between nothing and Stripe\'s minimum' => sub {
    # Ten parts of $50 still to come.
    @cancels = @updates = ();
    my $c = bigger( 55000, 5005 );
    is_deeply owed($c), [ (5000) x 10 ], 'ten parts to come';
    my ( $run, $decision ) = decided($c);
    ok !$decision->{errors}, 'decide accepts the move' or diag explain $decision;
    is $run->data->{change_outcome}{schedule_delta_cents}, -49995, '$499.95 cheaper';
    is $run->data->{change_outcome}{refund_cents}, 0, 'which the parts hold';
    my $forgiven = told('A change forgave a small remainder')->@*;
    through($run);
    is_deeply owed($c), [ (0) x 10 ], 'five cents is not a charge: every part is nothing';
    my @forgiven = told('A change forgave a small remainder')->@*;
    is scalar @forgiven - $forgiven, 1, 'and the admins are told it was forgiven';
    like $forgiven[-1], qr/\A.*Instalment child \d+.* 5 cents/s, 'naming the child and the amount';
    is_deeply [ map { $_->{id} } @cancels ], [ $c->{schedule} ], 'and the schedule is cancelled, as Registry\'s own';
    is_deeply \@updates, [], 'with no update';

    # $4.00 left: eight parts of 50 cents, and the last two of nothing.
    @cancels = @updates = ();
    my $d = bigger( 55000, 5400 );
    my ($run2) = decided($d);
    through($run2);
    is_deeply owed($d), [ (50) x 8, 0, 0 ], 'four dollars is eight parts of the minimum, and the rest nothing';
    my ($u) = @updates or return fail 'Stripe was not told';
    is $u->{'phases[0][iterations]'}, 8, 'the schedule is sent with eight parts';
    is $u->{'phases[0][items][0][price_data][unit_amount]'}, 50, 'of 50 cents';
    ok !exists $u->{'phases[1][iterations]'}, 'and ends there';
    is_deeply $studio->query( q{SELECT status FROM payments WHERE stripe_schedule_id = ? AND instalment_seq >= 10 ORDER BY instalment_seq}, $d->{schedule} )->arrays->flatten->to_array,
        [ 'cancelled', 'cancelled' ], 'the two parts after it are owed by no one';

    # $20.00 left: ten parts of $2, no part to fix.
    @cancels = @updates = ();
    my $e = bigger( 55000, 7000 );
    my ($run3) = decided($e);
    through($run3);
    is_deeply owed($e), [ (200) x 10 ], 'parts that reach the minimum are spread evenly as before';
};

subtest 'dates are read from the phases Stripe returns, however many it leaves out' => sub {
    my $c = booking( 24000, 30000, count => 4 );
    my $row = sub ($seq) { $studio->query( q{SELECT id FROM payments WHERE stripe_schedule_id = ? AND instalment_seq = ?}, $c->{schedule}, $seq )->array->[0] };
    my $dates = sub { [ map { $studio->query( q{SELECT due_date::text FROM payments WHERE id = ?}, $row->($_) )->array->[0] } 2 .. 4 ] };
    $studio->query( 'UPDATE payments SET due_date = ? WHERE id = ?', "2027-0" . ( $_ + 0 ) . "-10", $row->($_) ) for 2 .. 4;
    Registry::DAO::Payment->complete_instalment( $studio, $row->(2), 'pi_gone_by', 'in_gone_by' );
    # Stripe's schedule no longer lists the phase that billed part two: it starts at part three, a day later than stored.
    my $now = { id => $c->{schedule}, status => 'active', phases => [ {
        start_date => Registry::DAO::Payment::_epoch_for_date('2027-03-11'), end_date => Registry::DAO::Payment::_epoch_for_date('2027-05-11'),
        items => [ { price => 'price_x' } ] } ] };
    Registry::DAO::Payment->_follow_stripe_dates( $studio, $c->{entitlement}, { cadence => 'monthly' }, $c->{schedule}, $now );
    is scalar( take_warnings() ), 1, 'the change in dates is said';
    is_deeply $dates->(), [ '2027-02-10', '2027-03-11', '2027-04-11' ],
        'the part that was billed keeps its date and the parts to come follow the phases Stripe returned';
};

subtest 'a booking whose instalments are not set up yet cannot be changed, and is told to try shortly' => sub {
    my $c = booking( 27000, 30000, schedule => 0 );
    my $r = chosen($c);
    like $r->{errors}[0], qr/\AInstalment child \d+'s payments are not set up yet; try again shortly\z/, 'choosing it is refused, with that';
    $c->{schedule} = $c->{payment}->schedule_instalments_for( $studio, $c->{entitlement} );
    ok !chosen($c)->{errors}, 'and once the schedule is made it is not';
};

subtest 'a part due today and not yet invoiced is not stranded when the rest is zeroed' => sub {
    @cancels = @updates = ();
    # Parts of $90 at 3 x: part two is due today (Stripe's schedule, which starts at noon UTC, may not have begun) and part three later.
    my $c = booking( 27000, 18000 );
    $studio->query( q{UPDATE payments SET due_date = (now() AT TIME ZONE 'UTC')::date WHERE stripe_schedule_id = ? AND instalment_seq = 2}, $c->{schedule} );
    is $SCHEDULE{ $c->{schedule} }{status}, 'not_started', 'the schedule has not begun';
    my ( $run, $decision ) = decided($c);
    ok !$decision->{errors}, 'decide accepts the move' or diag explain $decision;
    my $done = through($run);
    ok !$done->{errors} && !$done->{retry}, 'the change completes' or diag explain $done;
    is_deeply \@cancels, [], 'the schedule is not cancelled: a part is still to bill';
    is_deeply $studio->query( q{SELECT amount_cents, status FROM payments WHERE stripe_schedule_id = ? ORDER BY instalment_seq}, $c->{schedule} )->arrays->to_array,
        [ [ 9000, 'pending' ], [ 0, 'cancelled' ] ], 'part two is still owed at its price, and part three is nothing';
    my ($u) = @updates or return fail 'Stripe was not told';
    is $u->{'phases[0][end_date]'}, Registry::DAO::Payment::_epoch_for_date( $studio->query( q{SELECT due_date::text FROM payments WHERE stripe_schedule_id = ? AND instalment_seq = 3}, $c->{schedule} )->array->[0] ),
        'the update keeps the first phase and ends it where part three would have begun';
    ok !exists $u->{'phases[1][start_date]'}, 'with no phase after it';
    take_warnings();
};

subtest 'a failure or an invoice Stripe reports waits for a change that holds the booking' => sub {
    my $c = booking( 27000, 30000 );
    my $eid = $c->{entitlement}->id;
    my ($row) = $studio->query( q{SELECT id FROM payments WHERE stripe_schedule_id = ? AND instalment_seq = 2}, $c->{schedule} )->array->@*;
    # Another connection, as the webhook has, that gives up rather than waits.
    my $other = Registry::DAO->new( url => $test_db->uri )->connect_schema($SLUG)->db;
    $other->query("SET lock_timeout = '300ms'");
    my %reports = (
        'a failed payment'    => sub { Registry::DAO::Payment->fail_instalment( $other, $row, 'declined', 'pi_race', 'in_race' ) },
        'an invoice'          => sub { Registry::DAO::Payment->bind_instalment_invoice( $other, $row, 'in_race' ) },
        'the set being locked' => sub { $other->begin; Registry::DAO::Payment->lock_instalment_set( $other, $c->{schedule} ) },
    );
    for my $what ( sort keys %reports ) {
        my $tx = $studio->begin;    # what complete holds: the booking's row
        $studio->query( 'SELECT 1 FROM entitlements WHERE id = ? FOR UPDATE', $eid );
        ok !eval { $reports{$what}->(); 1 }, "$what is held up";
        like $@, qr/lock timeout/, 'by the booking\'s lock';
        undef $tx;
    }
    is $studio->select( 'payments', 'status', { id => $row } )->array->[0], 'pending', 'and nothing was written meanwhile';
    ok eval { Registry::DAO::Payment->fail_instalment( $other, $row, 'declined', 'pi_race', 'in_race' ); 1 }, 'once the lock is let go it is written';
    is $studio->select( 'payments', 'status', { id => $row } )->array->[0], 'failed', 'as a failure';
};

subtest 'an update whose first part has fallen due is not retried for ever' => sub {
    my $subject = 'A change could not re-price instalments';
    my $c = booking( 27000, 30000 );
    my ($run) = decided($c);
    $run->process( $studio, step('hold-target'), {} );
    my $sent = 0;
    my $done;
    {
        no warnings 'redefine';
        local *Registry::Service::Stripe::update_subscription_schedule_async = sub ( $s, $id, $p ) {
            $sent++;
            return Mojo::Promise->reject("Stripe invalid_request_error: start_date is in the past\n");
        };
        $done = settle( step('complete-change')->process( $studio, {}, reload($run) ) );
        ok $done->{retry}, 'while its date is ahead a refusal is retried';
        # The day the first re-priced part falls due.
        $studio->query( q{UPDATE workflow_runs SET data = jsonb_set(data, '{change_resettle,plan,due_epoch}', '1') WHERE id = ?}, $run->id );
        my $before = told($subject)->@*;
        # Anything but Stripe's refusal may have reached Stripe, whose answer the same key gets back: it is retried.
        {
            no warnings 'redefine';
            local *Registry::Service::Stripe::update_subscription_schedule_async = sub ( $s, $id, $p ) {
                $sent++;
                return Mojo::Promise->reject("Can't connect: timed out\n");
            };
            $done = settle( step('complete-change')->process( $studio, {}, reload($run) ) );
        }
        ok $done->{retry}, 'a transport error after the date is retried';
        is scalar told($subject)->@*, $before, 'and tells no one';
        $done = settle( step('complete-change')->process( $studio, {}, reload($run) ) );
        ok !$done->{retry}, 'a refusal by Stripe after it is not';
        my @told = told($subject)->@*;
        is scalar @told - $before, 1, 'and the admins are told';
        like $told[-1], qr/refused.*has passed|has passed.*refused/s, 'why';
        my $asked = $sent;
        settle( step('complete-change')->process( $studio, {}, reload($run) ) );
        is $sent, $asked, 'nothing more is asked of Stripe';
        is scalar told($subject)->@*, scalar @told, 'nor the admins told again';
    }
    is_deeply owed($c), [ 9000, 9000 ], 'the rows stay as Stripe holds them';
};

subtest 'a forgiven remainder is told from the settlement, and only when something is forgiven' => sub {
    my $forgave = 'A change forgave a small remainder';
    my $c = bigger( 55000, 5005 );
    my $before = told($forgave)->@*;
    # Called as it is without a move's frozen rows: the remainder is the settlement's own.
    my $made = settle( Registry::DAO::Payment->resettle_instalments( $studio, $c->{entitlement}, -49995, key => "resettle:direct:$$" ) );
    my @told = told($forgave)->@*;
    is scalar @told - $before, 1, 'the admins are told';
    like $told[-1], qr/ 5 cents /, 'of the five cents';

    # A schedule Stripe has ended is not touched, so nothing was forgiven.
    my $d = bigger( 55000, 5005 );
    my ($run) = decided($d);
    $run->process( $studio, step('hold-target'), {} );
    $SCHEDULE{ $d->{schedule} }{status} = 'completed';
    $before = told($forgave)->@*;
    settle( step('complete-change')->process( $studio, {}, reload($run) ) );
    is scalar told($forgave)->@*, $before, 'not told of a remainder on a schedule that was left alone';
};

is_deeply [ take_warnings() ], [], 'nothing else was warned';

done_testing;
