use 5.42.0;
use Object::Pad;

class Registry::DAO::Family {
    use Carp qw( croak );
    use Registry::DAO::Resource;
    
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
    
    # Which bookings a viewer's panel reads, as a WHERE condition on entitlements e and its binds.
    # A parent's are those they pay for that a child of their family holds. A student's are those
    # they hold themselves (ADR 008, decision 10): no user account is linked to a family member, so
    # a booking a parent made for a child stays the parent's. `pays` is whether the viewer pays for
    # it, the payer or a holder who paid for themselves: only then is its money theirs to see.
    my %SCOPE = (
        family => sub ($id) {
            ( q{e.payer_user_id = ? AND e.holder_family_member_id IN (SELECT id FROM family_members WHERE family_id = ?)}, $id, $id );
        },
        holder => sub ($id) { ( q{e.holder_user_id = ?}, $id ) },
    );
    sub _scope ( $scope, $id ) {
        croak "no booking scope '$scope'" unless $SCOPE{$scope};
        croak "$scope: viewer id must be a scalar" if ref $id;
        return $SCOPE{$scope}->($id);
    }
    my $PAYS = q{coalesce(e.payer_user_id, e.holder_user_id) = ?};

    # The Stripe invoices a payer's past due bookings owe, earliest failure
    # first. The dashboard shows each one's pay link, which only Stripe holds.
    sub past_due_invoice_ids ( $class, $db, $payer_id ) { $class->_past_due( $db, family => $payer_id ) }

    # The Stripe invoices owed on the past due bookings user $user_id holds and pays for themselves.
    sub held_past_due_invoice_ids ( $class, $db, $user_id ) { $class->_past_due( $db, holder => $user_id ) }

    sub _past_due ( $class, $db, $scope, $id ) {
        $db = $db->db if $db isa Registry::DAO;
        my ( $where, @bind ) = _scope( $scope, $id );
        return $db->query( qq{
            SELECT p.invoice_id
              FROM entitlement_past_due_invoices p
              JOIN entitlements e ON e.id = p.entitlement_id AND e.state = 'active'
             WHERE $where AND $PAYS
             ORDER BY p.failed_at, p.invoice_id
        }, @bind, $id )->arrays->flatten->to_array;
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
        require Registry::DAO::WaitlistEntry;

        my @children = $db->select( 'family_members', [ 'id', 'child_name' ], { family_id => $payer_id },
            { -asc => [ 'child_name', 'id' ] } )->hashes->each;
        my %child = map { $_->{id} => { id => $_->{id}, name => $_->{child_name}, bookings => [], waitlist => [] } } @children;

        my ( $bookings, $stats ) = $class->_bookings( $db, family => $payer_id, $invoice_urls );
        push $child{ $_->{child_id} }{bookings}->@*, $_->{booking} for @$bookings;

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
            stats    => { %$stats, waitlist => $waiting },
        };
    }

    # What a student sees (ADR 008, decision 10): the bookings user $user_id holds, as dashboard
    # gives them, under one entry for the student with no name and no waitlist (a waiting place is
    # a family member's). Nothing of anyone else's: a booking someone else holds is never read, and
    # one the student holds but someone else pays for shows no money (past_due and plan are undef).
    sub holder_dashboard ( $class, $db, $user_id, $invoice_urls = {} ) {
        $db = $db->db if $db isa Registry::DAO;
        my ( $bookings, $stats ) = $class->_bookings( $db, holder => $user_id, $invoice_urls );
        return {
            children => [ { id => $user_id, name => undef, bookings => [ map { $_->{booking} } @$bookings ], waitlist => [] } ],
            stats    => { %$stats, waitlist => 0 },
        };
    }

    # The bookings $scope gives viewer $id, each as { child_id, booking } in the shape dashboard
    # documents, and their stats (bookings, attendance_rate).
    sub _bookings ( $class, $db, $scope, $id, $invoice_urls ) {
        require Registry::DAO::Entitlement;
        require Registry::DAO::Payment;
        my ( $where, @bind ) = _scope( $scope, $id );

        my $TITLE    = Registry::DAO::Resource->title_sql;
        my $bookings = $db->query( qq{
            SELECT e.id AS entitlement_id, e.holder_family_member_id AS child_id, e.state, o.name AS offer,
                   r.title AS session, d.first_day, d.last_day, $PAYS AS pays,
                   CASE WHEN e.state = 'active' AND e.past_due_since IS NOT NULL
                        THEN to_char(e.past_due_since AT TIME ZONE d.time_zone, 'YYYY-MM-DD') END AS past_due_since,
                   (SELECT q.kind FROM entitlement_requests q WHERE q.entitlement_id = e.id AND q.state = 'pending') AS pending_request
              FROM entitlements e
              JOIN offers o ON o.id = e.offer_id
              JOIN LATERAL (
                   SELECT r.id, r.name, $TITLE AS title, r.event_id FROM entitlement_units u JOIN resources r ON r.id = u.resource_id
                    WHERE u.entitlement_id = e.id ORDER BY r.name, r.id LIMIT 1 ) r ON true
              JOIN LATERAL (
                   SELECT to_char(min(ev.time AT TIME ZONE l.time_zone), 'YYYY-MM-DD') AS first_day,
                          to_char(max(ev.time AT TIME ZONE l.time_zone), 'YYYY-MM-DD') AS last_day,
                          coalesce(min(l.time_zone), 'UTC') AS time_zone
                     FROM events ev JOIN locations l ON l.id = ev.location_id
                    WHERE ev.session_resource_id = r.id OR ev.id = r.event_id ) d ON true
             WHERE $where AND e.state <> 'transferred'
             ORDER BY d.first_day, r.name, e.id
        }, $id, @bind )->hashes->to_array;
        my @ids = map { $_->{entitlement_id} } @$bookings;

        my ( %owed, %invoices, %marks, %credits, %paid );
        %paid = %{ Registry::DAO::Entitlement->paid_cents_for( $db, \@ids ) };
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
        my @out;
        for my $b (@$bookings) {
            my $id    = $b->{entitlement_id};
            my $mark  = $marks{$id} // {};
            my $pays  = $b->{pays};
            my ($url) = grep {defined} map { $invoice_urls->{$_} } ( $invoices{$id} // [] )->@*;
            $present += grep { $_ eq 'present' } values %$mark;
            $marked  += keys %$mark;
            push @out, { child_id => $b->{child_id}, booking => {
                entitlement_id => $id,
                offer          => $b->{offer},
                session        => $b->{session},
                first_day      => $b->{first_day},
                last_day       => $b->{last_day},
                state          => $b->{state},
                past_due       => $pays && defined $b->{past_due_since} ? {
                    since => $b->{past_due_since}, invoice_url => $url,
                    # a grace policy's last day, in the location's zone; none when the place is kept
                    ends_on => scalar( ( Registry::DAO::Entitlement->find( $db, { id => $id } )->grace_deadline($db) )[1] ),
                } : undef,
                plan           => $pays ? {
                    paid_cents => $paid{$id} // 0,
                    owed       => $owed{$id} // [],
                } : undef,
                marks           => $mark,
                makeup_credits  => $credits{$id} // 0,
                pending_request => $b->{pending_request},
            } };
        }

        return ( \@out, {
            bookings        => scalar( grep { $_->{state} eq 'active' } @$bookings ),
            attendance_rate => $marked ? int( 100 * $present / $marked + 0.5 ) : 0,
        } );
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
    
    # The marks most recently taken for the bookings a parent pays for, newest
    # first: present or absent, the day in the location's zone and the day it
    # was marked.
    sub recent_attendance ($class, $db, $parent_id, $limit = 10) {
        $db = $db->db if $db isa Registry::DAO;
        $limit = 10 unless defined $limit && $limit =~ /\A\d{1,3}\z/;

        return $db->query(q{
            SELECT x.mark AS status, fm.child_name, coalesce(ev.metadata->>'session_title', r.name) AS session_name,
                   to_char(ev.time AT TIME ZONE l.time_zone, 'Mon DD, HH12:MI AM') AS event_time,
                   to_char(x.recorded_at AT TIME ZONE l.time_zone, 'Mon DD') AS marked_on
              FROM entitlement_uses x
              JOIN entitlements e ON e.id = x.entitlement_id AND e.payer_user_id = ?
              JOIN family_members fm ON fm.id = e.holder_family_member_id AND fm.family_id = ?
              JOIN events ev ON ev.id = x.event_id
              JOIN locations l ON l.id = ev.location_id
              JOIN resources r ON r.id = x.occurrence_id
             ORDER BY x.recorded_at DESC, x.event_id
             LIMIT ?
        }, $parent_id, $parent_id, $limit)->hashes->to_array;
    }

    # Check if family has multiple children
    sub has_multiple_children ($class, $db, $family_id) {
        $db = $db->db if $db isa Registry::DAO;
        my $count = $db->select('family_members', 'COUNT(*)', { family_id => $family_id })->array->[0];
        return $count > 1;
    }
}