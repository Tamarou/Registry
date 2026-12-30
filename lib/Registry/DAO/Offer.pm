# ABOUTME: A PriceOps offer: the family whose append-only versions carry a tenant's terms.
# ABOUTME: New terms are a new draft version; publishing it supersedes the current one. It can be taken off sale, and removed if nobody ever held it.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::Offer :isa(Registry::DAO::Object) {
    use Registry::DAO::Entitlement;
    use Registry::DAO::Hold;
    use Registry::DAO::OfferVersion;
    use Registry::DAO::Payment;
    use Registry::PriceOps::PlatformTerms qw( $SOLO_OFFER_ID );

    field $id :param :reader;
    field $name :param :reader;
    field $created_at :param :reader;
    field $removed_at :param :reader = undef;

    sub table { 'offers' }

    method draft ( $db, $terms ) {
        return Registry::DAO::OfferVersion->draft( $db, $id, $terms );
    }

    # The published, unsuperseded version, or undef while only drafts exist.
    method current_version ($db) {
        return scalar Registry::DAO::OfferVersion->find( $db,
            { offer_id => $id, published_at => { '!=' => undef }, superseded_at => undef } );
    }

    # The version published last, superseded or not: the terms an offer off sale was sold at. Undef while only drafts exist.
    method newest_published ($db) {
        return scalar Registry::DAO::OfferVersion->find( $db,
            { offer_id => $id, published_at => { '!=' => undef } }, { -desc => [qw( published_at version )] } );
    }

    # This schema's offers that a new version of an offer may name in its policies, by name: those on sale, and those of
    # @$kept, which the version before names, also off sale. None that was removed.
    sub nameable ( $class, $db, $kept = [] ) {
        my %kept = map { $_ => 1 } @$kept;
        return grep { $_->current_version($db) || $kept{ $_->id } && $_->newest_published($db) }
            $class->find( $db, { removed_at => undef }, { -asc => 'name' } );
    }

    # Its name for a list to choose from, which says when it is off sale.
    method listed_as ($db) { return $name . ( $self->state($db) eq 'off_sale' ? ' (off sale)' : '' ) }

    # draft, on_sale or off_sale.
    method state ($db) {
        return $self->current_version($db) ? 'on_sale' : $self->newest_published($db) ? 'off_sale' : 'draft';
    }

    # How many entitlements to it are in effect, and how many there ever were: { now, ever }.
    method holders ($db) {
        my $in_effect = Registry::DAO::Entitlement->in_effect_sql( 'e', q{tstzrange(now(), now(), '[]')} );
        return $db->query( "SELECT count(*) FILTER (WHERE $in_effect) AS now, count(*) AS ever FROM entitlements e WHERE e.offer_id = ?", $id )->hash;
    }

    # Whether the version published last of offer row o, or the draft of one never published, is made to the tenant itself.
    my $IS_OWN = q{coalesce( ( SELECT v.conditions @> '[{"kind": "holder_is_offerer"}]' FROM offer_versions v WHERE v.offer_id = o.id
                                ORDER BY v.published_at DESC NULLS LAST, v.version DESC LIMIT 1 ), false )};

    # The offers an admin has: this schema's that are not removed and not made to the tenant itself, by name.
    sub for_admin ( $class, $db ) {
        return $db->query("SELECT o.* FROM offers o WHERE o.removed_at IS NULL AND NOT $IS_OWN ORDER BY o.name, o.id")
            ->hashes->map( sub { $class->new( $_->%* ) } )->to_array;
    }

    # Those of them that can be taken back: all but Solo, which stays (why_not_taken_back).
    sub to_take_back ( $class, $db ) { return [ grep { $_->id ne $SOLO_OFFER_ID } $class->for_admin($db)->@* ] }

    my sub refuse ($why) { Registry::DAO::Offer::Refused->throw($why) }

    # Why it cannot be taken back at all, or undef when it can. Solo is known by its id, whatever its name.
    method why_not_taken_back ($db) {
        return 'Every new tenant accepts this offer, so it stays on sale.' if $id eq $SOLO_OFFER_ID;
        return q{This offer is Registry's own bookkeeping and is not for sale.}
            if $db->query( "SELECT $IS_OWN FROM offers o WHERE o.id = ?", $id )->array->[0];
        return undef;
    }

    # Takes it off sale: nobody new gets it, and whoever holds it keeps what they have. Done already is done.
    # Publishing a new version puts it back. Throws a Refused.
    method take_off_sale ($db) {
        if ( my $why = $self->why_not_taken_back($db) ) { refuse($why) }
        Registry::DAO::OfferVersion::with_offer_locked( $db, $id, sub {
            my $current = $self->current_version($db) or return;
            # In a savepoint, so that a refusal leaves a caller's transaction as it was. The database guards the last
            # offer to tenants when a transaction commits; it is asked now, so that it can be answered in words.
            $db->query('SAVEPOINT take_off_sale');
            $db->query( 'UPDATE offer_versions SET superseded_at = now() WHERE id = ?', $current->id );
            unless ( eval { $db->query('SET CONSTRAINTS registry.offer_versions_keep_platform_offer IMMEDIATE'); 1 } ) {
                my ( $why, $code ) = ( $@, $db->dbh->state // '' );
                $db->query('ROLLBACK TO SAVEPOINT take_off_sale');
                die $why unless $code eq 'P0001';    # the guard's RAISE
                refuse('Signup needs an offer to tenants. Publish another one first.');
            }
            $db->query('SET CONSTRAINTS registry.offer_versions_keep_platform_offer DEFERRED');
            $db->query('RELEASE SAVEPOINT take_off_sale');
        } );
        return;
    }

    # Removes it: no list shows it any more, and it cannot be put back on sale. Only one off sale that nobody ever
    # held, or can still come to hold. Done already is done. Throws a Refused.
    method remove ($db) {
        if ( my $why = $self->why_not_taken_back($db) ) { refuse($why) }
        Registry::DAO::OfferVersion::with_offer_locked( $db, $id, sub {
            return if defined __PACKAGE__->find( $db, { id => $id } )->removed_at;
            if ( my $why = $self->why_not_removed($db) ) { refuse($why) }
            $db->query( 'UPDATE offers SET removed_at = now() WHERE id = ?', $id );
        } );
        return;
    }

    # Why an offer that can be taken back is not removed now, or undef when it may be. A page asks it too, without the
    # lock under which remove asks.
    method why_not_removed ($db) {
        return 'Take it off sale first.' if $self->current_version($db);

        # Read in the order in which a purchase goes on, held, then paid, then booked. So one that goes on
        # meanwhile is seen at one of them. What lasts longest is what is told.
        my $until   = $self->_held_until($db);
        my $paying  = $self->_may_still_be_paid($db);
        return 'Somebody has this offer or had it before. It stays in your lists, off sale, so that you can still see what they got.'
            if $self->holders($db)->{ever};
        if ( my $by = $self->promised_by($db) ) {
            return "It is promised as a make-up class by $by. It stays in your lists, off sale, until nobody is promised one any more.";
        }
        return "$paying Removing it has to wait until that payment is finished or cancelled." if defined $paying;
        return "Somebody has a place held at this price$until. You can remove the offer after that, if they have not bought it."
            if defined $until;
        return undef;
    }

    # Who may still come to hold it, as { now, says }: now is true while somebody has a place held, and says is the sentence.
    # Undef when nobody may. A card form that was left open can be paid days later.
    method being_bought ($db) {
        my $until = $self->_held_until($db);
        return { now => 1, says => "Somebody has a place held at this price$until." } if defined $until;
        my $paying = $self->_may_still_be_paid($db);
        return defined $paying ? { now => 0, says => $paying } : undef;
    }

    # Whether the screens of offer-publishing can publish a new version of it, which puts it back on sale: it sells one
    # resource or a class, and nothing that they do not ask for.
    method can_have_new_version ($db) {
        my $newest = $self->newest_published($db) or return 0;
        return ( $newest->resource_id // $newest->class_project_id ) && !$newest->has_more_than_screens($db) ? 1 : 0;
    }

    # The names of the offers that promise this one as a make-up, in a version that is on sale or that somebody holds now
    # or later, as words; undef when none does. An absence earns the credit even while this offer is off sale.
    method promised_by ($db) {
        my $held = Registry::DAO::Entitlement->in_effect_sql( 'e', 'tstzrange(now(), NULL)' );
        my $by   = $db->query( qq{
            SELECT DISTINCT o.name FROM offer_versions v JOIN offers o ON o.id = v.offer_id
             WHERE v.policies #>> '{use,offer_id}' = ?
               AND ( v.published_at IS NOT NULL AND v.superseded_at IS NULL
                     OR EXISTS (SELECT 1 FROM entitlements e WHERE e.offer_version_id = v.id AND $held) )
             ORDER BY o.name
        }, $id )->arrays->flatten->map( sub { qq{"$_"} } )->to_array;
        my $last = pop @$by;
        return @$by ? CORE::join( ', ', @$by ) . " and $last" : $last;
    }

    # Whether the text $id_sql is the id of a version of the offer that is bound here.
    my sub is_a_version ($id_sql) { return "$id_sql IN (SELECT v.id::text FROM offer_versions v WHERE v.offer_id = ?)" }

    # Whether the list at $path in the jsonb $json names one. A list that is not there names none.
    my sub names_a_version ( $json, $path ) {
        return "EXISTS (SELECT 1 FROM jsonb_path_query($json, '$path') AS named(it) WHERE " . is_a_version(q{named.it #>> '{}'}) . ')';
    }

    # The price that the booking of run row r is changing to. Its payment names the offer that the booking has.
    my $CHANGES_TO_IT = is_a_version(q{r.data #>> '{change_hold,transfer,offer_version_id}'});

    # Until when the last live hold of a run that buys this offer lasts, as " until " and the time where its place is;
    # undef when there is none. A resource without an event has no place, so no time is said.
    method _held_until ($db) {
        my @buys = ( is_a_version(q{r.data ->> 'booking_offer_version_id'}), is_a_version(q{r.data #>> '{booking_hold,offer_version_id}'}),
            names_a_version( 'r.data', '$.cart_lines[*].offer_version_id' ), $CHANGES_TO_IT );
        my $live = Registry::DAO::Hold->live_sql('h');
        my $last = $db->query( qq{
            SELECT coalesce( to_char(h.expires_at AT TIME ZONE z.name, '" until "FMDay, FMMonth FMDD "at" FMHH12:MI AM'), ' for now' )
              FROM holds h JOIN workflow_runs r ON r.id = h.workflow_run_id
              CROSS JOIN LATERAL (SELECT ( SELECT l.time_zone
                    FROM resources res JOIN events ev ON ev.session_resource_id = res.id OR ev.id = res.event_id
                    JOIN locations l ON l.id = ev.location_id
                   WHERE res.id = h.resource_id ORDER BY ev.time, ev.id LIMIT 1 ) AS name) z
             WHERE $live AND (@{[ join ' OR ', @buys ]})
             ORDER BY h.expires_at DESC LIMIT 1
        }, ($id) x @buys )->array;
        return $last && $last->[0];
    }

    # The payment for this offer begun last that may still make a holder, in a sentence, or undef: one that can be paid, now
    # or late, or one that is paid while its run has neither booked nor refunded it.
    method _may_still_be_paid ($db) {
        my @for_it = ( is_a_version('p.offer_version_id::text'), names_a_version( 'p.metadata', '$.lines[*].offer_version_id' ), $CHANGES_TO_IT );
        my $open   = Registry::DAO::Payment->may_be_paid_sql('p');
        my $newest = $self->newest_published($db);
        my $row    = $db->query( qq{
            SELECT to_char(p.created_at AT TIME ZONE ?, 'FMMonth FMDD, YYYY') AS day, p.status = 'completed' AS is_paid
              FROM payments p LEFT JOIN workflow_runs r ON r.id::text = p.metadata ->> 'workflow_run_id'
             WHERE (@{[ join ' OR ', @for_it ]})
               AND ( $open OR p.status = 'completed' AND p.entitlement_id IS NULL
                     AND NOT EXISTS (SELECT 1 FROM entitlements e WHERE e.payment_id = p.id)
                     AND NOT coalesce( r.data #>> '{booking_refund,payment_id}' = p.id::text, false )
                     AND NOT coalesce( jsonb_typeof(r.data -> 'checkout_outcome') = 'object', false )
                     AND NOT EXISTS (SELECT 1 FROM jsonb_path_query(r.data, '\$.change_refund.refunds[*].payment_id') AS back(it)
                                      WHERE back.it #>> '{}' = p.id::text) )
             ORDER BY p.created_at DESC LIMIT 1
        }, $newest && $newest->time_zone($db) // 'UTC', ($id) x @for_it )->hash or return undef;
        return $row->{is_paid} ? "Somebody began to pay for it on $row->{day}. The money is there, and their booking is not made yet."
            : "Somebody began to pay for it on $row->{day} and could still finish.";
    }

    # Every version, drafts included, oldest first.
    method versions ($db) {
        return [ Registry::DAO::OfferVersion->find( $db, { offer_id => $id }, { -asc => 'version' } ) ];
    }
}

# Why an offer is not taken back: a sentence for the page.
package Registry::DAO::Offer::Refused { use Mojo::Base 'Mojo::Exception' }

1;
