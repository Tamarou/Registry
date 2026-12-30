# ABOUTME: entitlement-change step: checks a change against the entitlement's stamped policy and lists its targets.
# ABOUTME: Targets are the places its change policy lists (its own offer's, on sale or not, listed offers', or its program's) that have room.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::ChooseChangeTarget :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use Registry::DAO::Entitlement;
    use Registry::DAO::EntitlementRequest;
    use Registry::DAO::Offer;
    use Registry::DAO::Resource;
    use Registry::DAO::WorkflowSteps::GenerateOccurrences;

    my $UUID = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;

    method link_may_carry () { return 'entitlement_id' }

    method process ( $db, $form_data, $run = undef ) {
        my $id = $form_data->{entitlement_id};
        my $entitlement = defined $id && !ref $id && $id =~ $UUID && Registry::DAO::Entitlement->find( $db, { id => $id } );
        return { stay => 1, errors => ['Choose a booking to change'] } unless $entitlement;
        if ( my $refusal = __PACKAGE__->stranger( $entitlement, $run && $run->data->{user} )
            // __PACKAGE__->refusal( $db, $entitlement ) ) {
            return { stay => 1, errors => [$refusal] };
        }
        return {
            change_entitlement_id => $entitlement->id,
            change_targets        => __PACKAGE__->listed( $db, $entitlement ),
        };
    }

    # Takes $run back to where the person chooses a place for $entitlement, with the places listed anew; the page there
    # says $why, when there is something to explain. In the caller's transaction, if it has one. Of a change that an admin
    # approved, only that place was approved: it ends, and its last page offers a new change.
    sub choose_again ( $class, $db, $run, $entitlement, $why = undef ) {
        return { change_refused => $why // 'You asked for another place than the one that was approved' }
            if Registry::DAO::EntitlementRequest->for_run( $db, $run->id );
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        return { stay => 1 } unless $run->go_back_to( $db, 'choose-destination' );
        $run->update_data( $db, { change_again => $why, ( map { $_ => undef } qw( change_hold change_outcome change_destination_id ) ),
            change_targets => $class->listed( $db, $entitlement ) } );
        $tx->commit if $tx;
        return { stay => 1, redirect => join '/', '', $run->workflow($db)->slug, $run->id, 'choose-destination' };
    }

    # What the button "Choose another place" of a step before the hold does.
    sub another_place ( $class, $db, $run ) {
        my $id = $run->data->{change_entitlement_id};
        my $entitlement = defined $id && !ref $id && Registry::DAO::Entitlement->find( $db, { id => $id } );
        return { stay => 1, errors => ['Choose a booking to change'] } unless $entitlement;
        if ( my $refusal = $class->stranger( $entitlement, $run->data->{user} ) ) { return { stay => 1, errors => [$refusal] } }
        return $class->choose_again( $db, $run, $entitlement );
    }

    # Its targets as choose-destination's page lists them.
    sub listed ( $class, $db, $entitlement ) {
        return [ map { {
            id => $_->{resource}->id, name => $_->{resource}->name, price_cents => $_->{version}->price_cents,
            offer_name => Registry::DAO::Offer->find( $db, { id => $_->{version}->offer_id } )->name,
        } } $class->targets( $db, $entitlement )->@* ];
    }

    # A link that names a booking shows that booking's change: $run if it is about it, else the change of it
    # that is not finished yet. Without one, and $run being about another booking, a run of its own is begun.
    method run_to_resume ( $db, $run, $params ) {
        require Registry::DAO::UnfinishedChange;
        my $id = $params->{entitlement_id};
        my $asked = defined $id && !ref $id && $id =~ $UUID
            && Registry::DAO::Entitlement->find( $db, { id => $id } ) or return $run;
        my $about = $run && $run->data->{change_entitlement_id};
        return $run if $about && grep { $_->id eq $about } $asked->chain($db)->@*;
        my $unfinished = Registry::DAO::UnfinishedChange->run_for( $db, $asked );
        return $unfinished ? scalar Registry::DAO::WorkflowRun->find( $db, { id => $unfinished } ) : $about ? undef : $run;
    }

    # The signed-in person's bookings that are in effect, to choose from.
    method prepare_template_data ( $db, $run, $params = {} ) {
        my $user_id = ( $run->data->{user} // {} )->{id} or return { bookings => [] };
        my $current = Registry::DAO::Entitlement->in_effect_sql( 'e', 'tstzrange(now(), NULL)' );
        return { bookings => $db->query( qq{
            SELECT DISTINCT e.id, r.name FROM entitlements e
              JOIN entitlement_units u ON u.entitlement_id = e.id
              JOIN resources r ON r.id = u.resource_id
             WHERE $current AND ( e.holder_user_id = ? OR e.payer_user_id = ? )
             ORDER BY r.name
        }, $user_id, $user_id )->hashes->to_array };
    }

    # Why $user (the run's server-owned user) may not act on $entitlement, or
    # nothing: it is theirs when they hold or paid for it, and a tenant's
    # admin or staff acts for its holder. Asked again at hold and at charge,
    # so another person posting to the run's URLs gets no further. $verb
    # names the act in the refusal (entitlement-refund asks it too).
    sub stranger ( $class, $entitlement, $user, $verb = 'change' ) {
        my $id = ref $user eq 'HASH' ? $user->{id} // '' : '';
        return "Sign in to $verb a booking" unless length $id;
        return undef if grep { ( $_ // '' ) eq $id } $entitlement->holder_user_id, $entitlement->payer_user_id;
        return undef if ( $user->{role} // '' ) =~ /\A(?:admin|staff)\z/;
        return "That booking is not yours to $verb";
    }

    # Who pays a change's charge (ruling, 2026-12-09): the booking's family, whoever starts the change.
    # Its payer when a child holds the place, else its holder; the payment, its receipt and its history
    # are theirs even when staff or an admin run the change for them. Undef when no one can be billed.
    sub payer_id ( $class, $entitlement ) { $entitlement->payer_user_id // $entitlement->holder_user_id }

    # A run an admin declined, or one that was refused while it waited, goes no further:
    # the steps after the wait only pass it through to done.
    sub called_off ( $class, $data ) { $data->{change_refused} || defined $data->{change_declined} }

    # Why $entitlement may not change while its payments are not set up or one is outstanding, or nothing. A change moves
    # the booking onto an entitlement that no missed-payment rule or grace sweep looks at, so a debt
    # (past due, a failed instalment, an invoice Stripe has raised and not had paid) is paid first.
    # Nor while the last change still has Stripe work to do, which this one would count as not done and do again.
    sub outstanding ( $class, $db, $entitlement ) {
        require Registry::DAO::Payment;
        require Registry::DAO::UnfinishedChange;
        my $holder = $entitlement->holder_family_member_id;
        my ($child) = $holder ? $db->select( 'family_members', 'child_name', { id => $holder } )->array->@* : ();
        return ( $child ? "$child's payments are" : 'The payments for this booking are' ) . ' not set up yet; try again shortly'
            if Registry::DAO::Payment->schedule_not_made( $db, $entitlement->id );
        return 'The last change to ' . ( $child ? "$child\'s" : 'this' ) . ' booking is still being finished; try again shortly'
            if Registry::DAO::UnfinishedChange->run_for( $db, $entitlement );
        return undef unless $entitlement->is_past_due || Registry::DAO::Payment->payment_outstanding( $db, $entitlement->id );
        return ( $child ? "$child's booking" : 'This booking' ) . ' has a payment outstanding; pay it before changing';
    }

    # Why $entitlement may not change at $at (default the clock) under the
    # change policy it was sold under (its stamped version, never the current
    # one), or nothing. The cutoff is its occurrence's local start less
    # window_hours on the wall clock of the location's zone, read back to an
    # instant by the occurrence-generation DST rule. The boundary is inclusive
    # (ADR 005 8b): at exactly the cutoff, a change is still allowed.
    sub refusal ( $class, $db, $entitlement, $at = undef ) {
        my $current = Registry::DAO::Entitlement->in_effect_sql( 'e', 'tstzrange(now(), NULL)' );
        return 'This booking has ended and cannot be changed'
            unless $db->query( "SELECT $current FROM entitlements e WHERE e.id = ?", $entitlement->id )->array->[0];
        # A make-up credit holds no place until it is booked: there is nothing to move.
        return 'This booking holds no place, so it cannot be changed' unless $entitlement->unit_count($db);
        if ( my $owed = $class->outstanding( $db, $entitlement ) ) { return $owed }
        my $policy = $entitlement->offer_version($db)->policies->{change} // {};
        return "This booking's offer says it cannot be changed" unless ( $policy->{kind} // '' ) eq 'window';
        my ($resource_id) = $db->select( 'entitlement_units', 'resource_id',
            { entitlement_id => $entitlement->id } )->arrays->flatten->each;
        # An occurrence's one day, or a session's first day, in its location's zone.
        my $local = $db->query( q{
            SELECT (e.time AT TIME ZONE l.time_zone) - make_interval(hours => ?) AS wall, l.time_zone
              FROM resources r JOIN events e ON e.id = r.event_id OR e.session_resource_id = r.id
              JOIN locations l ON l.id = e.location_id
             WHERE r.id = ? ORDER BY e.time LIMIT 1
        }, $policy->{window_hours}, $resource_id )->hash;
        my $cutoff = Registry::DAO::WorkflowSteps::GenerateOccurrences->instant( $db, $local->@{qw( wall time_zone )} )
            ->{instant};
        return sprintf 'Changes close %d hours before the class starts', $policy->{window_hours}
            unless Registry::DAO::Entitlement->within_boundary( $db, $at, $cutoff );
        return;
    }

    # Where $entitlement may move to now, each { resource, version }: its
    # change targets that are on sale (published and still to start, as a
    # booking asks) and have room for every seat it holds.
    sub targets ( $class, $db, $entitlement ) {
        my $seats = $class->seats( $db, $entitlement );
        return [ grep { $_->{resource}->on_sale($db) && $_->{resource}->free_for_public($db) >= $seats }
                $entitlement->change_targets($db)->@* ];
    }

    sub seats ( $class, $db, $entitlement ) {
        return $db->select( 'entitlement_units', 'count(*)', { entitlement_id => $entitlement->id } )
            ->array->[0];
    }
}

1;
