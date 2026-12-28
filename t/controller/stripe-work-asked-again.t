#!/usr/bin/env perl
# ABOUTME: Stripe work that fails after a step has saved what it did (a refund, new instalment amounts) is asked again until it is done, once.
# ABOUTME: Over HTTP and through the run's job, never by calling a step. Only the request to Stripe is stood in for, with its keys as Stripe keeps them.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Mojo::JSON qw( encode_json );
use Mojo::Promise;
use Test::More;
use Test::Registry::Change qw( paid_for );
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as days_from_now import_all_workflows join_tenant );
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::Mojo;
use Test::Registry::Offers qw( instalment_plan offer_terms );
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::SessionCheckout qw( started_charge );
use Test::Registry::Sessions qw( held_cart make_session session_offer );
use Test::Registry::StripeSchedule qw( phases_of );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::Offer;
use Registry::DAO::Payment;
use Registry::DAO::Resource;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowRunStep;
use Registry::Terms;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
Test::Registry::Fixtures::platform_seller($db);
$db->query(q{UPDATE registry.tenants SET stripe_charges_enabled = true, stripe_details_submitted = true WHERE slug = 'registry'});
give_tenant_terms( $db, 'registry', { rate => '0.025' } );

# Stripe. A key that was answered gets the same answer again, and is refused with anything else. While $STRIPE is down
# nothing arrives; while it is mute it does what a POST asks and the answer is lost.
my $STRIPE = 'up';
my ( %ANSWERED, %SCHEDULE, @refunds, @reprices );

my sub answer ( $method, $path, $p ) {
    if ( $path eq 'refunds' ) {
        push @refunds, {%$p};
        return { id => 're_again_' . @refunds, object => 'refund', amount => $p->{amount}, currency => 'usd',
            payment_intent => $p->{payment_intent}, status => 'succeeded' };
    }
    if ( my ($intent) = $path =~ m{\Apayment_intents/(\w[\w-]*)\z} ) {
        my ($amount) = $db->query( 'SELECT amount_cents FROM payments WHERE stripe_payment_intent_id = ?', $intent )->array->@*;
        my $back = 0;
        $back += $_->{amount} for grep { $_->{payment_intent} eq $intent } @refunds;
        return { id => $intent, object => 'payment_intent', customer => 'cus_again', payment_method => 'pm_again',
            latest_charge => { id => "ch_$intent", object => 'charge', amount => $amount, amount_refunded => $back } };
    }
    return { id => 'prod_again', object => 'product' } if $path eq 'products';
    return { data => [] } if $path eq 'subscription_schedules' && $method eq 'GET';
    if ( $path eq 'subscription_schedules' ) {
        my $id = 'sub_sched_again_' . ( 1 + keys %SCHEDULE );
        return $SCHEDULE{$id} = { id => $id, object => 'subscription_schedule', status => 'not_started', current_phase => undef,
            metadata => { entitlement_id => $p->{'metadata[entitlement_id]'} }, phases => phases_of($p) };
    }
    if ( my ($id) = $path =~ m{\Asubscription_schedules/(\w+)\z} ) {
        my $now = $SCHEDULE{$id};
        return $now if $method eq 'GET';
        push @reprices, {%$p};
        $now->{metadata}{entitlement_id} = $p->{'metadata[entitlement_id]'} if $p->{'metadata[entitlement_id]'};
        $now->{phases} = phases_of( { %$p, start_date => $p->{'phases[0][start_date]'} } ) if $p->{'phases[0][iterations]'};
        return $now;
    }
    die "Stripe was asked for $method $path, which this test does not know\n";
}

{
    no warnings 'redefine';
    *Registry::Service::Stripe::_request_async = sub ( $self, $method, $path, $p = {}, $key = undef, $on_platform = 0 ) {
        return Mojo::Promise->reject("Stripe api_error: Stripe cannot be reached\n") if $STRIPE eq 'down';
        my $sent = encode_json( [ $path, map { ( $_ => $p->{$_} ) } sort keys %$p ] );
        my $kept = defined $key ? $ANSWERED{$key} : undef;
        return Mojo::Promise->reject("Stripe idempotency_error: the key $key was used with other parameters\n") if $kept && $kept->{sent} ne $sent;
        my $answer = $kept ? $kept->{answer} : answer( $method, $path, $p );
        $ANSWERED{$key} = { sent => $sent, answer => $answer } if defined $key;
        return $STRIPE eq 'mute' && $method eq 'POST' ? Mojo::Promise->reject("Stripe api_error: no answer in time\n") : Mojo::Promise->resolve($answer);
    };
}

my $minion = Test::Registry::Mojo->new('Registry')->app->minion;
my $made   = 0;

my sub member ($role) {
    my $n    = ++$made;
    my $user = Test::Registry::Fixtures::create_user( $dao, {
        username => "again_$n", name => "Again $n", email => "again_$n\@again.test", user_type => $role } );
    join_tenant( $dao, $user, $role );
    return $user;
}
my $admin = member('admin');

my sub client ($user) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->log->level('fatal');
    authenticate_as( $t, $user );
    return $t;
}
$minion->app->log->level('fatal');

my sub reload ($run) { return Registry::DAO::WorkflowRun->find( $db, { id => $run->id } ) }
my sub waits_at ($run) { my $next = reload($run)->next_step($db); return $next ? $next->slug : 'nothing' }
my sub outcomes_of ( $run, $step ) {
    return [ map { $_->outcome } grep { $_->step eq $step } Registry::DAO::WorkflowRunStep->of_run( $db, $run->id )->@* ];
}
my sub alerts_for ($run) {
    return $db->query( q{SELECT count(*) FROM notifications WHERE user_id = ? AND channel = 'email' AND subject LIKE 'A background task stopped%'
        AND metadata->>'workflow_run_id' = ?}, $admin->id, $run->id )->array->[0];
}

# The jobs that drive $run, oldest first.
my sub jobs_of ($run) {
    return [ sort { $a->{id} <=> $b->{id} } grep { $_->{args}[0]{run_id} eq $run->id }
        $minion->backend->list_jobs( 0, 1000, { tasks => ['continue_workflow_run'] } )->{jobs}->@* ];
}

# One attempt of this job, as when Minion's wait before it is over. Gives the job after it.
my sub attempt ($id) {
    $db->query( 'UPDATE minion_jobs SET delayed = now() WHERE id = ?', $id );
    $minion->perform_jobs_in_foreground( { id => $id } );
    return $minion->job($id)->info;
}

# A job for $run, as the webhook of its payment queues it.
my sub queued ($run) {
    return $minion->enqueue( continue_workflow_run => [ { tenant => 'registry', run_id => $run->id } ], { attempts => 3 } );
}

# The text of the page's own part, on one line.
my sub text ($t) {
    my $part = $t->tx->res->dom->at('#workflow-content') or return 'no page';
    return $part->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr;
}

# The place that $c's child or person may move to, at $price, and the change policy that lists it.
my sub target ( $price, %terms ) {
    my $to = session_offer( $db, scalar make_session($db), price_cents => $price, policies => { refund => { kind => 'none' }, missed_payment => { kind => 'keep_and_owe' } }, %terms );
    return ( $to->covered_resources($db)->[0], { kind => 'window', window_hours => 48, fee_cents => 0,
        targets => { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' } );
}

# A booking of $300 that may move to a place of $270, for this fee.
my sub paid_booking ( $fee = 0 ) {
    my ( $to, $change ) = target(27000);
    $change->{fee_cents} = $fee;
    my $session = scalar make_session($db);
    my $version = session_offer( $db, $session, price_cents => 30000,
        policies => { refund => { kind => 'none' }, missed_payment => { kind => 'end' }, change => $change } );
    my $person = member('parent');
    my $e = Registry::DAO::Entitlement->grant( $db, { holder_user_id => $person->id, offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $session->id, units => 1, paid_for( $db, 'registry', $person->id, 30000 ) } );
    return { person => $person, entitlement => $e, to => $to };
}

# A child's booking of $270 in three parts, the first paid, that may move to a place of $300.
my sub instalment_booking () {
    my ( $to, $change ) = target( 30000, payment_plans => [ instalment_plan( count => 3 ) ] );
    my $person = member('parent');
    my $c = instalment_checkout( $db, slug => 'registry', price_cents => 27000, count => 3, parent => $person->id, change => $change );
    my $schedule = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} );
    return { person => $person, entitlement => $c->{entitlement}, to => $to, schedule => $schedule };
}
my sub owed ($c) {
    return $db->query( 'SELECT amount_cents FROM payments WHERE stripe_schedule_id = ? ORDER BY instalment_seq', $c->{schedule} )->arrays->flatten->to_array;
}
my sub moved ($c) { return $db->query( 'SELECT id FROM entitlements WHERE transferred_from_entitlement_id = ?', $c->{entitlement}->id )->arrays->flatten->to_array }

# $c's person walks the change up to the page that makes it, or to its payment when it has a fee. Gives their browser and the run.
my sub up_to_the_move ( $c, $e = $c->{entitlement}, $to = $c->{to} ) {
    my $t = client( $c->{person} );
    $t->get_ok( '/entitlement-change?entitlement_id=' . $e->id )->status_is(200);
    for my $fields ( { target_occurrence_id => $to->id }, {}, {} ) {
        $t->post_ok( $t->tx->res->dom->at('#workflow-content form')->attr('action') => form => $fields )->status_is(302);
        $t->get_ok( $t->tx->res->headers->location )->status_is(200);
    }
    my ($id) = $t->tx->req->url->path =~ m{/entitlement-change/([0-9a-f-]{36})/(?:pay|complete-change)\z} or die 'the walk did not reach the move';
    return ( $t, Registry::DAO::WorkflowRun->find( $db, { id => $id } ) );
}

my $MOVED  = 'Your booking has moved You are booked into the new time you chose.';
my $REFUND = 'We are still sending your refund of $30.00.';
my $PARTS  = 'We are still updating the payments you have left to match your new booking.';
my $WAIT   = 'You do not need to do anything, or pay again.';
my $HALTED = 'This is taking longer than it should. The tenant has been told and will finish it for you.';

subtest 'a refund that fails is made by a later attempt, once' => sub {
    my $c = paid_booking();
    my ( $t, $run ) = up_to_the_move($c);
    my $url = '/entitlement-change/' . $run->id;
    my $asked = @refunds;

    $STRIPE = 'down';
    $t->post_ok("$url/complete-change")->status_is(200);
    is scalar moved($c)->@*, 1, 'the booking has moved';
    like text($t), qr/\Q$MOVED $REFUND $WAIT\E/, 'and the page says so, and that the refund is still to come';
    unlike $t->tx->res->body, qr/Move my booking|You have paid|comes back to you/, 'and no longer offers the move';
    is waits_at($run), 'complete-change', 'the run stays where it can be driven again';
    is_deeply outcomes_of( $run, 'complete-change' ), ['stayed'], 'and its record says so';
    my $jobs = jobs_of($run);
    is scalar @$jobs, 1, 'one job is queued' or return;

    $t->get_ok("$url/complete-change")->status_is(200);
    like text($t), qr/\Q$MOVED $REFUND $WAIT\E/, 'the page says the same when it is loaded again';
    $t->get_ok('/entitlement-change')->status_is(200);
    like text($t), qr/\Q$MOVED $REFUND $WAIT\E/, 'and when they come back to the address of the workflow';
    is scalar jobs_of($run)->@*, 1, 'looking queues nothing';

    my $job = attempt( $jobs->[0]{id} );
    is_deeply [ $job->@{qw( state retries )} ], [ 'inactive', 1 ], 'an attempt that fails is tried again by Minion';
    is waits_at($run), 'complete-change', 'with the run where it was';
    is alerts_for($run), 0, 'and nobody is told yet';

    $STRIPE = 'up';
    $job = attempt( $job->{id} );
    is $job->{state}, 'finished', 'the attempt that finds Stripe back finishes';
    is scalar @refunds, $asked + 1, 'one refund was made' or return;
    is $refunds[-1]{amount}, 3000, 'of $30';
    ok reload($run)->completed($db), 'and the run is finished';
    is_deeply outcomes_of( $run, 'complete-change' ), [qw( stayed stayed moved )], 'the record has every attempt';
    is scalar moved($c)->@*, 1, 'the booking moved once';
    my ($now) = Registry::DAO::Entitlement->find( $db, { id => moved($c)->[0] } );
    is $now->paid_cents($db), 27000, 'and has paid the new price';

    for my $step (qw( complete-change done )) {
        $t->get_ok("$url/$step")->status_is(200);
        is text($t), $MOVED, "$step now shows the normal end";
    }
    attempt( queued($run) );
    is scalar @refunds, $asked + 1, 'another job refunds nothing';
};

subtest 'a refund whose answer was lost is not made twice' => sub {
    my $c = paid_booking();
    my ( $t, $run ) = up_to_the_move($c);
    my $asked = @refunds;
    $STRIPE = 'mute';
    $t->post_ok( '/entitlement-change/' . $run->id . '/complete-change' )->status_is(200);
    $STRIPE = 'up';
    is scalar @refunds, $asked + 1, 'Stripe made the refund';
    is waits_at($run), 'complete-change', 'and Registry does not know it';
    my ($job) = jobs_of($run)->@*;
    ok $job, 'a job is queued' or return;
    attempt( $job->{id} );
    is scalar @refunds, $asked + 1, 'asked again under its key, Stripe makes no second one';
    ok reload($run)->completed($db), 'and the run is finished';
};

subtest 'a refund that never succeeds is put before the admins' => sub {
    my $c = paid_booking();
    my ( $t, $run ) = up_to_the_move($c);
    $STRIPE = 'down';
    $t->post_ok( '/entitlement-change/' . $run->id . '/complete-change' )->status_is(200);
    my ($job) = jobs_of($run)->@*;
    ok $job, 'a job is queued' or return;
    $job = attempt( $job->{id} ) for 1 .. 3;
    $STRIPE = 'up';
    is $job->{state}, 'failed', 'the job gives up after its last attempt';
    is alerts_for($run), 1, 'and the admins are told, once';
    $t->get_ok( '/entitlement-change/' . $run->id . '/complete-change' )->status_is(200);
    like text($t), qr/\Q$MOVED $REFUND $HALTED $WAIT\E/, 'the page says that the tenant was told';

    # Nothing else is lost: driven again, by hand, it still finishes.
    my $asked = @refunds;
    is attempt( queued($run) )->{state}, 'finished', 'a new job finishes the run';
    is scalar @refunds, $asked + 1, 'with the one refund';
};

subtest 'a change that only a job makes is asked again too' => sub {
    my $c = paid_booking();
    my ( $t, $run ) = up_to_the_move($c);
    my $asked = @refunds;
    $STRIPE = 'down';
    my $job = attempt( queued($run) );
    is_deeply [ $job->@{qw( state retries )} ], [ 'inactive', 1 ], 'the attempt fails, so Minion tries again';
    is scalar moved($c)->@*, 1, 'the booking has moved';
    $STRIPE = 'up';
    is attempt( $job->{id} )->{state}, 'finished', 'the next attempt finishes';
    is scalar @refunds, $asked + 1, 'and makes the refund';
    is scalar moved($c)->@*, 1, 'the booking moved once';
};

subtest 'instalments that Stripe could not be told of are updated by a later attempt, once' => sub {
    my $c = instalment_booking();
    is_deeply owed($c), [ 9000, 9000 ], 'two parts of $90 are still to come';
    my ( $t, $run ) = up_to_the_move($c);
    my $url = '/entitlement-change/' . $run->id . '/complete-change';
    my $asked = @reprices;
    $STRIPE = 'down';
    $t->post_ok($url)->status_is(200);
    like text($t), qr/\Q$MOVED $PARTS $WAIT\E/, 'the page says that the payments left are still to be updated';
    is_deeply owed($c), [ 9000, 9000 ], 'they are as Stripe has them';
    is waits_at($run), 'complete-change', 'and the run stays';
    my ($job) = jobs_of($run)->@*;
    ok $job, 'one job is queued' or return;
    $job = attempt( $job->{id} );
    is $job->{state}, 'inactive', 'an attempt that fails is tried again';
    $STRIPE = 'up';
    is attempt( $job->{id} )->{state}, 'finished', 'and a later one finishes';
    is_deeply owed($c), [ 10500, 10500 ], 'with the $30 on the two parts';
    is scalar @reprices, $asked + 1, 'Stripe was told once';
    is scalar moved($c)->@*, 1, 'the booking moved once';
    $t->get_ok($url)->status_is(200);
    is text($t), $MOVED, 'the page shows the normal end';
};

subtest 'a paid change that cannot be made is refunded by a later attempt, and says why' => sub {
    my $c = paid_booking(1000);
    my ( $t, $run ) = up_to_the_move($c);
    my $pay     = $run->next_step($db);
    $run->update_data( $db, { payment_user_id => $c->{person}->id } );    # as the step has it when it starts the charge
    my $payment = started_charge( $db, $run, $pay );
    $payment->mark_completed( $db, $payment->stripe_payment_intent_id );
    $db->query( 'UPDATE workflow_runs SET latest_step_id = ? WHERE id = ?', $pay->id, $run->id );
    $db->query( q{UPDATE events SET status = 'closed' WHERE session_resource_id = ?}, $c->{to}->id );
    my $url   = '/entitlement-change/' . $run->id . '/complete-change';
    my $why   = 'Your change could not be made: the place you chose is no longer on sale, so your booking has not moved. Your payment of $10.00 is being refunded in full.';
    my $asked = @refunds;
    $STRIPE = 'down';
    $t->post_ok($url)->status_is(302);
    for my $when ( 'at once', 'when loaded again' ) {
        $t->get_ok($url)->status_is(200);
        is text($t), $why, "the page says why, and once, $when";
    }
    my ($job) = jobs_of($run)->@*;
    ok $job, 'one job is queued' or return;
    is attempt( $job->{id} )->{state}, 'inactive', 'an attempt that fails is tried again';
    $STRIPE = 'up';
    is attempt( $job->{id} )->{state}, 'finished', 'a later one finishes';
    is scalar @refunds, $asked + 1, 'with one refund';
    is_deeply moved($c), [], 'and the booking has not moved';
};

subtest 'the person and then the job make one refund' => sub {
    my $c = paid_booking();
    my ( $t, $run ) = up_to_the_move($c);
    my $url = '/entitlement-change/' . $run->id . '/complete-change';
    my $asked = @refunds;
    $STRIPE = 'down';
    $t->post_ok($url)->status_is(200);
    $STRIPE = 'up';
    $t->post_ok($url)->status_is(302)->header_like( Location => qr{/done\z}, 'the person sends the form again, Stripe is back, and they are led to the end' );
    my ($job) = jobs_of($run)->@*;
    ok $job, 'a job is queued' or return;
    is attempt( $job->{id} )->{state}, 'finished', 'the job that was queued finds nothing to do';
    is scalar @refunds, $asked + 1, 'one refund was made';
    ok reload($run)->completed($db), 'and the run is finished';
};

subtest 'a booking is not changed again while the last change is unfinished' => sub {
    for my $case ( [ 'a refund', paid_booking() ], [ 'new instalments', instalment_booking() ] ) {
        my ( $what, $c ) = @$case;
        my ( $t, $run ) = up_to_the_move($c);
        $STRIPE = 'down';
        $t->post_ok( '/entitlement-change/' . $run->id . '/complete-change' )->status_is(200);
        $STRIPE = 'up';
        my $e = Registry::DAO::Entitlement->find( $db, { id => moved($c)->[0] } );
        # Counted now, what the first change still owes would be given back a second time.
        my $again = 'Registry::DAO::WorkflowSteps::ChooseChangeTarget';
        like $again->outstanding( $db, $e ) // 'nothing', qr/last change .* is still being finished; try again shortly/, "$what: a second change must wait";
        attempt( queued($run) );
        is $again->outstanding( $db, $e ), undef, "$what: and may be made once the first is finished";
    }
};

# A payment that settles after its seats are gone: the two checkouts refund it, and say why with their own errors.
subtest 'a checkout whose refund fails is asked again' => sub {
    my $person  = member('parent');
    my ( $kid, $sib ) = map { Registry::DAO::FamilyMember->create( $db, { family_id => $person->id, child_name => $_, birth_date => '2016-01-01' } ) } qw( Kid Sib );
    my $session = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 2 );
    my $version = session_offer( $db, $session, price_cents => 30000 );
    my ( $run, $pay ) = held_cart( $dao, $person->id, map { [ $_->id, $session->id, $version->id, 'pay' ] } $kid, $sib );
    $run->update_data( $db, { user => { id => $person->id } } );
    my $payment = started_charge( $db, $run, $pay );
    $payment->mark_completed( $db, $payment->stripe_payment_intent_id );
    $db->query( q{UPDATE workflow_runs SET latest_step_id = ? WHERE id = ?}, $pay->id, $run->id );
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id::text = ?},
        reload($run)->data->{cart_holds}{ $sib->id . ':' . $session->id } );
    my $other = Registry::DAO::FamilyMember->create( $db, { family_id => member('parent')->id, child_name => 'Stranger', birth_date => '2016-01-01' } );
    Registry::DAO::Entitlement->grant( $db, { holder_family_member_id => $other->id, payer_user_id => $other->family_id,
        offer_version_id => $version->id, payment_plan_id => 'pay', starts_at => 'now', resource_id => $session->id, units => 1 } );

    my $t     = client($person);
    my $asked = @refunds;
    $STRIPE = 'down';
    $t->post_ok( '/session-checkout/' . $run->id . '/complete' )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->status_is(200)->content_like( qr/Kid is booked\. Sib could not be booked; \$300\.00 for Sib is being refunded/ );
    is waits_at($run), 'complete', 'the run stays';
    is_deeply outcomes_of( $run, 'complete' ), ['refused'], 'with an outcome that did not move on';
    my $jobs = jobs_of($run);
    is scalar @$jobs, 1, 'one job is queued' or return;
    is attempt( $jobs->[0]{id} )->{state}, 'inactive', 'an attempt that fails is tried again';
    $STRIPE = 'up';
    is attempt( $jobs->[0]{id} )->{state}, 'finished', 'a later one finishes';
    is scalar @refunds, $asked + 1, 'with one refund';
    ok reload($run)->completed($db), 'and the run is finished';
};

subtest 'a class booking whose refund fails is asked again' => sub {
    my $person  = member('parent');
    my $teacher = member('staff');
    my $n       = ++$made;
    my $class   = Test::Registry::Fixtures::create_project( $db, { name => "Again class $n", slug => "again-class-$n" } );
    my $room    = Test::Registry::Fixtures::create_location( $db, { name => "Again room $n", slug => "again-room-$n", time_zone => 'America/New_York' } );
    my $event   = $db->insert( 'events', { project_id => $class->id, location_id => $room->id, teacher_id => $teacher->id,
        time => \"now() + interval '7 days'", duration => 90, status => 'published', capacity => 4 }, { returning => 'id' } )->hash->{id};
    my $version = Registry::DAO::Offer->create( $db, { name => "Again offer $n" } )->draft( $db, offer_terms( undef, class_project_id => $class->id,
        policies => { refund => { kind => 'none' }, expiry => { kind => 'end_of_occurrence' } } ) )->publish($db);
    my $occurrence = Registry::DAO::Resource->for_occurrence( $db, $event );
    my $workflow   = $dao->find( Workflow => { slug => 'in-studio-booking' } );
    my $run        = $workflow->new_run($db);
    $run->update_data( $db, { user => { id => $person->id, name => $person->name }, user_id => $person->id, __tenant_slug => 'registry' } );
    for my $pair ( [ occurrence => { occurrence_id => $occurrence->id } ],
        [ offer => { offer_version_id => $version->id, count => 1, agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } ],
        [ account => { action => 'continue_logged_in' } ], [ hold => {} ] ) {
        my $r = $run->process( $db, $workflow->get_step( $db, { slug => $pair->[0] } ), $pair->[1] );
        die "$pair->[0] refused: $r->{errors}[0]" if $r->{errors};
    }
    my $pay     = $workflow->get_step( $db, { slug => 'payment' } );
    my $payment = started_charge( $db, reload($run), $pay );
    $payment->mark_completed( $db, $payment->stripe_payment_intent_id );
    $db->query( 'UPDATE workflow_runs SET latest_step_id = ? WHERE id = ?', $pay->id, $run->id );
    $db->query( q{UPDATE events SET time = now() - interval '1 hour' WHERE id = ?}, $event );

    my $t     = client($person);
    my $asked = @refunds;
    $STRIPE = 'down';
    $t->post_ok( '/in-studio-booking/' . $run->id . '/complete' )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->status_is(200)->content_like(qr/you are not booked\. Your payment of \$\d+\.\d\d is being refunded in full/);
    is_deeply outcomes_of( $run, 'complete' ), ['refused'], 'the step did not move on';
    my $jobs = jobs_of($run);
    is scalar @$jobs, 1, 'one job is queued' or return;
    is attempt( $jobs->[0]{id} )->{state}, 'inactive', 'an attempt that fails is tried again';
    $STRIPE = 'up';
    is attempt( $jobs->[0]{id} )->{state}, 'finished', 'a later one finishes';
    is scalar @refunds, $asked + 1, 'with one refund';
    is waits_at($run), 'complete', 'and the run stays on the page that says why';
};

done_testing;
