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
        return { object => 'list', data => [ reverse grep { $_->{payment_intent} eq $p->{payment_intent} } @refunds ] } if $method eq 'GET';
        push @refunds, { id => 're_again_' . ( 1 + @refunds ), object => 'refund', amount => $p->{amount}, currency => 'usd', created => time,
            payment_intent => $p->{payment_intent}, status => 'succeeded', metadata => { map { /\Ametadata\[(\w+)\]\z/ ? ( $1 => $p->{$_} ) : () } keys %$p } };
        return $refunds[-1];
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
    $t->app->log->level( $ENV{SAY} // 'fatal' );
    authenticate_as( $t, $user );
    return $t;
}
$minion->app->log->level( $ENV{SAY} // 'fatal' );

my sub reload ($run) { return Registry::DAO::WorkflowRun->find( $db, { id => $run->id } ) }
my sub waits_at ($run) { my $next = reload($run)->next_step($db); return $next ? $next->slug : 'nothing' }
my sub outcomes_of ( $run, $step ) {
    return [ map { $_->outcome } grep { $_->step eq $step } Registry::DAO::WorkflowRunStep->of_run( $db, $run->id )->@* ];
}
my sub alerts_for ($run) {
    return $db->query( q{SELECT count(*) FROM notifications WHERE user_id = ? AND channel = 'email' AND subject LIKE '%it needs you'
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

my sub lives ( $code, $name ) { my $ok = eval { $code->(); 1 }; return ok( $ok, $name ) || diag $@ }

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
    $job = attempt( $job->{id} ) for 1 .. 10;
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


# The change's page is halted: its person sent it, and the job gave up.
my sub halted_change ( $c = paid_booking() ) {
    my ( $t, $run ) = up_to_the_move($c);
    $STRIPE = 'down';
    $t->post_ok( '/entitlement-change/' . $run->id . '/complete-change' )->status_is(200);
    my ($job) = jobs_of($run)->@*;
    attempt( $job->{id} ) for 1 .. 10;
    $STRIPE = 'up';
    return ( $t, $run );
}
my sub paid_now ($c) { return Registry::DAO::Entitlement->find( $db, { id => moved($c)->[0] // $c->{entitlement}->id } )->paid_cents($db) }
my sub waiting ($run) { return grep { $_->{state} =~ /active/ } jobs_of($run)->@* }

# The admin opens the change, and presses the button of this choice on the page that is open.
my sub opened ($run) {
    my $t = client($admin);
    $t->get_ok( '/entitlement-decision?change=' . $run->id )->status_is(200);
    return $t;
}
my sub press ( $t, $choice, %also ) {
    my $input = $t->tx->res->dom->at(qq{input[name="choice"][value="$choice"]}) or return fail "the page offers $choice";
    my $form  = $input->ancestors('form')->first;
    return $t->post_ok( $form->attr('action') => form => { ( map { $_->{name} => $_->{value} } $form->find('input[type="hidden"]')->map('attr')->each ), %also } );
}

# A refund that an admin makes in Stripe, and Stripe's report of it, as its webhook stores it and its run applies it.
my sub refunded_in_stripe ( $run, $cents = 3000 ) {
    my $payment = Registry::DAO::Payment->find( $db, { id => reload($run)->data->{change_refund}{refunds}[0]{payment_id} } );
    push @refunds, { id => 're_hand_' . ( 1 + @refunds ), object => 'refund', amount => $cents, currency => 'usd', created => time,
        payment_intent => $payment->stripe_payment_intent_id, status => 'succeeded', metadata => {} };
    return $refunds[-1];
}
my sub reported ($refund) {
    Registry::DAO::Entitlement->take_back( $db, { id => $refund->{id}, amount => $refund->{amount}, payment_intent => $refund->{payment_intent},
        ended_as => 'refunded', noun => 'refund', asked => $refund->{metadata}{entitlement_id} } );
}

subtest 'the alert of a halt leads an admin to the change, who has it tried again' => sub {
    my $c = paid_booking();
    my ( undef, $run ) = halted_change($c);
    my $alerts = $db->query( q{SELECT subject, message FROM notifications WHERE user_id = ? AND metadata->>'workflow_run_id' = ?}, $admin->id, $run->id )->hashes;
    is scalar @$alerts, 1, 'the admin has one alert' or return;
    is $alerts->[0]{subject}, 'A refund of $30.00 was not made: it needs you', 'which says how much';
    my $id = $run->id;
    my $says = qr/Registry has not refunded the \$30\.00 it owes\. Stripe could not be reached, or could not answer\. Open https:\S+\/entitlement-decision\?change=\Q$id\E to have Registry try again\..*Do not do both/;
    like $alerts->[0]{message}, $says, 'why, where to go, and not to do it twice';

    my $t = opened($run);
    my $name = $c->{person}->name;
    like text($t), qr/A change Registry could not finish \Q$name\E, /, 'the page says whose booking it is';
    like text($t), qr/The booking has moved\. What is left: A refund of \$30\.00 on the payment of \$300\.00 \(\S+ in Stripe\)\. Why it stopped: Stripe could not be reached, or could not answer\./,
        'what is left, and why it stopped';
    $t->get_ok('/entitlement-decision')->status_is(200)->element_exists( qq{a[href="/entitlement-decision?change=$id"]}, 'and the queue has it' );

    my $two = opened($run);
    $t = opened($run);
    my $asked = @refunds;
    for my $each ( $t, $two ) {
        press( $each, 'again' )->status_is(302);
        $each->get_ok( $each->tx->res->headers->location )->content_like(qr/Registry is trying again/);
    }
    is scalar waiting($run), 1, 'however often it is pressed, one job waits';
    is attempt( ( waiting($run) )[0]{id} )->{state}, 'finished', 'which finishes the change';
    is scalar @refunds, $asked + 1, 'with one refund';
    ok reload($run)->completed($db), 'and the run is finished';
    $t = opened($run);
    is text($t), 'This change is finished There is nothing left to do.', 'the page then says so';
    $t->element_exists_not( '#workflow-content form', 'and offers nothing' );
};

subtest 'only an admin of the tenant opens it, asked on each request' => sub {
    my $c = paid_booking();
    my ( $theirs, $run ) = halted_change($c);
    for my $who ( $c->{person}, member('staff') ) {
        client($who)->get_ok( '/entitlement-decision?change=' . $run->id );
        my $t = client($who);
        isnt $t->get_ok( '/entitlement-decision?change=' . $run->id )->tx->res->code, 200, 'not ' . $who->name;
    }
    my $was = member('admin');
    my $t   = client($was);
    $t->get_ok( '/entitlement-decision?change=' . $run->id )->status_is(200);
    my $form = $t->tx->res->dom->at('#workflow-content form')->attr('action');
    $db->query( q{UPDATE registry.tenant_users SET role = 'staff' WHERE user_id = ?}, $was->id );
    $t->post_ok( $form => form => { change => $run->id, choice => 'again' } );
    isnt $t->tx->res->code, 302, 'an admin who is none any more is refused on the page that is open';
    is scalar waiting($run), 0, 'and queues nothing';
    my $now  = client( member('staff') );
    $now->post_ok( $form => form => { change => $run->id, choice => 'again' } );
    is scalar waiting($run), 0, 'nor may somebody else send the form that an admin opened';
    client($admin)->get_ok('/entitlement-decision?change=00000000-0000-4000-8000-000000000000')->content_like(qr/There is no such change/);
    client($admin)->get_ok('/entitlement-decision?change=nonsense')->status_is(200)->content_like(qr/There is no such change/);
};

subtest 'a refund that an admin made by hand is recorded once, whenever Stripe reports it' => sub {
    for my $order ( 'before', 'after' ) {
        my $c = paid_booking();
        my ( undef, $run ) = halted_change($c);
        my $refund = refunded_in_stripe($run);
        my $asked  = @refunds;
        reported($refund) if $order eq 'before';
        my $t = opened($run);
        like text($t), qr/Stripe has reported a refund of \$30\.00 \(\d{4}-\d\d-\d\d, \Q$refund->{id}\E\)/, 'the page points at it' if $order eq 'before';
        press( $t, 'given_back' )->status_is(302);
        $t->get_ok( $t->tx->res->headers->location )->content_like(qr/The refund is recorded/);
        reported($refund) if $order eq 'after';
        is attempt( ( waiting($run) )[0]{id} )->{state}, 'finished', "reported $order: the run goes on";
        reported($refund);
        ok reload($run)->completed($db), 'and is finished';
        is scalar @refunds, $asked, 'Stripe is not asked for a refund';
        is paid_now($c), 27000, 'and it is counted once';
    }
};

subtest 'without a refund at Stripe the admin has to be sure' => sub {
    for my $case ( [ 'up', qr/Stripe shows no refund of \$30\.00/ ], [ 'down', qr/Stripe could not be asked/ ] ) {
        my ( $stripe, $says ) = @$case;
        my $c = paid_booking();
        my ( undef, $run ) = halted_change($c);
        my $asked = @refunds;
        my $t     = opened($run);
        $STRIPE = $stripe;
        press( $t, 'given_back' )->status_is(200)->content_like($says)->content_like(qr/I am sure that the family has this money back/);
        is paid_now($c), 30000, "$stripe: nothing is recorded yet";
        press( $t, 'given_back', sure => 1 )->status_is(302);
        $STRIPE = 'up';
        is paid_now($c), 27000, 'it is once they are sure';
        if ( $stripe eq 'down' ) {
            reported( refunded_in_stripe($run) );
            $asked++;
            is paid_now($c), 27000, 'and the report of the same refund, later, counts no second one';
        }
        attempt( ( waiting($run) )[0]{id} );
        ok reload($run)->completed($db), 'the run is finished';
        is scalar @refunds, $asked, 'and Registry refunded nothing';
    }
};

subtest 'the two choices exclude each other, and a job at work' => sub {
    my $c = paid_booking();
    my ( undef, $run ) = halted_change($c);
    my ( $first, $second, $third ) = map { opened($run) } 1 .. 3;
    my $other = Registry::DAO->new( url => $test_db->uri )->db;
    Registry::DAO::WorkflowRun->take_driver_lock( $other, $run->id );
    press( $first, $_ )->status_is(200)->content_like(qr/Registry is asking Stripe at this moment/) for qw( again given_back );
    is scalar waiting($run), 0, 'while a job is at work neither is taken';
    Registry::DAO::WorkflowRun->release_driver_lock( $other, $run->id );

    press( $second, 'again' )->status_is(302);
    refunded_in_stripe($run);
    press( $third, 'given_back' )->status_is(200)->content_like(qr/Registry is trying again by itself/);
    is paid_now($c), 30000, 'after Try again nobody can say that it was made by hand';

    $c = paid_booking();
    ( undef, $run ) = halted_change($c);
    ( $first, $second ) = map { opened($run) } 1 .. 2;
    refunded_in_stripe($run);
    press( $first,  'given_back' )->status_is(302);
    press( $second, 'again' )->status_is(200)->content_like(qr/This change is finished/);
};

subtest 'instalments offer Try again alone' => sub {
    my $c = instalment_booking();
    my ( undef, $run ) = halted_change($c);
    my $t = opened($run);
    like text($t), qr/The payments still to come have to be updated in Stripe to the new price/, 'the page says what is left';
    $t->element_exists_not('input[value="given_back"]');
    press( $t, 'again' )->status_is(302);
    attempt( ( waiting($run) )[0]{id} );
    is_deeply owed($c), [ 10500, 10500 ], 'and they are updated';
};

subtest 'a refund whose answer was lost is found at Stripe after it has forgotten the key' => sub {
    my $c = paid_booking();
    my ( $t, $run ) = up_to_the_move($c);
    my $asked = @refunds;
    $STRIPE = 'mute';
    $t->post_ok( '/entitlement-change/' . $run->id . '/complete-change' )->status_is(200);
    $STRIPE = 'down';
    my ($job) = jobs_of($run)->@*;
    attempt( $job->{id} ) for 1 .. 10;
    $STRIPE   = 'up';
    %ANSWERED = ();    # a day later
    press( opened($run), 'again' );
    attempt( ( waiting($run) )[0]{id} );
    is scalar @refunds, $asked + 1, 'there is one refund';
    ok reload($run)->completed($db), 'and the run is finished';
    is paid_now($c), 27000, 'with it counted once';
};

subtest 'loading the posted page again adds no job and no alert' => sub {
    my $c = paid_booking();
    my ( $t, $run ) = up_to_the_move($c);
    my $url = '/entitlement-change/' . $run->id . '/complete-change';
    $STRIPE = 'down';
    $t->post_ok($url)->status_is(200) for 1 .. 3;
    my @jobs = waiting($run);
    is scalar @jobs, 1, 'one job waits';
    is $jobs[0]{attempts}, 10, 'with ten attempts';
    attempt( $jobs[0]{id} ) for 1 .. 10;
    $STRIPE = 'up';
    my $asked = @refunds;
    $t->post_ok($url)->status_is(200) for 1 .. 2;
    like text($t), qr/\Q$HALTED\E/, 'after the halt the page says who has it now';
    is scalar waiting($run), 0, 'and nothing is queued by it';
    is scalar @refunds, $asked, 'nor asked of Stripe, for an admin may be making the refund';
    is alerts_for($run), 1, 'one halt is one alert';
};

subtest 'an unfinished change does not stand in the way of another booking' => sub {
    my $c     = paid_booking();
    my $other = paid_booking();
    $db->query( 'UPDATE entitlements SET holder_user_id = ? WHERE id = ?', $c->{person}->id, $other->{entitlement}->id );
    my ( $t, $run ) = halted_change($c);
    $t->get_ok( '/entitlement-change?entitlement_id=' . $other->{entitlement}->id )->status_is(200);
    ok $t->tx->res->dom->at( 'input[name="target_occurrence_id"][value="' . $other->{to}->id . '"]' ), 'its link begins its own change';
    for my $e ( $c->{entitlement}->id, moved($c)->[0] ) {
        $t->get_ok("/entitlement-change?entitlement_id=$e")->status_is(200);
        like text($t), qr/\Q$MOVED $REFUND\E/, 'and the link of the first one shows the unfinished change';
    }
};

subtest 'a paid change that the admins must settle keeps saying so, and is never made later' => sub {
    my $c = paid_booking(1000);
    my ( $t, $run ) = up_to_the_move($c);
    my $pay = $run->next_step($db);
    $run->update_data( $db, { payment_user_id => $c->{person}->id } );
    my $payment = started_charge( $db, $run, $pay );
    $payment->mark_completed( $db, $payment->stripe_payment_intent_id );
    $db->query( 'UPDATE workflow_runs SET latest_step_id = ? WHERE id = ?', $pay->id, $run->id );
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE workflow_run_id = ?}, $run->id );
    my $full = Registry::DAO::Entitlement->grant( $db, { holder_user_id => member('parent')->id, offer_version_id => $run->data->{change_hold}{transfer}{offer_version_id}, payment_plan_id => 'pay',
        starts_at => 'now', resource_id => $c->{to}->id, units => $c->{to}->free_units($db) } );
    my $url = '/entitlement-change/' . $run->id . '/complete-change';
    my $why = 'Your change fee is paid, but the target occurrence is now full, so your booking has not moved. The tenant has been told and will sort it out with you.';
    $t->post_ok($url)->status_is(302);
    for ( 1 .. 2 ) { $t->get_ok($url)->status_is(200); is text($t), $why, 'the page says why, with no button' }
    is scalar jobs_of($run)->@*, 0, 'no job is queued, for there is nothing for it to do';
    $full->end( $db, 'expired', 'there is room again' );
    attempt( queued($run) );
    is_deeply moved($c), [], 'and with room again it is not made behind the admins';
};

subtest 'the page says what is left of two refunds' => sub {
    my $c = paid_booking();
    my ( $t, $run ) = halted_change($c);
    my $refund = reload($run)->data->{change_refund};
    my $ask    = $refund->{refunds}[0];
    $run->update_data( $db, { change_refund => { %$refund, refunds => [ { %$ask, amount_cents => 2000, settled => 'stripe' }, { %$ask, amount_cents => 1000 } ] } } );
    $t->get_ok( '/entitlement-change/' . $run->id . '/complete-change' );
    like text($t), qr/We are still sending your refund of \$10\.00\./, 'the ten dollars, not the thirty';
    $run->update_data( $db, { change_refund => { %$refund, refunds => 'x' } } );
    lives( sub { Registry::DAO::WorkflowSteps::ChooseChangeTarget->outstanding( $db, Registry::DAO::Entitlement->find( $db, { id => moved($c)->[0] } ) ) }, 'and a run whose refunds are no list breaks nothing' );
};


my $HAND = qr/a refund of \$30\.00 \(\d{4}-\d\d-\d\d, re_hand_\d+\)/;

subtest 'Try again does not pay a refund that an admin made already' => sub {
    for my $case ( 'Stripe shows it', 'Stripe shows it, and waits for the customer', 'Stripe reported it, and cannot be asked' ) {
        my $c = paid_booking();
        my ( undef, $run ) = halted_change($c);
        my $refund = refunded_in_stripe($run);
        my $asked  = @refunds;
        $refund->{status} = 'requires_action' if $case =~ /waits/;
        if ( $case =~ /reported/ ) { reported($refund); $STRIPE = 'down' }
        my $t = opened($run);
        press( $t, 'again' )->status_is(200)->content_like( $HAND, "$case: the page names it" )
            ->content_like(qr/That was for something else\. Refund \$30\.00 as well/);
        $STRIPE = 'up';
        is scalar waiting($run), 0, 'and queues nothing';
        press( $t, 'given_back' )->status_is(302);
        attempt( ( waiting($run) )[0]{id} );
        is scalar @refunds, $asked, 'so it is not paid twice';
        is paid_now($c), 27000, 'and counts once';
    }
};

subtest 'a refund for something else does not stop Try again once the admin says so, nor the job' => sub {
    my $c = paid_booking();
    my ( undef, $run ) = halted_change($c);
    my $refund = refunded_in_stripe($run);
    my $asked  = @refunds;
    my $t      = opened($run);
    press( $t, 'again' )->status_is(200);
    press( $t, 'again', not_this => $refund->{id} )->status_is(302);
    is attempt( ( waiting($run) )[0]{id} )->{state}, 'finished', 'the job goes on';
    is scalar @refunds, $asked + 1, 'and makes the refund';
    ok reload($run)->completed($db), 'and the run is finished';
};

subtest 'the job stops at a refund that an admin made while Stripe could not be asked' => sub {
    my $c = paid_booking();
    my ( undef, $run ) = halted_change($c);
    refunded_in_stripe($run);
    my $asked = @refunds;
    $STRIPE = 'down';
    press( opened($run), 'again' )->status_is( 302, 'that Stripe is down is no reason to refuse' );
    $STRIPE = 'up';
    my $job = attempt( ( waiting($run) )[0]{id} );
    is $job->{state}, 'finished', 'the job does not ask again and again';
    is scalar @refunds, $asked, 'nor pays';
    is reload($run)->data->{__driver}{state}, 'halted', 'the run is halted';
    is alerts_for($run), 2, 'and the admins are told of this halt too';
    my $says = $db->query( q{SELECT message FROM notifications WHERE metadata->>'workflow_run_id' = ? ORDER BY created_at DESC LIMIT 1}, $run->id )->array->[0];
    like $says, qr/Stripe has $HAND on this payment that Registry did not make\. Registry stopped so as not to pay twice\./, 'with the reason';
    like text( opened($run) ), qr/Why it stopped: Stripe has $HAND/, 'which the page gives as well';
};

subtest "Registry's own refund whose answer was lost is one that the admin may say was made" => sub {
    my $c = paid_booking();
    my ( $t, $run ) = up_to_the_move($c);
    my $asked = @refunds;
    $STRIPE = 'mute';
    $t->post_ok( '/entitlement-change/' . $run->id . '/complete-change' )->status_is(200);
    $STRIPE = 'down';
    my ($job) = jobs_of($run)->@*;
    attempt( $job->{id} ) for 1 .. 10;
    $STRIPE = 'up';
    press( opened($run), 'given_back' )->status_is(302);
    is attempt( ( waiting($run) )[0]{id} )->{state}, 'finished', 'the run goes on';
    ok reload($run)->completed($db), 'and is finished';
    is scalar @refunds, $asked + 1, 'with the one refund';
    is paid_now($c), 27000, 'counted once';
};

subtest 'the reason is the one Stripe gave' => sub {
    my $http = \&Registry::Service::Stripe::_request_async;
    my %says = (
        "Stripe invalid_request_error: Insufficient funds in your Stripe balance to refund this amount.\n" => 'Stripe refused it: Insufficient funds in your Stripe balance to refund this amount.',
        "Stripe invalid_request_error: No such payment_intent: 'pi_123' (resource_missing)\n" => 'Stripe refused it.',
        "Stripe idempotency_error: Keys for idempotent requests can only be used once\n" => 'Stripe refused it.',
        "Stripe api_error: An unknown error occurred\n" => 'Stripe could not be reached, or could not answer.',
        "Connect timeout\n"                             => 'Stripe could not be reached, or could not answer.',
        "Can't call method on an undefined value\n"     => 'Registry could not do it.',
        failed                                          => 'Stripe took the refund, but then it failed.',
    );
    for my $answer ( sort keys %says ) {
        my $c = paid_booking();
        my ( $t, $run ) = up_to_the_move($c);
        no warnings 'redefine';
        local *Registry::Service::Stripe::_request_async = sub ( $self, $method, $path, @rest ) {
            return $http->( $self, $method, $path, @rest ) unless $method eq 'POST' && $path eq 'refunds';
            return Mojo::Promise->reject($answer) unless $answer eq 'failed';
            return Mojo::Promise->resolve( { id => 're_failed', object => 'refund', amount => 3000, status => 'failed' } );
        };
        $t->post_ok( '/entitlement-change/' . $run->id . '/complete-change' )->status_is(200);
        my ($job) = jobs_of($run)->@*;
        attempt( $job->{id} ) for 1 .. 10;
        like text( opened($run) ), qr/Why it stopped: \Q$says{$answer}\E (?:Try again|Stripe has reported)/, "$says{$answer}";
        my $mail = $db->query( q{SELECT message FROM notifications WHERE metadata->>'workflow_run_id' = ?}, $run->id )->array->[0];
        like $mail, qr/it owes\. \Q$says{$answer}\E Open /, 'and the same in the email';
    }
};

subtest 'by hand, the sum has to be exact' => sub {
    my $c = paid_booking();
    my ( undef, $run ) = halted_change($c);
    my $t = opened($run);
    like text($t), qr/Or refund it yourself in Stripe, exactly \$30\.00, and then say so here/, 'the page says how much';
    my $first = refunded_in_stripe( $run, 1000 );
    press( $t, 'given_back', sure => 1 )->status_is(200)
        ->content_like(qr/Stripe shows a refund of \$10\.00 \([^)]+\) on this payment, but this refund is exactly \$30\.00\. Refund the other \$20\.00 in Stripe, and then press again\./);
    is paid_now($c), 30000, 'and records nothing';
    my $second = refunded_in_stripe( $run, 2000 );
    press( $t, 'given_back' )->status_is(302);
    reported($_) for $first, $second;
    is paid_now($c), 27000, 'the two together are the sum, and count once';

    $c = paid_booking();
    ( undef, $run ) = halted_change($c);
    my $more = refunded_in_stripe( $run, 5000 );
    $t = opened($run);
    press( $t, 'given_back', sure => 1 )->status_is(200)
        ->content_like(qr/Stripe shows a refund of \$50\.00 \([^)]+\) on this payment, but this refund is exactly \$30\.00\. If that included it, tick the box\./)
        ->content_like(qr/The larger refund included this one/);
    press( $t, 'given_back', included => 1 )->status_is(302);
    reported($more);
    is paid_now($c), 25000, 'the books say what the family got';
    attempt( ( waiting($run) )[0]{id} );
    ok reload($run)->completed($db), 'and the run is finished';
};

subtest 'one of two refunds made by hand is recorded, and the other stays' => sub {
    my $c = paid_booking();
    my ( undef, $run ) = halted_change($c);
    my $refund = reload($run)->data->{change_refund};
    my $ask    = $refund->{refunds}[0];
    $run->update_data( $db, { change_refund => { %$refund, refunds => [
        { %$ask, amount_cents => 1000 }, { %$ask, amount_cents => 2000, idempotency_key => "$ask->{idempotency_key}:2" } ] } } );
    refunded_in_stripe( $run, 1000 );
    my $t = opened($run);
    press( $t, 'given_back' )->status_is(200)->content_like(qr/Stripe shows no refund of \$20\.00/);
    is paid_now($c), 29000, 'the ten dollars are recorded';
    unlike text($t), qr/A refund of \$10\.00/, 'and are not left any more';
    my $asked = @refunds;
    press( $t, 'again' )->status_is(302);
    attempt( ( waiting($run) )[0]{id} );
    is $refunds[-1]{amount}, 2000, 'Registry makes the other one';
    is scalar @refunds, $asked + 1, 'alone';
    is paid_now($c), 27000, 'and the books agree';
};

done_testing;
