# ABOUTME: A change of booking that is decided but still has Stripe work to do: a refund, or new amounts for the instalments.
# ABOUTME: What is left is read from the change's own run. When its job has given up, an admin asks again or says that the money was given back.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::UnfinishedChange {
    use List::Util qw( sum0 );
    use Mojo::Promise;
    use Registry::DAO::Entitlement;
    use Registry::DAO::Payment;
    use Registry::DAO::WorkflowRun;
    use Registry::Utility::BaseDomain ();

    my $CLASS = 'Registry::DAO::WorkflowSteps::CompleteChange';
    my $UUID  = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;
    my sub dollars ($cents) { sprintf '$%.2f', $cents / 100 }

    # What is left of the change that $data, a run's, holds: { refunds => [ those not settled ], instalments => 0 or 1 },
    # or undef when nothing is.
    sub left ( $class, $data ) {
        my ( $refund, $resettle ) = map { ref $data->{$_} eq 'HASH' ? $data->{$_} : {} } qw( change_refund change_resettle );
        my @refunds     = grep { ref eq 'HASH' && !$_->{settled} } ref $refund->{refunds} eq 'ARRAY' ? $refund->{refunds}->@* : ();
        my $instalments = %$resettle && !$resettle->{done} ? 1 : 0;
        return @refunds || $instalments ? { refunds => \@refunds, instalments => $instalments } : undef;
    }

    # Whether the job has given up on the run that $data is of.
    sub is_halted ( $class, $data ) { ref $data->{__driver} eq 'HASH' && ( $data->{__driver}{state} // '' ) eq 'halted' ? 1 : 0 }

    # Notes on the run that the refund asked under $key is settled, and how: by stripe, by_hand, or nothing_left there to refund.
    sub settle ( $class, $db, $run, $key, $how ) {
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        $run->update_data( $db, {} );    # takes the row's lock and reads its data again
        my $refund = $run->data->{change_refund};
        $_->{settled} = $how for grep { $_->{idempotency_key} eq $key } $refund->{refunds}->@*;
        $run->update_data( $db, { change_refund => $refund } );
        $tx->commit if $tx;
        return;
    }

    # The run of the change that made $entitlement what it is, while that change has Stripe work to do, or undef.
    # Until it is done, what was paid and what is owed are the old figures, and a second change would give the
    # same difference back again.
    # shortcut: it reads the runs that stand just before this step; index workflow_runs.latest_step_id if that grows slow.
    sub run_for ( $class, $db, $entitlement ) {
        $db = $db->db if $db isa Registry::DAO;
        my $row = $db->query( q{
            SELECT r.id FROM workflow_steps s JOIN workflow_runs r ON r.latest_step_id = s.depends_on
             WHERE s.class = ?
               AND ( r.data->'change_resettle'->>'entitlement_id' = ANY(?)
                  OR r.data->'change_refund'->>'made' = '1'
                     AND EXISTS ( SELECT 1 FROM jsonb_array_elements( CASE jsonb_typeof(r.data->'change_refund'->'refunds')
                                          WHEN 'array' THEN r.data->'change_refund'->'refunds' ELSE '[]' END ) f
                                   WHERE f->>'entitlement_id' = ANY(?) ) )
             LIMIT 1 }, $CLASS, ( [ map { $_->id } $entitlement->chain($db)->@* ] ) x 2 )->array;
        return $row ? $row->[0] : undef;
    }

    # What an admin reads of the change of run $id, or undef when it is none, or none that is decided: whose booking and
    # which, what is left, why it failed, and its state: finished, halted, or trying (its job has not given up).
    sub described ( $class, $db, $id ) {
        $db = $db->db if $db isa Registry::DAO;
        return undef unless defined $id && !ref $id && $id =~ $UUID;
        my $run = Registry::DAO::WorkflowRun->find( $db, { id => $id } ) or return undef;
        my $data   = $run->data;
        my $refund = ref $data->{change_refund} eq 'HASH' ? $data->{change_refund} : undef;
        return undef unless $refund || ref $data->{change_resettle} eq 'HASH';

        my $left = $class->left($data);
        my $asked = ref $data->{change_entitlement_id} ? undef : $data->{change_entitlement_id};
        my $about = $asked && $db->query( q{
            SELECT coalesce(fm.child_name, up.name, u.username) AS holder, o.name AS offer_name
              FROM entitlements e JOIN offers o ON o.id = e.offer_id
              LEFT JOIN family_members fm ON fm.id = e.holder_family_member_id
              LEFT JOIN users u ON u.id = e.holder_user_id
              LEFT JOIN user_profiles up ON up.user_id = u.id
             WHERE e.id = ? }, $asked )->hash;
        my @refunds = map {
            my $payment = Registry::DAO::Payment->find( $db, { id => $_->{payment_id} } );
            +{ %$_, amount => dollars( $_->{amount_cents} ), of => dollars( $payment->amount_cents ),
              intent => $payment->stripe_payment_intent_id,
              seen   => $payment->refund_by_hand( $db, $_->{amount_cents}, $refund->{decided_at} // 0 ) ? 1 : 0 };
        } $left ? $left->{refunds}->@* : ();
        return {
            id          => $run->id,
            holder      => ( $about // {} )->{holder} // 'the customer',
            offer_name  => ( $about // {} )->{offer_name},
            has_moved   => !$refund || $refund->{made} ? 1 : 0,
            refunds     => \@refunds,
            instalments => $left ? $left->{instalments} : 0,
            why         => $class->_why( ( $data->{__driver} // {} )->{error} ),
            state       => !$left ? 'finished' : $class->is_halted($data) ? 'halted' : 'trying',
        };
    }

    # The changes whose job has given up, for the admins' queue.
    # shortcut: it reads every run's data; give the halted ones an index if that grows slow.
    sub halted ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        my $ids = $db->query( q{SELECT id FROM workflow_runs WHERE data->'__driver'->>'state' = 'halted'
            AND ( data->'change_refund' IS NOT NULL OR data->'change_resettle' IS NOT NULL ) ORDER BY created_at, id} )->arrays->flatten;
        return [ grep { $_ && $_->{state} eq 'halted' } map { $class->described( $db, $_ ) } @$ids ];
    }

    # Why the last attempt failed, in words for somebody who does not know the code.
    sub _why ( $class, $error ) {
        return undef unless defined $error;
        my ( $type, $says ) = $error =~ /Stripe (\w+_error): (.*)/s;
        return 'Stripe could not be reached, or did not answer.' if !$type || $type eq 'api_error' || $type eq 'rate_limit_error';
        return 'Stripe refused it: ' . ( $says =~ s/\s+\z//r );
    }

    # What the admins are told when the job gives up on $run: { subject, message }, or undef when nothing is left.
    sub alert ( $class, $db, $run ) {
        my $change = $class->described( $db, $run->id );
        return undef if !$change || $change->{state} eq 'finished';
        my $sum   = dollars( sum0 map { $_->{amount_cents} } $change->{refunds}->@* );
        my $slug  = $db->query('SELECT current_schema()')->array->[0];
        my $link  = Registry::Utility::BaseDomain::tenant_url( $slug, "/entitlement-decision?change=$change->{id}" );
        my $whose = $change->{holder} . ( defined $change->{offer_name} ? "'s booking ($change->{offer_name})" : "'s booking" );
        my $done  = $change->{has_moved} ? "$whose was changed" : "$whose could not be changed";
        my $also  = 'The payments still to come have not been updated to the new price either. ';
        return { subject => "A refund of $sum was not made: it needs you",
            message => "$done, but Registry could not refund the $sum it owes. $change->{why} " . ( $change->{instalments} ? $also : '' )
                . "Open $link to have Registry try again. If you would rather refund it yourself in Stripe, do that first and then say so on that page. "
                . 'Do not do both: the family would get the money twice.' } if $change->{refunds}->@*;
        return { subject => 'Instalments were not updated: it needs you',
            message => "$done, but the payments still to come could not be updated in Stripe to the new price. $change->{why} Open $link to have Registry try again." };
    }

    # Locks the run of $id for an admin's choice, in the caller's transaction. Returns it, and what stands in the way, if
    # anything. While its job is at work it holds the driver's lock, and nothing can be chosen.
    sub _locked ( $class, $db, $id ) {
        my $run = Registry::DAO::WorkflowRun->find( $db, { id => $id } ) or return ( undef, 'Choose a change to finish' );
        return ( $run, 'Registry is asking Stripe at this moment. Look again in a minute.' )
            unless Registry::DAO::WorkflowRun->try_driver_lock( $db, $id );
        $run->update_data( $db, {} );
        return ( $run, $class->left( $run->data ) ? undef : 'This change is finished. There is nothing left to do.' );
    }

    # An admin has Registry try again. Returns why not, or undef; the caller queues the job. That the job had given up is
    # taken back, so that until it does so again nobody can say that the refund was made by hand.
    sub try_again ( $class, $db, $id ) {
        my $tx = $db->begin;
        my ( $run, $wrong ) = $class->_locked( $db, $id );
        return $wrong if $wrong;
        $run->update_data( $db, { __driver => undef } );
        $tx->commit;
        return undef;
    }

    # An admin says that what is left to refund was given back by hand. Resolves to why that is not taken, or undef.
    # It is recorded under the key Registry asks with, as if Registry had made it.
    # The refund that Stripe has is the one recorded, from its report or by asking, so that it is not counted
    # twice. When Stripe shows none, the admin has to be sure ($is_sure).
    sub given_back ( $class, $db, $id, $is_sure ) {
        my $run  = Registry::DAO::WorkflowRun->find( $db, { id => $id } );
        my $left = $run && $class->left( $run->data );
        my %at_stripe;    # by payment; a payment that Stripe could not be asked about is not in it
        my @asked = map {
            my $payment_id = $_->{payment_id};
            Mojo::Promise->resolve->then( sub { Registry::DAO::Payment->find( $db, { id => $payment_id } )->refunds_at_stripe($db) } )
                ->then( sub ($refunds) { $at_stripe{$payment_id} = $refunds }, sub (@) { } );
        } $left ? $left->{refunds}->@* : ();
        return Mojo::Promise->all( Mojo::Promise->resolve, @asked )->then( sub (@) { $class->_record_given_back( $db, $id, $is_sure, \%at_stripe ) } );
    }

    sub _record_given_back ( $class, $db, $id, $is_sure, $at_stripe ) {
        my $tx = $db->begin;
        my ( $run, $wrong ) = $class->_locked( $db, $id );
        return $wrong if $wrong;
        return 'Registry is trying again by itself. This can be said once it has stopped.' unless $class->is_halted( $run->data );
        my $left = $class->left( $run->data );
        return 'The payments still to come must be updated first. Choose Try again.' if $left->{instalments};

        my $since = $run->data->{change_refund}{decided_at} // 0;
        for my $ask ( $left->{refunds}->@* ) {
            my $payment = Registry::DAO::Payment->find( $db, { id => $ask->{payment_id} } );
            my $shown   = $at_stripe->{ $ask->{payment_id} };
            my $found   = $payment->refund_by_hand( $db, $ask->{amount_cents}, $since, $shown );
            if ( !$found && !$is_sure ) {
                my $sum = dollars( $ask->{amount_cents} );
                return $shown ? "Stripe shows no refund of $sum on this payment. Refund it there first, or, if the family has the money in another way, tick the box."
                    : "Stripe could not be asked whether it has a refund of $sum on this payment. Try again in a few minutes, or, if you are sure, tick the box.";
            }
            # by_hand gives way to the refund that Stripe reports later (Entitlement->take_back); outside_stripe is none.
            $payment->record_by_hand( $db, $ask, $found // ( $shown ? 'outside_stripe:' : 'by_hand:' ) . $ask->{idempotency_key} );
            # The charge of a change that was not made is the booking's own once its refund is recorded, as in CompleteChange.
            Registry::DAO::Payment->attach_to_entitlement( $db, $payment->id, $ask->{entitlement_id} ) unless $run->data->{change_refund}{made};
            $class->settle( $db, $run, $ask->{idempotency_key}, 'by_hand' );
        }
        # Its job finds nothing left to ask, and finishes the run.
        $run->update_data( $db, { __driver => undef } );
        $tx->commit;
        return undef;
    }
}

1;
