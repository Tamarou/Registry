# ABOUTME: Gated real-Stripe proof that a session checkout with an instalment child works on a connected account.
# ABOUTME: One saved-card charge with the 2.5% fee, then one weekly schedule carrying the entitlement, which Stripe accepts an update of.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::StripeConnect;
use Test::Registry::StripeConfirm;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Offers qw( instalment_plan );
use Test::Registry::Sessions qw( make_session session_offer held_cart );
use Test::Registry::Async qw( settle );

use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::FamilyMember;
use Registry::DAO::Entitlement;
use Registry::DAO::Payment;
use Registry::DAO::WorkflowRun;
use Registry::Job::InstalmentSchedule;
use Registry::Service::Stripe;
use Registry::PriceOps::PlatformTerms qw( platform_terms_for_tenant );

plan skip_all => 'STRIPE_SECRET_KEY (sk_test_) not set'
    unless Test::Registry::StripeConnect::available();

# Set once the seller's account is known; cleanup acts on that account.
my ( $stripe, @customers, @schedules );
END {
    local $?;
    my $s = $stripe or return;

    # Products are left behind on purpose: Stripe refuses to delete a product
    # that has prices, and each run's account is fresh, so they touch nothing.

    # Schedules first: a customer with a live schedule cannot be deleted. Those
    # recorded, and any the customer has that a dying subtest never recorded.
    my %live = map { $_ => 1 } @schedules;
    for my $customer (@customers) {
        my $made = eval { $s->list_subscription_schedules( { customer => $customer, limit => 100 } )->{data} } // [];
        $live{ $_->{id} } = 1 for grep { ( $_->{status} // '' ) =~ /\A(?:not_started|active)\z/ } @$made;
    }
    for my $id ( sort keys %live ) {
        eval { $s->cancel_subscription_schedule($id); 1 } or warn "# could not cancel $id: $@";
    }
    for my $id (@customers) {
        eval { $s->_await( $s->delete_customer_async($id) ); 1 } or warn "# could not delete $id: $@";
    }
    warn "# session-instalment-checkout cleanup: cancelled (" . join( ', ', sort keys %live )
       . "), deleted (" . join( ', ', @customers ) . ")\n"
        if %live || @customers;
}

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

# The checkout queues the child's schedule job, so the app registers its Minion.
my $t      = Test::Registry::Mojo->new('Registry');
my $minion = $t->app->minion;

my $slug  = "inst_live_$$";
my $admin = Registry::DAO::User->create( $db, {
    username => "inst_live_admin_$$", email => "inst_live_admin_$$\@test.example",
    name => 'Instalment Live Admin', user_type => 'admin' } );
Registry::DAO::Tenant->provision( $db, { name => "Instalment Live $$", slug => $slug, users => [$admin] } );
my $tdao = $dao->connect_schema($slug);
my $tdb  = $tdao->db;

note 'Waiting for charges_enabled on ready Stripe test account (up to 180s)...';
my $acct = Test::Registry::StripeConnect::ready_account();
like $acct, qr/^acct_/, 'ready account id obtained';
Registry::DAO::Tenant->find( $db, { slug => $slug } )->update( $db, {
    stripe_connect_account_id => $acct, stripe_charges_enabled => 1, stripe_details_submitted => 1 } );
give_tenant_terms( $db, $slug, { rate => '0.025' } );

# Everything below is read back from the seller's account, as production's
# seller-bound client (Payment::stripe_client) puts it there.
$stripe = Registry::Service::Stripe->from_env->for_account($acct);

my $parent = Registry::DAO::User->create( $tdb, {
    username => "inst_live_parent_$$", email => "inst_live_parent_$$\@test.example",
    name => 'Instalment Live Parent', user_type => 'parent' } );
my ( $kid, $sib ) = map {
    Registry::DAO::FamilyMember->create( $tdb, { family_id => $parent->id, child_name => $_, birth_date => '2016-01-01' } )
} qw( Kid Sib );

# Kid at $300 once, Sib at $270 in three weekly parts of $90: $390 due today.
my $s = make_session( $tdb, days => [ map { days_from_now($_) } 30 .. 32 ] );
my $once  = session_offer( $tdb, $s, price_cents => 30000 );
my $parts = session_offer( $tdb, $s, price_cents => 27000,
    policies      => { refund => { kind => 'none' }, missed_payment => { kind => 'end' } },
    payment_plans => [ { id => 'pay', kind => 'one_time' }, instalment_plan( id => 'parts', count => 3, cadence => 'weekly' ) ] );
my ( $run, $pay ) = held_cart( $tdao, $parent->id,
    [ $kid->id, $s->id, $once->id, 'pay' ], [ $sib->id, $s->id, $parts->id, 'parts' ] );
my $complete = $tdao->find( Workflow => { slug => 'session-checkout' } )->get_step( $tdb, { slug => 'complete' } );

sub reloaded_run () { Registry::DAO::WorkflowRun->find( $tdb, { id => $run->id } ) }
sub payment_of_run () { Registry::DAO::Payment->find( $tdb, { id => reloaded_run()->data->{owed_payment_id} } ) }
sub api ( $method, $path, $params = {} ) { $stripe->_await( $stripe->_request_async( $method, $path, $params ) ) }

# A schedule's phase price, as Stripe stored it (the phase holds only its id):
# [ unit_amount, interval, interval_count ].
sub price_of ($phase) {
    my $price = $stripe->_await( $stripe->retrieve_price_async( $phase->{items}[0]{price} ) );
    return [ $price->{unit_amount}, $price->{recurring}{interval}, $price->{recurring}{interval_count} ];
}

# Shared between the subtests, in order: each fails, rather than skips, when
# what it needs was not made.
my ( $payment, $customer, $sib_entitlement, $schedule_id );

subtest 'one payment intent saves the card and takes the fee' => sub {
    my $first = settle( $run->process( $tdb, $pay, {} ) );
    ok $first->{stay}, 'the payment step waits for the card';
    is $first->{template_data}{step_data}{stripe_account}, $acct, "for the seller's account";

    $payment = payment_of_run();
    my $intent_id = $payment->stripe_payment_intent_id;
    $customer = $payment->metadata->{stripe_customer_id};
    push @customers, $customer if $customer;
    like $intent_id, qr/^pi_/, 'a real intent was created';
    like $customer,  qr/^cus_/, 'on a customer made for the payer';

    my $intents = api( GET => 'payment_intents', { customer => $customer, limit => 10 } )->{data};
    is scalar @$intents, 1, 'the one intent the customer has, for the whole cart';

    my $intent = Test::Registry::StripeConfirm::payment_intent( $intent_id, $acct );
    is $intent->{amount}, 39000, 'for both children\'s first shares: $300 and $90';
    is $intent->{setup_future_usage}, 'off_session', 'it saves the card for the later instalments';
    is $intent->{customer}, $customer, 'to the payer\'s customer';
    is $intent->{application_fee_amount}, 975, 'with a fee of 2.5% of the charge';
    is $intent->{application_fee_amount},
        Registry::DAO::Payment::application_fee_cents( 39000, platform_terms_for_tenant( $db, $slug )->{fraction} ),
        'as Registry rounds it';
    ok !$intent->{transfer_data}, 'a direct charge, with no transfer_data';

    my $confirmed = Test::Registry::StripeConfirm::confirm( $intent_id, undef, $acct );
    is $confirmed->{status}, 'succeeded', 'Stripe takes the test card on the seller\'s account';
    is Test::Registry::StripeConfirm::payment_method( $confirmed->{payment_method}, $acct )->{customer}, $customer,
        'and the card is now the customer\'s';

    settle( $run->process( $tdb, $pay, { payment_intent_id => $intent_id } ) );
    # Reload: the DAO's status is a plain field, so the earlier object is stale.
    $payment = payment_of_run();
    is $payment->status, 'completed', 'the return completes the payment';
};

subtest 'completion builds one weekly schedule with the entitlement id' => sub {
    $payment && $payment->status eq 'completed' && $customer or return fail 'no completed payment to complete';

    my $done = settle( $complete->process( $tdb, {}, reloaded_run() ) );
    ok !$done->{stay}, 'the checkout is complete';

    my @made = Registry::DAO::Entitlement->created_by_payment( $tdb, $payment->id );
    is scalar @made, 2, 'one entitlement a child';
    ($sib_entitlement) = grep { $_->holder_family_member_id eq $sib->id } @made;
    ok $sib_entitlement, 'including the one paying in instalments' or return;
    my ($kid_entitlement) = grep { $_->holder_family_member_id eq $kid->id } @made;

    is $minion->jobs( { tasks => ['instalment_schedule'], notes => [ $sib_entitlement->id ] } )->total, 1,
        'completion queued the schedule job for Sib';
    is $minion->jobs( { tasks => ['instalment_schedule'], notes => [ $kid_entitlement->id ] } )->total, 0,
        'and none for Kid, who paid once';

    # What the job does, run here so the Stripe calls are made in this process.
    $schedule_id = Registry::Job::InstalmentSchedule->new->create_for( $tdb, $sib_entitlement );
    like $schedule_id, qr/^sub_sched_/, 'the job made a schedule';
    push @schedules, $schedule_id if $schedule_id;
    $schedule_id or return;

    my $made = $stripe->retrieve_subscription_schedule($schedule_id);
    is $made->{customer}, $customer, 'on the payer\'s customer, where the card is saved';
    is $made->{status}, 'not_started', 'which starts on the second due date';
    is $made->{end_behavior}, 'cancel', 'it ends after the instalments rather than renewing';
    is $made->{metadata}{entitlement_id}, $sib_entitlement->id, "it names Sib's entitlement";
    is $made->{default_settings}{application_fee_percent} + 0, 2.5, 'and our revenue share is the application fee';
    ok !$made->{default_settings}{transfer_data}, 'with no transfer: each charge is already the seller\'s';

    my @phases = @{ $made->{phases} };
    is scalar @phases, 1, 'in one phase, as the two remaining parts are equal';
    is_deeply price_of( $phases[0] ), [ 9000, 'week', 1 ], '$90 every week';
    is $phases[0]{end_date} - $phases[0]{start_date}, 2 * 7 * 86400, 'for two weeks: the parts after the first';
    is $phases[0]{proration_behavior}, 'none', 'with no proration';

    my $all = api( GET => 'subscription_schedules', { customer => $customer, limit => 100 } )->{data};
    is scalar @$all, 1, 'the only schedule the customer has';
};

subtest 'stripe accepts a schedule update with proration_behavior none' => sub {
    $schedule_id or return fail 'no schedule was made to update';

    my @rows = sort { $a->instalment_seq <=> $b->instalment_seq }
        Registry::DAO::Payment->find( $tdb, { entitlement_id => $sib_entitlement->id } );
    is scalar @rows, 2, 'Registry holds the two parts still to come';

    # A cheaper place, as Task 29 settles it: $70 for each of the two parts.
    my $NEW     = '00000000-0000-4000-8000-0000000000e2';
    my $product = $stripe->create_product( { name => 'Summer Camp', 'metadata[purpose]' => 'registry-test-suite' } );
    my $params  = Registry::DAO::Payment::resettle_params( {
        schedule => $stripe->retrieve_subscription_schedule($schedule_id), entitlement_id => $NEW,
        key => "resettle:$$:" . time, cadence => 'weekly', currency => 'usd', description => 'Summer Camp',
        product => $product->{id},
        rows => [ map { { due_date => $_->due_date, amount_cents => 7000 } } @rows ],
    } );
    is $params->{proration_behavior}, 'none', 'the update asks for no proration';

    my $updated = eval { $stripe->_await( $stripe->update_subscription_schedule_async( $schedule_id, $params ) ) };
    ok $updated, 'Stripe accepts it' or do { diag $@; return };
    is $updated->{metadata}{entitlement_id}, $NEW, 'and the schedule names the new entitlement';
    is scalar @{ $updated->{phases} }, 1, 'in one phase';
    is $updated->{phases}[0]{proration_behavior}, 'none', 'with no proration';
    is_deeply price_of( $updated->{phases}[0] ), [ 7000, 'week', 1 ], 'at the new $70 a week';
    is $updated->{phases}[0]{end_date} - $updated->{phases}[0]{start_date}, 2 * 7 * 86400, 'still for two parts';
};

subtest 'the checkout payment carries no instalment columns' => sub {
    $payment && $sib_entitlement or return fail 'no checkout was made';

    my $charge = Registry::DAO::Payment->find( $tdb, { id => $payment->id } );
    is $charge->amount_cents, 39000, 'the one charge, for both first shares';
    ok !$charge->is_instalment, 'is not an instalment';
    ok !defined $charge->$_, "and has no $_" for qw( instalment_seq instalment_count due_date stripe_schedule_id entitlement_id );

    my @later = sort { $a->instalment_seq <=> $b->instalment_seq }
        Registry::DAO::Payment->find( $tdb, { entitlement_id => $sib_entitlement->id } );
    is_deeply [ map { $_->instalment_seq } @later ], [ 2, 3 ], 'the later parts are rows of their own';
    is_deeply [ map { $_->instalment_count } @later ], [ 3, 3 ], 'each of three';
    is_deeply [ map { $_->amount_cents } @later ], [ 9000, 9000 ], 'at $90';
    ok $schedule_id && !grep( { ( $_->stripe_schedule_id // '' ) ne $schedule_id } @later ),
        'each naming the schedule Stripe made';
};

done_testing;
