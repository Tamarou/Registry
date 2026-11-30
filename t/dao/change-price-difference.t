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
use Test::Registry::Change qw( paid_for );
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::Async qw( settle );

use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::Offer;
use Registry::DAO::Payment;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowSteps::ChooseChangeTarget;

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
{
    no warnings 'redefine';
    *Registry::Service::Stripe::create_refund_async = sub ( $s, $p ) {
        push @refunds, $p;
        Mojo::Promise->resolve( {
            id => 're_cpd_' . @refunds, object => 'refund', amount => $p->{amount}, currency => 'usd',
            payment_intent => $p->{payment_intent}, reason => $p->{reason}, status => 'succeeded',
            metadata => { map { /\Ametadata\[(.+)\]\z/ ? ( $1 => $p->{$_} ) : () } keys %$p },
        } );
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

done_testing;
