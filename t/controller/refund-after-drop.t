#!/usr/bin/env perl
# ABOUTME: What happens to an instalment entitlement's money around a drop that refunds it: a charge in flight, an open invoice.
# ABOUTME: Signed Connect events and the cancel job against real Postgres; Registry::Service::Stripe's calls are swapped in place.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is ok like is_deeply subtest )];
use Test::Registry::Fork qw( forget_inherited_handles reap );
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::PricingProbe ();
use Test::Registry::StripeWebhook;
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Registry::DAO::Entitlement;
use Registry::DAO::Payment;
use Registry::DAO::Tenant;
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
    Mojo::Promise->timer(0.3)->wait;    # the refund the handler sends after answering Stripe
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
    local *Registry::Service::Stripe::retrieve_subscription_schedule = sub ( $s, $id ) { { id => $id, status => 'active' } };
    local *Registry::Service::Stripe::cancel_subscription_schedule   = sub ( $s, $id, $p = {} ) { { id => $id, status => 'canceled' } };
    local *Registry::Service::Stripe::retrieve_invoice = sub ( $s, $inv ) { { id => $inv, object => 'invoice', status => $seen{voided}{$inv} ? 'void' : 'open' } };
    local *Registry::Service::Stripe::void_invoice = sub ( $s, $inv, $p = {} ) { $seen{voided}{$inv} = 1; { id => $inv, object => 'invoice', status => 'void' } };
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
    is $seen->{refunds}[0]{_idempotency_key}, "refund:entitlement:$s->{eid}:$row", 'under the key a re-drop would use';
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
