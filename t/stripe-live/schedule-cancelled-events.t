#!/usr/bin/env perl
# ABOUTME: Stripe reports a cancelled schedule as subscription_schedule.canceled and its subscription as customer.subscription.deleted.
# ABOUTME: Requires STRIPE_SECRET_KEY (sk_test_); skips entirely without one.

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(signatures);
use Test::More;
use Test::Registry::StripeConnect;
use Registry::Service::Stripe;
use Registry::DAO::Payment;

plan skip_all => 'STRIPE_SECRET_KEY (sk_test_) not set'
    unless Test::Registry::StripeConnect::available();

my $stripe;
my @schedules;
my @customers;
END {
    local $?;
    my $s = $stripe or return;
    for my $id (@schedules) {
        eval { $s->cancel_subscription_schedule($id); 1 } or warn "# could not cancel $id: $@";
    }
    for my $id (@customers) {
        eval { $s->_await( $s->delete_customer_async($id) ); 1 } or warn "# could not delete $id: $@";
    }
}

my $acct = Test::Registry::StripeConnect::ready_account();
like $acct, qr/^acct_/, "a charges_enabled connected account ($acct)";
$stripe = Registry::Service::Stripe->from_env->for_account($acct);

my $customer = $stripe->create_customer({ email => 'instalments@tamarou.com', 'metadata[purpose]' => 'registry-test-suite' });
push @customers, $customer->{id};
my $pm = $stripe->_await( $stripe->create_payment_method_async({ type => 'card', 'card[token]' => 'tok_visa' }) );
$stripe->_await( $stripe->attach_payment_method_async( $pm->{id}, $customer->{id} ) );
my $product = $stripe->_await( $stripe->create_product_async({ name => 'Summer Camp', 'metadata[purpose]' => 'registry-test-suite' }) );

# The newest event of $type on the account whose object satisfies $match; events
# are written a moment after the call that caused them.
sub event_of ( $type, $match ) {
    for ( 1 .. 15 ) {
        my $list = $stripe->_await( $stripe->_request_async( 'GET', 'events', { type => $type, limit => 20 } ) );
        my ($found) = grep { $match->( $_->{data}{object} ) } @{ $list->{data} // [] };
        return $found if $found;
        sleep 1;
    }
    return undef;
}

subtest 'cancelling a schedule reports the schedule and the subscription it managed' => sub {
    my $params = Registry::DAO::Payment::instalment_schedule_params({
        product => $product->{id}, customer => $customer->{id}, payment_method => $pm->{id},
        revenue_share_pct => 2.5, currency => 'usd', description => 'Summer Camp', cadence => 'monthly',
        entitlement_id => '00000000-0000-4000-8000-000000000002',
        instalments => [ { amount_cents => 3333, due_date => '2027-07-01' }, { amount_cents => 3334, due_date => '2027-08-01' } ],
    });
    $params->{start_date} = 'now';

    my $schedule = eval { $stripe->create_subscription_schedule($params) };
    ok $schedule, 'the schedule was created' or do { diag $@; return };
    push @schedules, $schedule->{id};
    my $sub_id = $schedule->{subscription};

    # The cancel Registry's own job sends: the same parameters and idempotency key.
    $stripe->cancel_subscription_schedule( $schedule->{id},
        Registry::DAO::Payment::instalment_cancel_params( $params->{'metadata[entitlement_id]'}, $schedule->{id} ) );

    my $sched_event = event_of( 'subscription_schedule.canceled', sub ($o) { ( $o->{id} // '' ) eq $schedule->{id} } );
    ok $sched_event, 'subscription_schedule.canceled was sent';
    is $sched_event->{data}{object}{status}, 'canceled', 'the object is the schedule, canceled';
    is $sched_event->{data}{object}{metadata}{entitlement_id}, $params->{'metadata[entitlement_id]'},
        'and carries the entitlement id Registry wrote';

    my $sub_event = event_of( 'customer.subscription.deleted', sub ($o) { ( $o->{id} // '' ) eq $sub_id } );
    ok $sub_event, "customer.subscription.deleted was sent for the schedule's subscription";
    is $sub_event->{data}{object}{schedule}, $schedule->{id}, 'and its schedule field is the schedule id string';
};

# Stripe's docs: a subscription managed by a schedule is first released from it
# and then cancelled. So a studio cancelling the subscription directly sends the
# deleted event with no schedule on it, and Registry finds the schedule through
# the customer's schedules (Webhooks::_schedule_cancelled).
subtest 'cancelling the subscription directly names the schedule, and the customer finds it too' => sub {
    my $params = Registry::DAO::Payment::instalment_schedule_params({
        product => $product->{id}, customer => $customer->{id}, payment_method => $pm->{id},
        revenue_share_pct => 2.5, currency => 'usd', description => 'Summer Camp', cadence => 'monthly',
        entitlement_id => '00000000-0000-4000-8000-000000000003',
        instalments => [ { amount_cents => 3333, due_date => '2027-07-01' }, { amount_cents => 3334, due_date => '2027-08-01' } ],
    });
    $params->{start_date} = 'now';
    my $schedule = eval { $stripe->create_subscription_schedule($params) };
    ok $schedule, 'the schedule was created' or do { diag $@; return };
    push @schedules, $schedule->{id};
    my $sub_id = $schedule->{subscription};

    $stripe->cancel_subscription($sub_id);

    my $deleted = event_of( 'customer.subscription.deleted', sub ($o) { ( $o->{id} // '' ) eq $sub_id } );
    ok $deleted, 'customer.subscription.deleted was sent';
    diag 'the deleted event names schedule: ' . ( $deleted->{data}{object}{schedule} // 'null' );
    is $deleted->{data}{object}{customer}, $customer->{id}, 'and names the customer';

    # Seen in CI (PR #517): Stripe does not release the schedule first; the
    # deleted event still names it, so Registry's direct path finds the place.
    is $deleted->{data}{object}{schedule}, $schedule->{id}, 'the deleted event still names its schedule';

    my $list = $stripe->list_subscription_schedules({ customer => $customer->{id}, limit => 100 });
    my ($found) = grep { ( $_->{released_subscription} // '' ) eq $sub_id || ( $_->{subscription} // '' ) eq $sub_id } @{ $list->{data} };
    is $found && $found->{id}, $schedule->{id}, "so the customer's schedules name the subscription's schedule";
};

done_testing;
