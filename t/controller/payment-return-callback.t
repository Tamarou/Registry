#!/usr/bin/env perl
# ABOUTME: Stripe returns the browser from confirmPayment with a GET, so the GET handler
# ABOUTME: must settle the session cart's charge and move on instead of re-rendering the card form.
use 5.42.0;
use warnings;
use utf8;
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Registry;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows days_from_now );
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Sessions qw( make_session session_offer held_cart );
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Test::Registry::Async;
use Test::Registry::MinionDown qw( minion_down );
use Registry::DAO::Payment;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowRunStep;
use Registry::Service::Stripe;
use Mojo::Promise;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $seller = Test::Registry::Fixtures::platform_seller($db);
$db->query( q{UPDATE registry.tenants SET stripe_charges_enabled = TRUE, stripe_details_submitted = TRUE
               WHERE slug = ?}, $seller );
state_platform_terms( $db, $seller, { rate => 0 } );
local $ENV{STRIPE_SECRET_KEY} = 'sk_test_placeholder_not_real';

my $t = Test::Registry::Mojo->new('Registry');
# Do not follow redirects: the response itself is the evidence that the run
# advanced past payment rather than re-rendering the card form.
$t->ua->max_redirects(0);

# The parent the runs belong to: a run answers only to its own user.
my $parent = Test::Registry::Fixtures::create_user( $dao, { username => 'return_parent', name => 'Return Parent',
    email => 'return_parent@example.com', user_type => 'parent' } );
authenticate_as( $t, $parent );
my $kids = 0;

# A cart whose charge was started, as it is when the parent is sent to Stripe:
# the run, and the payment holding the intent Registry created.
sub run_awaiting_payment () {
    my $kid = Registry::DAO::FamilyMember->create( $db, {
        family_id => $parent->id, child_name => 'Kid ' . ++$kids, birth_date => '2016-01-01' } );
    my $s = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ] );
    my ( $run, $pay ) = held_cart( $dao, $parent->id,
        [ $kid->id, $s->id, session_offer( $db, $s, price_cents => 10000 )->id, 'pay' ] );
    my $payment = $pay->owed_payment( $db, $run )->{payment};
    $payment->_record_intent( $db, { id => "pi_returned_$kids", client_secret => 's' } );
    return ( $run, $payment );
}

my $retrieved = 0;
sub succeeded ($payment) {
    sub ( $s, $id ) {
        $retrieved++;
        Mojo::Promise->resolve( { id => $id, status => 'succeeded', amount => 10000,
            payment_method => 'pm_card', metadata => { payment_id => $payment->id } } );
    };
}

sub step_of ($run) { Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->latest_step($db)->slug }

subtest 'Stripe return GET completes the run instead of re-rendering payment' => sub {
    my ( $run, $payment ) = run_awaiting_payment();
    my $intent = $payment->stripe_payment_intent_id;

    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = succeeded($payment);

    # Stripe's own redirect params, appended to return_url; a plain GET.
    $t->get_ok( "/session-checkout/@{[ $run->id ]}/payment?payment_intent=$intent"
            . "&payment_intent_client_secret=${intent}_secret&redirect_status=succeeded" )
      ->content_unlike( qr/Due today/, 'the payment page is not shown again' );

    is Registry::DAO::Payment->find( $db, { id => $payment->id } )->status, 'completed',
        'the returned intent settled the charge';
    # Past payment, the controller completes the checkout at once: it has
    # nothing to ask until the cart is booked.
    is step_of($run), 'complete', 'and the run moved past its payment and booked the cart';
    is Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->next_step($db)->slug, 'done',
        'leaving the done page to show';
    is drivers($run), 0, 'and with nothing left to finish, no driver is queued';
};

subtest 'an ordinary GET with no Stripe params still renders the form' => sub {
    my ($run) = run_awaiting_payment();
    $t->get_ok("/session-checkout/@{[ $run->id ]}/payment")->status_is(200)
      ->content_like( qr/Due today/, 'the payment page' );
};

subtest 'the Stripe params alone do not advance a non-payment step' => sub {
    # The dispatch is keyed on the step handling payment callbacks, not on the
    # query string. Otherwise any step URL could be advanced by appending
    # ?payment_intent=... to a GET.
    my ( $run, $payment ) = run_awaiting_payment();
    $retrieved = 0;
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = succeeded($payment);

    $t->get_ok( "/session-checkout/@{[ $run->id ]}/hold?payment_intent=pi_forged&redirect_status=succeeded" )
      ->status_is(200);
    is $retrieved, 0, 'no intent is looked up';
    is Registry::DAO::Payment->find( $db, { id => $payment->id } )->status, 'pending', 'nothing is settled';
    is step_of($run), 'hold', 'and the run stays where it was';
};

# Two children in a two-seat session; the second's hold lapsed while the parent
# paid and another family took the seat. The return settles the charge, and the
# controller completes the checkout: Kid is booked, Sib's line is refunded.
my $carts = 0;
sub lost_line_cart () {
    my $n = ++$carts;
    my ( $kid, $sib ) = map { Registry::DAO::FamilyMember->create( $db, {
        family_id => $parent->id, child_name => "$_ $$ $n", birth_date => '2016-01-01' } ) } qw( Kid Sib );
    my $s = make_session( $db, capacity => 2, days => [ map { days_from_now($_) } 30 .. 32 ] );
    my $v = session_offer( $db, $s, price_cents => 10000 );
    my ( $run, $pay ) = held_cart( $dao, $parent->id, map { [ $_->id, $s->id, $v->id, 'pay' ] } $kid, $sib );
    my $payment = $pay->owed_payment( $db, $run )->{payment};
    $payment->_record_intent( $db, { id => "pi_returned_lost_${$}_$n", client_secret => 's' } );
    $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE id::text = ?},
        Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data->{cart_holds}{ $sib->id . ':' . $s->id } );
    my $other = Test::Registry::Fixtures::create_user( $db, { username => "return_other_${$}_$n" } );
    Registry::DAO::Entitlement->grant( $db, { holder_family_member_id => Registry::DAO::FamilyMember->create( $db, {
            family_id => $other->id, child_name => 'Other', birth_date => '2016-01-01' } )->id,
        offer_version_id => $v->id, payment_plan_id => 'pay', starts_at => 'now', resource_id => $s->id, units => 1,
        payer_user_id => $other->id } );
    return ( $run, $payment, $n );
}

# The run's queued drivers.
sub drivers ($run) {
    scalar grep { $_->{args}[0]{run_id} eq $run->id }
        $t->app->minion->backend->list_jobs( 0, 100, { tasks => ['continue_workflow_run'], states => ['inactive'] } )->{jobs}->@*;
}

# The parent's return from Stripe for $payment, with Stripe's refund create
# answering as $refund does; the loop is given time to finish what the
# response did not wait for.
sub return_from_stripe ( $run, $payment, $refund ) {
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = sub ( $self, $id ) {
        Mojo::Promise->resolve( { id => $id, status => 'succeeded', amount => $payment->amount_cents,
            payment_method => 'pm_card', metadata => { payment_id => $payment->id } } );
    };
    local *Registry::Service::Stripe::create_refund_async = $refund;
    my $intent = $payment->stripe_payment_intent_id;
    $t->get_ok( "/session-checkout/@{[ $run->id ]}/payment?payment_intent=$intent"
        . "&payment_intent_client_secret=s&redirect_status=succeeded" );
    for ( 1 .. 40 ) { Mojo::IOLoop->timer( 0.05 => sub { } ); Mojo::IOLoop->one_tick }
}

subtest 'a line refund made on the return queues no driver and leaves no failure' => sub {
    my ( $run, $payment ) = lost_line_cart();
    my @refunds;
    return_from_stripe( $run, $payment, sub ( $self, $p ) {
        push @refunds, $p;
        Mojo::Promise->resolve( { id => 're_returned_made', status => 'succeeded' } );
    } );
    is scalar @refunds, 1, "Sib's line is refunded on the return";
    is drivers($run), 0, 'no driver is queued to race it';
    my $after = Registry::DAO::Payment->find( $db, { id => $payment->id } );
    is $after->refunded_cents, 10000, 'the refund is recorded';
    ok !exists $after->metadata->{refund_last_failure}, 'and no failure is stamped';
};

subtest 'a driver that cannot be queued is put before the admins' => sub {
    my $admin = Test::Registry::Fixtures::create_user( $db, { username => "return_admin_$$", name => 'Admin',
        email => "return_admin_$$\@example.com", user_type => 'admin' } );
    my ( $run, $payment ) = lost_line_cart();
    {
        my $down = minion_down( $t->app->minion );
        return_from_stripe( $run, $payment, sub ( $self, $p ) { Mojo::Promise->reject("Stripe api_error: try later\n") } );
    }
    my $told = $db->query( q{SELECT message FROM notifications WHERE user_id = ? AND subject LIKE 'A checkout was not carried on%'},
        $admin->id )->hashes;
    is scalar @$told, 1, 'the admins are told once';
    like $told->[0]{message}, qr/\Q${\ $run->id }\E/, 'naming the run';
};

subtest 'a line refund that fails on the return is driven again until it is made' => sub {
    my ( $run, $payment, $n ) = lost_line_cart();
    my $minion = $t->app->minion;
    my @refunds;
    return_from_stripe( $run, $payment, sub ( $self, $p ) {
        push @refunds, $p;
        Mojo::Promise->reject("Stripe api_error: try later\n");
    } );
    is scalar @refunds, 1, 'the return asked Stripe for the refund, which failed';
    is drivers($run), 1, "and queued the run's driver to try it again";

    # S2: the page says who is booked, and what is being refunded.
    $t->get_ok("/session-checkout/@{[ $run->id ]}/complete")->status_is(200)
      ->content_like( qr/Kid $$ $n/, 'Kid is listed as booked' )
      ->content_like( qr/Sib $$ $n.*?\$100\.00/s, "Sib's refund is listed" )
      ->content_unlike( qr/Nothing could be booked/, 'and it does not say nothing was booked' );
    my $step = $dao->find( Workflow => { slug => 'session-checkout' } )->get_step( $db, { slug => 'complete' } );
    my $again = do {
        no warnings 'redefine';
        local *Registry::Service::Stripe::create_refund_async = sub ( $self, $p ) { Mojo::Promise->reject("down\n") };
        Test::Registry::Async::settle( $step->process( $db, {}, Registry::DAO::WorkflowRun->find( $db, { id => $run->id } ) ) );
    };
    like $again->{errors}[0], qr/Kid $$ $n is booked\. Sib $$ $n could not be booked; \$100\.00 for Sib $$ $n is being refunded\./,
        'a failed retry says so, not that nothing was booked';

    {
        no warnings 'redefine';
        local *Registry::Service::Stripe::create_refund_async = sub ( $self, $p ) {
            push @refunds, $p;
            Mojo::Promise->resolve( { id => 're_returned_lost', status => 'succeeded' } );
        };
        my $jobs = $minion->jobs( { tasks => ['continue_workflow_run'], states => ['inactive'] } );
        while ( my $job = $jobs->next ) { $minion->perform_jobs_in_foreground( { id => $job->{id} } ) }
    }
    is $refunds[-1]{amount}, 10000, "the driver refunds Sib's line";
    is Registry::DAO::Payment->find( $db, { id => $payment->id } )->refunded_cents, 10000, 'and it is recorded';
    is step_of($run), 'done', 'the run goes on to done';
};

subtest 'a return that comes after the run is finished still reaches the payment step' => sub {
    my ( $run, $payment ) = run_awaiting_payment();
    my $address = "/session-checkout/@{[ $run->id ]}";
    my $intent  = $payment->stripe_payment_intent_id;
    my $rows    = sub { [ map { join ' ', $_->step, $_->outcome } Registry::DAO::WorkflowRunStep->of_run( $db, $run->id )->@* ] };
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = succeeded($payment);

    $t->get_ok("$address/payment?payment_intent=$intent")->status_is(302);
    for my $what ( 'where only the last page is left', 'which is over' ) {
        $db->update( 'workflow_runs', { latest_step_id => Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->workflow($db)->last_step($db)->id }, { id => $run->id } )
            if $what eq 'which is over';
        my $before = $rows->();
        $t->get_ok("$address/payment?payment_intent=$intent")->status_is(302)->header_is( Location => "$address/done", "a run $what: the parent is sent to its last page" );
        is_deeply $rows->(), [ @$before, 'payment stayed' ], 'by the step, which was given the return';
    }
    is scalar( my @made = Registry::DAO::Entitlement->created_by_payment( $db, $payment->id ) ), 1, 'and the cart is booked once';
};

# The error page as production shows it.
subtest 'a return that dies shows the error page' => sub {
    local $ENV{MOJO_SECRET} = 'payment-return-test-secret';
    my $live = Test::Registry::Mojo->new( Registry->new( mode => 'production' ) );
    $live->ua->max_redirects(0);
    $live->app->log->level('debug');    # the access line has the reference
    authenticate_as( $live, $parent );

    # The step that takes the return, and one that is passed over after it, once the money is in.
    for my $dies (qw( payment complete )) {
        my ( $run, $payment ) = run_awaiting_payment();
        my $intent = $payment->stripe_payment_intent_id;
        no warnings 'redefine';
        local *Registry::Service::Stripe::retrieve_payment_intent_async = succeeded($payment);

        $db->query(qq{CREATE FUNCTION cold_kiln() RETURNS trigger LANGUAGE plpgsql AS \$\$ BEGIN RAISE EXCEPTION 'the kiln is cold'; END \$\$});
        $db->query("CREATE TRIGGER cold_kiln BEFORE INSERT ON workflow_run_steps FOR EACH ROW WHEN (NEW.step = '$dies' AND NEW.outcome = 'moved') EXECUTE FUNCTION cold_kiln()");
        my $log = '';
        open my $handle, '>', \$log or die "cannot open scalar handle: $!";
        $live->app->log->handle($handle);
        $live->get_ok("/session-checkout/@{[ $run->id ]}/payment?payment_intent=$intent")->status_is( 500, "$dies dies" );
        $db->query('DROP FUNCTION cold_kiln CASCADE');

        $live->text_is( '.error-page h1' => 'Something went wrong', 'the error page' )
          ->element_exists( '.error-page a.btn[href]', 'with a way home' )
          ->text_like( '.error-page .error-reference code' => qr/\S/, 'and a reference to quote' )
          ->content_unlike( qr/kiln/, 'but not what it died of' );
        like $log, qr/Workflow step failed: [^\n]*the kiln is cold/, 'which is logged';
        my $reference = $live->tx->res->dom->at('.error-reference code');
        like $log, qr/\Q@{[ $reference ? $reference->text : 'no reference' ]}\E/, 'under that reference';
        is Registry::DAO::Payment->find( $db, { id => $payment->id } )->status, 'completed', 'and the payment is kept';
    }
};

done_testing();
