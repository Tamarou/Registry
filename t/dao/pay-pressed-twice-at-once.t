#!/usr/bin/env perl
# ABOUTME: Pay pressed twice at one instant, on two server processes, makes one payment and one intent, which both presses get.
# ABOUTME: Two forked processes meet at a lock on the payments table, which lets each look a payment up and none be made.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::JSON qw( decode_json encode_json );
use Mojo::Pg;
use POSIX ();
use Time::HiRes qw( sleep time );
use Test::Registry::Async qw( settle );
use Test::Registry::Change qw( paid_for destined );
use Test::Registry::DB;
use Test::Registry::FakeStripe;
use Test::Registry::Fixtures;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::Helpers qw( days_from_now own_run_right );
use Test::Registry::Offers qw( instalment_plan offer_terms );
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::Sessions qw( make_session session_offer held_cart );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::Offer;
use Registry::DAO::Payment;
use Registry::DAO::Resource;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;

local $ENV{STRIPE_SECRET_KEY} = 'sk_test_placeholder_not_real';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $stripe  = Test::Registry::FakeStripe->new( seconds => 0.3 );

my $seller = Test::Registry::Fixtures::platform_seller($db);
$db->query( q{UPDATE registry.tenants SET stripe_charges_enabled = TRUE, stripe_details_submitted = TRUE WHERE slug = ?}, $seller );
state_platform_terms( $db, $seller, { rate => '0.025' } );
my $parent = Test::Registry::Fixtures::create_user( $db, { username => 'twice_parent', name => 'Twice Payer', email => 'twice@test.example' } );

sub reload ($run) { Registry::DAO::WorkflowRun->find( $db, { id => $run->id } ) }
sub payments_of ($run) {
    $db->query( q{SELECT * FROM payments WHERE metadata->>'workflow_run_id' = ? ORDER BY created_at}, $run->id )->expand->hashes->to_array;
}

# Two processes post the step $slug of $run. Each has read the run before either may write a payment: the
# table lock lets them read, and is let go once both wait. Returns what each was told.
sub pressed_at_once ( $run, $slug ) {
    my $gate = Mojo::Pg->new( $test_db->uri );
    my $held = $gate->db;
    my $tx   = $held->begin;
    $held->query('LOCK TABLE registry.payments IN SHARE ROW EXCLUSIVE MODE');

    my @children;
    for ( 1 .. 2 ) {
        pipe( my $reads, my $writes ) or die "pipe: $!";
        my $pid = fork() // die "fork: $!";
        unless ($pid) {
            my @warned;
            local $SIG{__WARN__} = sub { push @warned, @_ };
            my $told = eval {
                forget_inherited_handles();
                my $own  = Registry::DAO->new( url => $test_db->uri, schema => 'registry' );
                my $mine = Registry::DAO::WorkflowRun->find( $own->db, { id => $run->id } );
                my $step = $mine->workflow( $own->db )->get_step( $own->db, { slug => $slug } );
                settle( $mine->process( $own->db, $step, {} ) );
            } // { died => "$@" };
            syswrite $writes, encode_json( { warned => "@warned", errors => $told->{errors}, died => $told->{died}, $told->{template_data}{step_data}
                ? $told->{template_data}{step_data}->%{qw( payment_id client_secret )} : () } );
            POSIX::_exit(0);
        }
        close $writes;
        push @children, { pid => $pid, reads => $reads };
    }

    my $until = time + 20;
    my $waiting = 0;
    while ( time < $until ) {
        $waiting = $db->query( q{SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock'} )->array->[0];
        last if $waiting == 2;
        sleep 0.02;
    }
    is $waiting, 2, 'both presses are under way before either makes a payment';
    $tx->commit;

    return map { my $fh = $_->{reads}; local $/; my $said = readline $fh; reap( $_->{pid}, 20 ); decode_json( $said || '{"died":"said nothing"}' ) } @children;
}

# One payment row more than $before, one intent for it, and both presses have them.
sub one_payment ( $run, $slug, $before = 0 ) {
    my @told = pressed_at_once( $run, $slug );
    is_deeply [ map { $_->{died} // $_->{errors} } @told ], [ undef, undef ], 'neither press is refused' or diag explain \@told;
    is join( '', map { $_->{warned} } @told ), '', 'and nothing goes to the log';
    my @rows = @{ payments_of($run) };
    is scalar @rows, $before + 1, 'one payment is made' or return;
    my $made    = $rows[-1];
    my @intents = grep { $_->{path} eq 'payment_intents' && $_->{'metadata[workflow_run_id]'} eq $run->id } @{ $stripe->seen->{made} };
    is scalar @intents, $before + 1, 'and one intent at Stripe';
    is_deeply [ map { $_->{payment_id} } @told ], [ ( $made->{id} ) x 2 ], 'both presses get that payment';
    is_deeply [ map { $_->{client_secret} } @told ], [ ( "$intents[-1]{id}_secret" ) x 2 ], 'and its intent';
    is $made->{stripe_payment_intent_id}, $intents[-1]{id}, 'which the row names';
    is reload($run)->data->{owed_payment_id}, $made->{id}, 'and the run names the row';
    return $made;
}

# A run of three steps that owes 1060 cents at its middle one.
my $workflow = Registry::DAO::Workflow->create( $db, { name => 'Twice', slug => 'pay-twice', description => 'pay twice test' } );
own_run_right( $db, $workflow );
$workflow->add_step( $db, { slug => $_->[0], class => $_->[1] } ) for
    [ before => 'Registry::DAO::WorkflowStep' ],
    [ pay    => 'Registry::DAO::WorkflowSteps::OneTimePayment' ],
    [ after  => 'Registry::DAO::WorkflowStep' ];
my $version = Registry::DAO::Offer->create( $db, { name => 'Drop-in' } )
    ->draft( $db, offer_terms( Registry::DAO::Resource->create( $db, { name => 'Twice seat', kind => 'unbounded' } )->id ) )->publish($db);
sub owing () {
    my $run = $workflow->new_run( $db, {} );
    $run->process( $db, $workflow->first_step($db), {} );
    $run->update_data( $db, { user_id => $parent->id, __tenant_slug => $seller, owed_payment => {
        offer_version_id => $version->id, payment_plan => 'pay', amount_cents => 1060, description => 'Drop-in' } } );
    return $run;
}

subtest "a one-time payment, time $_" => sub { one_payment( owing(), 'pay' ) } for 1 .. 4;

subtest 'a cart with a child in instalments' => sub {
    my $session = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ] );
    my $offered = session_offer( $db, $session, price_cents => 27000,
        policies      => { refund => { kind => 'none' }, missed_payment => { kind => 'end' } },
        payment_plans => [ instalment_plan( id => 'parts', count => 3, cadence => 'weekly' ) ] );
    my $child = Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => 'Kid', birth_date => '2016-01-01' } );
    my ( $run, $pay ) = held_cart( $dao, $parent->id, [ $child->id, $session->id, $offered->id, 'parts' ] );
    my $made = one_payment( $run, $pay->slug ) or return;
    my @customers = grep { $_->{path} eq 'customers' } @{ $stripe->seen->{made} };
    is_deeply [ map { $_->{id} } @customers ], [ $made->{metadata}{stripe_customer_id} ], 'one customer is made for the card';
};

subtest 'what a change of booking costs' => sub {
    my $change = Registry::DAO::Workflow->create( $db, { name => 'Change twice', slug => 'change-twice', description => 'change twice test' } );
    own_run_right( $db, $change );
    $change->add_step( $db, { slug => $_->[0], class => "Registry::DAO::WorkflowSteps::$_->[1]" } ) for
        [ 'choose-target' => 'ChooseChangeTarget' ], [ 'hold-target' => 'HoldChangeTarget' ],
        [ 'pay' => 'PayChangeDifference' ], [ 'complete-change' => 'CompleteChange' ];
    my %policy = ( kind => 'window', window_hours => 48, fee_cents => 1000 );
    my $to     = session_offer( $db, scalar make_session($db), price_cents => 33000,
        policies => { refund => { kind => 'none' }, missed_payment => { kind => 'end' }, change => { %policy, targets => 'same_offer' } } );
    my $from   = make_session($db);
    my $sold   = session_offer( $db, $from, price_cents => 30000, policies => { refund => { kind => 'none' }, missed_payment => { kind => 'end' },
        change => { %policy, targets => { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' } } );
    my $booking = Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $parent->id, offer_version_id => $sold->id, payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z',
        resource_id => $from->id, units => 1, paid_for( $db, $seller, $parent->id, 30000 ) } );

    my $run = $change->new_run($db);
    $run->update_data( $db, { user_id => $parent->id, __tenant_slug => $seller, user => { id => $parent->id } } );
    $run->process( $db, $change->get_step( $db, { slug => 'choose-target' } ), { entitlement_id => $booking->id } );
    destined( $run, $db, $to->covered_resources($db)->[0]->id );
    my $held = $run->process( $db, $change->get_step( $db, { slug => 'hold-target' } ), {} );
    ok !$held->{errors}, 'the new place is held' or diag explain $held;
    my $made = one_payment( reload($run), 'pay' ) or return;
    is $made->{amount_cents}, 4000, 'for the difference and the fee';
};

subtest 'a new charge after a card was declined' => sub {
    my $run = owing();
    my $pay = $workflow->get_step( $db, { slug => 'pay' } );
    settle( $run->process( $db, $pay, {} ) );
    my $declined = payments_of($run)->[0];
    $db->query( q{UPDATE payments SET status = 'failed' WHERE id = ?}, $declined->{id} );
    one_payment( $run, 'pay', 1 );
};

subtest 'a press that waited while the payment was made and paid charges nothing more' => sub {
    my $run   = owing();
    my $stale = reload($run);
    my $pay   = $workflow->get_step( $db, { slug => 'pay' } );
    settle( $run->process( $db, $pay, {} ) );
    my $paid = payments_of($run)->[0];
    Registry::DAO::Payment->find( $db, { id => $paid->{id} } )->mark_completed( $db, $paid->{stripe_payment_intent_id} );
    is_deeply settle( $pay->process( $db, {}, $stale ) ), {}, 'the run goes on';
    is scalar @{ payments_of($run) }, 1, 'on the payment that was made';
};

subtest 'a press that read the run before the first payment was made, and comes after its decline' => sub {
    my $run   = owing();
    my $stale = reload($run);
    my $pay   = $workflow->get_step( $db, { slug => 'pay' } );
    settle( $run->process( $db, $pay, {} ) );
    my $declined = payments_of($run)->[0];
    $db->query( q{UPDATE payments SET status = 'failed' WHERE id = ?}, $declined->{id} );
    ok settle( $pay->process( $db, {}, $stale ) )->{data}{step_data}{client_secret}, 'gets a new charge';
    is scalar @{ payments_of($run) }, 2, 'on a second payment';
    is scalar( grep { $_->{path} eq "payment_intents/$declined->{stripe_payment_intent_id}/cancel" } @{ $stripe->seen->{made} } ), 1,
        'and the declined intent is cancelled first';
};

subtest 'when Stripe is slow the second press is told to wait, in plain words' => sub {
    my $slow = Test::Registry::FakeStripe->new( seconds => 10 );    # longer than all the waits between tries
    my $run  = owing();
    my @told = sort { defined $a->{errors} <=> defined $b->{errors} } pressed_at_once( $run, 'pay' );
    ok $told[0]{client_secret}, 'the first press gets its card form';
    is_deeply $told[1]{errors}, ['Your payment is still being set up. Nothing has been charged. Wait a moment, then press Pay again.'],
        'the second is told what to do';
    like $told[1]{warned}, qr/idempotency_key_in_use/, 'and the log has the reason';
    is scalar @{ payments_of($run) }, 1, 'there is one payment';
    is settle( reload($run)->process( $db, $workflow->get_step( $db, { slug => 'pay' } ), {} ) )->{template_data}{step_data}{client_secret},
        $told[0]{client_secret}, 'and pressing again gives its form';
};

cmp_ok $stripe->seen->{in_use}, '>', 0, 'Stripe was asked under one key by both presses at once at least one time';

done_testing;
