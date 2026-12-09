#!/usr/bin/env perl
# ABOUTME: A refund whose policy needs approval waits for an admin; only an approved one refunds, and stops instalments first.
# ABOUTME: Drives the real entitlement-refund workflow against real Postgres, with Stripe's answers swapped in place.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Mojo;
use Test::Registry::Async qw( settle );
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Registry::DAO::Entitlement;
use Registry::DAO::EntitlementRequest;
use Registry::DAO::Payment;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Mojo::Promise;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
my $minion = Test::Registry::Mojo->new('Registry')->app->minion;
my $SELLER = Test::Registry::Fixtures::platform_seller($db);
import_all_workflows($dao);
my $flow = Registry::DAO::Workflow->find( $db, { slug => 'entitlement-refund' } );

my $made = 0;
sub person () { $db->insert( 'users', { username => 'ra-' . ++$made }, { returning => 'id' } )->hash->{id} }
my $admin = person();

sub payment ( $cents, %more ) {
    return Registry::DAO::Payment->create( $db, {
        user_id => person(), amount_cents => $cents, status => 'completed',
        stripe_payment_intent_id => 'pi_ra_' . ++$made, metadata => { tenant_slug => $SELLER }, %more,
    } );
}

# A 27000 instalment entitlement: share 9000 at checkout and two paid rows of 9000,
# sold under refund policy $refund.
sub instalments ( $refund ) {
    my $c = instalment_checkout( $db, count => 3, price_cents => 27000, slug => $SELLER, refund => $refund );
    my @rows = map {
        payment( 9000, entitlement_id => $c->{entitlement}->id, instalment_seq => $_, instalment_count => 3,
            stripe_schedule_id => 'sub_sched_ra_' . $c->{entitlement}->id )
    } 2, 3;
    return ( $c->{entitlement}, $c->{payment}, @rows );
}

my $open = { kind => 'full_until_cutoff', cutoff_at => '2099-01-01T00:00:00Z' };
my $past = { kind => 'full_until_cutoff', cutoff_at => '2020-01-01T00:00:00Z' };

# Stripe's answers, swapped in place: every charge is whole, every refund succeeds.
sub stripe ( $calls, $seen = sub { } ) {
    return (
        retrieve_payment_intent_async => sub ( $self, $intent, $params = {} ) {
            return Mojo::Promise->resolve( { id => $intent, object => 'payment_intent', amount => 9000,
                latest_charge => { id => "ch_$intent", object => 'charge', payment_intent => $intent,
                    amount => 9000, amount_refunded => 0 } } );
        },
        create_refund_async => sub ( $self, $params ) {
            $seen->();
            push @{ $calls->{refunds} }, {%$params};
            return Mojo::Promise->resolve( { id => 're_ra_' . @{ $calls->{refunds} }, object => 'refund',
                amount => $params->{amount}, currency => 'usd', payment_intent => $params->{payment_intent},
                status => 'succeeded', reason => $params->{reason} } );
        },
    );
}

# Runs the steps from where $run stands, as a person and the run's driver would,
# until a step waits or the run ends.
sub drive ($run) {
    my $last;
    while ( !$run->completed($db) ) {
        my $step = $run->next_step($db) or last;
        $last = settle( $run->process( $db, $step, $run->data ) );
        last if $last->{stay} || $last->{errors};
    }
    return $last;
}

# A run asking for $e's refund, as an admin, at its first step: the booking chosen.
sub asked ($e) {
    my $run = $flow->new_run($db);
    $run->update_data( $db, { user => { id => $admin, role => 'admin' } } );
    my $chosen = settle( $run->process( $db, $run->next_step($db), { entitlement_id => $e->id } ) );
    die 'choose failed: ' . join ' ', @{ $chosen->{errors} // [] } if $chosen->{errors};
    return $run;
}

sub cancel_jobs ($e) { $minion->jobs( { tasks => ['cancel_instalment_schedule'], notes => [ $e->id ] } )->total }
sub reread ($run)    { Registry::DAO::WorkflowRun->find( $db, { id => $run->id } ) }
sub waiting_at ($run) { my $next = $run->next_step($db); $next && $next->slug }

subtest 'an in-studio version refunds at once' => sub {
    my ( $e, $cart, @rows ) = instalments($open);
    my %calls;
    my %swap = stripe( \%calls );
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async           = $swap{create_refund_async};

    my $run = asked($e);
    my $stopped = drive($run);
    ok !$stopped->{errors}, 'no error' or diag explain $stopped;
    ok $run->completed($db), 'with no approval asked for the run goes straight to done';
    is $run->data->{refund_approved}, 1, 'approved by the policy itself';
    is scalar @{ Registry::DAO::EntitlementRequest->pending($db) }, 0, 'and no request waits for an admin';
    is scalar @{ $calls{refunds} // [] }, 3, 'three refunds were sent';
};

subtest 'approval required parks with one pending request' => sub {
    my ( $e, $cart, @rows ) = instalments( { %$open, approval => 'required' } );
    my %calls;
    my %swap = stripe( \%calls );
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async           = $swap{create_refund_async};

    my $run = asked($e);
    drive($run);
    is waiting_at($run), 'await-approval', 'the run waits at await-approval';
    my $request = Registry::DAO::EntitlementRequest->for_run( $db, $run->id );
    is $request->state, 'pending', 'its request is pending';
    is $request->kind,  'refund',  'a refund request';
    is $request->entitlement_id, $e->id, 'for this booking';
    is $request->outcome->{amount_cents}, 27000, 'the outcome is the 27000 paid so far';
    is scalar @{ $request->outcome->{requests} }, 3, 'in three requests';
    is scalar grep( { $_->{entitlement_id} eq $e->id } @{ Registry::DAO::EntitlementRequest->pending($db) } ), 1,
        'and it is the entitlement\'s only pending request';

    drive( reread($run) );
    is waiting_at($run), 'await-approval', 'asked again, it still waits';
    is scalar @{ $calls{refunds} // [] }, 0, 'nothing is refunded while it waits';
    is cancel_jobs($e), 0, 'and the schedule is not cancelled';
    ok !Registry::DAO::Payment->refund_requested( $db, $e->id ), 'nor is the drop recorded';
};

subtest 'approved cancels the schedule then requests three refunds' => sub {
    my ( $e, $cart, @rows ) = instalments( { %$open, approval => 'required' } );
    my $run = asked($e);
    drive($run);
    Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->decide( $db, 'approved', $admin );

    my ( %calls, @cancelled_when_sent );
    my %swap = stripe( \%calls, sub { push @cancelled_when_sent, Registry::DAO::Payment->schedule_cancelled( $db, $cart->id, $e->id ) ? 1 : 0 } );
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async           = $swap{create_refund_async};

    my $stopped = drive( reread($run) );
    ok !$stopped->{errors}, 'no error' or diag explain $stopped;
    ok reread($run)->completed($db), 'the run reaches done';
    ok Registry::DAO::Payment->schedule_cancelled( $db, $cart->id, $e->id ), 'the schedule is recorded as cancelled';
    is cancel_jobs($e), 1, 'and its cancel is queued';
    is_deeply \@cancelled_when_sent, [ 1, 1, 1 ], 'before each of the refunds went out';
    is_deeply [ map { $_->{amount} } @{ $calls{refunds} } ], [ 9000, 9000, 9000 ], 'three refunds of 9000';
    is_deeply [ map { $_->{_idempotency_key} } @{ $calls{refunds} } ],
        [ map { 'refund:entitlement:' . $e->id . ':' . $_->id . ':0:0' } $cart, @rows ], 'each under its own key';
};

subtest 'declined reaches done and refunds nothing' => sub {
    my ( $e, $cart, @rows ) = instalments( { %$open, approval => 'required' } );
    my %calls;
    my %swap = stripe( \%calls );
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async           = $swap{create_refund_async};

    my $run = asked($e);
    drive($run);
    Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->decide( $db, 'declined', $admin, 'Past the add period' );
    drive( reread($run) );

    my $after = reread($run);
    ok $after->completed($db), 'the run reaches done';
    is $after->data->{refund_declined}, 'Past the add period', 'with the admin\'s note';
    ok !$after->data->{refund_approved}, 'and no approval';
    is scalar @{ $calls{refunds} // [] }, 0, 'nothing was refunded';
    is cancel_jobs($e), 0, 'the instalments keep billing: no cancel is queued';
    ok !Registry::DAO::Payment->schedule_cancelled( $db, $cart->id, $e->id ), 'and none is recorded';
    ok !Registry::DAO::Payment->refund_requested( $db, $e->id ), 'no drop is recorded';
    is Registry::DAO::Entitlement->find( $db, { id => $e->id } )->state, 'active', 'the booking is unchanged';

    # The person may ask again, now the decision is made.
    my $again = asked($e);
    drive($again);
    is waiting_at($again), 'await-approval', 'a new ask opens a new request';
};

subtest 'a policy refusal opens no request' => sub {
    my ( $e, $cart, @rows ) = instalments( { %$past, approval => 'required' } );
    my $run = asked($e);
    drive($run);
    ok reread($run)->completed($db), 'the run reaches done';
    like reread($run)->data->{refund_refused}, qr/only until 2020-01-01/, 'refused in the policy\'s words';
    ok !Registry::DAO::EntitlementRequest->for_run( $db, $run->id ), 'no request was opened';
    is cancel_jobs($e), 0, 'and the instalments keep billing';
};

subtest 'a request for another booking does not resume the run' => sub {
    my ( $e )     = instalments( { %$open, approval => 'required' } );
    my ( $other ) = instalments( { %$open, approval => 'required' } );
    my $run = asked($e);
    # A run waits for its own request; this one was opened for another child's booking.
    $run->update_data( $db, { refund_outcome => { amount_cents => 27000, requests => [] } } );
    my $stray = Registry::DAO::EntitlementRequest->open( $db, {
        entitlement_id => $other->id, kind => 'refund', workflow_run_id => $run->id,
        outcome => { amount_cents => 27000 }, requested_by => $admin } );
    $stray->decide( $db, 'approved', $admin );
    my $run_id = $run->id;
    $db->update( 'workflow_runs', { latest_step_id => $db->select( 'workflow_steps', 'id',
        { workflow_id => $flow->id, slug => 'decide' } )->hash->{id} }, { id => $run_id } );

    my %calls;
    my %swap = stripe( \%calls );
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async           = $swap{create_refund_async};
    my $stopped = drive( reread($run) );
    ok $stopped->{stay} || $stopped->{errors}, 'the run stays where it is';
    ok !reread($run)->data->{refund_approved}, 'with no approval written';
    is scalar @{ $calls{refunds} // [] }, 0, 'and nothing refunded';
    is cancel_jobs($e) + cancel_jobs($other), 0, 'for either booking';
};

subtest 'a second request for a booking already waiting is refused' => sub {
    my ($e) = instalments( { %$open, approval => 'required' } );
    my $first = asked($e);
    drive($first);
    my $second = asked($e);
    my $stopped = drive($second);
    like "@{ $stopped->{errors} // [] }", qr/already has a pending request/, 'the second ask is told it is waiting';
    ok !Registry::DAO::EntitlementRequest->for_run( $db, $second->id ), 'and opens none';
};

# Runs the apply step alone on a run for $e whose data says $data, as a forged or buggy run would.
sub apply_with ( $e, %data ) {
    my $run = $flow->new_run($db);
    $run->update_data( $db, { refund_entitlement_id => $e->id, user => { id => $admin, role => 'admin' }, %data } );
    return ( $run, settle( $run->process( $db, $flow->get_step( $db, { slug => 'apply' } ), {} ) ) );
}

subtest 'apply without approval refuses and sends nothing' => sub {
    my ( $e, $cart, @rows ) = instalments($open);
    my %calls;
    my %swap = stripe( \%calls );
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async           = $swap{create_refund_async};

    my ( undef, $result ) = apply_with($e);
    like "@{ $result->{errors} // [] }", qr/not been approved/, 'a run nobody approved is refused';
    is scalar @{ $calls{refunds} // [] }, 0, 'nothing is sent to Stripe';
    is cancel_jobs($e), 0, 'and no schedule is cancelled';
    ok !Registry::DAO::Payment->refund_requested( $db, $e->id ), 'nor is a drop recorded';
};

subtest 'apply trusts an approved request, not the flag alone' => sub {
    my ( $e, $cart, @rows ) = instalments( { %$open, approval => 'required' } );
    my $other = ( instalments( { %$open, approval => 'required' } ) )[0];
    my %calls;
    my %swap = stripe( \%calls );
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async           = $swap{create_refund_async};

    my ( $run, $result ) = apply_with( $e, refund_approved => 1 );
    like "@{ $result->{errors} // [] }", qr/no approved request/, 'a flag with no request, under a policy that needs one, is refused';

    my $pending = Registry::DAO::EntitlementRequest->open( $db, {
        entitlement_id => $e->id, kind => 'refund', workflow_run_id => $run->id,
        outcome => { amount_cents => 27000 }, requested_by => $admin } );
    $result = settle( $run->process( $db, $flow->get_step( $db, { slug => 'apply' } ), {} ) );
    like "@{ $result->{errors} // [] }", qr/not approved/, 'a flag with a pending request is refused';

    $pending->decide( $db, 'declined', $admin, 'No' );
    $result = settle( $run->process( $db, $flow->get_step( $db, { slug => 'apply' } ), {} ) );
    like "@{ $result->{errors} // [] }", qr/not approved/, 'and so is a declined one';

    # An approved request, but for another child's booking.
    my ( $run2 ) = apply_with( $e, refund_approved => 1 );
    Registry::DAO::EntitlementRequest->open( $db, {
        entitlement_id => $other->id, kind => 'refund', workflow_run_id => $run2->id,
        outcome => { amount_cents => 27000 }, requested_by => $admin } )->decide( $db, 'approved', $admin );
    $result = settle( $run2->process( $db, $flow->get_step( $db, { slug => 'apply' } ), {} ) );
    like "@{ $result->{errors} // [] }", qr/not for this run's booking/, 'an approved request for another booking is refused';

    is scalar @{ $calls{refunds} // [] }, 0, 'nothing was sent';
    is cancel_jobs($e) + cancel_jobs($other), 0, 'and no schedule was cancelled';
};

subtest 'a refund above the approved outcome tells the admins' => sub {
    my ( $e, $cart, @rows ) = instalments( { %$open, approval => 'required' } );
    my $run = asked($e);
    drive($run);
    # While the request waited, a fourth part of 9000 was billed and paid.
    payment( 9000, entitlement_id => $e->id, instalment_seq => 4, instalment_count => 4,
        stripe_schedule_id => 'sub_sched_ra_' . $e->id );
    Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->decide( $db, 'approved', $admin );

    my %calls;
    my %swap = stripe( \%calls );
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = $swap{retrieve_payment_intent_async};
    local *Registry::Service::Stripe::create_refund_async           = $swap{create_refund_async};
    $db->insert( 'users', { username => 'ra-admin-' . ++$made, user_type => 'admin' } );
    my $told = sub { $db->query( q{SELECT count(*) FROM notifications WHERE subject = 'A refund is larger than the one approved'} )->array->[0] };
    my $before = $told->();
    drive( reread($run) );
    is scalar @{ $calls{refunds} }, 4, 'what was paid so far is refunded, the new part too';
    my $admins = $db->query(q{SELECT count(*) FROM users WHERE user_type = 'admin' AND deactivated_at IS NULL})->array->[0];
    is $told->() - $before, $admins, 'each admin is told once';
    my $body = $db->query( q{SELECT message FROM notifications WHERE subject = 'A refund is larger than the one approved' ORDER BY created_at DESC LIMIT 1} )->array->[0];
    like $body, qr/270\.00/, 'naming the approved amount';
    like $body, qr/360\.00/, 'and the amount sent';
};

done_testing;
