#!/usr/bin/env perl
# ABOUTME: Tests AdminDashboard->capacity_and_pricing: open seats, the prices a buyer could choose, and what they could bring in.
# ABOUTME: Real sessions, class occurrences, offers and waitlist offers; money stays per currency and conditional prices are labelled.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::Sessions qw( make_session session_offer );
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::Offer;
use Registry::DAO::Resource;
use Registry::DAO::WaitlistEntry;
use Registry::PriceOps::Hold;
use Registry::DAO::AdminDashboard;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$dao->import_workflows( [q(workflows/session-checkout.yml)] );

my $THROUGH = days_from_now(60);
my $made    = 0;

sub days ( $from, $count = 2 ) { [ map { days_from_now($_) } $from .. $from + $count - 1 ] }

sub rows () { +{ map { ( $_->{resource_id} => $_ ) } Registry::DAO::AdminDashboard->capacity_and_pricing( $db, through => $THROUGH, finances => 1 )->@* } }

my $filler = Test::Registry::Fixtures::create_user( $db, { username => 'cp_filler' } );
my $parent = Test::Registry::Fixtures::create_user( $db, { username => 'cp_parent' } );

sub book ( $s, $version ) {
    Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $filler->id, offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $s->id, units => 1 } );
}

sub hold ( $s, $units ) {
    my $workflow = $db->insert( 'workflows', { slug => 'cp-' . ++$made, name => "CP $made" }, { returning => 'id' } )->hash->{id};
    my $run      = $db->insert( 'workflow_runs', { workflow_id => $workflow }, { returning => 'id' } )->hash->{id};
    Registry::PriceOps::Hold->place( $db, { resource_id => $s->id, units => $units, workflow_run_id => $run,
        expires_at => \"clock_timestamp() + interval '15 minutes'" } );
}

subtest 'open seats are capacity less committed seats' => sub {
    my $s = make_session( $db, days => days(10), capacity => 5 );
    my $v = session_offer( $db, $s );
    is rows()->{ $s->id }{open_seats}, 5, 'nothing taken: every seat is open';
    book( $s, $v );
    is rows()->{ $s->id }{open_seats}, 4, 'a booked seat counts';
    hold( $s, 2 );
    my $row = rows()->{ $s->id };
    is $row->{open_seats}, 2, 'a live hold counts';
    is $row->{capacity}, 5, 'capacity is the resource\'s';

    # An offered waitlist seat is taken, though free_for_public is 0 for another reason.
    my $q = make_session( $db, days => days(12), capacity => 1, waitlist => { kind => 'queue', offer_hold_hours => 48 } );
    my $qv = session_offer( $db, $q );
    my $booking = book( $q, $qv );
    my $child = Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => 'CP Kid', birth_date => '2018-01-01' } );
    Registry::DAO::WaitlistEntry->join_and_tell( $db, { resource_id => $q->id, family_member_id => $child->id, payer_user_id => $parent->id } );
    is rows()->{ $q->id }{open_seats}, 0, 'a full session has no open seats';
    $booking->end( $db, 'refunded', 're_cp' );
    my $offered = Registry::DAO::WaitlistEntry->offer_next( $db, $q->id );
    ok $offered, 'the child in line is offered the freed seat';
    is rows()->{ $q->id }{open_seats}, 0, 'a seat owed to an offered child is taken';
    is $q->free_for_public($db), 0, 'though the public could not take it either way';

    # A seat a waiting child may get is still possible: free_for_public says 0, open_seats does not.
    my $w = make_session( $db, days => days(13), capacity => 1, waitlist => { kind => 'queue', offer_hold_hours => 48 } );
    my $wb = book( $w, session_offer( $db, $w ) );
    my $kid = Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => 'CP Waiter', birth_date => '2018-01-01' } );
    Registry::DAO::WaitlistEntry->join_and_tell( $db, { resource_id => $w->id, family_member_id => $kid->id, payer_user_id => $parent->id } );
    $wb->end( $db, 'refunded', 're_cp2' );
    is $w->free_for_public($db), 0, 'a freed seat is held for the child in line';
    is rows()->{ $w->id }{open_seats}, 1, 'but it is still an open seat';
};

subtest 'each choosable version has a price and a potential' => sub {
    my $s = make_session( $db, days => days(15), capacity => 5 );
    my $usd  = session_offer( $db, $s, price_cents => 30000 );
    my $eur  = session_offer( $db, $s, price_cents => 25000, currency => 'eur' );
    book( $s, $usd );
    my $row = rows()->{ $s->id };
    is $row->{kind}, 'session', 'a session';
    ok $row->{program_id} && $row->{program_name} && $row->{name}, 'with its program and name';
    is $row->{first_day}, days_from_now(15), 'its first day is a local date';
    my %by = map { ( $_->{offer_version_id} => $_ ) } $row->{prices}->@*;
    is scalar keys %by, 2, 'one price for each version';
    my $u = $by{ $usd->id };
    is_deeply [ @$u{qw( currency price_cents conditional conditions potential_cents )} ], [ 'USD', 30000, 0, [], 4 * 30000 ],
        'potential is open seats times the price';
    is $u->{offer_name}, Registry::DAO::Offer->find( $db, { id => $usd->offer_id } )->name, 'with the offer\'s name';
    my $e = $by{ $eur->id };
    is_deeply [ @$e{qw( currency price_cents potential_cents )} ], [ 'EUR', 25000, 100000 ], 'a euro price stays in euros, never added to dollars';
};

subtest 'sibling and early-bird versions are labelled conditional' => sub {
    my $s = make_session( $db, days => days(20), capacity => 4 );
    my $regular = session_offer( $db, $s, price_cents => 30000 );
    my $sibling = session_offer( $db, $s, price_cents => 27000, conditions => [ { kind => 'family_holds_entitlement' } ] );
    my $early   = session_offer( $db, $s, price_cents => 25000, conditions => [ { kind => 'before', at => '2099-01-01T00:00:00Z' } ] );
    my %by = map { ( $_->{offer_version_id} => $_ ) } rows()->{ $s->id }{prices}->@*;
    is_deeply [ @{ $by{ $regular->id } }{qw( conditional conditions )} ], [ 0, [] ], 'a plain version is not conditional';
    is_deeply [ @{ $by{ $sibling->id } }{qw( conditional conditions )} ], [ 1, ['family_holds_entitlement'] ], 'a sibling price is';
    is_deeply [ @{ $by{ $early->id } }{qw( conditional conditions )} ], [ 1, ['before'] ], 'an early-bird price is';
    is $by{ $sibling->id }{potential_cents}, 4 * 27000, 'each still has its own potential';
};

subtest 'an early-bird whose deadline passed is not listed' => sub {
    my $s = make_session( $db, days => days(22), capacity => 4 );
    my $regular = session_offer( $db, $s, price_cents => 30000 );
    my $early   = session_offer( $db, $s, price_cents => 25000, conditions => [ { kind => 'before', at => '2020-01-01T00:00:00Z' } ] );
    my @ids = map { $_->{offer_version_id} } rows()->{ $s->id }{prices}->@*;
    is_deeply \@ids, [ $regular->id ], 'only the version someone could still choose';
};

subtest 'in-studio class occurrences are included as classes' => sub {
    my $class = Test::Registry::Fixtures::create_project( $db, { name => 'CP Class', slug => 'cp-class' } );
    my $room  = Test::Registry::Fixtures::create_location( $db, { name => 'CP Room', slug => 'cp-room', time_zone => 'America/Chicago' } );
    my $teacher = Test::Registry::Fixtures::create_user( $db, { username => 'cp_teacher' } );
    my $occurrence = sub ( $interval, %o ) {
        my $event = $db->insert( 'events', {
            project_id => $class->id, location_id => $room->id, teacher_id => $teacher->id, duration => 60, capacity => 6,
            status => 'published', time => \"now() + interval '$interval'", %o,
        }, { returning => 'id' } )->hash->{id};
        Registry::DAO::Resource->for_occurrence( $db, $event );
    };
    my $soon = $occurrence->('5 days');
    my $late = $occurrence->('200 days');
    my $v = Registry::DAO::Offer->create( $db, { name => 'CP class offer' } )
        ->draft( $db, offer_terms( undef, class_project_id => $class->id, price_cents => 1500 ) )->publish($db);
    my $row = rows()->{ $soon->id };
    is $row->{kind}, 'class', 'a class';
    is $row->{program_name}, 'CP Class', 'under its program';
    is $row->{capacity}, 6, 'with the event\'s seats';
    is $row->{open_seats}, 6, 'all open';
    is $row->{first_day}, $db->query( q{SELECT (time AT TIME ZONE 'America/Chicago')::date::text FROM events WHERE id = ?}, $soon->event_id )->array->[0],
        'on the occurrence\'s local date';
    is_deeply [ map { @$_{qw( offer_version_id price_cents potential_cents )} } $row->{prices}->@* ], [ $v->id, 1500, 9000 ], 'priced by the class offer';
    ok !rows()->{ $late->id }, 'an occurrence past through is left out';
};

subtest 'past and unpublished sessions are not' => sub {
    my $past = make_session( $db, days => days( -5, 2 ), capacity => 3 );
    my $far  = make_session( $db, days => days( 90, 2 ), capacity => 3 );
    my $draft = make_session( $db, days => days(25), capacity => 3, status => 'draft' );
    # Its first day is today at the location and it began at 00:00 there, whatever the server's zone.
    my $ny_today = $db->query( q{SELECT (now() AT TIME ZONE 'America/New_York')::date::text} )->array->[0];
    my $today = make_session( $db, days => [$ny_today], capacity => 3, start => '00:00', minutes => 1 );
    session_offer( $db, $_ ) for $past, $far, $draft, $today;
    my $got = rows();
    ok !$got->{ $past->id }, 'a session whose first day is before today';
    ok !$got->{ $far->id }, 'one whose first day is after through';
    ok !$got->{ $draft->id }, 'one not on sale';
    ok !$got->{ $today->id }, 'one that has already begun';
    my $edge = make_session( $db, days => days(60), capacity => 3 );
    ok rows()->{ $edge->id }, 'a first day on through itself is in';
};

subtest 'money is left out unless asked for, and local today is the studio\'s' => sub {
    my @plain = Registry::DAO::AdminDashboard->capacity_and_pricing( $db, through => $THROUGH )->@*;
    ok @plain && !grep( { exists $_->{prices} } @plain ), 'no prices key by default';
    my ( $min, $max ) = Registry::DAO::AdminDashboard->local_today_range($db);
    ok $min le $max, 'an earliest and a latest local today';
    is $min, $db->query( q{SELECT min((now() AT TIME ZONE time_zone)::date)::text FROM locations} )->array->[0], 'read from the locations\' zones';
};

done_testing;
