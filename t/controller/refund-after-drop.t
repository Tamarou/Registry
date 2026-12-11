#!/usr/bin/env perl
# ABOUTME: What happens to an instalment entitlement's money around a drop that refunds it: a charge in flight, an open invoice.
# ABOUTME: Signed Connect events and the cancel job against real Postgres; Registry::Service::Stripe's calls are swapped in place.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is ok like is_deeply subtest diag explain )];
use Test::Registry::Fork qw( forget_inherited_handles reap );
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Helpers qw( own_run_right );
use Test::Registry::Mojo;
use Test::Registry::Offers qw( instalment_plan );
use Test::Registry::PricingProbe ();
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::StripeWebhook;
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::Async qw( promised );
use Registry::DAO::Entitlement;
use Registry::DAO::Payment;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowSteps::ApplyRefundPolicy;
use Registry::Job::InstalmentSchedule;
use Registry::Service::Stripe;
use Mojo::IOLoop;
use Mojo::Promise;

local $ENV{STRIPE_WEBHOOK_SECRET}         = 'whsec_local_platform_drop';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_local_connect_drop';

my $t_db = Test::Registry::DB->new;
my $dao  = $t_db->db;
$ENV{DB_URL} = $t_db->uri;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );

my $slug  = "drop_$$";
my $admin = $dao->create( User => { username => "drop_admin_$$", user_type => 'admin' } );
Registry::DAO::Tenant->provision( $dao->db, {
    name => "Drop $$", slug => $slug, users => [$admin], stripe_connect_account_id => "acct_drop_$$",
} );
Test::Registry::PricingProbe::give_tenant_terms( $dao->db, $slug, { rate => '0.025', name => 'Solo' } );
my $tdao    = $dao->connect_schema($slug);
my $db      = $tdao->db;
my $account = "acct_drop_$$";
my $step    = 'Registry::DAO::WorkflowSteps::ApplyRefundPolicy';

my %SUBSCRIPTIONS;
no warnings 'redefine';
local *Registry::Service::Stripe::retrieve_subscription_async = sub ( $s, $id, $params = {} ) {
    my $sub = $SUBSCRIPTIONS{$id} or return Mojo::Promise->reject("No such subscription: '$id'");
    return Mojo::Promise->resolve($sub);
};
use warnings 'redefine';

my $n = 0;

# One child's checkout, its parts two and three owed on a schedule of its own.
sub setup (%o) {
    my $i      = ++$n;
    my $parent = $tdao->create( User => { username => "drop_parent_${i}_$$", user_type => 'parent' } );
    my $c      = instalment_checkout( $db, parent => $parent->id, slug => $slug,
        refund => { kind => 'full_until_cutoff', cutoff_at => '2099-01-01T00:00:00Z' }, %o );
    my ( $sched, $sub ) = ( "sub_sched_drop_$i", "sub_drop_$i" );
    $SUBSCRIPTIONS{$sub} = { id => $sub, schedule => { id => $sched, metadata => {} } };
    my @rows = map {
        $db->insert( 'payments', {
            user_id => $parent->id, amount_cents => 3333, currency => 'USD', status => 'pending',
            instalment_seq => $_, instalment_count => 3, due_date => sprintf( '2026-%02d-01', 5 + $_ ),
            stripe_schedule_id => $sched, entitlement_id => $c->{entitlement}->id,
            metadata => { -json => { instalment_of => $c->{payment}->id, stripe_account_id => $account } },
        }, { returning => 'id' } )->hash->{id}
    } 2 .. 3;
    return { %$c, sub => $sub, sched => $sched, rows => \@rows, eid => $c->{entitlement}->id, parent => $parent };
}

sub invoice ( $s, $i, %more ) {
    return { id => "in_drop_$s->{eid}_$i", object => 'invoice', subscription => $s->{sub},
        payment_intent => "pi_drop_$s->{eid}_$i", billing_reason => 'subscription_cycle',
        amount_due => 3333, amount_paid => 0, status => 'open', attempt_count => 1, next_payment_attempt => undef, %more };
}

sub deliver ( $type, $invoice ) {
    Test::Registry::StripeWebhook::post_connect( $t, { type => $type, account => $account, data => { object => $invoice } } )->status_is(200);
    $t->app->minion->perform_jobs_in_foreground;    # the refund the handler queued, in this process so the Stripe swaps are seen
}

# The drop as ApplyRefundPolicy->process makes it, short of the Stripe calls.
sub dropped ($s) {
    $step->request( $db, $s->{entitlement} );
    $step->stop_instalments( $db, $s->{entitlement} );
}

sub with_stripe ($code) {
    my %seen;
    no warnings 'redefine';
    local *Registry::Service::Stripe::create_refund_async = sub ( $self, $params ) {
        push @{ $seen{refunds} }, {%$params};
        return Mojo::Promise->resolve( { id => 're_drop_' . @{ $seen{refunds} }, object => 'refund', amount => $params->{amount},
            currency => 'usd', payment_intent => $params->{payment_intent}, status => 'succeeded' } );
    };
    local *Registry::Service::Stripe::retrieve_payment_intent_async = sub ( $self, $pi, $p = {} ) {
        Mojo::Promise->resolve( { id => $pi, object => 'payment_intent', latest_charge => { id => "ch_$pi", object => 'charge', amount => 3333, amount_refunded => 0 } } );
    };
    local *Registry::Service::Stripe::retrieve_subscription_schedule_async = promised sub ( $s, $id ) { { id => $id, status => 'active' } };
    local *Registry::Service::Stripe::cancel_subscription_schedule_async   = promised sub ( $s, $id, $p = {} ) { { id => $id, status => 'canceled' } };
    local *Registry::Service::Stripe::retrieve_invoice_async = promised sub ( $s, $inv ) { { id => $inv, object => 'invoice', status => $seen{voided}{$inv} ? 'void' : 'open' } };
    local *Registry::Service::Stripe::void_invoice_async = promised sub ( $s, $inv, $p = {} ) { $seen{voided}{$inv} = 1; { id => $inv, object => 'invoice', status => 'void' } };
    $code->();
    return \%seen;
}

sub admin_alerts () { $db->select( 'notifications', 'count(*)', { user_id => $admin->id } )->array->[0] }

subtest 'the drop records the schedule cancelled before the job runs' => sub {
    my $s = setup();
    ok !Registry::DAO::Payment->schedule_cancelled( $db, $s->{payment}->id, $s->{eid} ), 'not cancelled before the drop';
    dropped($s);
    ok Registry::DAO::Payment->schedule_cancelled( $db, $s->{payment}->id, $s->{eid} ), 'recorded cancelled at once, without the job';
};

subtest 'an instalment paid after the drop is refunded' => sub {
    my $s = setup();
    dropped($s);
    my $alerts = admin_alerts();
    my $seen = with_stripe( sub { deliver( 'invoice.paid', invoice( $s, 2, status => 'paid', amount_paid => 3333 ) ) } );
    my ($row) = @{ $s->{rows} };
    is scalar @{ $seen->{refunds} // [] }, 1, 'Stripe is asked for one refund';
    is $seen->{refunds}[0]{amount}, 3333, 'of what the instalment took';
    is $seen->{refunds}[0]{_idempotency_key}, "refund:entitlement:$s->{eid}:$row:0:0", 'under the key a re-drop would use';
    is $seen->{refunds}[0]{payment_intent}, "pi_drop_$s->{eid}_2", 'against that instalment charge';
    ok admin_alerts() > $alerts, 'and the admins are told';

    my $again = with_stripe( sub { deliver( 'invoice.paid', invoice( $s, 2, status => 'paid', amount_paid => 3333 ) ) } );
    is scalar @{ $again->{refunds} // [] }, 0, 'a redelivery refunds nothing more';
};

subtest 'an instalment paid by a family that did not drop is not refunded' => sub {
    my $s = setup();
    my $seen = with_stripe( sub { deliver( 'invoice.paid', invoice( $s, 2, status => 'paid', amount_paid => 3333 ) ) } );
    is scalar @{ $seen->{refunds} // [] }, 0, 'no refund';
};

subtest 'the cancel after a drop voids the open invoices bound to the entitlement' => sub {
    my $s = setup();
    $db->query( q{UPDATE payments SET metadata = metadata || '{"stripe_invoice_id":"in_open_drop"}' WHERE id = ?}, $s->{rows}[0] );
    dropped($s);
    my $seen = with_stripe( sub {
        Registry::Job::InstalmentSchedule->new->act_on( $db, $s->{entitlement}, 'cancel_instalment_schedule' ) } );
    is_deeply [ sort keys %{ $seen->{voided} // {} } ], ['in_open_drop'], 'the open invoice is voided';
};

# --- A place that was transferred by a change, then dropped ---------------

my $change = Registry::DAO::Workflow->create( $db,
    { slug => 'refund-after-drop-change', name => 'Change under test', description => 'change steps under test' } );
own_run_right( $db, $change );
$change->add_step( $db, { slug => $_->[0], class => $_->[1] } ) for
    [ 'choose-target'      => 'Registry::DAO::WorkflowSteps::ChooseChangeTarget' ],
    [ 'choose-destination' => 'Registry::DAO::WorkflowSteps::ChooseChangeDestination' ],
    [ 'decide'             => 'Registry::DAO::WorkflowSteps::DecideChange' ],
    [ 'hold-target'        => 'Registry::DAO::WorkflowSteps::HoldChangeTarget' ],
    [ 'complete-change'    => 'Registry::DAO::WorkflowSteps::CompleteChange' ];

# A change of $e to session $target, by the real change workflow.
sub change_to ( $e, $target ) {
    my $run = $change->new_run($db);
    $run->update_data( $db, { user => { id => $e->payer_user_id // $e->holder_user_id } } );
    for my $pair ( [ 'choose-target', { entitlement_id => $e->id } ],
        [ 'choose-destination', { target_occurrence_id => $target->id } ], [ 'decide', {} ], [ 'hold-target', {} ], [ 'complete-change', {} ] ) {
        my $result = $run->process( $db, $change->get_step( $db, { slug => $pair->[0] } ), $pair->[1] );
        die join ' ', @{ $result->{errors} } if $result->{errors};
    }
}

# An instalment place on one offer whose first part was paid at checkout and
# whose parts two and three wait on a schedule, then changed to another
# offer: the old one ended transferred and the pending parts follow the new.
sub transferred () {
    my $i      = ++$n;
    my $plans  = [ instalment_plan( id => 'parts' ) ];
    my $policy = sub ($change) { { refund => { kind => 'full_until_cutoff', cutoff_at => '2099-01-01T00:00:00Z' },
        missed_payment => { kind => 'end' }, change => $change } };
    my $target = make_session($db);
    my $to     = session_offer( $db, $target, price_cents => 33000, payment_plans => $plans,
        policies => $policy->( { kind => 'window', window_hours => 48, fee_cents => 0, targets => 'same_offer' } ) );
    my $session = make_session($db);
    my $from    = session_offer( $db, $session, price_cents => 33000, payment_plans => $plans,
        policies => $policy->( { kind => 'window', window_hours => 48, fee_cents => 0, targets => { offer_ids => [ $to->offer_id ] } } ) );
    my $parent = $tdao->create( User => { username => "drop_xfer_${i}_$$", user_type => 'parent' } );
    my $cart   = Registry::DAO::Payment->create( $db, { user_id => $parent->id, amount_cents => 11000, status => 'completed',
        stripe_payment_intent_id => "pi_xfer_cart_$i", metadata => { tenant_slug => $slug } } );
    my $old = Registry::DAO::Entitlement->grant( $db, { holder_user_id => $parent->id,
        offer_version_id => $from->id, payment_plan_id => 'parts', starts_at => '2020-01-01T00:00:00Z',
        resource_id => $session->id, units => 1, terms_version => '2026-11-01',
        payment_id => $cart->id, payment_share_cents => 11000 } );
    my ( $sched, $sub ) = ( "sub_sched_xfer_$i", "sub_xfer_$i" );
    $SUBSCRIPTIONS{$sub} = { id => $sub, schedule => { id => $sched, metadata => {} } };
    my @rows = map {
        $db->insert( 'payments', {
            user_id => $parent->id, amount_cents => 11000, currency => 'USD', status => 'pending',
            instalment_seq => $_, instalment_count => 3, due_date => sprintf( '2026-%02d-01', 5 + $_ ),
            stripe_schedule_id => $sched, entitlement_id => $old->id,
            metadata => { -json => { instalment_of => $cart->id, stripe_account_id => $account } },
        }, { returning => 'id' } )->hash->{id}
    } 2 .. 3;
    change_to( $old, $target );
    my $new = Registry::DAO::Entitlement->find( $db, { transferred_from_entitlement_id => $old->id } ) or die 'no transfer';
    return { old => $old, eid => $new->id, entitlement => $new, payment => $cart, rows => \@rows, sub => $sub, sched => $sched };
}

subtest 'a transferred place that is dropped is refunded for an instalment paid after' => sub {
    my $s = transferred();
    ok !$s->{entitlement}->payment_id, 'the new place has no payment of its own';
    dropped($s);
    ok Registry::DAO::Payment->schedule_cancelled( $db, $s->{payment}->id, $s->{old}->id ), 'the old place records the schedule cancelled';
    is $db->select( 'notifications', 'count(*)', { subject => 'Instalments were not cancelled' } )->array->[0], 0, 'nothing failed to queue';
    my $alerts = admin_alerts();
    my $seen = with_stripe( sub { deliver( 'invoice.paid', invoice( $s, 2, status => 'paid', amount_paid => 11000 ) ) } );
    is scalar @{ $seen->{refunds} // [] }, 1, 'Stripe is asked for a refund of it';
    is $seen->{refunds}[0]{_idempotency_key}, "refund:entitlement:$s->{eid}:$s->{rows}[0]:0:0", 'under the key a re-drop would use';
    ok admin_alerts() > $alerts, 'and the admins are told';
};

subtest 'the cancel for a transferred place cancels the schedule and voids the invoices it bound' => sub {
    my $s = transferred();
    $db->query( q{UPDATE payments SET metadata = metadata || '{"stripe_invoice_id":"in_open_xfer"}' WHERE id = ?}, $s->{rows}[0] );
    dropped($s);
    my %cancelled;
    my $seen = with_stripe( sub {
        no warnings 'redefine';
        local *Registry::Service::Stripe::cancel_subscription_schedule_async = promised sub ( $c, $id, $p = {} ) { $cancelled{$id}++; { id => $id, status => 'canceled' } };
        Registry::Job::InstalmentSchedule->new->act_on( $db, $s->{old}, 'cancel_instalment_schedule' ) } );
    is_deeply [ keys %cancelled ], [ $s->{sched} ], 'the schedule the old place made is cancelled at Stripe';
    is_deeply [ sort keys %{ $seen->{voided} // {} } ], ['in_open_xfer'], 'and the open invoice bound to the new place is voided';
};

subtest 'the refund of an instalment paid after a drop is a queued job' => sub {
    my $s = setup();
    dropped($s);
    my $row = $s->{rows}[0];
    my $jobs = sub ( @states ) { $t->app->minion->jobs( { tasks => ['refund_paid_after_drop'], notes => [$row], states => \@states } )->total };
    my $seen = with_stripe( sub {
        Test::Registry::StripeWebhook::post_connect( $t, { type => 'invoice.paid', account => $account,
            data => { object => invoice( $s, 2, status => 'paid', amount_paid => 3333 ) } } )->status_is(200) } );
    is $jobs->('inactive'), 1, 'the answer to Stripe leaves a job waiting, which a restart does not lose';
    is scalar @{ $seen->{refunds} // [] }, 0, 'and nothing has been sent yet';
    $seen = with_stripe( sub { $t->app->minion->perform_jobs_in_foreground } );
    is scalar @{ $seen->{refunds} // [] }, 1, 'the job sends the refund';
    is $jobs->('finished'), 1, 'and finishes';
};

subtest 'a retried job finds its instalment awaiting a pending refund and finishes' => sub {
    my $s = setup();
    dropped($s);
    my $row = $s->{rows}[0];
    $db->query( q{UPDATE payments SET status = 'refund_pending', stripe_payment_intent_id = ? WHERE id = ?}, "pi_held_$s->{eid}", $row );
    my $id = $t->app->minion->enqueue( refund_paid_after_drop => [ $row, $slug ], { attempts => 3 } );
    with_stripe( sub { $t->app->minion->perform_jobs_in_foreground( { id => $id } ) } );
    is $t->app->minion->job($id)->info->{state}, 'finished', 'a payment a pending refund is held on is recorded as paid';
};

subtest 'a refund the job cannot make on its last attempt tells the admins' => sub {
    my $s = setup();
    dropped($s);
    my $row = $s->{rows}[0];
    $db->query( q{UPDATE payments SET status = 'completed', stripe_payment_intent_id = ? WHERE id = ?}, "pi_late_$s->{eid}", $row );
    my $alerts = admin_alerts();
    $t->app->minion->enqueue( refund_paid_after_drop => [ $row, $slug ], { attempts => 1 } );
    with_stripe( sub {
        no warnings 'redefine';
        local *Registry::Service::Stripe::create_refund_async = sub { Mojo::Promise->reject('Stripe is down') };
        $t->app->minion->perform_jobs_in_foreground;
    } );
    ok admin_alerts() > $alerts, 'the admins are told to refund it by hand';
};
