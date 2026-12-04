use 5.42.0;
use Object::Pad;

class Registry::DAO::Family {
    use Carp qw( croak );
    
    # Add a child to a family
    sub add_child ($class, $db, $family_id, $child_data) {
        $child_data->{family_id} = $family_id;
        Registry::DAO::FamilyMember->create($db, $child_data);
    }
    
    # Update a child's information
    sub update_child ($class, $db, $child_id, $child_data) {
        my $child = Registry::DAO::FamilyMember->find($db, { id => $child_id });
        croak "Child not found" unless $child;
        
        $child->update($db, $child_data);
    }
    
    # List all children in a family
    sub list_children ($class, $db, $family_id) {
        $db = $db->db if $db isa Registry::DAO;

        # Refuse structure. This lands in a WHERE clause, where SQL::Abstract
        # reads a hashref as an OPERATOR rather than a value -- { '!=' => $x }
        # renders `family_id != ?` and returns every other family's children,
        # names, ages, grades and allergies included. The argument comes from
        # workflow run data, which a client can shape, so the refusal belongs
        # here rather than in each caller.
        croak 'list_children: family id must be a scalar'
            if ref $family_id;
        my $results = $db->select(
            'family_members',
            undef,
            { family_id => $family_id },
            { -asc => 'birth_date' }
        )->hashes;
        
        return [ map { Registry::DAO::FamilyMember->new(%$_) } @$results ];
    }
    
    # The Stripe invoices a payer's past due bookings owe, earliest failure
    # first. The dashboard shows each one's pay link, which only Stripe holds.
    sub past_due_invoice_ids ( $class, $db, $payer_id ) {
        $db = $db->db if $db isa Registry::DAO;
        croak 'past_due_invoice_ids: payer id must be a scalar' if ref $payer_id;
        return $db->query( q{
            SELECT p.invoice_id
              FROM entitlement_past_due_invoices p
              JOIN entitlements e ON e.id = p.entitlement_id AND e.state = 'active' AND e.payer_user_id = ?
              JOIN family_members fm ON fm.id = e.holder_family_member_id AND fm.family_id = ?
             ORDER BY p.failed_at, p.invoice_id
        }, $payer_id, $payer_id )->arrays->flatten->to_array;
    }

    # What a parent sees: each child of the family with the bookings the parent
    # pays for, and the places the parent waits for. Nothing of another
    # family's: a child must belong to the family and its booking to the payer.
    # Days are the location's. $invoice_urls maps a Stripe invoice id to its
    # pay link, which the caller asked Stripe for (past_due_invoice_ids).
    #
    #   { children => [ { id, name, bookings => [ { entitlement_id, offer,
    #       session, first_day, last_day, state, past_due => { since,
    #       invoice_url }, plan => { paid_cents, owed => [ { due_date,
    #       amount_cents, status } ] }, marks => { date => mark },
    #       makeup_credits => n, pending_request => kind } ],
    #       waitlist => [ { id, session, position, state, offer_expires_at } ] } ],
    #     stats => { bookings, waitlist, attendance_rate } }
    sub dashboard ( $class, $db, $payer_id, $invoice_urls = {} ) {
        $db = $db->db if $db isa Registry::DAO;
        croak 'dashboard: payer id must be a scalar' if ref $payer_id;
        require Registry::DAO::Entitlement;
        require Registry::DAO::Payment;
        require Registry::DAO::WaitlistEntry;

        my @children = $db->select( 'family_members', [ 'id', 'child_name' ], { family_id => $payer_id },
            { -asc => [ 'child_name', 'id' ] } )->hashes->each;
        my %child = map { $_->{id} => { id => $_->{id}, name => $_->{child_name}, bookings => [], waitlist => [] } } @children;

        my $bookings = $db->query( q{
            SELECT e.id AS entitlement_id, e.holder_family_member_id AS child_id, e.state, o.name AS offer,
                   r.name AS session, d.first_day, d.last_day,
                   CASE WHEN e.state = 'active' AND e.past_due_since IS NOT NULL
                        THEN to_char(e.past_due_since AT TIME ZONE d.time_zone, 'YYYY-MM-DD') END AS past_due_since,
                   (SELECT q.kind FROM entitlement_requests q WHERE q.entitlement_id = e.id AND q.state = 'pending') AS pending_request
              FROM entitlements e
              JOIN family_members fm ON fm.id = e.holder_family_member_id AND fm.family_id = ?
              JOIN offers o ON o.id = e.offer_id
              JOIN LATERAL (
                   SELECT r.id, r.name, r.event_id FROM entitlement_units u JOIN resources r ON r.id = u.resource_id
                    WHERE u.entitlement_id = e.id ORDER BY r.name, r.id LIMIT 1 ) r ON true
              JOIN LATERAL (
                   SELECT to_char(min(ev.time AT TIME ZONE l.time_zone), 'YYYY-MM-DD') AS first_day,
                          to_char(max(ev.time AT TIME ZONE l.time_zone), 'YYYY-MM-DD') AS last_day,
                          coalesce(min(l.time_zone), 'UTC') AS time_zone
                     FROM events ev JOIN locations l ON l.id = ev.location_id
                    WHERE ev.session_resource_id = r.id OR ev.id = r.event_id ) d ON true
             WHERE e.payer_user_id = ? AND e.state <> 'transferred'
             ORDER BY d.first_day, r.name, e.id
        }, $payer_id, $payer_id )->hashes->to_array;
        my @ids = map { $_->{entitlement_id} } @$bookings;

        my ( %owed, %invoices, %marks, %credits, %paid );
        # Paid so far, over each booking's transfer chain, as Entitlement->paid_cents counts it.
        $paid{ $_->[0] } = $_->[1] for $db->query( q{
            WITH RECURSIVE chain(root, id, prev) AS (
                SELECT e.id, e.id, e.transferred_from_entitlement_id FROM entitlements e WHERE e.id = ANY(?::uuid[])
                UNION ALL
                SELECT c.root, p.id, p.transferred_from_entitlement_id FROM entitlements p JOIN chain c ON p.id = c.prev ),
            shares AS (SELECT c.root, sum(e.payment_share_cents) AS cents FROM chain c JOIN entitlements e ON e.id = c.id GROUP BY c.root),
            took   AS (SELECT c.root, sum(p.amount_cents - coalesce((p.metadata->>'change_fee_cents')::int, 0)) AS cents
                         FROM chain c JOIN payments p ON p.entitlement_id = c.id AND p.status = ANY(?) GROUP BY c.root),
            back   AS (SELECT c.root, sum(r.amount_cents) AS cents FROM chain c JOIN entitlement_refunds r ON r.entitlement_id = c.id GROUP BY c.root)
            SELECT i.id, coalesce(shares.cents, 0) + coalesce(took.cents, 0) - coalesce(back.cents, 0)
              FROM unnest(?::uuid[]) AS i(id)
              LEFT JOIN shares ON shares.root = i.id LEFT JOIN took ON took.root = i.id LEFT JOIN back ON back.root = i.id
        }, \@ids, Registry::DAO::Payment->_settled_statuses, \@ids )->arrays->each;
        push $owed{ delete $_->{entitlement_id} }->@*, $_ for $db->query( q{
            SELECT entitlement_id, to_char(due_date, 'YYYY-MM-DD') AS due_date, amount_cents, status
              FROM payments
             WHERE entitlement_id = ANY(?::uuid[]) AND instalment_seq IS NOT NULL
               AND NOT (status = ANY(?)) AND status <> 'cancelled'
             ORDER BY due_date, instalment_seq
        }, \@ids, Registry::DAO::Payment->_settled_statuses )->hashes->each;
        push $invoices{ $_->{entitlement_id} }->@*, $_->{invoice_id} for $db->query( q{
            SELECT entitlement_id, invoice_id FROM entitlement_past_due_invoices
             WHERE entitlement_id = ANY(?::uuid[]) ORDER BY failed_at, invoice_id
        }, \@ids )->hashes->each;
        $marks{ $_->{entitlement_id} }{ $_->{date} } = $_->{mark} for $db->query( q{
            SELECT u.entitlement_id, u.mark, to_char(ev.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD') AS date
              FROM entitlement_uses u JOIN events ev ON ev.id = u.event_id JOIN locations l ON l.id = ev.location_id
             WHERE u.entitlement_id = ANY(?::uuid[])
        }, \@ids )->hashes->each;
        my $open = Registry::DAO::Entitlement->in_effect_sql( 'c', q{tstzrange(now(), now(), '[]')} );
        $credits{ $_->[0] } = $_->[1] for $db->query( qq{
            SELECT u.entitlement_id, count(DISTINCT c.id)
              FROM entitlement_uses u JOIN entitlements c ON c.id = u.credit_entitlement_id
             WHERE u.entitlement_id = ANY(?::uuid[]) AND $open
               AND NOT EXISTS (SELECT 1 FROM entitlement_units n WHERE n.entitlement_id = c.id)
             GROUP BY u.entitlement_id
        }, \@ids )->arrays->each;

        my ( $present, $marked ) = ( 0, 0 );
        for my $b (@$bookings) {
            my $id    = $b->{entitlement_id};
            my $mark  = $marks{$id} // {};
            my ($url) = grep {defined} map { $invoice_urls->{$_} } ( $invoices{$id} // [] )->@*;
            $present += grep { $_ eq 'present' } values %$mark;
            $marked  += keys %$mark;
            push $child{ $b->{child_id} }{bookings}->@*, {
                entitlement_id => $id,
                offer          => $b->{offer},
                session        => $b->{session},
                first_day      => $b->{first_day},
                last_day       => $b->{last_day},
                state          => $b->{state},
                past_due       => defined $b->{past_due_since} ? {
                    since => $b->{past_due_since}, invoice_url => $url,
                    # a grace policy's last day, in the location's zone; none when the place is kept
                    ends_on => scalar( ( Registry::DAO::Entitlement->find( $db, { id => $id } )->grace_deadline($db) )[1] ),
                } : undef,
                plan           => {
                    paid_cents => $paid{$id} // 0,
                    owed       => $owed{$id} // [],
                },
                marks           => $mark,
                makeup_credits  => $credits{$id} // 0,
                pending_request => $b->{pending_request},
            };
        }

        my $waiting = 0;
        for my $s ( Registry::DAO::WaitlistEntry->summaries_for_payer( $db, $payer_id )->@* ) {
            my $kid = $child{ $s->{family_member_id} } or next;
            push $kid->{waitlist}->@*, {
                id => $s->{id}, session => $s->{session}, position => $s->{position}, state => $s->{state},
                offer_expires_at => $s->{state} eq 'offered' ? $s->{deadline} : undef,
            };
            $waiting++;
        }

        return {
            children => [ map { $child{ $_->{id} } } @children ],
            stats    => {
                bookings        => scalar( grep { $_->{state} eq 'active' } @$bookings ),
                waitlist        => $waiting,
                attendance_rate => $marked ? int( 100 * $present / $marked + 0.5 ) : 0,
            },
        };
    }

    # Find eligible children for a session/event
    sub find_eligible_children ($class, $db, $family_id, $requirements = {}) {
        my $children = $class->list_children($db, $family_id);
        my @eligible;
        
        for my $child (@$children) {
            # Check age eligibility
            if (defined $requirements->{min_age} || defined $requirements->{max_age}) {
                next unless $child->is_age_eligible(
                    $requirements->{min_age},
                    $requirements->{max_age},
                    $requirements->{as_of_date}
                );
            }
            
            # Check grade eligibility
            if ($requirements->{grades}) {
                next unless $child->is_grade_eligible($requirements->{grades});
            }
            
            push @eligible, $child;
        }
        
        return \@eligible;
    }
    
    # Check if family has multiple children
    sub has_multiple_children ($class, $db, $family_id) {
        $db = $db->db if $db isa Registry::DAO;
        my $count = $db->select('family_members', 'COUNT(*)', { family_id => $family_id })->array->[0];
        return $count > 1;
    }
}