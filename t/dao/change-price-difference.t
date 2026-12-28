#!/usr/bin/env perl
# ABOUTME: A change to a different price charges or refunds the difference, as the change policy's price_difference says.
# ABOUTME: Walks real change runs through decide, hold, pay and complete; the Stripe refund call is swapped in place, never mocked away.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::Promise;
use Test::Registry::DB;
use Test::Registry::Helpers qw( own_run_right );
use Test::Registry::Change qw( paid_for );
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::Async qw( settle );

use Registry::DAO;
use Registry::DAO::AdminDashboard;
use Registry::DAO::Entitlement;
use Registry::DAO::Offer;
use Registry::DAO::Payment;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowStep;
use Registry::DAO::WorkflowSteps::ApplyRefundPolicy;
use Registry::DAO::WorkflowSteps::ApplyStripeRefund;
use Registry::DAO::WorkflowSteps::ChooseChangeTarget;
use Registry::DAO::WorkflowSteps::DecideChange;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

# A seller with a Stripe account and platform terms, so a charge has an account and terms.
my $SLUG    = "cpd_$$";
my $ACCOUNT = "acct_cpd_$$";
my $admin   = Registry::DAO::User->create( $db, {
    username => "cpd_admin_$$", email => "cpd_admin_$$\@test.example", name => 'CPD Admin', user_type => 'admin' } );
Registry::DAO::Tenant->provision( $db, {
    name => "CPD $$", slug => $SLUG, users => [$admin],
    stripe_connect_account_id => $ACCOUNT, stripe_charges_enabled => 1, stripe_details_submitted => 1 } );
give_tenant_terms( $db, $SLUG, { rate => '0.025' } );
my $studio = $dao->connect_schema($SLUG)->db;

# What Stripe is asked to refund: its real object shape comes back.
my @refunds;
my $REFUND_STATUS = 'succeeded';    # what Stripe answers a refund with
my $REFUND_DIES  = 0;               # Stripe is unreachable
{
    no warnings 'redefine';
    *Registry::Service::Stripe::create_refund_async = sub ( $s, $p ) {
        die "Stripe is unreachable\n" if $REFUND_DIES;
        my $id = 're_cpd_' . ( @refunds + 1 ) . "_$$";
        push @refunds, { %$p, _refund_id => $id };
        Mojo::Promise->resolve( {
            id => $id, object => 'refund', amount => $p->{amount}, currency => 'usd',
            payment_intent => $p->{payment_intent}, reason => $p->{reason}, status => $REFUND_STATUS,
            metadata => { map { /\Ametadata\[(.+)\]\z/ ? ( $1 => $p->{$_} ) : () } keys %$p },
        } );
    };
}

# What Stripe says of a charge: its amount and what it has refunded. A test sets it per payment intent.
my %STRIPE_REFUNDED;
{
    no warnings 'redefine';
    *Registry::Service::Stripe::list_refunds_async = sub ( $s, $p ) { Mojo::Promise->resolve( { data => [] } ) };
    *Registry::Service::Stripe::retrieve_payment_intent_async = sub ( $s, $id, $p = {} ) {
        my ($amount) = $studio->query( 'SELECT amount_cents FROM payments WHERE stripe_payment_intent_id = ?', $id )->array->@*;
        Mojo::Promise->resolve( { id => $id, object => 'payment_intent', latest_charge => {
            id => 'ch_' . $id, object => 'charge', amount => $amount, amount_refunded => $STRIPE_REFUNDED{$id} // 0 } } );
    };
}

my $made = 0;
sub person () { $studio->insert( 'users', { username => "cpd-p-$$-" . ++$made }, { returning => 'id' } )->hash->{id} }

sub change ( $targets, %more ) {
    return { kind => 'window', window_hours => 48, fee_cents => 1000, targets => $targets, %more };
}

# A session and a published offer selling it for $price at change policy $change.
sub offered ( $price, $change = change('same_offer') ) {
    my $session = make_session($studio);
    return ( $session, session_offer( $studio, $session, price_cents => $price, policies => {
        refund => { kind => 'none' }, missed_payment => { kind => 'end' }, change => $change } ) );
}

# The holder's entitlement to $version's $resource, paid for in full by a completed payment.
sub booking ( $version, $resource, $paid = $version->price_cents, %more ) {
    my $holder = person();
    return Registry::DAO::Entitlement->grant( $studio, {
        holder_user_id => $holder, offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $resource->id, units => 1,
        paid_for( $studio, $SLUG, $holder, $paid ),
        %more,
    } );
}

my $workflow = Registry::DAO::Workflow->create( $studio,
    { slug => 'change-price-test', name => 'Change price test', description => 'price differences under test' } );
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
sub reread ($e)   { Registry::DAO::Entitlement->find( $studio, { id => $e->id } ) }

# A run of $e's holder that has chosen to move to $target and been through decide; returns
# the run and decide's result.
sub decided ( $e, $target ) {
    my $run = $workflow->new_run($studio);
    $run->update_data( $studio, { user_id => $e->holder_user_id, __tenant_slug => $SLUG,
        user => { id => $e->holder_user_id } } );
    for my $pair ( [ 'choose-target', { entitlement_id => $e->id } ],
        [ 'choose-destination', { target_occurrence_id => $target->id } ] ) {
        my $r = $run->process( $studio, step( $pair->[0] ), $pair->[1] );
        die "$pair->[0] refused: @{ $r->{errors} }" if $r->{errors};
    }
    my $result = $run->process( $studio, step('decide'), {} );
    return ( reload($run), $result );
}

# The run held at the target; returns it reloaded.
sub held ($run) {
    my $held = $run->process( $studio, step('hold-target'), {} );
    die "hold refused: @{ $held->{errors} }" if $held->{errors};
    return reload($run);
}

# The run's charge started and settled, as Stripe's report settles it; returns the run.
sub charged ($run) {
    return $run unless $run->data->{owed_payment};
    my $payment = step('pay')->owed_payment( $studio, $run )->{payment};
    $payment->_record_intent( $studio, { id => 'pi_cpd_' . $payment->id, client_secret => 'x_secret' } );
    Registry::DAO::Payment->find( $studio, { id => $payment->id } )->mark_completed( $studio, 'pi_cpd_' . $payment->id );
    return reload($run);
}

sub completed ($run) { settle( $run->process( $studio, step('complete-change'), {} ) ) }

# Held, charged and completed; returns the completion.
sub through ($run) { completed( charged( held($run) ) ) }

sub outcome ($run) { +{ reload($run)->data->{change_outcome}->%{qw( difference_cents fee_cents charge_cents refund_cents )} } }

sub change_payments ($run) {
    $studio->query( q{SELECT * FROM payments WHERE metadata->>'workflow_run_id' = ?}, $run->id )->hashes->to_array;
}

subtest 'a dearer target charges the difference and the fee' => sub {
    my ( undef, $to ) = offered(33000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );

    my ( $run, $decision ) = decided( $e, $target );
    ok !$decision->{errors}, 'decide accepts the move' or diag explain $decision;
    is_deeply outcome($run), { difference_cents => 3000, fee_cents => 1000, charge_cents => 4000, refund_cents => 0 },
        'a $300 booking moving to $330 owes the $30 difference and the $10 fee';

    @refunds = ();
    $run->process( $studio, step('hold-target'), {} );
    is reload($run)->data->{owed_payment}{amount_cents}, 4000, 'the hold step owes the whole charge';
    my $payment = step('pay')->owed_payment( $studio, reload($run) )->{payment};
    is $payment->amount_cents, 4000, 'the pay step charges 4000';
    is $payment->metadata->{purpose}, 'change', 'for a change';
    is $payment->metadata->{change_fee_cents}, 1000, 'the payment names the part that is the fee';

    $payment->_record_intent( $studio, { id => 'pi_cpd_' . $payment->id, client_secret => 'x_secret' } );
    $payment->mark_completed( $studio, 'pi_cpd_' . $payment->id );
    my $done = settle( $run->process( $studio, step('complete-change'), {} ) );
    ok !$done->{errors}, 'the change completes' or diag explain $done;

    my $new = Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $e->id } );
    ok $new, 'a transfer made a new entitlement' or return;
    is $new->offer_version_id, $to->id, 'under the target\'s version';
    is $studio->select( 'payments', 'entitlement_id', { id => $payment->id } )->array->[0], $new->id,
        'the charge belongs to it';
    is $new->paid_cents($studio), 33000, 'it has paid the new price: the fee is not part of it';
    is_deeply \@refunds, [], 'nothing is refunded';
};

subtest 'a cheaper target charges the fee then refunds the difference' => sub {
    my ( undef, $to ) = offered(27000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my $checkout = $e->payment($studio);

    my ( $run, $decision ) = decided( $e, $target );
    ok !$decision->{errors}, 'decide accepts the move' or diag explain $decision;
    is_deeply outcome($run), { difference_cents => -3000, fee_cents => 1000, charge_cents => 1000, refund_cents => 3000 },
        'a $300 booking moving to $270 owes the $10 fee and is owed $30';

    @refunds = ();
    my $done = through($run);
    ok !$done->{errors}, 'the change completes' or diag explain $done;
    my ($charge) = change_payments($run)->@*;
    is $charge->{amount_cents}, 1000, 'the charge was the fee';
    is scalar @refunds, 1, 'one refund is asked of Stripe' or return;
    is_deeply { $refunds[0]->%{qw( payment_intent amount )} },
        { payment_intent => $checkout->stripe_payment_intent_id, amount => 3000 },
        'of 3000, on the payment the booking was bought with';
    is $refunds[0]{'metadata[entitlement_id]'}, $e->id, 'naming the entitlement it is for';
    is $refunds[0]{_idempotency_key}, 'refund:change:' . $run->id . ':' . $checkout->id, 'under a key for this run';

    my $again = settle( $run->process( $studio, step('complete-change'), {} ) );
    ok !$again->{errors}, 'completing again is not refused' or diag explain $again;
    is scalar @refunds, 1, 'and asks Stripe for no second refund';
};

subtest 'charge_only refunds nothing' => sub {
    my ( undef, $to ) = offered(27000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_only' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );

    my ( $run, $decision ) = decided( $e, $target );
    ok !$decision->{errors}, 'decide accepts the move' or diag explain $decision;
    is_deeply outcome($run), { difference_cents => -3000, fee_cents => 1000, charge_cents => 1000, refund_cents => 0 },
        'a cheaper target owes the fee and nothing comes back';
    @refunds = ();
    my $done = through($run);
    ok !$done->{errors}, 'the change completes' or diag explain $done;
    is_deeply \@refunds, [], 'Stripe is asked for no refund';
};

subtest 'in-studio same-offer changes behave as today' => sub {
    my $class = $studio->insert( 'projects', { name => 'Wheel cpd', slug => 'wheel-cpd' }, { returning => 'id' } )->hash->{id};
    my @occ = map {
        my $room = $studio->insert( 'locations', { time_zone => 'America/New_York', name => "R$_", slug => "r-cpd-$_" },
            { returning => 'id' } )->hash->{id};
        my $event = $studio->insert( 'events', { project_id => $class, location_id => $room, teacher_id => person(),
            time => \"now() + interval '$_ hours'", duration => 90, capacity => 4, status => 'published' },
            { returning => 'id' } )->hash->{id};
        Registry::DAO::Resource->for_occurrence( $studio, $event );
    } 72, 96;
    my $version = Registry::DAO::Offer->create( $studio, { name => 'Wheel class cpd' } )->draft( $studio,
        offer_terms( undef, class_project_id => $class, policies => {
            refund => { kind => 'none' }, change => change('same_offer'), expiry => { kind => 'end_of_occurrence' } } ) )
        ->publish($studio);
    my $e = booking( $version, $occ[0], 2000 );

    my ( $run, $decision ) = decided( $e, $occ[1] );
    ok !$decision->{errors}, 'decide accepts the move' or diag explain $decision;
    is_deeply outcome($run), { difference_cents => 0, fee_cents => 1000, charge_cents => 1000, refund_cents => 0 },
        'the same price owes the fee alone';
    @refunds = ();
    my $done = through($run);
    ok !$done->{errors}, 'the change completes' or diag explain $done;
    is_deeply $e->units( $studio, $occ[1]->id ), [1], 'the entitlement holds the new occurrence\'s seat';
    is $studio->select( 'entitlements', 'count(*)', { offer_version_id => $version->id } )->array->[0], 1,
        'and no second entitlement is made';
    is_deeply \@refunds, [], 'nothing is refunded';
    is $studio->select( 'payments', 'entitlement_id', { id => change_payments($run)->[0]{id} } )->array->[0], $e->id,
        'the fee belongs to the entitlement';
    is $e->paid_cents($studio), 2000, 'which has still paid only its price';
};

subtest 'same_price_only refuses a different price' => sub {
    my ( undef, $to ) = offered(33000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] } ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );

    my ( $run, $decision ) = decided( $e, $target );
    is_deeply $decision->{errors}, ['This booking can move only to the same price'], 'the move is refused, in words';
    ok !$decision->{change_outcome} && !reload($run)->data->{change_outcome}, 'no outcome is recorded';
    my $held = $run->process( $studio, step('hold-target'), {} );
    ok $held->{errors}, 'and hold-target will not hold the place without one';
    is $studio->select( 'holds', 'count(*)', { workflow_run_id => $run->id } )->array->[0], 0, 'no seat is held';

    my ( $sess2, $v2 ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'same_price_only' ) );
    my $e2 = booking( $v2, $sess2 );
    ( undef, $decision ) = decided( $e2, $target );
    ok $decision->{errors}, 'naming same_price_only says the same';
};

subtest 'the refund is limited to this entitlement\'s own share and comes from the latest payments first' => sub {
    my ( undef, $to ) = offered(27000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my $checkout = $e->payment($studio);
    # An earlier change took 4000: a $10 fee and $30 of difference.
    my $later = Registry::DAO::Payment->create( $studio, { user_id => $e->holder_user_id, amount_cents => 4000,
        status => 'completed', stripe_payment_intent_id => "pi_cpd_later_$$",
        entitlement_id => $e->id,
        metadata => { tenant_slug => $SLUG, purpose => 'change', change_fee_cents => 1000 } } );
    $studio->update( 'payments', { entitlement_id => $e->id }, { id => $later->id } );
    is $e->paid_cents($studio), 33000, 'it has paid 33000 for its place';

    my ( $run, $decision ) = decided( $e, $target );
    ok !$decision->{errors}, 'decide accepts the move' or diag explain $decision;
    is_deeply outcome($run), { difference_cents => -6000, fee_cents => 1000, charge_cents => 1000, refund_cents => 6000 },
        'against what was paid so far, not the list price';
    @refunds = ();
    my $done = through($run);
    ok !$done->{errors}, 'the change completes' or diag explain $done;
    is_deeply [ map { [ $_->{payment_intent}, $_->{amount} ] } @refunds ],
        [ [ "pi_cpd_later_$$", 3000 ], [ $checkout->stripe_payment_intent_id, 3000 ] ],
        'the later payment gives back its 3000 of difference, not its fee; the checkout payment the rest';
};

subtest 'a target that went off sale after the hold refunds the charge and keeps the seat' => sub {
    my ( undef, $to ) = offered(33000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my ( $run ) = decided( $e, $target );
    charged( held($run) );
    $studio->query( q{UPDATE events SET status = 'closed' WHERE session_resource_id = ?}, $target->id );
    ok !$target->on_sale($studio), 'the target is no longer on sale';

    @refunds = ();
    my $done = completed($run);
    ok $done->{errors}, 'the change is refused';
    is reread($e)->state, 'active', 'the entitlement is where it was';
    is $studio->select( 'entitlements', 'count(*)', { transferred_from_entitlement_id => $e->id } )->array->[0], 0,
        'and nothing was transferred';
    my ($charge) = change_payments($run)->@*;
    is_deeply [ map { [ $_->{payment_intent}, $_->{amount} ] } @refunds ],
        [ [ 'pi_cpd_' . $charge->{id}, 4000 ] ], 'the whole charge is refunded';
    is $studio->select( 'holds', 'state', { workflow_run_id => $run->id } )->array->[0], 'released', 'the hold is let go';
};

# A charge that is refunded for a change not made is the booking's own payment: what the booking has paid and
# what the studio kept both count it and its refund, or the refund alone is subtracted.
sub usd_tile () { ( map { $_->{cents} } grep { $_->{currency} eq 'USD' } Registry::DAO::AdminDashboard->monthly_revenue($studio)->@* )[0] // 0 }

subtest 'a refused change leaves what the booking has paid unchanged' => sub {
    my ( undef, $to ) = offered(33000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my ($run) = decided( $e, $target );
    charged( held($run) );
    $studio->query( q{UPDATE events SET status = 'closed' WHERE session_resource_id = ?}, $target->id );
    my ( $paid, $tile ) = ( $e->paid_cents($studio), usd_tile() );

    my $done = completed($run);
    ok $done->{errors}, 'the change is refused, the whole charge refunded';
    my ($charge) = change_payments($run)->@*;
    is $charge->{entitlement_id}, $e->id, 'the charge is the booking\'s own payment';
    is reread($e)->paid_cents($studio), $paid, 'what the booking has paid is unchanged';
    is usd_tile(), $tile, 'and the studio kept nothing of the refused charge: its refund cancels it on the tile';
};

subtest 'a change that needs an admin leaves what the booking has paid unchanged' => sub {
    my ( undef, $to ) = offered(33000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my ($run) = decided( $e, $target );
    charged( held($run) );
    $e->end( $studio, 'expired', 'ended before the change completed' );
    my ( $paid, $tile ) = ( $e->paid_cents($studio), usd_tile() );

    @refunds = ();
    completed($run);
    my ($charge) = change_payments($run)->@*;
    is $charge->{entitlement_id}, $e->id, 'the charge is the booking\'s own payment';
    is_deeply [ map { $_->{amount} } @refunds ], [3000], 'the difference is refunded, the fee kept';
    is reread($e)->paid_cents($studio), $paid, 'what the booking has paid is unchanged: the fee is not part of the place';
    is usd_tile(), $tile + 1000, 'and the tile gains the fee the studio kept, not a refund alone';
};

subtest 'a change refund still in flight is not counted as paid' => sub {
    my ( undef, $to ) = offered(33000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my ($run) = decided( $e, $target );
    charged( held($run) );
    $e->end( $studio, 'expired', 'ended before the change completed' );
    my $paid = $e->paid_cents($studio);

    $REFUND_DIES = 1;
    my $done = completed($run);
    $REFUND_DIES = 0;
    ok $done->{retry}, 'Stripe did not answer: the driver is asked to retry';
    my ($charge) = change_payments($run)->@*;
    is reread($e)->paid_cents($studio), $paid, 'the charge is not counted as paid while its refund is unrecorded';
    is scalar( grep { $_->{payment_id} eq $charge->{id} } $e->refund_sources( $studio, $paid + 4000 )->@* ), 0,
        'and is not offered as a source for another refund';

    completed($run);
    my ($linked) = change_payments($run)->@*;
    is $linked->{entitlement_id}, $e->id, 'once the refund is recorded the charge is the booking\'s own payment';
    is reread($e)->paid_cents($studio), $paid, 'and what the booking has paid is still unchanged: the fee is not part of the place';
};

subtest 'a change charge refunded outside Registry is not counted as paid' => sub {
    my ( undef, $to ) = offered(33000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my ($run) = decided( $e, $target );
    charged( held($run) );
    $e->end( $studio, 'expired', 'ended before the change completed' );
    my $paid = $e->paid_cents($studio);

    $REFUND_DIES = 1;
    completed($run);
    $REFUND_DIES = 0;
    my ($charge) = change_payments($run)->@*;
    # An admin refunds the whole charge in Stripe's dashboard; Registry's retry finds nothing left to refund.
    $STRIPE_REFUNDED{ $charge->{stripe_payment_intent_id} } = $charge->{amount_cents};
    @refunds = ();
    completed($run);
    delete $STRIPE_REFUNDED{ $charge->{stripe_payment_intent_id} };
    is scalar @refunds, 0, 'Registry asks Stripe for nothing more';
    ($charge) = change_payments($run)->@*;
    ok !$charge->{entitlement_id}, 'the charge is not the booking\'s own payment';
    is reread($e)->paid_cents($studio), $paid, 'and is not counted as paid';
    is scalar( grep { $_->{payment_id} eq $charge->{id} } $e->refund_sources( $studio, $paid + 4000 )->@* ), 0,
        'nor offered as a source for another refund';
};

subtest 'a target the child already holds refunds the charge' => sub {
    my ( undef, $to ) = offered(33000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my ( $run ) = decided( $e, $target );
    charged( held($run) );
    # The same child books the target some other way while the run waits.
    Registry::DAO::Entitlement->grant( $studio, { holder_user_id => $e->holder_user_id, offer_version_id => $to->id,
        payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z', resource_id => $target->id, units => 1 } );

    @refunds = ();
    my $done = completed($run);
    ok $done->{errors}, 'the change is refused';
    is reread($e)->state, 'active', 'the entitlement is where it was';
    is scalar @refunds, 1, 'and the charge is refunded';
    is $refunds[0]{amount}, 4000, 'in full';
};

subtest 'a transfer keeps the seat count, so a target whose units differ is no target' => sub {
    my $session = make_session($studio);
    my $other   = make_session($studio);
    my $to = session_offer( $studio, $other, price_cents => 30000, units_per_acceptance => 2, per_booking_cap => 1,
        policies => { refund => { kind => 'none' }, change => change('same_offer') } );
    my $v = session_offer( $studio, $session, price_cents => 30000,
        policies => { refund => { kind => 'none' }, change => change( { offer_ids => [ $to->offer_id ] } ) } );
    my $e = booking( $v, $session );
    is_deeply [ map { $_->{resource}->id } $e->change_targets($studio)->@* ], [],
        'a target selling two seats per acceptance is not offered to a booking of one';

    my $cap = session_offer( $studio, scalar make_session($studio), price_cents => 30000, per_booking_cap => 1,
        policies => { refund => { kind => 'none' }, change => change('same_offer') } );
    my $two = session_offer( $studio, scalar make_session($studio), price_cents => 30000, units_per_acceptance => 1,
        per_booking_cap => 2,
        policies => { refund => { kind => 'none' }, change => change( { offer_ids => [ $cap->offer_id ] } ) } );
    my ($two_session) = $two->covered_resources($studio)->@*;
    my $e2 = booking( $two, $two_session, 60000, units => 2 );
    is_deeply [ map { $_->{resource}->id } $e2->change_targets($studio)->@* ], [],
        'nor one whose cap is below the acceptances held';

    my $same = session_offer( $studio, scalar make_session($studio), price_cents => 30000,
        policies => { refund => { kind => 'none' }, change => change('same_offer') } );
    my $fits = session_offer( $studio, scalar make_session($studio), price_cents => 30000,
        policies => { refund => { kind => 'none' }, change => change( { offer_ids => [ $same->offer_id ] } ) } );
    my ($fits_session) = $fits->covered_resources($studio)->@*;
    my $e3 = booking( $fits, $fits_session );
    is scalar $e3->change_targets($studio)->@*, 1, 'a target of the same units is offered';
};

# The step that applies stored Stripe events, in a workflow of its own.
my $apply_flow = Registry::DAO::Workflow->create( $studio, {
    name => 'Apply Stripe refund (change test)', slug => 'apply-refund-change-test',
    description => 'drives ApplyStripeRefund', first_step => 'apply' } );
own_run_right( $studio, $apply_flow );
Registry::DAO::WorkflowStep->create( $studio, {
    workflow_id => $apply_flow->id, slug => 'apply', description => 'Apply a stored refund',
    class => 'Registry::DAO::WorkflowSteps::ApplyStripeRefund' } );
my $apply_step = Registry::DAO::WorkflowStep->find( $studio, { workflow_id => $apply_flow->id, slug => 'apply' } );
my ($tenant_id) = $studio->query( 'SELECT id FROM registry.tenants WHERE slug = ?', $SLUG )->array->@*;

# Stripe reports the refund Registry asked for in $ask (one of @refunds), as its event carries it.
sub reported ( $ask, $status = 'succeeded', $type = 'refund.created' ) {
    my $event = 'evt_cpd_' . ++$made;
    $studio->insert( 'registry.webhook_events', {
        stripe_event_id => $event, event_type => $type, account => $ACCOUNT, tenant_id => $tenant_id,
        payload => { -json => { type => $type, account => $ACCOUNT, data => { object => {
            id => $ask->{_refund_id}, object => 'refund', amount => $ask->{amount}, status => $status,
            payment_intent => $ask->{payment_intent},
            metadata => { map { /\Ametadata\[(.+)\]\z/ ? ( $1 => $ask->{$_} ) : () } keys %$ask } } } } },
    } );
    my $run = $apply_flow->new_run($studio);
    $run->update_data( $studio, { stripe_event_id => $event } );
    settle( $run->process( $studio, $apply_step, {} ) );
}

sub refunded_on ( $e, $payment ) { Registry::DAO::Payment->refunded_on_payment( $studio, $e->id, $payment->id ) }

# An entitlement paid 30000 at checkout, and an earlier change's payment of 4000 ($10 fee, $30 difference).
sub with_earlier_change () {
    my ( undef, $to ) = offered(27000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my $later = Registry::DAO::Payment->create( $studio, { user_id => $e->holder_user_id, amount_cents => 4000,
        status => 'completed', stripe_payment_intent_id => "pi_cpd_later_" . ++$made . "_$$",
        metadata => { tenant_slug => $SLUG, purpose => 'change', change_fee_cents => 1000 } } );
    Registry::DAO::Payment->attach_to_entitlement( $studio, $later->id, $e->id );
    return ( $e, $target, $later );
}

subtest 'a refund of a change payment is recorded against the entitlement it paid for' => sub {
    my ( $e, $target, $later ) = with_earlier_change();
    my ($run) = decided( $e, $target );
    @refunds = ();
    my $done = through($run);
    ok !$done->{errors}, 'the change completes' or diag explain $done;
    my ($ask) = grep { $_->{payment_intent} eq $later->stripe_payment_intent_id } @refunds;
    ok $ask, 'the later payment is asked for a refund' or return;
    is $ask->{'metadata[payment_id]'}, $later->id, 'which names the payment, as a refund policy refund does';
    my $new = Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $e->id } );
    is $new->paid_cents($studio), 27000, 'Stripe confirmed the refunds, so it has paid the new price already';
    reported($_) for @refunds;
    is refunded_on( $e, $later ), 3000, 'Stripe\'s report is recorded against the entitlement, on that payment';
    is $new->paid_cents($studio), 27000, 'and Stripe\'s later report of them counts nothing twice';
};

subtest 'a refund of a shared cart payment lands on the child that changed' => sub {
    my ( undef, $to ) = offered(27000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my ( $mum, $a_kid, $b_kid ) = ( person(), person(), person() );
    my $cart = Registry::DAO::Payment->create( $studio, { user_id => $mum, amount_cents => 60000, status => 'completed',
        stripe_payment_intent_id => "pi_cpd_cart_$$", metadata => { tenant_slug => $SLUG } } );
    my @kids = map { Registry::DAO::Entitlement->grant( $studio, { holder_user_id => $_, payer_user_id => $mum,
        offer_version_id => $v->id, payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z',
        resource_id => $session->id, units => 1, payment_id => $cart->id, payment_share_cents => 30000 } ) } $a_kid, $b_kid;
    my ($run) = decided( $kids[0], $target );
    $run->update_data( $studio, { user => { id => $mum } } );
    @refunds = ();
    my $done = through($run);
    ok !$done->{errors}, 'the change completes' or diag explain $done;
    is scalar @refunds, 1, 'one refund is asked of the cart payment' or return;
    reported( $refunds[0] );
    is refunded_on( $kids[0], $cart ), 3000, 'it is recorded against the child who changed';
    is refunded_on( $kids[1], $cart ), 0, 'and not against the sibling';
    is reread( $kids[1] )->paid_cents($studio), 30000, 'whose place is still paid in full';
};

subtest 'a drop refunds what was paid for the place, not the change fee' => sub {
    my ( $e ) = with_earlier_change();
    my $requests = Registry::DAO::WorkflowSteps::ApplyRefundPolicy->request( $studio, $e );
    is_deeply [ map { $_->{amount_cents} } @$requests ], [ 30000, 3000 ],
        'the checkout share and the change payment less its fee';
};

subtest 'a payment owing a capacity refund is not asked for more than it has left' => sub {
    my ( $e, $target, $later ) = with_earlier_change();
    $studio->query( 'UPDATE payments SET refund_owed_cents = 500 WHERE id = ?', $later->id );
    is_deeply [ map { [ $_->{payment_id} eq $later->id ? 'later' : 'checkout', $_->{cents} ] } $e->refund_sources( $studio, 6000 )->@* ],
        [ [ later => 2500 ], [ checkout => 3500 ] ], 'it gives 2500, what is not owed already, and the rest comes from the checkout';
    my ($run) = decided( $e, $target );
    @refunds = ();
    my $done = through($run);
    ok !$done->{errors}, 'the change still completes' or diag explain $done;
};

subtest 'a refund is cut to what Stripe still holds, and the admins are told' => sub {
    my ( undef, $to ) = offered(27000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my $checkout = $e->payment($studio);
    $STRIPE_REFUNDED{ $checkout->stripe_payment_intent_id } = 29000;
    my ($run) = decided( $e, $target );
    @refunds = ();
    my $done = through($run);
    delete $STRIPE_REFUNDED{ $checkout->stripe_payment_intent_id };
    ok !$done->{errors}, 'the change completes' or diag explain $done;
    is_deeply [ map { $_->{amount} } @refunds ], [1000], 'Stripe has 1000 of the charge left, so 1000 is asked';
    ok scalar( grep { $_->{subject} // '' eq 'Stripe and Registry disagree on a refund' } $studio->select( 'notifications', '*' )->hashes->each ),
        'and the admins are told the two differ';
};

subtest 'two quick changes refund what is owed once, before Stripe reports either' => sub {
    my ( undef, $t3 ) = offered(24000);
    my ( undef, $t2 ) = offered( 27000, change( { offer_ids => [ $t3->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ( $s1, $t1 ) = offered( 30000, change( { offer_ids => [ $t2->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($r2) = $t2->covered_resources($studio)->@*;
    my ($r3) = $t3->covered_resources($studio)->@*;
    my $e = booking( $t1, $s1 );

    @refunds = ();
    my ($run1) = decided( $e, $r2 );
    ok !through($run1)->{errors}, 'the first change, to $270, completes';
    is_deeply [ map { $_->{amount} } @refunds ], [3000], 'and refunds $30';
    my $second = Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $e->id } );
    is $second->paid_cents($studio), 27000, 'Stripe has confirmed it, so what was paid is already $270';

    my ($run2) = decided( $second, $r3 );
    ok !through($run2)->{errors}, 'the second change, to $240, completes before any webhook';
    is_deeply [ map { $_->{amount} } @refunds ], [ 3000, 3000 ], 'and refunds the $30 more that is owed, not $60';

    reported($_) for @refunds;
    my $third = Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $second->id } );
    is $third->paid_cents($studio), 24000, 'the webhooks arriving later change nothing';
    is $studio->query( q{SELECT coalesce(sum(amount_cents), 0) FROM entitlement_refunds WHERE entitlement_id = ANY(?)},
        [ map { $_->id } $e, $second, $third ] )->array->[0], 6000, 'each refund is recorded once';
};

subtest 'a refund that arrives between decide and complete lowers what the change refunds' => sub {
    my ( undef, $to ) = offered(27000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my ($run) = decided( $e, $target );
    is outcome($run)->{refund_cents}, 3000, 'decide owes $30 back';
    $run = charged( held($run) );
    $e->record_refund( $studio, { amount_cents => 2000, stripe_refund_id => "re_goodwill_$$", payment_id => $e->payment_id } );
    @refunds = ();
    ok !completed($run)->{errors}, 'the change completes';
    is_deeply [ map { $_->{amount} } @refunds ], [1000], 'with $20 already given back, only the $10 still owed is refunded';
};

subtest 'a goodwill refund does not block or recharge a reschedule under the same version' => sub {
    my $class = $studio->insert( 'projects', { name => 'Wheel gw', slug => 'wheel-gw' }, { returning => 'id' } )->hash->{id};
    my @occ = map {
        my $room = $studio->insert( 'locations', { time_zone => 'America/New_York', name => "GW$_", slug => "gw-$_" },
            { returning => 'id' } )->hash->{id};
        my $event = $studio->insert( 'events', { project_id => $class, location_id => $room, teacher_id => person(),
            time => \"now() + interval '$_ hours'", duration => 90, capacity => 4, status => 'published' },
            { returning => 'id' } )->hash->{id};
        Registry::DAO::Resource->for_occurrence( $studio, $event );
    } 72, 96;
    my $version = Registry::DAO::Offer->create( $studio, { name => 'Wheel class gw' } )->draft( $studio,
        offer_terms( undef, class_project_id => $class, policies => {
            refund => { kind => 'none' }, change => change('same_offer', price_difference => 'charge_and_refund'),
            expiry => { kind => 'end_of_occurrence' } } ) )->publish($studio);
    my $e = booking( $version, $occ[0], 2000 );
    $e->record_refund( $studio, { amount_cents => 500, stripe_refund_id => "re_gw_$$", payment_id => $e->payment_id } );
    my ( $run, $decision ) = decided( $e, $occ[1] );
    ok !$decision->{errors}, 'the move is not refused for the $5 given back' or diag explain $decision;
    is_deeply outcome($run), { difference_cents => 0, fee_cents => 1000, charge_cents => 1000, refund_cents => 0 },
        'and owes the fee alone: no recharge of the $5, no refund';
};

subtest 'a move is priced by the version it will be stamped with' => sub {
    my ( $sa, $sb ) = map { scalar make_session($studio) } 1, 2;
    my $offer = Registry::DAO::Offer->create( $studio, { name => 'Two sessions' } );
    my $policies = { refund => { kind => 'none' }, change => change('same_offer', price_difference => 'charge_and_refund') };
    my $v1 = $offer->draft( $studio, offer_terms( undef, resource_ids => [ $sa->id, $sb->id ], price_cents => 30000, policies => $policies ) )->publish($studio);
    my $e  = booking( $v1, $sa, 30000 );
    my $v2 = $offer->draft( $studio, offer_terms( undef, resource_ids => [ $sa->id, $sb->id ], price_cents => 20000, policies => $policies ) )->publish($studio);
    my $outcome = Registry::DAO::WorkflowSteps::DecideChange->outcome( $studio, $e, $v2, $sb->id );
    is $outcome->{difference_cents}, 0, 'its own version buys the place, so it stays $300 and the cheaper new version is not the price';
    is $outcome->{offer_version_id}, $v1->id, 'and the outcome names the version it keeps';
};

# A dearer change ($300 to $330, fee $10) held and paid: 4000 charged.
sub paid_dearer () {
    my ( undef, $to ) = offered(33000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my ($run) = decided( $e, $target );
    return ( $e, $to, $target, charged( held($run) ) );
}

sub admin_alerts ($like) {
    return scalar grep { ( $_->{subject} // '' ) =~ $like || ( $_->{message} // '' ) =~ $like }
        $studio->select( 'notifications', '*' )->hashes->each;
}

subtest 'a paid change that cannot be made refunds the difference and keeps only the fee' => sub {
    for my $case ( [ ended => sub ( $e, $to, $target, $run ) { $e->end( $studio, 'expired', 'test' ) } ],
                   [ full  => sub ( $e, $to, $target, $run ) {
                       $studio->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE workflow_run_id = ?}, $run->id );
                       Registry::DAO::Entitlement->grant( $studio, { holder_user_id => person(), offer_version_id => $to->id,
                           payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z', resource_id => $target->id,
                           units => $target->free_units($studio) } );
                   } ] ) {
        my ( $name, $spoil ) = @$case;
        my ( $e, $to, $target, $run ) = paid_dearer();
        $spoil->( $e, $to, $target, $run );
        @refunds = ();
        my $done = completed($run);
        ok $done->{errors}, "$name: the person is told the booking has not moved";
        is_deeply [ map { $_->{amount} } @refunds ], [3000], "$name: the \$30 difference is refunded";
        my ($charge) = change_payments($run)->@*;
        is $refunds[0]{payment_intent}, $charge->{stripe_payment_intent_id}, "$name: from the change payment";
        is reload($run)->data->{change_needs_admin}{payment_id}, $charge->{id}, "$name: the run is marked for an admin";
        ok admin_alerts(qr/difference.*refund|fee.*kept/i), "$name: and the alert says the difference is refunded and the fee kept";
        my $again = completed($run);
        is scalar @refunds, 1, "$name: asking again refunds nothing more";
    }
};

subtest 'a change whose refund cannot be covered is refused before anything is charged' => sub {
    my ( undef, $to ) = offered(27000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    $studio->query( 'UPDATE payments SET refund_owed_cents = 29000 WHERE id = ?', $e->payment_id );
    my ( $run, $decision ) = decided( $e, $target );
    is_deeply $decision->{errors}, ['This booking cannot move to a cheaper price: what it paid cannot be refunded the difference. Ask the tenant.'],
        'decide refuses, in words';
    ok !reload($run)->data->{change_outcome}, 'and records no outcome';
    $run->update_data( $studio, { change_outcome => { target_occurrence_id => $target->id } } );
    is_deeply $run->process( $studio, step('hold-target'), {} )->{errors}, $decision->{errors}, 'hold-target refuses as well, for the same reason';
    is $studio->select( 'holds', 'count(*)', { workflow_run_id => $run->id } )->array->[0], 0, 'no seat is held';

    my ( $s2, $v2 ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_only' ) );
    my $e2 = booking( $v2, $s2 );
    $studio->query( 'UPDATE payments SET refund_owed_cents = 29000 WHERE id = ?', $e2->payment_id );
    my ( undef, $ok ) = decided( $e2, $target );
    ok !$ok->{errors}, 'charge_only owes no refund, so it is not refused';
};

subtest 'the place held must be the place that was priced' => sub {
    my ( undef, $to ) = offered(27000);
    my ( $session, $v ) = offered( 30000, change( { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ($target) = $to->covered_resources($studio)->@*;
    my $e = booking( $v, $session );
    my ($run) = decided( $e, $target );
    $run = charged( held($run) );
    my $outcome = $run->data->{change_outcome};
    $run->update_data( $studio, { change_outcome => { %$outcome, target_occurrence_id => $session->id } } );
    @refunds = ();
    my $done = completed($run);
    is_deeply $done->{errors}, ['The place held is not the one that was priced'], 'completing is refused';
    is reread($e)->state, 'active', 'and nothing moved';
    is_deeply \@refunds, [], 'nor was anything refunded';
};

# A chain of offers $300 to $270 to $240, each listing the next, all charge_and_refund; returns the first
# offer's session and version and the two destinations' resources.
sub descending () {
    my ( undef, $t3 ) = offered(24000);
    my ( undef, $t2 ) = offered( 27000, change( { offer_ids => [ $t3->offer_id ] }, price_difference => 'charge_and_refund' ) );
    my ( $s1, $t1 ) = offered( 30000, change( { offer_ids => [ $t2->offer_id ] }, price_difference => 'charge_and_refund' ) );
    return ( $s1, $t1, $t2->covered_resources($studio)->[0], $t3->covered_resources($studio)->[0] );
}

subtest 'a refund Stripe has not settled counts at once, so a quick second change does not refund it twice' => sub {
    my ( $s1, $t1, $r2, $r3 ) = descending();
    my $e = booking( $t1, $s1 );
    $REFUND_STATUS = 'pending';
    @refunds = ();
    my ($run1) = decided( $e, $r2 );
    ok !through($run1)->{errors}, 'the first change, to $270, completes with its refund pending';
    my $second = Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $e->id } );
    is $second->paid_cents($studio), 27000, 'the pending $30 already counts as given back';
    my ($run2) = decided( $second, $r3 );
    ok !through($run2)->{errors}, 'the second change, to $240, completes before Stripe settles the first';
    is_deeply [ map { $_->{amount} } @refunds ], [ 3000, 3000 ], 'and asks for the $30 more that is owed, not $60';
    reported( $_, 'succeeded', 'refund.updated' ) for @refunds;
    my $third = Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $second->id } );
    is $third->paid_cents($studio), 24000, 'Stripe settling them adds nothing twice';
    $REFUND_STATUS = 'succeeded';
};

subtest 'a pending refund that fails is taken back off what was paid' => sub {
    my ( $s1, $t1, $r2 ) = descending();
    my $e = booking( $t1, $s1 );
    $REFUND_STATUS = 'pending';
    @refunds = ();
    ok !through( ( decided( $e, $r2 ) )[0] )->{errors}, 'the change completes with its refund pending';
    my $new = Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $e->id } );
    is $new->paid_cents($studio), 27000, 'the pending refund counts';
    my $payment = $e->payment($studio);
    my $failed  = { id => $refunds[0]{_refund_id}, status => 'failed', amount => 3000, failure_reason => 'declined' };
    $payment = Registry::DAO::Payment->find( $studio, { id => $payment->id } );
    is $payment->settle_pending_refund( $studio, $failed ), 'failed', 'Stripe says it failed';
    is $new->paid_cents($studio), 30000, 'so it is not counted, and the $30 is owed again';
    $REFUND_STATUS = 'succeeded';
};

subtest 'a refund recorded as succeeded that Stripe reports failed is taken back' => sub {
    my ( $s1, $t1, $r2 ) = descending();
    my $e = booking( $t1, $s1 );
    @refunds = ();
    ok !through( ( decided( $e, $r2 ) )[0] )->{errors}, 'the change completes';
    my $new = Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $e->id } );
    is $new->paid_cents($studio), 27000, 'the refund counts';
    reported( $refunds[0], 'failed', 'refund.failed' );
    is $new->paid_cents($studio), 30000, 'refund.failed takes it back';
    ok admin_alerts(qr/refund .*failed/i), 'and the admins are told';
};

done_testing;
