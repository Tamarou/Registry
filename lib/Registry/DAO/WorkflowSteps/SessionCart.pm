# ABOUTME: session-checkout step: one cart line per child and session, at a price the child qualifies for and a payment plan that fits.
# ABOUTME: Earlier lines count toward a sibling price; the cheapest choosable price is preselected; the /terms agreement is taken here.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::SessionCart :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use POSIX qw( strftime );
    use Registry::DAO::Family;
    use Registry::DAO::Offer;
    use Registry::DAO::OfferVersion;
    use Registry::DAO::Resource;
    use Registry::DAO::WaitlistEntry;
    use Registry::PriceOps::Instalments qw( parts );
    use Registry::Terms ();
    use Registry::DAO::WorkflowSteps::ChooseOccurrence;
    use Registry::DAO::WorkflowSteps::ChooseOfferAndUnits;
    use Registry::DAO::WorkflowSteps::InstalmentPaymentPlan;

    my $UUID     = qr/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/i;
    my @FIELDS   = qw( family_member_id resource_id offer_version_id payment_plan_id );
    my $UNFIT    = 'Not offered: the last payment would fall after the session ends';
    my $UNLISTED = 'Choose one of the listed prices';
    my $NO_SALE  = 'Choose one of the listed sessions';

    # The refusal of a price the cart would not list for its line now.
    sub unlisted ($class) { $UNLISTED }

    # Takes the line of $child in session $in out of the cart of $run, whose data is $now, and gives its seat back unless
    # that is hold $keep. What the cart owed goes too: the hold step prices what is left.
    my sub drop_line ( $db, $run, $now, $child, $in, $keep = undef ) {
        my %held = ref $now->{cart_holds} eq 'HASH' ? $now->{cart_holds}->%* : ();
        my $hold = $held{"$child:$in"};
        if ( defined $hold && $hold ne ( $keep // '' ) ) {
            delete $held{"$child:$in"};
            $db->query( q{UPDATE holds SET state = 'released' WHERE id::text = ? AND workflow_run_id = ? AND state = 'held'}, $hold, $run->id );
        }
        $run->update_data( $db, {
            cart_lines => [ grep { !( $_->{family_member_id} eq $child && $_->{resource_id} eq $in ) } ( $now->{cart_lines} // [] )->@* ],
            cart_holds => \%held, owed_payment => undef,
        } );
        return;
    }

    method process ( $db, $form_data, $run = undef ) {
        my $data   = $run->data // {};
        my $lines  = ref $data->{cart_lines} eq 'ARRAY' ? $data->{cart_lines} : [];
        my $action = $form_data->{action} // '';
        if ( $action eq 'add_line' ) {
            my $choice = $form_data->{choice};
            my ( $version, $plan ) = !ref $choice && ( $choice // '' ) =~ m{\A([^/]+)/(.+)\z};
            my $added = [ @$lines, {
                family_member_id => $form_data->{family_member_id}, resource_id => $form_data->{resource_id},
                offer_version_id => $version, payment_plan_id => $plan,
            } ];
            # The new line alone: one that is off sale by now keeps no other out of the cart.
            my $why = ( __PACKAGE__->refusals( $db, $data, $added, $run->id ) )[-1];
            return $why ? { stay => 1, errors => [$why] } : { stay => 1, cart_lines => $added };
        }
        if ( $action eq 'join_waitlist' ) {
            my $child = $form_data->{family_member_id};
            my $in    = $form_data->{resource_id};
            # One transaction: the join, the held seat given back and the cart's
            # new state stand or fall together. The run is locked first, then the
            # session (join_and_tell), the order HoldSessionSeats takes them in.
            my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
            my $now = $db->query( 'SELECT data FROM workflow_runs WHERE id = ? FOR UPDATE', $run->id )->expand->hash->{data} // {};
            my $why = __PACKAGE__->join_waitlist( $db, $now, $child, $in );
            return { stay => 1, errors => [$why] } if $why;
            # The child waits instead of buying: its line for that session goes,
            # and its held seat with it, so the seat stays closed to the public
            # while anyone waits (it is not left held for a cart that no longer wants it).
            drop_line( $db, $run, $now, $child, $in );
            $tx->commit if $tx;
            return { stay => 1 };
        }
        if ( $action eq 'remove_line' ) {
            my ( $child, $in ) = map { ref $_ ? '' : $_ // '' } $form_data->@{qw( family_member_id resource_id )};
            my $tx  = $db->dbh->{AutoCommit} ? $db->begin : undef;
            my $now = $db->query( 'SELECT data FROM workflow_runs WHERE id = ? FOR UPDATE', $run->id )->expand->hash->{data} // {};
            return { stay => 1, errors => ['This cart is already being paid for'] } if defined $now->{owed_payment_id};
            my $kept = ref $now->{cart_lines} eq 'ARRAY' ? $now->{cart_lines} : [];
            my @why  = __PACKAGE__->refusals( $db, $now, $kept, $run->id );
            my ($at) = grep { $kept->[$_]{family_member_id} eq $child && $kept->[$_]{resource_id} eq $in } keys @$kept;
            return { stay => 1 } unless defined $at;
            # Its price may be off sale, so it could not be put back.
            return { stay => 1, errors => ['This place is held for you at the price you were offered'] }
                if !$why[$at] && __PACKAGE__->is_offered_line( $db, $now, $run->id, $kept->[$at] );
            my $offered = Registry::DAO::WaitlistEntry->offered_to_run( $db, $run->id );
            drop_line( $db, $run, $now, $child, $in, $offered && $offered->hold_id );
            $tx->commit if $tx;
            return { stay => 1 };
        }
        return { stay => 1 } unless $action eq 'checkout';
        return { stay => 1, errors => ['Choose a session for at least one child'] } unless @$lines;
        # Asked again: a session may have filled or a price ended since its line.
        my @gone = grep { defined } map { $_->{problem} } __PACKAGE__->judged( $db, $data, $lines, $run->id )->@*;
        return { stay => 1, errors => \@gone } if @gone;
        my $why = Registry::Terms::record_agreement( $db, $run, $form_data );
        return $why ? { stay => 1, errors => [$why] } : {};
    }

    sub now_instant ($class) { strftime '%Y-%m-%dT%H:%M:%SZ', gmtime }

    # Puts the payer's child $child in the line for session $session_id, or
    # says why not: it is the payer's, the session is on sale, full to the
    # public and keeps a queue, and the child has no place in it. Joining a
    # line the child is already in is no error and tells no one twice.
    sub join_waitlist ( $class, $db, $data, $child, $session_id ) {
        my $payer = $data->{user_id};
        return 'Sign in to book' unless defined $payer && !ref $payer && $payer =~ $UUID;
        my %mine = map { $_->id => $_->child_name } Registry::DAO::Family->list_children( $db, $payer )->@*;
        return 'Choose one of your own children' if !defined $child || ref $child || !exists $mine{$child};
        my $session = $class->session_on_sale( $db, $session_id ) or return $NO_SALE;
        return sprintf '%s already has a place in %s', $mine{$child}, $session->name if $class->has_place( $db, $child, $session_id );
        return sprintf '%s keeps no waitlist', $session->name unless ( ( $session->waitlist // {} )->{kind} // '' ) eq 'queue';
        return sprintf '%s has room: add it to your cart instead', $session->name if $session->free_for_public($db) > 0;
        return sprintf '%s cannot buy any price for %s, so a place could not be offered', $mine{$child}, $session->name
            unless $class->offerable_line( $db, $session_id, $child );
        Registry::DAO::WaitlistEntry->join_and_tell( $db,
            { resource_id => $session_id, family_member_id => $child, payer_user_id => $payer } );
        return;
    }

    # The version and plan a child would be offered in session $resource_id now:
    # the cheapest price it may choose, by its first plan that fits. Empty if none.
    sub offerable_line ( $class, $db, $resource_id, $child ) {
        my ($version) = $class->choosable( $db, $resource_id, $child, [], $class->now_instant )->@* or return;
        my ($plan) = grep { $_->{fits} } $class->plans( $db, $version, $resource_id )->@* or return;
        return ( $version, $plan );
    }

    # How many seats of $session a cart may take now: what the public may
    # take, or every free seat for the run that was offered this session's
    # held seat (its waitlist_entry_id names an offered entry of its own).
    sub room ( $class, $db, $session, $data, $run_id ) {
        my $entry = $data->{waitlist_entry_id};
        return $session->free_for_public($db) unless defined $run_id && defined $entry && !ref $entry && $entry =~ $UUID;
        return Registry::DAO::WaitlistEntry->find( $db, { id => $entry, resource_id => $session->id,
            workflow_run_id => $run_id, state => 'offered' }, { -asc => 'id' } )
            ? $session->free_units( $db, $run_id ) : $session->free_for_public($db);
    }

    # Whether $line is, field for field, the line the offer made for run
    # $run_id (offered_line, server-owned), its entry is still offered to
    # this resource, child and run, and its offer was not removed, which it can
    # be once the held seat has lapsed. No other line gets the exemption.
    sub is_offered_line ( $class, $db, $data, $run_id, $line ) {
        my ( $offered, $entry ) = ( $data->{offered_line}, $data->{waitlist_entry_id} );
        return 0 unless defined $run_id && ref $offered eq 'HASH' && defined $entry && !ref $entry && $entry =~ $UUID;
        # The version offered, not its plan: the family may pay by any plan of it that fits.
        return 0 if grep { !defined $offered->{$_} || !defined $line->{$_} || $offered->{$_} ne $line->{$_} }
            qw( family_member_id resource_id offer_version_id );
        return 0 unless Registry::DAO::WaitlistEntry->find( $db, { id => $entry, resource_id => $line->{resource_id},
            family_member_id => $line->{family_member_id}, workflow_run_id => $run_id, state => 'offered' }, 'id' );
        my $version = Registry::DAO::OfferVersion->find( $db, { id => $line->{offer_version_id} } );
        return $version && Registry::DAO::Offer->find( $db, { id => $version->offer_id, removed_at => undef } ) ? 1 : 0;
    }

    # Session $id when a line may take a seat in it now: a session, on sale.
    sub session_on_sale ( $class, $db, $id ) {
        return undef unless defined $id && !ref $id && $id =~ $UUID;
        my $session = Registry::DAO::Resource->find( $db, { id => $id } ) or return undef;
        return $session->is_session($db) && $session->on_sale($db) ? $session : undef;
    }

    # The versions buying session $resource_id that child $child may choose at
    # $at, given the cart's earlier $lines, cheapest first. A line holds one
    # seat, so a version granting more per acceptance is not offered.
    sub choosable ( $class, $db, $resource_id, $child, $lines, $at ) {
        my @earlier = map { {
            family_member_id => $_->{family_member_id},
            offer_id => Registry::DAO::OfferVersion->find( $db, { id => $_->{offer_version_id} } )->offer_id,
        } } @$lines;
        return [ map { $_->{version} } grep { !$_->{unmet}->@* && $_->{version}->units_per_acceptance == 1 }
                Registry::DAO::OfferVersion->choosable_for( $db, $resource_id,
                { holder_family_member_id => $child, at => $at, cart_lines => \@earlier } )->@* ];
    }

    # $version's plans a parent may pay session $resource_id by, each with
    # `fits`: whether an instalment plan's last payment, bought today, falls
    # on or before the session's last day.
    sub plans ( $class, $db, $version, $resource_id ) {
        return [ map {
            { %$_, fits => $_->{kind} eq 'one_time' || !Registry::DAO::WorkflowSteps::InstalmentPaymentPlan->refusal(
                    $db, { offer_basics => { resource_id => $resource_id } }, $_ ) }
        } grep { $_->{kind} eq 'one_time' || $_->{kind} eq 'instalments' } $version->payment_plans($db)->@* ];
    }

    # Why the cart $lines may not be bought by the run's signed-in payer now, or nothing.
    sub refusal ( $class, $db, $data, $lines, $run_id = undef ) {
        return ( grep { defined } $class->refusals( $db, $data, $lines, $run_id ) )[0];
    }

    # For each of the cart $lines why it may not be bought now, or undef: its child is
    # the payer's, its session is on sale with room for the cart's lines in it, its
    # version is choosable for that child given the earlier lines, its plan is one of
    # that version's and fits, and a child is in a session at most once, never one it
    # already has a place in. A line refused takes no seat and gives no sibling price.
    # Seats run $run_id already holds for its lines (cart_holds) count as room.
    sub refusals ( $class, $db, $data, $lines, $run_id = undef ) {
        my $payer = $data->{user_id};
        return map { 'Sign in to book' } @$lines unless defined $payer && !ref $payer && $payer =~ $UUID;
        my %mine = map { $_->id => $_->child_name } Registry::DAO::Family->list_children( $db, $payer )->@*;
        my $at   = $class->now_instant;
        my %own = $class->own_holds( $db, $data, $run_id );
        my ( @earlier, %seen, %taking );
        my sub why ($line) {
            return $UNLISTED
                if ref $line ne 'HASH' || grep { !defined || ref } $line->@{@FIELDS};
            my ( $child, $resource_id, $version_id, $plan_id ) = $line->@{@FIELDS};
            return 'Choose one of your own children' unless exists $mine{$child};
            my $is_twice = $seen{"$child $resource_id"}++;
            my $session = $class->session_on_sale( $db, $resource_id )
                or return $NO_SALE;
            return 'A child can be in a session only once' if $is_twice;
            return sprintf '%s already has a place in %s', $mine{$child}, $session->name
                if $class->has_place( $db, $child, $resource_id );
            return sprintf '%s is full: it no longer has room for %s', $session->name, $mine{$child}
                if ( $taking{$resource_id} // 0 ) >= $class->room( $db, $session, $data, $run_id ) + ( $own{$resource_id} // 0 );
            # The line a waitlist offer made for this run is paid at the version
            # then in effect, though a newer one has been published since.
            my ($version) = $class->is_offered_line( $db, $data, $run_id, $line )
                ? Registry::DAO::OfferVersion->find( $db, { id => $version_id } )
                : grep { $_->id eq $version_id } $class->choosable( $db, $resource_id, $child, \@earlier, $at )->@*
                or return $UNLISTED;
            my ($plan) = grep { $_->{id} eq $plan_id } $class->plans( $db, $version, $resource_id )->@*
                or return 'Choose one of the listed payment plans';
            return $UNFIT unless $plan->{fits};
            push @earlier, $line;
            $taking{$resource_id}++;
            return undef;
        }
        return map { scalar why($_) } @$lines;
    }

    # Per session, how many of run $run_id's cart_holds are live and its own.
    sub own_holds ( $class, $db, $data, $run_id ) {
        my $held = ref $data->{cart_holds} eq 'HASH' ? $data->{cart_holds} : {};
        my @ids  = grep { defined && !ref && $_ =~ $UUID } values %$held;
        return unless @ids && defined $run_id;
        require Registry::PriceOps::Hold;
        my $live = Registry::PriceOps::Hold->live_sql('holds');
        return map {@$_} $db->query( qq{
            SELECT resource_id, count(*) FROM holds
             WHERE id = ANY(?::uuid[]) AND workflow_run_id = ? AND $live GROUP BY resource_id
        }, \@ids, $run_id )->arrays->@*;
    }

    # Whether child $child holds a seat in session $resource_id now or later:
    # active, past due included. Ended entitlements have freed theirs.
    sub has_place ( $class, $db, $child, $resource_id ) {
        require Registry::DAO::Entitlement;
        my $in_effect = Registry::DAO::Entitlement->in_effect_sql( 'e', 'tstzrange(now(), NULL)' );
        return $db->query( qq{
            SELECT EXISTS (SELECT 1 FROM entitlement_units u JOIN entitlements e ON e.id = u.entitlement_id
                            WHERE u.resource_id = ? AND e.holder_family_member_id = ? AND $in_effect)
        }, $resource_id, $child )->array->[0];
    }

    sub policy_words ( $class, $version ) {
        Registry::DAO::WorkflowSteps::ChooseOfferAndUnits->policy_words($version);
    }

    my sub dollars ($cents) { sprintf '%.2f', $cents / 100 }

    # What paying by $plan for $version means, in words.
    my sub plan_words ( $plan, $version ) {
        return "Pay \$${\ dollars( $version->price_cents ) } now" if $plan->{kind} eq 'one_time';
        return $UNFIT unless $plan->{fits};
        return sprintf 'Pay in %d %s payments of $%s', $plan->@{qw( count cadence )},
            dollars( parts( $version->price_cents, $plan, '2000-01-01' )->[0]{amount_cents} );
    }

    # Each of the cart $lines in words: child (named by %$name), session,
    # offer, price and plan.
    sub summary ( $class, $db, $lines, $name ) {
        return [ map {
            my $version = Registry::DAO::OfferVersion->find( $db, { id => $_->{offer_version_id} } );
            my $line    = $_;
            my ($plan)  = grep { $_->{id} eq $line->{payment_plan_id} }
                $class->plans( $db, $version, $line->{resource_id} )->@*;
            { child   => $name->{ $line->{family_member_id} } // '',
              session => Registry::DAO::Resource->find( $db, { id => $line->{resource_id} } )->name_with_days($db),
              offer   => Registry::DAO::Offer->find( $db, { id => $version->offer_id } )->name,
              price   => dollars( $version->price_cents ),
              plan    => $plan ? plan_words( $plan, $version ) : '' }
        } @$lines ];
    }

    # The cart $lines in words, each with what the page needs to drop it: its problem
    # by name when it may not be bought now, and whether it is_promised, that is a
    # waitlist offer's line, which stays while it may be bought.
    sub judged ( $class, $db, $data, $lines, $run_id ) {
        my %name  = map { $_->id => $_->child_name } Registry::DAO::Family->list_children( $db, $data->{user_id} )->@*;
        my @why   = $class->refusals( $db, $data, $lines, $run_id );
        my $words = $class->summary( $db, $lines, \%name );
        for my $i ( keys @$lines ) {
            my ( $w, $why ) = ( $words->[$i], $why[$i] );
            my %named = (
                $UNLISTED => "$w->{offer} (\$$w->{price}) is no longer offered for $w->{child} in $w->{session}",
                $NO_SALE  => "$w->{session} can no longer be booked for $w->{child}",
                $UNFIT    => "The payment plan for $w->{child} in $w->{session} is no longer offered: the last payment would fall after the session ends",
            );
            $words->[$i] = { %$w, $lines->[$i]->%{qw( family_member_id resource_id )}, problem => defined $why ? $named{$why} // $why : undef,
                is_promised => !defined $why && $class->is_offered_line( $db, $data, $run_id, $lines->[$i] ) };
        }
        return $words;
    }

    # The payer's chosen children, eldest first, each with every session on
    # sale: the prices the child may choose for its next line, or full.
    method prepare_template_data ( $db, $run, $params = {} ) {
        my $data  = $run->data // {};
        my $payer = $data->{user_id};
        return { children => [], lines => [] } unless defined $payer && !ref $payer && $payer =~ $UUID;
        my $lines  = ref $data->{cart_lines} eq 'ARRAY' ? $data->{cart_lines} : [];
        my %chosen = map { $_ => 1 } grep { defined && !ref }
            ( ref $data->{selected_child_ids} eq 'ARRAY' ? $data->{selected_child_ids}->@* : () );
        my @children = grep { $chosen{ $_->id } } Registry::DAO::Family->list_children( $db, $payer )->@*;
        my $judged   = __PACKAGE__->judged( $db, $data, $lines, $run->id );
        # A line that cannot be bought takes no seat and gives no sibling price.
        my @good     = map { $lines->[$_] } grep { !defined $judged->[$_]{problem} } keys @$lines;

        my %seen;
        my @sessions = sort { $a->[1] cmp $b->[1] || $a->[0]->name cmp $b->[0]->name }
            map { [ $_, ( $_->occurrence_window($db) )[0] ] }
            grep { !$seen{ $_->id }++ && $_->is_session($db) && $_->on_sale($db) }
            map { $_->covered_resources($db)->@* }
            Registry::DAO::WorkflowSteps::ChooseOccurrence->current_versions($db)->@*;
        my $at = __PACKAGE__->now_instant;
        # Seats this run holds are its own to take, as refusal counts them.
        my %own = __PACKAGE__->own_holds( $db, $data, $run->id );
        my sub offer_name ($version) { Registry::DAO::Offer->find( $db, { id => $version->offer_id } )->name }

        my @shown = map {
            my $child = $_;
            { id => $child->id, name => $child->child_name, sessions => [ map {
                my $session = $_->[0];
                my $taken   = grep { $_->{resource_id} eq $session->id } @good;
                my $room    = __PACKAGE__->room( $db, $session, $data, $run->id ) + ( $own{ $session->id } // 0 );
                my @prices  = $room > $taken ? map {
                    my $version = $_;
                    { id => $version->id, name => offer_name($version), price => dollars( $version->price_cents ),
                      policy => __PACKAGE__->policy_words($version),
                      plans  => [ map { { id => $_->{id}, fits => $_->{fits}, words => plan_words( $_, $version ) } }
                                  __PACKAGE__->plans( $db, $version, $session->id )->@* ] }
                } __PACKAGE__->choosable( $db, $session->id, $child->id, \@good, $at )->@* : ();
                # The cheapest price's first plan that fits.
                my ($first) = map { my $v = $_; map { "$v->{id}/$_->{id}" } grep { $_->{fits} } $v->{plans}->@* } @prices;
                my $entry = Registry::DAO::WaitlistEntry->find( $db,
                    { resource_id => $session->id, family_member_id => $child->id, state => 'waiting' }, { -asc => 'id' } );
                my $in_cart = grep { $_->{family_member_id} eq $child->id && $_->{resource_id} eq $session->id } @$lines;
                { id => $session->id, name => $session->name_with_days($db), in_cart => $in_cart ? 1 : 0,
                  full => !$in_cart && !@prices && $room <= $taken,
                  queue => ( $session->waitlist // {} )->{kind} eq 'queue',
                  waiting => $entry && Registry::DAO::WaitlistEntry->position( $db, $entry->id ),
                  prices => \@prices, preselected => $first // '' }
            } @sessions ] }
        } @children;

        # A run made for a waitlist offer says how long its place is held.
        my $offered = Registry::DAO::WaitlistEntry->offered_to_run( $db, $run->id );
        return {
            children => \@shown,
            lines    => $judged,
            offer    => $offered && $offered->facts($db),
        };
    }
}

1;
