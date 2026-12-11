# ABOUTME: Test helper seeding what the admin dashboard counts: children, paid bookings, refunds, requests, instalments.
# ABOUTME: Numbered from the process id, so browser setup scripts sharing one database never repeat a name.
use 5.42.0;
use warnings;

package Test::Registry::AdminData;

use Exporter 'import';
our @EXPORT_OK = qw( family_with_child paid_booking refund_of pending_request instalment_row );

use Test::Registry::Fixtures;
use Test::Registry::Change qw( paid_for );
use Registry::DAO::Entitlement;
use Registry::DAO::EntitlementRequest;
use Registry::DAO::Family;
use Registry::DAO::Payment;
use Registry::DAO::Workflow;
use Test::Registry::Helpers ();

my $made = $$ * 1000;

# family_with_child($db, %o): a parent with a name and an email, and one child; returns
# ( $parent_user, $child ). %o may give child_name, parent_name, parent_email, birth_date and child_extra (more family_members columns).
sub family_with_child ( $db, %o ) {
    my $n      = ++$made;
    my $parent = Test::Registry::Fixtures::create_user( $db, {
        username => "dash-parent-$n", user_type => 'parent',
        name     => $o{parent_name} // "Dash Parent $n", email => $o{parent_email} // "dash-parent-$n\@test.example",
    } );
    my $child = Registry::DAO::Family->add_child( $db, $parent->id,
        { child_name => $o{child_name} // "Dash Child $n", birth_date => $o{birth_date} // '2018-01-01', grade => '3', %{ $o{child_extra} // {} } } );
    return ( $parent, $child );
}

# paid_booking($db, $session, $version, $payer, $child, $cents, %o): the entitlement of $child's place in
# $session, bought with a settled payment of $cents (currency %o{currency}, default USD; completed at %o{completed_at};
# in effect until %o{ends_at}, default the session's end) of $payer.
# Returns ( $entitlement, $payment ).
sub paid_booking ( $db, $session, $version, $payer, $child, $cents, %o ) {
    my %paid = paid_for( $db, 'dash', $payer->id, $cents );
    $db->update( 'payments', { currency => $o{currency} }, { id => $paid{payment_id} } ) if $o{currency};
    $db->update( 'payments', { completed_at => $o{completed_at} }, { id => $paid{payment_id} } ) if $o{completed_at};
    my $e = Registry::DAO::Entitlement->grant( $db, {
        holder_family_member_id => $child->id, payer_user_id => $payer->id,
        offer_version_id => $version->id, payment_plan_id => $o{plan} // 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => $o{ends_at} // ( $session->occurrence_window($db) )[1],
        resource_id => $session->id, units => 1, %paid,
    } );
    return ( $e, scalar Registry::DAO::Payment->find( $db, { id => $paid{payment_id} } ) );
}

# refund_of($db, $entitlement, $payment, $cents): $cents of $payment recorded as refunded to $entitlement, as a
# Stripe refund report records it.
sub refund_of ( $db, $entitlement, $payment, $cents ) {
    $entitlement->record_refund( $db, { amount_cents => $cents, stripe_refund_id => 're_dash_' . ++$made, payment_id => $payment->id } );
}

# pending_request($db, $entitlement, $by, %o): a pending request (kind refund unless %o says) about $entitlement.
# %o{run_data} is what its parked run remembers (the booking key the decision page checks).
sub pending_request ( $db, $entitlement, $by, %o ) {
    state $flow = do {
        my $w = Registry::DAO::Workflow->create( $db, { slug => 'dash-flow-' . $$, name => 'Dashboard request flow ' . $$ } );
        Test::Registry::Helpers::own_run_right( $db, $w );    # the studio wrote it, so it runs it on its own right
        $w;
    };
    return Registry::DAO::EntitlementRequest->open( $db, {
        entitlement_id => $entitlement->id, kind => $o{kind} // 'refund', workflow_run_id => $flow->new_run( $db, $o{run_data} ? { data => $o{run_data} } : {} )->id,
        outcome        => { amount_cents => $o{amount_cents} // 1000 }, requested_by => $by->id,
    } );
}

# instalment_row($db, $entitlement, $payer, $seq, $status, %o): instalment $seq of 3 of $entitlement's plan, owed
# in $status (pending, failed or completed), due %o{due} (YYYY-MM-DD), for %o{cents} (default 10000).
sub instalment_row ( $db, $entitlement, $payer, $seq, $status, %o ) {
    return Registry::DAO::Payment->create( $db, {
        user_id => $payer->id, amount_cents => $o{cents} // 10000, status => $status, entitlement_id => $entitlement->id,
        instalment_seq => $seq, instalment_count => 3, due_date => $o{due}, stripe_schedule_id => 'sub_sched_dash_' . $entitlement->id,
        error_message => $o{error}, metadata => {},
    } );
}

1;
