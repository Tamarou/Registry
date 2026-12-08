#!/usr/bin/env perl
# ABOUTME: A change fee is non-refundable: Stripe taking it back never reduces what a place has paid.
# ABOUTME: Drives the real ApplyStripeRefund and ApplyStripeDispute steps against real Postgres.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use List::Util ();
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::Async qw( settle );
use Registry::DAO::Offer;
use Registry::DAO::Resource;
use Registry::DAO::Entitlement;
use Registry::DAO::Payment;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowSteps::ApplyRefundPolicy;
use Registry::DAO::WorkflowStep;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my $SELLER  = Test::Registry::Fixtures::platform_seller($db);
my $ACCOUNT = 'acct_platform_test';
my $tenant  = $db->query(q{SELECT id FROM registry.tenants WHERE slug = 'registry'})->array->[0];
my $made = 0;
sub person () { $db->insert( 'users', { username => 'cfnr-' . ++$made }, { returning => 'id' } )->hash->{id} }

my %step;
for my $class (qw( ApplyStripeDispute ApplyStripeRefund )) {
    my $wf = Registry::DAO::Workflow->create( $db, { name => $class, slug => "cfnr-$class", description => 'x', first_step => 'apply' } );
    Registry::DAO::WorkflowStep->create( $db, { workflow_id => $wf->id, slug => 'apply', description => 'x',
        class => "Registry::DAO::WorkflowSteps::$class" } );
    $step{$class} = [ $wf, Registry::DAO::WorkflowStep->find( $db, { workflow_id => $wf->id, slug => 'apply' } ) ];
}
sub event ( $class, $type, $object ) {
    my ( $wf, $step ) = $step{$class}->@*;
    my $id = $object->{id} . '_' . ++$made;    # a replay is another event reporting the same refund
    $db->insert( 'registry.webhook_events', { stripe_event_id => "evt_$id", event_type => $type,
        account => $ACCOUNT, tenant_id => $tenant, payload => { -json => { type => $type, account => $ACCOUNT, data => { object => $object } } } } );
    my $run = $wf->new_run($db); $run->update_data( $db, { stripe_event_id => "evt_$id" } );
    settle( $run->process( $db, $step, {} ) );
}
sub lost ( $intent, $id, $cents ) {
    event( 'ApplyStripeDispute', 'charge.dispute.closed',
        { id => $id, object => 'dispute', amount => $cents, status => 'lost', payment_intent => $intent } );
}
sub refunded ( $intent, $id, $cents ) {
    event( 'ApplyStripeRefund', 'refund.updated',
        { id => $id, object => 'refund', amount => $cents, status => 'succeeded', payment_intent => $intent } );
}
# The warnings $code raises, which a test that expects one asserts rather than lets reach stderr.
sub warned ($code) {
    my @warned;
    { local $SIG{__WARN__} = sub { push @warned, @_ }; $code->() }
    return @warned;
}
sub told ($like) { $db->query( q{SELECT count(*) FROM notifications WHERE subject LIKE ?}, $like )->array->[0] }

my $resource = Registry::DAO::Resource->create( $db, { name => 'Fee seats', kind => 'finite', capacity => 50 } );
my $version  = Registry::DAO::Offer->create( $db, { name => 'Fee' } )->draft( $db, offer_terms( $resource->id ) )->publish($db);
my %seat = ( offer_version_id => $version->id, payment_plan_id => 'pay',
    starts_at => '2020-01-01T00:00:00Z', resource_id => $resource->id, units => 1 );

# A place paid 2000, then changed: a 500 fee and a 1000 difference, one payment of 1500 (intent pi_$n).
sub changed ($n) {
    my $holder = person();
    my $first = Registry::DAO::Payment->create( $db, { user_id => $holder, amount_cents => 2000, status => 'completed',
        stripe_payment_intent_id => "pi_cfnr_a$n", metadata => { tenant_slug => $SELLER } } );
    my $old = Registry::DAO::Entitlement->grant( $db, { %seat, holder_user_id => $holder, payment_id => $first->id, payment_share_cents => 2000 } );
    $old->end( $db, 'transferred', 'moved' );
    my $new = Registry::DAO::Entitlement->grant( $db, { %seat, holder_user_id => $holder, transferred_from_entitlement_id => $old->id } );
    Registry::DAO::Payment->create( $db, { user_id => $holder, amount_cents => 1500, status => 'completed',
        stripe_payment_intent_id => "pi_cfnr_b$n", entitlement_id => $new->id,
        metadata => { tenant_slug => $SELLER, purpose => 'change', change_fee_cents => 500 } } );
    return $new;
}

subtest 'a lost dispute on a change payment leaves its fee out of the place' => sub {
    my $e = changed(1);
    is $e->paid_cents($db), 3000, 'setup: paid 3000 (the fee is not the price)';
    lost( 'pi_cfnr_b1', 'dp_cfnr_1', 1500 );
    is $e->paid_cents($db), 2000, 'only the 1000 difference is taken back: 2000 is still paid';
    is Registry::DAO::Entitlement->find( $db, { id => $e->current($db)->id } )->ended_at, undef, 'and the booking is not ended';
};

subtest 'a dashboard refund of a whole change payment leaves its fee out of the place' => sub {
    my $e = changed(2);
    refunded( 'pi_cfnr_b2', 're_cfnr_2', 1500 );
    is $e->paid_cents($db), 2000, 'only the 1000 difference is taken back: 2000 is still paid';
    refunded( 'pi_cfnr_b2', 're_cfnr_2', 1500 );
    is $e->paid_cents($db), 2000, 'the same refund replayed changes nothing';
};

subtest 'admins are told when a change fee goes back' => sub {
    my $e = changed(3);
    my $subject = '%non-refundable change fee%';
    my ( $fee, $differ ) = ( told($subject), told('Stripe and Registry disagree%') );
    refunded( 'pi_cfnr_b3', 're_cfnr_3', 1500 );
    is told($subject), $fee + 1, 'the admins are told a non-refundable change fee was refunded';
    is told('Stripe and Registry disagree%'), $differ, 'which is not a disagreement: the fee is the whole excess';
    refunded( 'pi_cfnr_b3', 're_cfnr_3', 1500 );
    my @warned = warned( sub { lost( 'pi_cfnr_b3', 'dp_cfnr_3', 1500 ) } );
    like "@warned", qr/\AStripe dispute dp_cfnr_3 of 1500 cents on payment \S+ is more than its entitlements' remaining 0 cents; 0 applied\n\z/,
        'a dispute of money already refunded is logged as a disagreement';
    is told($subject), $fee + 1, 'and once per payment, replays and a later dispute included';

    my $f = changed(4);
    my $lost = told('%non-refundable change fee%lost%');
    lost( 'pi_cfnr_b4', 'dp_cfnr_4', 1500 );
    is told('%non-refundable change fee%lost%'), $lost + 1, 'a lost dispute says it was lost to a dispute';

    my $g = changed(5);
    my $before = told('Stripe and Registry disagree%');
    @warned = warned( sub { refunded( 'pi_cfnr_b5', 're_cfnr_5', 1800 ) } );
    like "@warned", qr/\AStripe refund re_cfnr_5 of 1800 cents on payment \S+ is more than its entitlements' remaining 1000 cents; 1000 applied\n\z/,
        'and the disagreement is logged';
    is told('Stripe and Registry disagree%'), $before + 1, 'Stripe taking more than the fee beyond the place still disagrees';
    is $g->paid_cents($db), 2000, 'and the place loses only the 1000';
};


subtest 'a fee refund reported by several events alerts once and never disagrees' => sub {
    my $e = changed(7);
    my ( $fee, $differ ) = ( told('%non-refundable change fee%'), told('Stripe and Registry disagree%') );
    # A refund of the fee alone: the place has already lost its 1000, so this takes back 500 of the 500 fee.
    refunded( 'pi_cfnr_b7', 're_cfnr_7a', 1000 );
    my $o = { id => 're_cfnr_7b', object => 'refund', amount => 500, status => 'succeeded', payment_intent => 'pi_cfnr_b7' };
    event( 'ApplyStripeRefund', 'refund.created', $o );
    event( 'ApplyStripeRefund', 'refund.updated', $o );
    event( 'ApplyStripeRefund', 'refund.updated', $o );
    is told('%non-refundable change fee%'), $fee + 1, 'the admins are told once';
    is told('Stripe and Registry disagree%'), $differ, 'and never that the two disagree';
    is $e->paid_cents($db), 2000, 'the place is untouched';
};

subtest 'a fee taken back over two refunds never disagrees' => sub {
    my $e = changed(8);
    my ( $fee, $differ ) = ( told('%non-refundable change fee%'), told('Stripe and Registry disagree%') );
    refunded( 'pi_cfnr_b8', 're_cfnr_8a', 1200 );
    refunded( 'pi_cfnr_b8', 're_cfnr_8b', 300 );
    is told('%non-refundable change fee%'), $fee + 1, 'the admins are told once, for the first fee taken';
    is told('Stripe and Registry disagree%'), $differ, 'the totals match Stripe, so no disagreement';
    is $e->paid_cents($db), 2000, 'the place lost only the 1000';
    my @warned = warned( sub { refunded( 'pi_cfnr_b8', 're_cfnr_8c', 100 ) } );
    like "@warned", qr/\AStripe refund re_cfnr_8c of 100 cents on payment \S+ is more than its entitlements' remaining 0 cents; 0 applied\n\z/,
        'and it is logged';
    is told('Stripe and Registry disagree%'), $differ + 1, 'a take-back beyond the whole fee still disagrees';
};

subtest 'Registry never asks to refund a change fee' => sub {
    my $e = changed(6);
    my %got = map { $_->{payment_id} => $_->{unrefunded_cents} } Registry::DAO::WorkflowSteps::ApplyRefundPolicy->parts( $db, $e )->@*;
    is_deeply [ sort { $a <=> $b } values %got ], [ 1000, 2000 ], 'a refund policy sees 2000 and the 1000 difference, not the 500 fee';
    is List::Util::sum0( map { $_->{cents} } $e->refund_sources( $db, 5000 )->@* ), 3000, 'and never offers more than the 3000 paid for the place';
};

done_testing;
