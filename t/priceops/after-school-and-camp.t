#!/usr/bin/env perl
# ABOUTME: The after-school and camp milestone's acceptance test: SACP sets up camp weeks and an after-school term, parents buy,
# ABOUTME: pay by instalments, miss one, drop, transfer and make up a day, through the real workflows and stored Stripe events.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use File::Spec;
use Mojo::Promise;
use DateTime;
use DateTime::Format::Pg;
use DateTime::Format::Strptime;
use Test::Registry::DB;
use Test::Registry::SoloVersion qw( solo_current_id );
use Test::Registry::Mojo;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant days_from_now );
use Test::Registry::AfterSchool qw( staff_in );
use Test::Registry::Sessions qw( book_child );
use Test::Registry::Async qw( settle );
use Test::Registry::SessionCheckout qw( post_succeeded drive );
use Test::Registry::StripeSchedule qw( phases_of );
use Test::Registry::StripeWebhook;
use Registry;
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::EntitlementRequest;
use Registry::DAO::FamilyMember;
use Registry::DAO::Hold;
use Registry::DAO::Family;
use Registry::DAO::Payment;
use Registry::DAO::Location;
use Registry::DAO::Notification;
use Registry::DAO::Offer;
use Registry::DAO::OfferVersion;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::WaitlistEntry;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::PriceOps::PlatformTerms ();
use Registry::Service::Stripe;
use Registry::Terms;
use Registry::Utility::WorkflowProcessor;

# Many screens from one client in a few minutes: lift the per-IP limit, as the other screen walks do.
$Registry::Middleware::RateLimit::GENERAL_LIMIT = $Registry::Middleware::RateLimit::AUTH_LIMIT = 100_000;

local $ENV{STRIPE_SECRET_KEY}             = 'sk_test_placeholder_after_school_and_camp';
local $ENV{STRIPE_WEBHOOK_SECRET}         = 'whsec_after_school_and_camp';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_after_school_and_camp_connect';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $SOLO_CURRENT = solo_current_id($db);    # Solo's current version when this test starts
my @SESSION_WORKFLOWS = qw( session-setup session-checkout entitlement-decision makeup-booking
    entitlement-refund entitlement-change );
my @RETIRED = qw( admin-drop-approval admin-transfer-approval drop-request-processing parent-drop-request
    parent-transfer-request pricing-plan-creation session-creation summer-camp-registration transfer-request-processing );

# The instalments of a camp week: one more than the issue's three, so that a payment is still to come
# after one is paid and one is missed and made good, for the transfer to settle against.
my ( $PARTS, $CADENCE ) = ( 4, 'monthly' );

# SACP signs up as any studio does: the tenant-signup workflow, accepting Solo's current version.
my ($signup) = Registry::DAO::Workflow->find( $db, { slug => 'tenant-signup' } );
my $processor = Registry::WorkflowProcessor->new( dao => $db );
my $run       = $processor->new_run( $signup, {
    name => 'Super Awesome Cool Pottery', subdomain => 'sacp', admin_name => 'Victoria',
    admin_email => 'victoria@sacp.test', admin_username => 'victoria', admin_user_type => 'admin',
    profile => { name => 'Super Awesome Cool Pottery', slug => 'sacp' },
} );
$processor->process_workflow_run_step( $run, $signup->get_step( $db, { slug => $_ } ), {} ) for qw( profile users );
$processor->process_workflow_run_step( $run, $signup->get_step( $db, { slug => 'review' } ),
    { terms_accepted => 1, offer_version => Registry::PriceOps::PlatformTerms::platform_offers_to_tenants($db)->[0]{id} } );
$processor->process_workflow_run_step( $run, $signup->get_step( $db, { slug => 'complete' } ), {} );
$db->query('SET search_path = registry, public');
my $sacp = Registry::DAO::Tenant->find( $db, { slug => 'sacp' } );
my ( $uri, $seed ) = ( $test_db->uri, File::Spec->rel2abs('sql/seed/sacp-tenant.sql') );
my $seeded = system(qq{psql -q -v ON_ERROR_STOP=1 "$uri" -f "$seed" >/dev/null 2>&1});

# SACP's connected account, as Connect onboarding leaves it; no Stripe call is made from here.
my $ACCOUNT = 'acct_after_school_sacp';
$sacp->update( $db, { stripe_connect_account_id => $ACCOUNT, stripe_charges_enabled => 1, stripe_details_submitted => 1 } );

my $sdao = Registry::DAO->new( url => $test_db->uri, schema => 'sacp' );
my $sdb  = $sdao->db;
my %SACP = ( Host => 'sacp.localhost' );

my $victoria = Registry::DAO::User->find( $db, { username => 'victoria' } );
my $teacher  = staff_in( $dao, 'sacp', username => 'ms_okoye', name => 'Ms Okoye', email => 'okoye@sacp.test' );
my $studio = Registry::DAO::Location->find( $sdb, { slug => 'sacp_studio' } );

sub client ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user ) if $user;
    return $t;
}

# Submits the page's form with %fields on SACP's host and opens the screen it redirects to (or stays on).
sub submit ( $t, $fields ) {
    my $form = $t->tx->res->dom->at('#workflow-content form') or return fail 'no form';
    $t->post_ok( $form->attr('action') => \%SACP => form => $fields );
    return $form->attr('action') unless $t->tx->res->code == 302;
    my $next = $t->tx->res->headers->location;
    $t->get_ok( $next => \%SACP )->status_is(200);
    return $next;
}

subtest 'sacp signs up holding the current solo and runs the seed' => sub {
    ok $sacp, 'signup created sacp';
    my @held = Registry::DAO::Entitlement->held_by( $db, $sacp->id );
    is scalar @held, 1, 'it holds one entitlement';
    is $held[0]->offer_version_id, $SOLO_CURRENT, "Solo's current version";
    cmp_ok Registry::DAO::OfferVersion->find( $db, { id => $SOLO_CURRENT } )->version, '>=', 4, 'which is Solo v4 or later';
    is $held[0]->payment_plan_id, 'revenue_share', 'under its revenue-share plan';
    is Registry::PriceOps::PlatformTerms::platform_terms_for_tenant( $db, 'sacp' )->{fraction}, '0.025', 'at 2.5%';
    ok( Registry::DAO::Tenant->holds( $db, $sacp->id, "run:" . $_ ), "sacp may run $_" ) for @SESSION_WORKFLOWS;
    ok( !Registry::DAO::Tenant->holds( $db, $sacp->id, "run:" . $_ ), "and not the retired $_" ) for @RETIRED;
    is $seeded, 0, 'the seed runs after signup';
    ok $studio, 'and gave sacp its studio';
};

# What a visitor sees as published, current prices: the offer's current version, found by the offer's name.
sub current ($name) {
    my ($offer) = Registry::DAO::Offer->find( $sdb, { name => $name } );
    return $offer && $offer->current_version($sdb);
}

# A new session-setup run's program step, then its sessions. Returns the client on the sessions step.
sub new_program ( $name ) {
    my $t = client($victoria);
    $t->get_ok( '/session-setup' => \%SACP )->status_is(200);
    submit( $t, { program_mode => 'create', program_name => $name, location_id => $studio->id } );
    return $t;
}

sub add_session ( $t, %o ) {
    submit( $t, { weekdays => [ 1 .. 7 ], capacity => 12, waitlist => 'queue', offer_hold_hours => 48, action => 'add',
        teacher_id => $teacher->id, %o } );
}

sub session_named ($name) { scalar Registry::DAO::Resource->find( $sdb, { name => $name } ) }

# From the sessions step of a run, everything a published price asks, to its complete page.
# %o: sessions (their names), name, cents, sibling, early (a local date-time), instalments (a plan, or none),
# makeup (the make-up class offer).
sub publish_price ( $t, %o ) {
    submit( $t, { action => 'continue' } );
    submit( $t, { resource_ids => [ map { session_named($_)->id } $o{sessions}->@* ], offer_name => $o{name} } );
    submit( $t, { price_cents => $o{cents}, currency => 'USD', units_per_acceptance => 1, per_booking_cap => 1 } );
    submit( $t, { sibling => $o{sibling} // 'none', $o{early} ? ( early_bird_until => $o{early} ) : () } );
    submit( $t, { one_time => 'offered' } );
    if ( $o{instalments} ) {
        submit( $t, { instalments => 'offered', count => $PARTS, cadence => $CADENCE } );
        submit( $t, { missed_payment => 'grace', grace_days => 7 } );
    }
    else {
        submit( $t, { instalments => 'declined' } );
    }
    submit( $t, { refund => 'full_until_cutoff', cutoff_hours => 72, approval => 'required' } );
    submit( $t, { change => 'window', window_hours => 48, fee_cents => 0, targets => 'same_program',
        price_difference => 'charge_and_refund', approval => 'required' } );
    submit( $t, { use => 'makeup', makeup_offer_id => $o{makeup}->offer_id, credit_days => 30 } );
    submit( $t, { expiry => 'end_of_occurrence' } );
    my $done = submit( $t, { action => 'publish' } );
    like $done, qr{/complete\z}, "$o{name} is published";
    return $t;
}

# From the complete page, another price for the same program: back to its sessions step.
sub another_price ($t) {
    my %hidden = map { $_->attr('name') => $_->val } $t->tx->res->dom->find('#workflow-content form input[type="hidden"]')->each;
    submit( $t, \%hidden );
}

my $EARLY_ENDS = days_from_now(40) . 'T00:00';
my ( $makeup_version, @weeks, $term, $fall );

subtest 'victoria sets up camp and after-school in session-setup' => sub {
    # The make-up class: a class offer and one occurrence a week out, as an in-studio class is set up.
    my $t = client($victoria);
    $t->get_ok( '/in-studio-class-setup' => \%SACP )->status_is(200);
    submit( $t, $_ ) for
        { class_mode => 'create', class_name => 'Make-up wheel', location_id => $studio->id, seats_per_occurrence => 6 },
        { offer_name => 'Make-up seat' },
        { price_cents => 4500, currency => 'USD', units_per_acceptance => 1, per_booking_cap => 1 },
        { one_time => 'offered' }, { refund => 'none' }, { change => 'none' }, { use => 'optional_attendance' },
        { expiry => 'end_of_occurrence' };
    like submit( $t, { action => 'publish' } ), qr{/complete\z}, 'the make-up class is published';
    $makeup_version = current('Make-up seat') or return fail 'no make-up offer';
    my ($class) = Registry::DAO::Project->find( $sdb, { name => 'Make-up wheel' } );
    $t->get_ok( '/in-studio-schedule' => \%SACP )->status_is(200);
    my $scheduled = submit( $t, { class_project_id => $class->id, location_id => '', teacher_id => $teacher->id,
        weekdays => [qw( monday tuesday wednesday thursday friday saturday sunday )], start_time => '10:00', duration => 60, first_date => days_from_now(7),
        last_date => days_from_now(7) } );
    like $scheduled, qr{/complete\z}, 'and has an occurrence' or diag $t->tx->res->dom->at('#workflow-content')->all_text;

    # Camp: two weeks, each a queue that holds a seat 48 hours, and a price in each tier.
    $t = new_program('Summer camp');
    my %week = ( 'Camp week 1' => 150, 'Camp week 2' => 157 );
    add_session( $t, name => $_, capacity => $_ eq 'Camp week 1' ? 2 : 12, first_day => days_from_now( $week{$_} ),
        last_day => days_from_now( $week{$_} + 4 ), start => '09:00', minutes => 420 ) for sort keys %week;
    @weeks = map { session_named($_) } sort keys %week;
    is_deeply [ map { $_->waitlist } @weeks ], [ ( { kind => 'queue', offer_hold_hours => 48 } ) x 2 ], 'both weeks queue, holding a seat 48 hours';
    is_deeply [ map { $_->capacity } @weeks ], [ 2, 12 ], 'the first holds two children, the second twelve';
    my $priced = 0;
    for my $w ( [ 'Camp week 1', 30000, 27000, 25000 ], [ 'Camp week 2', 36000, 33000, 31000 ] ) {
        my ( $name, @cents ) = @$w;
        for my $tier ( [ regular => {} ], [ sibling => { sibling => 'any' } ], [ 'early bird' => { early => $EARLY_ENDS } ] ) {
            another_price($t) if $priced++;
            publish_price( $t, sessions => [$name], name => "$name $tier->[0]", cents => shift @cents,
                instalments => 1, makeup => $makeup_version, $tier->[1]->%* );
        }
    }
    my $v = current('Camp week 1 sibling');
    is_deeply $v->conditions, [ { kind => 'family_holds_entitlement' } ], 'a sibling price is for a family already holding a place';
    my ( $y, $mo, $d ) = $EARLY_ENDS =~ /\A(\d{4})-(\d\d)-(\d\d)T00:00\z/ or die "odd date $EARLY_ENDS";
    my $ends = DateTime->new( year => $y, month => $mo, day => $d, time_zone => $studio->time_zone )->epoch;
    my ($early) = current('Camp week 1 early bird')->conditions->@*;
    is $early->{kind}, 'before', 'an early-bird price ends at a time';
    is( DateTime::Format::Strptime->new( pattern => '%Y-%m-%dT%H:%M:%SZ', time_zone => 'UTC', on_error => 'croak' )->parse_datetime( $early->{at} )->epoch, $ends, "which is the midnight Victoria named, in the studio's zone" );
    my ($plan) = grep { $_->{kind} eq 'instalments' } $v->payment_plans($sdb)->@*;
    is_deeply [ $plan->@{qw( count cadence )} ], [ $PARTS, $CADENCE ], 'monthly instalments';
    is_deeply $v->policies->{missed_payment}, { kind => 'grace', days => 7 }, 'a missed one has seven days of grace';
    is_deeply $v->policies->{refund}, { kind => 'full_until_cutoff', cutoff_hours => 72, approval => 'required' }, 'refunds need approval';
    is $v->policies->{change}{targets}, 'same_program', 'a change moves within the program';
    is $v->policies->{change}{price_difference}, 'charge_and_refund', 'settling the price difference both ways';
    is $v->policies->{change}{approval}, 'required', 'with approval';
    is_deeply $v->policies->{use}, { kind => 'makeup', offer_id => $makeup_version->offer_id, credit_days => 30 },
        'a missed day earns a make-up in the make-up class';

    # After-school: one term already under way, so its days can be marked.
    $t = new_program('After-school pottery');
    add_session( $t, name => 'After-school term', weekdays => [3], capacity => 12, waitlist => 'none',
        first_day => days_from_now(-21), last_day => days_from_now(-1), start => '15:00', minutes => 90 );
    $term = session_named('After-school term');
    # And one starting in a month, which parents can buy.
    add_session( $t, name => 'Fall after-school', weekdays => [3], capacity => 12, waitlist => 'none',
        first_day => days_from_now(30), last_day => days_from_now(51), start => '15:00', minutes => 90 );
    $fall = session_named('Fall after-school');
    my $term_priced = 0;
    for my $tier ( [ regular => 18000, {} ], [ sibling => 16000, { sibling => 'any' } ], [ 'early bird' => 15000, { early => $EARLY_ENDS } ] ) {
        another_price($t) if $term_priced++;
        publish_price( $t, sessions => [ 'After-school term', 'Fall after-school' ], name => "After-school term $tier->[0]", cents => $tier->[1],
            makeup => $makeup_version, $tier->[2]->%* );
    }
    ok current("After-school term $_"), "the term has its $_ price" for 'regular', 'sibling', 'early bird';

    # Then she puts the programs and the weeks on sale.
    my $admin = client($victoria);
    for my $program ( 'Summer camp', 'After-school pottery' ) {
        my ($project) = Registry::DAO::Project->find( $sdb, { name => $program } );
        $admin->post_ok( '/admin/programs/' . $project->id . '/status' => \%SACP => form => { status => 'published' } )
            ->status_is( 200, "$program is published" );
    }
    for my $session ( @weeks, $fall ) {
        $admin->post_ok( '/admin/sessions/' . $session->id . '/status' => \%SACP => form => { status => 'published' } )
            ->status_is( 200, $session->name . ' is published' );
        ok $session->on_sale($sdb), $session->name . ' is on sale';
    }
};

# ---------------------------------------------------------------------------------------------------------
# Stripe's side. Registry::Service::Stripe's async methods are the only stand-ins: each answers as Stripe
# would and records what it was asked. Everything Stripe reports back arrives as a stored, signed webhook.
my ( @customers, @intents, @schedules, @updates, @refunds, @cancelled, %SUBSCRIPTION, %PHASES );
{
    no warnings 'redefine';
    *Registry::Service::Stripe::create_customer_async = sub ( $s, $p ) {
        push @customers, {%$p};
        Mojo::Promise->resolve( { id => 'cus_acc_' . @customers } );
    };
    *Registry::Service::Stripe::create_payment_intent_async = sub ( $s, $p ) {
        push @intents, {%$p};
        Mojo::Promise->resolve( { id => 'pi_acc_' . @intents, client_secret => 'pi_acc_secret' } );
    };
    *Registry::Service::Stripe::retrieve_payment_intent_async = sub ( $s, $id, $p = {} ) {
        my ($made) = grep { 'pi_acc_' . ( $_ + 1 ) eq $id } 0 .. $#intents;
        my $amount = defined $made ? $intents[$made]{amount} : 6750;    # an instalment's invoice is one part
        my $back   = 0;
        $back += $_->{amount} for grep { ( $_->{payment_intent} // '' ) eq $id } @refunds;
        Mojo::Promise->resolve( { id => $id, object => 'payment_intent', customer => 'cus_acc_1', payment_method => 'pm_acc',
            amount => $amount, latest_charge => { id => "ch_$id", object => 'charge', payment_intent => $id,
                amount => $amount, amount_refunded => $back } } );
    };
    *Registry::Service::Stripe::create_product_async = sub ( $s, $p ) { Mojo::Promise->resolve( { id => 'prod_acc' } ) };
    *Registry::Service::Stripe::list_subscription_schedules_async = sub ( $s, $p ) { Mojo::Promise->resolve( { data => [] } ) };
    *Registry::Service::Stripe::create_subscription_schedule_async = sub ( $s, $p ) {
        push @schedules, {%$p};
        my $id = 'sub_sched_acc_' . @schedules;
        $SUBSCRIPTION{"sub_acc_" . @schedules} = { id => 'sub_acc_' . @schedules, schedule => { id => $id, metadata => {} } };
        Mojo::Promise->resolve( { id => $id, phases => $PHASES{$id} = phases_of($p) } );
    };
    *Registry::Service::Stripe::retrieve_subscription_async = sub ( $s, $id, $p = {} ) {
        my $sub = $SUBSCRIPTION{$id} or return Mojo::Promise->reject("No such subscription: '$id'");
        Mojo::Promise->resolve($sub);
    };
    *Registry::Service::Stripe::update_subscription_schedule_async = sub ( $s, $id, $p ) {
        push @updates, [ $id, {%$p} ];
        Mojo::Promise->resolve( { id => $id, status => 'active', phases => $PHASES{$id} // [] } );
    };
    *Registry::Service::Stripe::retrieve_subscription_schedule_async = sub ( $s, $id, $p = {} ) {
        Mojo::Promise->resolve( { id => $id, status => 'active', metadata => {}, phases => $PHASES{$id} // [] } );
    };
    *Registry::Service::Stripe::cancel_subscription_schedule_async = sub ( $s, $id, $p = {} ) {
        push @cancelled, $id;
        Mojo::Promise->resolve( { id => $id, status => 'canceled' } );
    };
    *Registry::Service::Stripe::create_refund_async = sub ( $s, $p ) {
        push @refunds, {%$p};
        Mojo::Promise->resolve( { id => 're_acc_' . @refunds, object => 'refund', amount => $p->{amount}, currency => 'usd',
            payment_intent => $p->{payment_intent}, status => 'succeeded' } );
    };
}

my $hook   = client();                      # Stripe's deliveries, to the Connect webhook endpoint
my $minion = $hook->app->minion;

# Stripe reports $type with $object, on SACP's account, as a stored and signed event.
sub deliver ( $type, $object, %event ) {
    Test::Registry::StripeWebhook::post_connect( $hook, { type => $type, account => $ACCOUNT, data => { object => $object }, %event } )
        ->status_is( 200, "Stripe's $type is accepted" );
}

my $parent = Test::Registry::Fixtures::create_user( $sdao,
    { username => 'pat_parent', name => 'Pat Parent', email => 'pat@parents.test', user_type => 'parent' } );
my ( $ada, $ben, $cy ) = map {
    Registry::DAO::Family->add_child( $sdb, $parent->id, { child_name => $_->[0], birth_date => $_->[1], grade => '3',
        medical_info => {}, emergency_contact => { name => 'Pat Parent', phone => '555-0100' } } )
} [ Ada => '2016-05-01' ], [ Ben => '2018-05-01' ], [ Cy => '2019-05-01' ];

# A parent's signed-in client on SACP's host, at the cart with $kids chosen; returns it and the cart's URL.
sub at_cart (@kids) {
    my $t = client($parent);
    $t->get_ok( '/session-checkout' => \%SACP )->status_is(200);
    submit( $t, { action => 'continue_logged_in' } );
    my $cart = submit( $t, { action => 'continue', map { ( 'child_' . $_->id => 1 ) } @kids } );
    like $cart, qr{/cart\z}, 'on to the cart';
    return ( $t, $cart );
}

sub run_at ($url) { my ($id) = $url =~ m{/session-checkout/([^/]+)/}; scalar Registry::DAO::WorkflowRun->find( $sdb, { id => $id } ) }
sub plan_of ( $version, $kind ) { ( grep { $_->{kind} eq $kind } $version->payment_plans($sdb)->@* )[0] }

my ( $checkout, $charge, $e_ada, $e_ben );

subtest 'a parent buys two children in one checkout' => sub {
    my ( $early, $sibling ) = ( current('Camp week 1 early bird'), current('Camp week 1 sibling') );
    my ( $t, $cart ) = at_cart( $ada, $ben );
    $t->post_ok( $cart => \%SACP => form => { action => 'add_line', family_member_id => $ada->id, resource_id => $weeks[0]->id,
        choice => $early->id . '/' . plan_of( $early, 'one_time' )->{id} } )->status_is(200);
    $t->post_ok( $cart => \%SACP => form => { action => 'add_line', family_member_id => $ben->id, resource_id => $weeks[0]->id,
        choice => $sibling->id . '/' . plan_of( $sibling, 'instalments' )->{id} } )->status_is(200);
    $checkout = run_at($cart);
    is_deeply [ map { [ $_->{family_member_id}, $_->{offer_version_id} ] } $checkout->data->{cart_lines}->@* ],
        [ [ $ada->id, $early->id ], [ $ben->id, $sibling->id ] ], 'Ada takes the early-bird price, Ben the sibling price';
    $t->post_ok( $cart => \%SACP => form => { action => 'checkout', agree_to_terms => 1,
        terms_version_shown => Registry::Terms::VERSION } )->status_is(302);
    my $hold = $t->tx->res->headers->location;
    $t->get_ok( $hold => \%SACP )->status_is(200);
    submit( $t, {} );
    is $weeks[0]->free_units($sdb), 0, 'the two seats of the week are held';

    my $workflow = $sdao->find( Workflow => { slug => 'session-checkout' } );
    $checkout = Registry::DAO::WorkflowRun->find( $sdb, { id => $checkout->id } );
    my $out = settle( $checkout->process( $sdb, $workflow->get_step( $sdb, { slug => 'payment' } ), {} ) );
    ok !$out->{errors}, 'the card form is offered' or diag explain $out;
    is scalar @intents, 1, 'one charge is made at Stripe';
    my $first = 25000 + 6750;
    is $intents[0]{amount}, $first, "for Ada's price and Ben's first part: both first parts";
    is $intents[0]{setup_future_usage}, 'off_session', "saving the card for Ben's later parts";
    is scalar @customers, 1, 'one customer';
    is $intents[0]{application_fee_amount}, 794, 'carrying 2.5% of $317.50, to the cent';

    $charge = Registry::DAO::Payment->find( $sdb, { id => Registry::DAO::WorkflowRun->find( $sdb, { id => $checkout->id } )->data->{owed_payment_id} } );
    is $charge->amount_cents, $first, 'registry has the one payment';
    is $charge->metadata->{stripe_account_id}, $ACCOUNT, "on SACP's account";
    post_succeeded( $hook, $charge = Registry::DAO::Payment->find( $sdb, { id => $charge->id } ), $ACCOUNT )->status_is(200);
    drive($minion);

    my @made = sort { $b->payment_share_cents <=> $a->payment_share_cents } Registry::DAO::Entitlement->created_by_payment( $sdb, $charge->id );
    is scalar @made, 2, 'two entitlements from the one charge' or return;
    ( $e_ada, $e_ben ) = @made;
    is_deeply [ map { $_->holder_family_member_id } @made ], [ $ada->id, $ben->id ], 'held by the children';
    is_deeply [ map { $_->payer_user_id } @made ], [ ( $parent->id ) x 2 ], 'paid by their parent';
    is_deeply [ map { $_->payment_share_cents } @made ], [ 25000, 6750 ], 'each with its share of the charge';
    is_deeply [ map { $_->offer_version_id } @made ], [ $early->id, $sibling->id ], 'each stamped with the version it was sold under';
    is_deeply [ map { $_->terms_version } @made ], [ (Registry::Terms::VERSION) x 2 ], 'and the terms the parent agreed to';
    is_deeply [ map { $_->state } @made ], [qw( active active )], 'both active';
    is $e_ben->payment_plan($sdb)->{kind}, 'instalments', "Ben's place is on instalments";
    is $minion->jobs( { tasks => ['instalment_schedule'] } )->total, 1, 'one instalment schedule is queued';
    is $minion->jobs( { tasks => ['instalment_schedule'], notes => [ $e_ben->id ] } )->total, 1, "for Ben's place alone";
};

sub fresh ($e) { scalar Registry::DAO::Entitlement->find( $sdb, { id => $e->id } ) }
sub rows_of ($e) { [ Registry::DAO::Payment->find( $sdb, { entitlement_id => $e->id }, { -asc => 'instalment_seq' } ) ] }
sub mail_to ($user) { [ Registry::DAO::Notification->find( $sdb, { user_id => $user->id }, { -asc => 'created_at' } ) ] }

# An invoice of Ben's schedule as Stripe sends it from the schedule's subscription.
sub invoice ( $id, %more ) {
    return {
        id => $id, object => 'invoice', subscription => 'sub_acc_1', payment_intent => "pi_$id",
        billing_reason => 'subscription_cycle', amount_due => 6750, amount_paid => 0, status => 'open',
        attempt_count => 4, next_payment_attempt => undef, hosted_invoice_url => "https://invoice.stripe.com/i/$ACCOUNT/$id", %more,
    };
}
sub paid ( $id, %more ) { invoice( $id, status => 'paid', amount_paid => 6750, application_fee_amount => 169, %more ) }

subtest 'the schedule rows and invoices settle' => sub {
    my $queued = $minion->jobs( { tasks => ['instalment_schedule'], states => ['inactive'] } );
    while ( my $job = $queued->next ) { $minion->perform_jobs_in_foreground( { id => $job->{id} } ) }
    is scalar @schedules, 1, "one Stripe schedule is made, for Ben's later parts";
    my $params = $schedules[0];
    is $params->{end_behavior}, 'cancel', 'which ends after the last part';
    is $params->{'metadata[entitlement_id]'}, $e_ben->id, "naming Ben's place";
    my $every = 'phases[0][items][0][price_data][recurring]';
    is_deeply [ $params->{"$every\[interval]"}, $params->{"$every\[interval_count]"}, $params->{'phases[0][iterations]'} ],
        [ 'month', 1, $PARTS - 1 ], 'a part every month, for the remaining parts';
    is $params->{'default_settings[application_fee_percent]'}, '2.5', "carrying Solo's 2.5%";
    is $params->{'phases[0][items][0][price_data][unit_amount]'}, 6750, 'each part billed at $67.50';
    my $rows = rows_of($e_ben);
    is_deeply [ map { $_->instalment_seq } @$rows ], [ 2 .. $PARTS ], 'the rows are parts two to the last';
    is_deeply [ map { $_->amount_cents } @$rows ], [ (6750) x ( $PARTS - 1 ) ], 'each a quarter of $270';
    is_deeply [ map { $_->status } @$rows ], [ ('pending') x ( $PARTS - 1 ) ], 'all owed';
    is_deeply [ map { $_->user_id } @$rows ], [ ( $parent->id ) x ( $PARTS - 1 ) ], 'by the parent';
    is_deeply [ map { $_->stripe_schedule_id } @$rows ], [ ('sub_sched_acc_1') x ( $PARTS - 1 ) ], 'on the one schedule';
    is_deeply rows_of($e_ada), [], "and Ada, who paid in full, has none";
    is $e_ben->paid_cents($sdb), 6750, 'Ben has paid his first part';

    deliver( 'invoice.paid', paid('in_acc_2') );
    is_deeply [ map { $_->status } @{ rows_of($e_ben) } ], [ 'completed', ('pending') x ( $PARTS - 2 ) ], 'the first invoice pays the first row';
    deliver( 'invoice.paid', paid('in_acc_2') );
    is_deeply [ map { $_->status } @{ rows_of($e_ben) } ], [ 'completed', ('pending') x ( $PARTS - 2 ) ], 'and its redelivery pays nothing more';
    is fresh($e_ben)->paid_cents($sdb), 13500, 'Ben has paid two parts';
};

subtest 'a final failed retry puts child 2 past due, paying restores it' => sub {
    my $mail = @{ mail_to($parent) };
    deliver( 'invoice.payment_failed', invoice( 'in_acc_3', next_payment_attempt => time + 86_400 ) );
    ok !fresh($e_ben)->is_past_due, 'a failure Stripe will retry changes nothing';
    is scalar @{ mail_to($parent) }, $mail, 'and sends nothing';

    deliver( 'invoice.payment_failed', invoice('in_acc_3') );
    my $ben = fresh($e_ben);
    ok $ben->is_past_due, 'the last failed retry makes his place past due';
    is $ben->state, 'active', 'still active: the seat is kept';
    is_deeply [ map { $_->status } @{ rows_of($e_ben) } ], [ 'completed', 'failed', ('pending') x ( $PARTS - 3 ) ], 'the owed row is the failed one';
    my @sent = grep { $_->subject eq 'Your instalment could not be collected' } @{ mail_to($parent) };
    is scalar @sent, 1, 'the parent is emailed once';
    like $sent[0]->message, qr{https://invoice\.stripe\.com/i/\Q$ACCOUNT\E/in_acc_3}, 'with the pay link';
    # Seven days of grace from the day he went past due, in the studio's zone: the place ends as the eighth begins.
    my $ends = DateTime::Format::Pg->parse_timestamptz( $ben->past_due_since )->set_time_zone( $studio->time_zone )->truncate( to => 'day' )->add( days => 8 );
    my $by   = $ends->month_name . ' ' . $ends->day . ', ' . $ends->year;
    like $sent[0]->message, qr/If it is not paid before \Q$by\E, Ben's place ends\./, "and the day his place ends: $by";
    ok( ( grep { $_->subject eq 'An instalment was missed' } @{ mail_to($victoria) } ), 'and Victoria is alerted' );
    ok !fresh($e_ada)->is_past_due, "Ada's place is not touched";

    deliver( 'invoice.payment_failed', invoice('in_acc_3') );
    is scalar( grep { $_->subject eq 'Your instalment could not be collected' } @{ mail_to($parent) } ), 1,
        'the same failure delivered again is not mailed again';

    deliver( 'invoice.paid', paid('in_acc_3') );
    $ben = fresh($e_ben);
    ok !$ben->is_past_due, 'paying the invoice restores him';
    is $ben->state, 'active', 'active';
    is_deeply [ map { $_->status } @{ rows_of($e_ben) } ], [ 'completed', 'completed', ('pending') x ( $PARTS - 3 ) ], 'and its row is paid';
};

# The decision an admin makes of a request over HTTP: Victoria opens it, decides, and the parked run is queued.
sub decide ( $request, $decision, $note = '' ) {
    my $t = client($victoria);
    $t->get_ok( '/entitlement-decision?request_id=' . $request->id => \%SACP )->status_is(200);
    my $form = $t->tx->res->dom->at('#workflow-content form') or return fail 'no decision form';
    $t->post_ok( $form->attr('action') => \%SACP => form => { request_id => $request->id, decision => $decision, note => $note } )
        ->status_is(302);
    return $t;
}

# A parent asks, over HTTP, to $workflow ('entitlement-refund' or 'entitlement-change') $entitlement; $fields answer
# each step in turn. Returns the client and the run, parked wherever the walk ends.
sub asks ( $workflow, $entitlement, @steps ) {
    my $t = client($parent);
    $t->get_ok( "/$workflow?entitlement_id=" . $entitlement->id => \%SACP )->status_is(200);
    for my $fields (@steps) {
        $t->post_ok( $t->tx->res->dom->at('#workflow-content form')->attr('action') => \%SACP => form => $fields )->status_is(302);
        $t->get_ok( $t->tx->res->headers->location => \%SACP )->status_is(200);
    }
    my ($id) = $t->tx->req->url->path =~ m{/$workflow/([0-9a-f-]{36})/};
    return ( $t, scalar Registry::DAO::WorkflowRun->find( $sdb, { id => $id } ) );
}

my ( $cy_entry, $offer_run );

subtest 'a third child joins the full week, gets a held seat when child 1 drops after approval' => sub {
    # Cy joins the queue of the full week.
    is $weeks[0]->free_units($sdb), 0, 'the first week is full';
    my ( $t, $cart ) = at_cart($cy);
    $t->post_ok( $cart => \%SACP => form => { action => 'join_waitlist', family_member_id => $cy->id, resource_id => $weeks[0]->id } )
        ->status_is(200);
    ($cy_entry) = Registry::DAO::WaitlistEntry->find( $sdb, { resource_id => $weeks[0]->id, family_member_id => $cy->id }, 'id' );
    is $cy_entry->state, 'waiting', 'Cy is waiting';
    is Registry::DAO::WaitlistEntry->position( $sdb, $cy_entry->id ), 1, 'first in line';

    # Ada's parent asks to drop her: the refund waits for an admin.
    my ( $ask, $run ) = asks( 'entitlement-refund', $e_ada, {} );
    my $request = Registry::DAO::EntitlementRequest->for_run( $sdb, $run->id );
    is $request->state, 'pending', 'the drop waits for an admin';
    is $request->outcome->{amount_cents}, 25000, 'to refund all Ada has paid: $250.00';
    is fresh($e_ada)->state, 'active', "and Ada keeps her place meanwhile";
    is scalar @refunds, 0, 'nothing is refunded yet';

    decide( $request, 'approve', 'Fine' );
    is Registry::DAO::EntitlementRequest->for_run( $sdb, $run->id )->state, 'approved', 'Victoria approves it';
    drive($minion);
    ok Registry::DAO::WorkflowRun->find( $sdb, { id => $run->id } )->completed($sdb), "the parent's parked run goes on to its end";
    is scalar @refunds, 1, 'one refund is asked of Stripe';
    is $refunds[0]{amount}, 25000, 'for all she paid so far';
    is $refunds[0]{payment_intent}, $charge->stripe_payment_intent_id, 'of the cart charge';

    # Stripe reports the refund; the stored event ends her place.
    deliver( 'charge.refunded', { id => 'ch_' . $charge->stripe_payment_intent_id, object => 'charge',
        payment_intent => $charge->stripe_payment_intent_id, amount_refunded => 25000,
        refunds => { object => 'list', data => [ { id => 're_acc_1', object => 'refund', amount => 25000, status => 'succeeded',
            payment_intent => $charge->stripe_payment_intent_id } ] } } );
    drive($minion);
    is fresh($e_ada)->state, 'refunded', "Stripe's report ends Ada's place as refunded";
    is $weeks[0]->free_units($sdb), 1, 'and frees her seat';
    is $weeks[0]->free_for_public($sdb), 0, 'which the public cannot take while Cy waits';

    # The sweep offers the seat to Cy: a held seat, in a run only his parent can open.
    my $sweep = $minion->enqueue('waitlist_offers');
    $minion->perform_jobs_in_foreground( { id => $sweep } );
    $cy_entry = Registry::DAO::WaitlistEntry->find( $sdb, { id => $cy_entry->id }, 'id' );
    is $cy_entry->state, 'offered', "Cy is offered Ada's seat";
    is $weeks[0]->free_units($sdb), 0, 'and it is held for him';
    my $hold = Registry::DAO::Hold->find( $sdb, { id => $cy_entry->hold_id }, 'id' );
    my $lasts = DateTime::Format::Pg->parse_timestamptz( $hold->expires_at )->epoch - DateTime::Format::Pg->parse_timestamptz( $cy_entry->offered_at )->epoch;
    ok abs( $lasts - 48 * 3600 ) < 60, "and the hold lasts the 48 hours the week sets ($lasts seconds)";
    $offer_run = Registry::DAO::WorkflowRun->find( $sdb, { id => $cy_entry->workflow_run_id } );
    is $offer_run->data->{user_id}, $parent->id, "the offer's run belongs to his parent";
    is $offer_run->workflow($sdb)->slug, 'session-checkout', 'it is a session checkout';
    my $stranger = client( Test::Registry::Fixtures::create_user( $sdao, { username => 'stray_parent', name => 'Stray Parent',
        email => 'stray@parents.test', user_type => 'parent' } ) );
    $stranger->get_ok( '/session-checkout/' . $offer_run->id . '/cart' => \%SACP )->status_is( 404, 'no one else can open it' );
    my $owner = client($parent);
    $owner->get_ok( '/session-checkout/' . $offer_run->id . '/cart' => \%SACP )->status_is( 200, 'his parent can' );
    ok( ( grep { $_->type eq 'waitlist_offered' } @{ mail_to($parent) } ), 'and was told by email' );
};

my $e_ben_moved;

subtest 'a transfer to the other week settles the difference on the remaining instalments after approval' => sub {
    my $target = current('Camp week 2 early bird');
    my ( $paid, $to_come ) = ( fresh($e_ben)->paid_cents($sdb), 6750 );
    is $paid, 20250, 'Ben has paid three of his four parts';
    my @updates_before = @updates;

    # His parent asks to move him to the second week: the cheapest price he may have there, the early bird's $310.
    my ( $t, $run ) = asks( 'entitlement-change', $e_ben, { target_occurrence_id => $weeks[1]->id }, {} );
    is $run->next_step($sdb)->slug, 'await-approval', 'the move waits for the studio';
    my $request = Registry::DAO::EntitlementRequest->for_run( $sdb, $run->id );
    is $request->kind, 'change', 'a change request';
    is $request->outcome->{offer_version_id}, $target->id, "on the second week's early-bird price";
    is $request->outcome->{difference_cents}, 31000 - $paid - $to_come, '$310 less what he has paid and still owes';
    is $request->outcome->{charge_cents}, 0, 'owing nothing now: the studio charges no fee';
    is $request->outcome->{schedule_delta_cents}, 4000, 'but $40 more on the parts to come';
    is fresh($e_ben)->state, 'active', 'he keeps his place meanwhile';
    is scalar @updates, scalar @updates_before, 'and the schedule at Stripe is not touched';

    decide( $request, 'approve', 'Yes' );
    drive($minion);
    ok Registry::DAO::WorkflowRun->find( $sdb, { id => $run->id } )->completed($sdb), 'the run goes on to its end on its own';

    my $old = fresh($e_ben);
    is $old->state, 'transferred', "Ben's first place ends as transferred";
    ($e_ben_moved) = grep { ( $_->transferred_from_entitlement_id // '' ) eq $old->id }
        Registry::DAO::Entitlement->held_by( $sdb, $ben->id );
    ok $e_ben_moved, 'and a new one holds his place' or return;
    is $e_ben_moved->state, 'active', 'active';
    is $e_ben_moved->offer_version_id, $target->id, 'stamped with the second week\'s version';
    is $e_ben_moved->payer_user_id, $parent->id, 'still paid by his parent';
    is_deeply $e_ben_moved->units( $sdb, $weeks[1]->id ), [1], 'holding a seat in the second week';
    is $weeks[0]->free_units($sdb), 1, "and Ben's seat in the first week is free again (Cy holds the other)";
    is $weeks[1]->free_units($sdb), 12 - 1, 'while the second week has one fewer';
    is_deeply [ map { [ $_->status, $_->amount_cents ] } @{ rows_of($e_ben_moved) } ], [ [ pending => 6750 + 4000 ] ],
        'the last part is now $107.50: the $40 is settled against it';
    is_deeply [ map { [ $_->status, $_->amount_cents ] } @{ rows_of($old) } ], [ map { [ completed => 6750 ] } 1 .. 2 ],
        'the two instalments paid stay on the first place (the first part was the checkout)';
    is $e_ben_moved->paid_cents($sdb), $paid, 'what he paid counts for the new place';
    is scalar @updates, scalar @updates_before + 1, 'the schedule at Stripe is updated once';
    is $updates[-1][1]{proration_behavior}, 'none', 'without proration';
    my ($final) = sort { $b <=> $a } map { /\Aphases\[(\d+)\]/ ? $1 : () } keys $updates[-1][1]->%*;
    is $updates[-1][1]{"phases[$final][items][0][price_data][unit_amount]"}, 6750 + 4000, "Stripe's last part is now billed at \$107.50";
    is $updates[-1][1]{"phases[$final][iterations]"}, 1, 'once';
    is $updates[-1][0], 'sub_sched_acc_1', "on Ben's schedule";
    my $request_after = Registry::DAO::EntitlementRequest->for_run( $sdb, $run->id );
    is $request_after->state, 'approved', 'approved';
    ok( ( grep { $_->type eq 'general' && $_->subject =~ /approved/ } @{ mail_to($parent) } ), 'and the parent was told' );
};

my ( $e_dee, $credit );

subtest 'the teacher marks an absence and staff book the make-up' => sub {
    # Dee's term place: the term is already under way, so it is not on sale and there is no screen to book her
    # into it; the place is granted with a DAO call (the one-time plan of the regular price).
    my $dee = Registry::DAO::Family->add_child( $sdb, $parent->id, { child_name => 'Dee', birth_date => '2017-05-01', grade => '3',
        medical_info => {}, emergency_contact => { name => 'Pat Parent', phone => '555-0100' } } );
    my $price = current('After-school term regular');
    $e_dee = Registry::DAO::Entitlement->grant( $sdb, {
        holder_family_member_id => $dee->id, payer_user_id => $parent->id, offer_version_id => $price->id,
        payment_plan_id => plan_of( $price, 'one_time' )->{id}, starts_at => '2020-01-01T00:00:00Z',
        ends_at => ( $term->occurrence_window($sdb) )[1], resource_id => $term->id, units => 1,
    } );
    my @days = map { $_->{id} } $term->session_days($sdb)->@*;
    ok scalar @days >= 2, 'the term has days behind it' or return;

    # The teacher's register for the first day: Dee is on it.
    my $t = client($teacher);
    $t->get_ok( "/teacher/attendance/$days[0]" => \%SACP )->status_is(200);
    is_deeply [ map { $_->attr('data-entitlement-id') } $t->tx->res->dom->find('[data-entitlement-id]')->each ], [ $e_dee->id ],
        "the register lists Dee, the term's only child";
    $t->post_ok( "/teacher/attendance/$days[0]" => \%SACP => form => { 'marks[' . $e_dee->id . ']' => 'absent' } )->status_is(200);
    is_deeply fresh($e_dee)->day_marks($sdb), { $days[0] => 'absent' }, 'she is marked absent';
    my @credits = fresh($e_dee)->makeup_credits($sdb)->@*;
    is scalar @credits, 1, 'and earns one make-up credit' or return;
    ($credit) = @credits;
    is $credit->holder_family_member_id, $dee->id, 'held by Dee';
    is $credit->offer_version_id, $makeup_version->id, 'for the make-up class';
    is $credit->state, 'active', 'and good to use';

    # The parent may not book it: she calls ahead and staff book.
    my $p = client($parent);
    $p->get_ok( '/makeup-booking?q=Dee' => \%SACP );
    is $p->tx->res->code, 403, 'a parent is turned away from the booking';

    # Staff (the teacher is staff) find the credit by the child's name and book the class a week out.
    my $staff = client($teacher);
    $staff->get_ok( '/makeup-booking?q=Dee' => \%SACP )->status_is(200)->content_like(qr/Dee/);
    my $form = $staff->tx->res->dom->at('#workflow-content form[method=POST]') or return fail 'no credit form';
    $staff->post_ok( $form->attr('action') => \%SACP => form => { credit_id => $credit->id } )->status_is(302);
    $staff->get_ok( $staff->tx->res->headers->location => \%SACP )->status_is(200);
    my @listed = map { $_->attr('value') } $staff->tx->res->dom->find('#workflow-content input[name=occurrence_id]')->each;
    is scalar @listed, 1, 'one make-up class is offered' or return;
    my $wheel = Registry::DAO::Resource->find( $sdb, { id => $listed[0] } );
    my $free  = $wheel->free_units($sdb);
    $staff->post_ok( $staff->tx->res->dom->at('#workflow-content form[method=POST]')->attr('action') => \%SACP
        => form => { occurrence_id => $wheel->id } )->status_is(302);
    $staff->get_ok( $staff->tx->res->headers->location => \%SACP )->status_is(200)->content_like(qr/booked/i);

    is $wheel->free_units($sdb), $free - 1, 'a seat of the make-up class is taken';
    is_deeply Registry::DAO::Entitlement->find( $sdb, { id => $credit->id } )->units( $sdb, $wheel->id ), [1], 'by the credit';
    is fresh($e_dee)->state, 'active', "and Dee's term place is untouched";

    # After-school is sold through the same cart: Fay takes the fall term at the sibling price, Pat's family
    # already holding places, and pays in full.
    my $fay     = Registry::DAO::Family->add_child( $sdb, $parent->id, { child_name => 'Fay', birth_date => '2016-09-01', grade => '3',
        medical_info => {}, emergency_contact => { name => 'Pat Parent', phone => '555-0100' } } );
    my $sibling = current('After-school term sibling');
    ok $fall->on_sale($sdb), 'the fall term is on sale';
    my ( $ct, $cart ) = at_cart($fay);
    $ct->post_ok( $cart => \%SACP => form => { action => 'add_line', family_member_id => $fay->id, resource_id => $fall->id,
        choice => $sibling->id . '/' . plan_of( $sibling, 'one_time' )->{id} } )->status_is(200);
    $ct->post_ok( $cart => \%SACP => form => { action => 'checkout', agree_to_terms => 1,
        terms_version_shown => Registry::Terms::VERSION } )->status_is(302);
    $ct->get_ok( $ct->tx->res->headers->location => \%SACP )->status_is(200);
    submit( $ct, {} );
    my $buy = run_at($cart);
    is_deeply [ map { [ $_->{family_member_id}, $_->{resource_id}, $_->{offer_version_id} ] } $buy->data->{cart_lines}->@* ],
        [ [ $fay->id, $fall->id, $sibling->id ] ], 'the cart holds Fay on the fall term at the sibling price';
    my $pay = $sdao->find( Workflow => { slug => 'session-checkout' } )->get_step( $sdb, { slug => 'payment' } );
    my $out = settle( $buy->process( $sdb, $pay, {} ) );
    ok !$out->{errors}, 'the card form is offered' or diag explain $out;
    is $intents[-1]{amount}, 16000, 'for $160';
    is $intents[-1]{application_fee_amount}, 400, 'carrying 2.5% of it';
    my $paid = Registry::DAO::Payment->find( $sdb, { id => Registry::DAO::WorkflowRun->find( $sdb, { id => $buy->id } )->data->{owed_payment_id} } );
    post_succeeded( $hook, $paid, $ACCOUNT )->status_is(200);
    drive($minion);
    my ($term_place) = Registry::DAO::Entitlement->created_by_payment( $sdb, $paid->id );
    ok $term_place, 'Fay has a place' or return;
    is $term_place->holder_family_member_id, $fay->id, 'held by Fay';
    is $term_place->offer_version_id, $sibling->id, 'on the sibling price';
    is $term_place->state, 'active', 'active';
    is_deeply $term_place->units( $sdb, $fall->id ), [1], 'holding a seat of the fall term';
};

subtest 'the parent and admin dashboards show it all, the storefront lists what is on sale' => sub {
    # Pat's dashboard: each child's place as it now stands.
    my $pt = client($parent);
    $pt->get_ok( '/parent/dashboard/bookings' => \%SACP )->status_is(200);
    my $dom  = $pt->tx->res->dom;
    my $text = sub ($selector) { my $n = $dom->at($selector); $n ? $n->all_text =~ s/\s+/ /gr : '' };
    like $text->( '[data-booking="' . $e_ada->id . '"]' ), qr/Camp week 1.*refunded/, 'Ada, who dropped, shows as refunded';
    my $ben_text = $text->( '[data-booking="' . $e_ben_moved->id . '"]' );
    like $ben_text, qr/Camp week 2.*active/, 'Ben shows in the second week, active';
    like $ben_text, qr/Paid so far: \$202\.50/, 'with what he has paid';
    my ($part) = grep { $_->status eq 'pending' } @{ rows_of($e_ben_moved) };
    like $ben_text, qr/\Q${\ $part->due_date}\E: \$107\.50 \(pending\)/, 'and the part to come, on its due date with its new amount';
    unlike $ben_text, qr/past due|missed/i, 'and nothing missed';
    like $text->( '[data-waitlist="' . $cy_entry->id . '"]' ), qr/A place is being held for Cy/, 'Cy shows his held seat';
    my $dee_text = $text->( '[data-booking="' . $e_dee->id . '"]' );
    like $dee_text, qr/After-school term.*absent/, "Dee's term shows her absence";
    like $dom->all_text =~ s/\s+/ /gr, qr/Make-up wheel/, 'and the make-up class she is booked into';
    like $dom->all_text =~ s/\s+/ /gr, qr/Waitlist Entries\s*1/, 'one child on the waitlist';

    # Victoria's dashboards.
    my $admin = client($victoria);
    my $page  = sub ($path) { $admin->get_ok( "/admin/dashboard/$path" => \%SACP )->status_is(200); $admin->tx->res->body =~ s/<[^>]+>/ /gr =~ s/\s+/ /gr };
    my $programs = $page->('program_overview?range=all');
    like $programs, qr/Summer camp/, 'the program overview lists the camp';
    like $programs, qr/After-school pottery/, 'and the after-school program';
    my $owed = $page->('outstanding_instalments');
    like $owed, qr/Pat Parent.*Ben.*Camp week 2.*4 of 4.*107\.50/, "outstanding instalments: Ben's last part, on the second week";
    unlike $owed, qr/\bAda\b|\bDee\b/, 'and nobody else';
    my $waiting = $page->('waitlist_management');
    like $waiting, qr/Camp week 1.*Cy.*Pat Parent.*Offered/, "the waitlist: Cy's offer on the first week";
    like $page->('pending_requests'), qr/Nothing is waiting for a decision/, 'no requests are waiting: both were decided';

    # The storefront lists the weeks on sale with what is left, and not the term, which started three weeks ago.
    $admin->post_ok( '/admin/sessions/' . $term->id . '/status' => \%SACP => form => { status => 'published' } );
    ok !$term->on_sale($sdb), 'a published term that has started is not on sale';
    my $store = client();
    $store->get_ok( '/' => \%SACP )->status_is(200);
    my $shop = $store->tx->res->body =~ s/<(script|style).*?<\/\1>//gsr =~ s/<[^>]+>/ /gr =~ s/\s+/ /gr;
    like $shop, qr/Camp week 1.*From \$300.*1 spot left.*Camp week 2.*From \$360.*11 spots left/, 'the storefront lists both weeks, from their regular price, with the seats left';
    like $shop, qr/Fall after-school.*From \$180.*11 spots left/s, "and the fall after-school term, from its regular price, a seat taken by Fay";
    unlike $shop, qr/After-school term/, 'and not the term that has started';
    unlike $shop, qr/Make-up wheel/, 'nor the make-up class';
};

subtest 'camp checkout is open in production mode' => sub {
    my $eve = Registry::DAO::Family->add_child( $sdb, $parent->id, { child_name => 'Eve', birth_date => '2017-09-01', grade => '3',
        medical_info => {}, emergency_contact => { name => 'Pat Parent', phone => '555-0100' } } );
    my $price = current('Camp week 2 regular');
    my ( $t, $cart ) = at_cart($eve);
    $t->post_ok( $cart => \%SACP => form => { action => 'add_line', family_member_id => $eve->id, resource_id => $weeks[1]->id,
        choice => $price->id . '/' . plan_of( $price, 'one_time' )->{id} } )->status_is(200);
    $t->post_ok( $cart => \%SACP => form => { action => 'checkout', agree_to_terms => 1,
        terms_version_shown => Registry::Terms::VERSION } )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location => \%SACP )->status_is(200);
    submit( $t, {} );
    my $run  = run_at($cart);
    my $step = $sdao->find( Workflow => { slug => 'session-checkout' } )->get_step( $sdb, { slug => 'payment' } );
    my $made = @intents;

    my $out = do { local $ENV{MOJO_MODE} = 'production'; settle( $run->process( $sdb, $step, {} ) ) };
    ok !$out->{errors}, 'the card form is offered in production' or diag explain $out;
    is scalar @intents, $made + 1, 'and the charge is made at Stripe';
    is $intents[-1]{amount}, 36000, "for Eve's whole price";
    my $payment = Registry::DAO::Payment->find( $sdb, { id => Registry::DAO::WorkflowRun->find( $sdb, { id => $run->id } )->data->{owed_payment_id} } );
    ok $payment, 'registry has the payment' or return;
    is $payment->amount_cents, 36000, 'for that amount';

    post_succeeded( $hook, $payment, $ACCOUNT )->status_is(200);
    drive($minion);
    my ($place) = Registry::DAO::Entitlement->created_by_payment( $sdb, $payment->id );
    ok $place && $place->state eq 'active', 'and her place is made when Stripe confirms it';
};

my $OTHER_SLUG = 'clay_other';

subtest 'another tenant sees none of it' => sub {
    my $other_signup = Registry::DAO::Workflow->find( $db, { slug => 'tenant-signup' } );
    my $processor = Registry::WorkflowProcessor->new( dao => $db );
    my $orun      = $processor->new_run( $other_signup, {
        name => 'Clay Other', subdomain => $OTHER_SLUG, admin_name => 'Other Admin', admin_email => 'admin@clay-other.test',
        admin_username => 'clay_other_admin', admin_user_type => 'admin', profile => { name => 'Clay Other', slug => $OTHER_SLUG },
    } );
    $processor->process_workflow_run_step( $orun, $other_signup->get_step( $db, { slug => $_ } ), {} ) for qw( profile users );
    $processor->process_workflow_run_step( $orun, $other_signup->get_step( $db, { slug => 'review' } ),
        { terms_accepted => 1, offer_version => Registry::PriceOps::PlatformTerms::platform_offers_to_tenants($db)->[0]{id} } );
    $processor->process_workflow_run_step( $orun, $other_signup->get_step( $db, { slug => 'complete' } ), {} );
    $db->query('SET search_path = registry, public');
    my $other_admin = Registry::DAO::User->find( $db, { username => 'clay_other_admin' } );
    my $other_staff = staff_in( $dao, $OTHER_SLUG, username => 'clay_other_staff', name => 'Other Staff', email => 'staff@clay-other.test' );
    my %OTHER = ( Host => "$OTHER_SLUG.localhost" );
    my $odb   = Registry::DAO->new( url => $test_db->uri, schema => $OTHER_SLUG )->db;

    # What a tenant's own data holds of SACP's camp and after-school: counted in one place, so the same probe
    # is run on SACP's schema (it must find plenty) and on the other tenant's (it must find none).
    my $count = sub ( $class, @find ) { sub ($d) { my @rows = $class->find( $d, @find ); scalar @rows } };
    my %seen = (
        entitlements => $count->('Registry::DAO::Entitlement'),
        payments     => $count->('Registry::DAO::Payment'),
        children     => $count->('Registry::DAO::FamilyMember'),
        sessions     => sub ($d) { scalar grep { $_->name =~ /^(?:Camp week|After-school term)/ } Registry::DAO::Resource->find($d) },
        offers       => $count->( 'Registry::DAO::Offer', { name => 'Camp week 1 regular' } ),
        waitlist     => $count->( 'Registry::DAO::WaitlistEntry', {}, 'id' ),
        requests     => $count->('Registry::DAO::EntitlementRequest'),
        mail         => $count->('Registry::DAO::Notification'),
    );
    for my $what ( sort keys %seen ) {
        ok $seen{$what}->($sdb) > 0, "SACP's own $what are there to be found";
        is $seen{$what}->($odb), 0, "and the other tenant's data holds no $what of it";
    }

    # What a studio's people see of SACP's families and money through the dashboards and the storefront.
    my $MARKERS = qr/Pat Parent|pat\@parents\.test|\bBen\b|\bCy\b|\bAda\b|\bDee\b|Camp week|After-school|Summer camp|Make-up/;
    my $pages = sub ( $user, $host ) {
        my $c = client($user);
        my $found = '';
        for my $path ( map { "/admin/dashboard/$_" } 'program_overview?range=all', qw( outstanding_instalments waitlist_management
            pending_requests recent_notifications todays_events ) ) {
            $c->get_ok( $path => $host );
            $found .= $c->tx->res->body =~ s/<[^>]+>/ /gr;
        }
        return $found;
    };
    like $pages->( $victoria, \%SACP ), $MARKERS, "SACP's own admin sees them (so the probe can fail)";
    unlike $pages->( $other_admin, \%OTHER ), $MARKERS, "the other tenant's admin sees none of it on its dashboards";

    my $shop = sub ($host) { my $c = client(); $c->get_ok( '/' => $host ); $c->tx->res->body =~ s/<(script|style).*?<\/\1>//gsr =~ s/<[^>]+>/ /gr };
    like $shop->( \%SACP ), qr/Camp week 1/, "SACP's storefront lists the camp";
    unlike $shop->( \%OTHER ), qr/Camp week|After-school|Summer camp/, "the other tenant's storefront lists none of it";

    # Its staff and admin are refused SACP's roster, and SACP's people are not its own.
    my @days = map { $_->{id} } $term->session_days($sdb)->@*;
    for my $who ( $other_admin, $other_staff ) {
        my $c = client($who);
        $c->get_ok( "/teacher/attendance/$days[0]" => \%SACP )->status_is( 403, 'the other tenant\'s ' . $who->username . ' may not open SACP\'s register' );
        $c->get_ok( "/teacher/attendance/$days[0]" => \%OTHER );
        isnt $c->tx->res->code, 200, 'nor find it on its own host';
        unlike $c->tx->res->body, qr/Dee/, 'with no child shown';
    }
    # And it may not write to SACP either: taking the fall term off sale is refused, and it stays on sale.
    my $writer = client($other_admin);
    $writer->post_ok( '/admin/sessions/' . $fall->id . '/status' => \%SACP => form => { status => 'draft' } )
        ->status_is( 403, "the other tenant's admin may not change SACP's sessions" );
    ok $fall->on_sale($sdb), 'and the fall term is still on sale';

    my $pat = client($parent);
    $pat->get_ok( '/parent/dashboard/bookings' => \%OTHER );
    isnt $pat->tx->res->code, 200, "SACP's parent is not let in to the other tenant's bookings";
    unlike $pat->tx->res->body, qr/Camp week|\bBen\b/, 'and sees none of her children there';
};

done_testing;
