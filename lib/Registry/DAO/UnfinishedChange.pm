# ABOUTME: A change of booking that is decided but still has Stripe work to do: a refund, or new amounts for the instalments.
# ABOUTME: What is left is read from the change's own run. When its job has given up, an admin asks again or says that the money was given back.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::UnfinishedChange {
    use List::Util qw( sum0 );
    use Mojo::Date;
    use Mojo::Promise;
    use Registry::DAO::Entitlement;
    use Registry::DAO::Notification;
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
              others => Registry::DAO::Payment->refund_words( $payment->refunds_by_hand( $db, $refund->{decided_at} // 0, $refund->{not_this} // [] ) ) };
        } $left ? $left->{refunds}->@* : ();
        return {
            id          => $run->id,
            holder      => ( $about // {} )->{holder} // 'the customer',
            offer_name  => ( $about // {} )->{offer_name},
            has_moved   => !$refund || $refund->{made} ? 1 : 0,
            refunds     => \@refunds,
            instalments => $left ? $left->{instalments} : 0,
            why         => $class->why( ( $data->{__driver} // {} )->{error} ),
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

    # Why the last attempt failed, in words for somebody who does not know the code. What is not known here is not guessed.
    sub why ( $class, $error ) {
        return undef unless defined $error;
        my $by_hand = Registry::DAO::Payment::MADE_BY_HAND;
        return $1 =~ s/\s+\z//r if $error =~ /$by_hand: (.*)/s;
        return "Stripe took the refund, but then it " . ( $1 eq 'failed' ? 'failed' : 'was canceled' ) . '.' if $error =~ /Stripe refund \S+ on payment \S+ is (failed|canceled)\b/;
        my ( $type, $says ) = $error =~ /Stripe (\w+_error): (.*)/s;
        if ( $type && $type !~ /\A(?:api|rate_limit|api_connection)_error\z/ ) {
            $says =~ s/\s+at \S+ line \d+\.?\s*\z//;
            $says =~ s/\s+\z//;
            # Its words are passed on when they are about the money, not about how Registry asked.
            my $is_fit = $type =~ /\A(?:card|invalid_request)_error\z/ && length $says <= 200 && $says !~ m{\b(?:api|parameter|idempoten\w*)\b|://|\b[a-z]{2,5}_\w|\S\@\S}i;
            return $is_fit ? "Stripe refused it: $says" : 'Stripe refused it.';
        }
        return 'Stripe could not be reached, or could not answer.'
            if $type || $error =~ /Stripe API Error: HTTP 5|timeout|Connection (?:refused|reset)|Premature connection close|Can't resolve|Network is unreachable|Can't connect/i;
        return 'Registry could not do it.';
    }

    # Halts $run at $step for $error, which only an admin can settle, and tells them. Its job stops there.
    sub halt ( $class, $db, $run, $step, $error ) {
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        $run->update_data( $db, { __driver => { step => $step, error => $error, state => 'halted', at => Mojo::Date->new->to_datetime } } );
        my $alert = $class->alert( $db, $run );
        Registry::DAO::Notification->alert_admins( $db, $alert->{subject}, $alert->{message}, { workflow_run_id => $run->id, step => $step } ) if $alert;
        $tx->commit if $tx;
        return;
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
            message => "$done, but Registry has not refunded the $sum it owes. $change->{why} " . ( $change->{instalments} ? $also : '' )
                . "Open $link to have Registry try again. If you would rather refund exactly $sum yourself in Stripe, do that first and then say so on that page. "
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

    # What Stripe shows of the refunds of each payment that $run still has to refund: { payment id => refunds }. A payment that
    # Stripe could not be asked about is not in it.
    sub _ask_stripe ( $class, $db, $run ) {
        my $left = $run && $class->left( $run->data );
        my %shown;
        my @asked = map {
            my $payment_id = $_->{payment_id};
            Mojo::Promise->resolve->then( sub { Registry::DAO::Payment->find( $db, { id => $payment_id } )->refunds_at_stripe($db) } )
                ->then( sub ($refunds) { $shown{$payment_id} = $refunds }, sub (@) { } );
        } $left ? $left->{refunds}->@* : ();
        return Mojo::Promise->all( Mojo::Promise->resolve, @asked )->then( sub (@) { \%shown } );
    }

    # An admin has Registry try again. Resolves to what stands in the way, { wrong, and ask, the tick that would allow it },
    # or undef; the caller queues the job. A refund that an admin seems to have made stands in the way, unless its
    # id is among @$not_this: those were for something else, and the job is told so too. That the job had given up is
    # taken back, so that until it does so again nobody can say that the refund was made by hand.
    sub try_again ( $class, $db, $id, $not_this ) {
        return $class->_ask_stripe( $db, Registry::DAO::WorkflowRun->find( $db, { id => $id } ) )->then( sub ($shown) {
            my $tx = $db->begin;
            my ( $run, $wrong ) = $class->_locked( $db, $id );
            return { wrong => $wrong } if $wrong;
            my $refund = $run->data->{change_refund};
            my $left   = $class->left( $run->data )->{refunds};
            if (@$left) {
                my @known  = ( ( $refund->{not_this} // [] )->@*, @$not_this );
                my @others = map {
                    my $payment = Registry::DAO::Payment->find( $db, { id => $_->{payment_id} } );
                    my $at      = $shown->{ $_->{payment_id} };
                    # Registry's own, whose answer was lost, is found by the job.
                    Registry::DAO::Payment->made_under( $at // [], $_->{idempotency_key} ) ? ()
                        : $payment->refunds_by_hand( $db, $refund->{decided_at} // 0, \@known, $at );
                } @$left;
                return { ask => 'not_this', others => [ map { $_->{id} } @others ],
                    wrong => 'Stripe has ' . Registry::DAO::Payment->refund_words(@others) . ' on this payment that Registry did not make. '
                        . 'If that was this refund, choose "I refunded it by hand". If it was for something else, tick the box and try again.' } if @others;
                $run->update_data( $db, { change_refund => { %$refund, not_this => \@known } } ) if @$not_this;
            }
            $run->update_data( $db, { __driver => undef } );
            $tx->commit;
            return undef;
        } );
    }

    # An admin says that what is left to refund was given back by hand. Resolves as try_again does. It is recorded under
    # the key Registry asks with, as if Registry had made it. The refund that Stripe has is the one recorded, from its
    # report or by asking, so that it is not counted twice; Registry's own, whose answer was lost, counts as well.
    # %$ticks: sure, that the family has the money though Stripe shows no refund; included, that a larger refund was this one too.
    sub given_back ( $class, $db, $id, $ticks ) {
        return $class->_ask_stripe( $db, Registry::DAO::WorkflowRun->find( $db, { id => $id } ) )
            ->then( sub ($shown) { $class->_record_given_back( $db, $id, $ticks, $shown ) } );
    }

    sub _record_given_back ( $class, $db, $id, $ticks, $shown ) {
        my $tx = $db->begin;
        my ( $run, $wrong ) = $class->_locked( $db, $id );
        return { wrong => $wrong } if $wrong;
        return { wrong => 'Registry is trying again by itself. This can be said once it has stopped.' } unless $class->is_halted( $run->data );
        my $left = $class->left( $run->data );
        return { wrong => 'The payments still to come must be updated first. Choose Try again.' } if $left->{instalments};

        my $refund = $run->data->{change_refund};
        my $no;    # what stands in the way of one of them; the others are recorded all the same
        for my $ask ( $left->{refunds}->@* ) {
            my $payment = Registry::DAO::Payment->find( $db, { id => $ask->{payment_id} } );
            my $at      = $shown->{ $ask->{payment_id} };
            if ( my $made = Registry::DAO::Payment->made_under( $at // [], $ask->{idempotency_key} ) ) {
                $payment->take_answer( $db, $made, $ask->{idempotency_key} );    # its job does the rest
                next;
            }
            my ( $found, $why ) = _which_was_it( $ask, $ticks, $at, $payment->refunds_by_hand( $db, $refund->{decided_at} // 0, $refund->{not_this} // [], $at ) );
            if ($why) { $no //= $why; next }
            $payment->record_by_hand( $db, $ask, $_->{id}, $_->{cents} ) for @$found;
            # The charge of a change that was not made is the booking's own once its refund is recorded, as in CompleteChange.
            Registry::DAO::Payment->attach_to_entitlement( $db, $payment->id, $ask->{entitlement_id} ) unless $refund->{made};
            $class->settle( $db, $run, $ask->{idempotency_key}, 'by_hand' );
        }
        # Its job finds nothing left to ask, and finishes the run.
        $run->update_data( $db, { __driver => undef } ) unless $no;
        $tx->commit;
        return $no;
    }

    # Which refunds that Registry did not make are $ask, each { id, cents }, or undef and what is wrong. The sum has to be
    # exact, or the books would not say what the family got.
    sub _which_was_it ( $ask, $ticks, $at, @others ) {
        my $want    = $ask->{amount_cents};
        my ($exact) = grep { $_->{cents} == $want } @others;
        return [$exact] if $exact;
        my $total = sum0 map { $_->{cents} } @others;
        return \@others if @others && ( $total == $want || $total > $want && $ticks->{included} );
        my $sum = dollars($want);
        if (@others) {
            my $shows = 'Stripe shows ' . Registry::DAO::Payment->refund_words(@others) . " on this payment, but this refund is exactly $sum. ";
            return ( undef, { ask => 'included', wrong => "${shows}If that included it, tick the box." } ) if $total > $want;
            return ( undef, { wrong => $shows . 'Refund the other ' . dollars( $want - $total ) . ' in Stripe, and then press again.' } );
        }
        # by_hand gives way to the refund that Stripe reports later (Entitlement->take_back); outside_stripe is none.
        return [ { id => ( $at ? 'outside_stripe:' : 'by_hand:' ) . $ask->{idempotency_key}, cents => $want } ] if $ticks->{sure};
        return ( undef, { ask => 'sure', wrong => $at
            ? "Stripe shows no refund of $sum on this payment. Refund exactly $sum there first, or, if the family has the money in another way, tick the box."
            : "Stripe could not be asked whether it has a refund of $sum on this payment. Look again in a few minutes, or, if you are sure, tick the box." } );
    }
}

1;
