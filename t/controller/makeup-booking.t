#!/usr/bin/env perl
# ABOUTME: The makeup-booking workflow over HTTP: staff find a child's make-up credit and book an occurrence with it.
# ABOUTME: A booking takes a seat under the resource lock; parents call ahead, so only staff and admins may book.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::Sessions qw( make_session );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::Offer;
use Registry::DAO::Resource;
use Registry::DAO::WaitlistEntry;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $made = 0;

sub member ( $role, $type = $role ) {
    my $n    = ++$made;
    my $user = Test::Registry::Fixtures::create_user( $dao, {
        username => "mb_${role}_$n", name => "MB \u$role $n", email => "mb_${role}_$n\@makeup.test",
        user_type => $type } );
    join_tenant( $dao, $user, $role );
    return $user;
}

my $teacher = member('staff');
my $floor   = Test::Registry::Fixtures::create_location( $db,
    { name => 'Studio floor', slug => 'studio-floor', time_zone => 'America/New_York' } );
# Each subtest sells its own make-up class, so one's occurrences are never listed in another.
my ( $class, $makeup_offer );
sub fresh_class (%policies) {
    my $n = ++$made;
    $class = $db->insert( 'projects', { name => "Make-up wheel $n", slug => "makeup-wheel-$n" }, { returning => 'id' } )->hash->{id};
    $makeup_offer = Registry::DAO::Offer->create( $db, { name => "Make-up wheel class $n" } )
        ->draft( $db, offer_terms( undef, class_project_id => $class, per_booking_cap => 1,
            policies => { refund => { kind => 'none' }, expiry => { kind => 'end_of_occurrence' }, %policies } ) )
        ->publish($db);
}

# An occurrence of the make-up class $hours from now with $capacity seats.
sub occurrence ( $hours, $capacity = 4 ) {
    my $event = $db->insert( 'events', {
        project_id => $class, location_id => $floor->id, teacher_id => $teacher->id,
        time => \"now() + interval '$hours hours'", duration => 60, capacity => $capacity, status => 'published',
    }, { returning => 'id' } )->hash->{id};
    return Registry::DAO::Resource->for_occurrence( $db, $event );
}

# A child whose absence from a session earned a make-up credit, good for
# $days days: ( the credit, the child's name, the payer ).
sub credit ( $days = 30 ) {
    my $n       = ++$made;
    my $session = make_session( $db, days => [qw( 2020-06-01 2020-06-02 2020-06-03 )] );    # its absence is marked
    my $parent  = member('parent');
    my $name    = "Mabel$n Makeup";
    my $kid     = Registry::DAO::FamilyMember->create( $db,
        { family_id => $parent->id, child_name => $name, birth_date => '2018-05-01' } )->id;
    my $use     = { kind => 'makeup', offer_id => $makeup_offer->offer_id, credit_days => $days };
    my $version = Registry::DAO::Offer->create( $db, { name => "Term $n" } )
        ->draft( $db, offer_terms( $session->id, policies => { refund => { kind => 'none' }, use => $use } ) )->publish($db);
    my $booking = Registry::DAO::Entitlement->grant( $db, {
        holder_family_member_id => $kid, payer_user_id => $parent->id,
        offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($db) )[1],
        resource_id => $session->id, units => 1,
    } );
    $booking->mark_day( $db, $session->session_days($db)->[0]{id}, 'absent', $teacher->id );
    return ( $booking->makeup_credits($db)->[0], $name, $parent );
}

sub client ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user ) if $user;
    return $t;
}

sub post_form ($t) { $t->tx->res->dom->at('#workflow-content form[method=POST]') }

# Staff search for $name, choose the credit, and reach the occurrence page.
sub to_occurrences ( $t, $credit, $name ) {
    $t->get_ok( '/makeup-booking?q=' . $name =~ s/ /+/gr )->status_is(200)->content_like(qr/\Q$name\E/);
    my $form = post_form($t) or return fail 'the credit page has a form';
    $t->post_ok( $form->attr('action') => form => { credit_id => $credit->id } )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->status_is(200);
}

sub listed ($t) { [ map { $_->attr('value') } $t->tx->res->dom->find('#workflow-content input[name=occurrence_id]')->each ] }

subtest 'staff book a make-up and a seat is taken' => sub {
    fresh_class();
    my ( $credit, $name ) = credit();
    my $when = occurrence(48);
    my $free = $when->free_units($db);

    my $t = client( member('staff') );
    to_occurrences( $t, $credit, $name );
    is_deeply listed($t), [ $when->id ], 'the occurrence is offered';
    $t->post_ok( post_form($t)->attr('action') => form => { occurrence_id => $when->id } )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->status_is(200)->content_like(qr/booked/i);

    is $when->free_units($db), $free - 1, 'a seat is taken';
    is_deeply Registry::DAO::Entitlement->find( $db, { id => $credit->id } )->units( $db, $when->id ), [1], 'the credit holds it';
    my ( undef, $ends ) = $when->occurrence_window($db);
    ok $db->query( q{SELECT upper(in_effect) = ?::timestamptz FROM entitlements WHERE id = ?}, $ends, $credit->id )->array->[0],
        'its period ends when the class does';

    my $day = $db->query( q{SELECT to_char(time AT TIME ZONE 'America/New_York', 'YYYY-MM-DD') FROM events WHERE id = ?},
        $when->event_id )->array->[0];
    $t->get_ok("/in-studio-day-view?location_id=${\ $floor->id }&day=$day")->status_is(200);
    my $row = $t->tx->res->dom->at(qq{[data-occurrence="${\ $when->id }"] [data-entitlement="${\ $credit->id }"]});
    ok $row, 'the class shows the make-up booking on the day view';
    like $row->all_text, qr/\Q$name\E/, 'under the child';
};

subtest 'a second booking with the same credit is refused' => sub {
    fresh_class();
    my ( $credit, $name ) = credit();
    my ( $first, $second ) = ( occurrence(24), occurrence(30) );
    $credit->book_makeup( $db, $first->id, $teacher->id );

    my $free = $second->free_units($db);
    throws_ok { $credit->book_makeup( $db, $second->id, $teacher->id ) } 'Registry::DAO::Entitlement::Refused',
        'the credit holds a seat already';
    is $second->free_units($db), $free, 'nothing is taken';

    my $t = client( member('staff') );
    $t->get_ok( '/makeup-booking?q=' . $name =~ s/ /+/gr )->status_is(200)->content_unlike(qr/credit_id/);
    $t->get_ok('/makeup-booking')->status_is(200);
    $t->post_ok( post_form($t)->attr('action') => form => { credit_id => $credit->id } )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->content_like(qr/not available/i);
    is $second->free_units($db), $free, 'posting the credit again takes nothing';
};

subtest 'an occurrence after the credit end is not listed' => sub {
    fresh_class();
    my ( $credit, $name ) = credit(30);
    my ( $soon, $late ) = ( occurrence(48), occurrence( 24 * 45 ) );

    my $t = client( member('staff') );
    to_occurrences( $t, $credit, $name );
    is_deeply listed($t), [ $soon->id ], 'only the class that starts before the credit ends';
    throws_ok { $credit->book_makeup( $db, $late->id, $teacher->id ) } 'Registry::DAO::Entitlement::Refused', 'booking it is refused';
    is $late->free_units($db), $late->capacity, 'and takes no seat';
};

subtest 'a full or elsewhere-sold occurrence is refused' => sub {
    fresh_class();
    my ( $credit, $name ) = credit();
    my $full = occurrence( 20, 1 );
    my ( $other, $e ) = credit();
    $other->book_makeup( $db, $full->id, $teacher->id );
    throws_ok { $credit->book_makeup( $db, $full->id, $teacher->id ) } 'Registry::DAO::Entitlement::Refused', 'no room';

    my $stray = $db->insert( 'projects', { name => 'Other class', slug => 'other-class' }, { returning => 'id' } )->hash->{id};
    my $event = $db->insert( 'events', {
        project_id => $stray, location_id => $floor->id, teacher_id => $teacher->id,
        time => \"now() + interval '30 hours'", duration => 60, capacity => 4, status => 'published',
    }, { returning => 'id' } )->hash->{id};
    my $other_class = Registry::DAO::Resource->for_occurrence( $db, $event );
    throws_ok { $credit->book_makeup( $db, $other_class->id, $teacher->id ) } 'Registry::DAO::Entitlement::Refused',
        'a class its offer does not buy';
    is $credit->unit_count($db), 0, 'the credit is still unspent';
};

subtest 'an ended credit cannot book' => sub {
    fresh_class();
    my ($credit) = credit();
    $credit->end( $db, 'expired', 'test' );
    my $when = occurrence(24);
    throws_ok { $credit->book_makeup( $db, $when->id, $teacher->id ) } 'Registry::DAO::Entitlement::Refused', 'refused';
    is $when->free_units($db), $when->capacity, 'no seat taken';
};

subtest 'a make-up does not take a seat a waiting child is owed' => sub {
    fresh_class();
    my ($credit) = credit();
    my $when = occurrence(24);
    $db->update( 'resources', { waitlist => { -json => { kind => 'queue', offer_hold_hours => 24 } } }, { id => $when->id } );
    my $waiting = Registry::DAO::FamilyMember->create( $db,
        { family_id => member('parent')->id, child_name => 'Waiting child', birth_date => '2018-05-01' } );
    Registry::DAO::WaitlistEntry->join( $db, {
        resource_id => $when->id, family_member_id => $waiting->id, payer_user_id => $waiting->family_id } );

    throws_ok { $credit->book_makeup( $db, $when->id, $teacher->id ) } 'Registry::DAO::Entitlement::Refused',
        'a waiting queue closes the freed seat to a make-up';
    is $credit->unit_count($db), 0, 'the credit is unspent';
    is_deeply $credit->makeup_occurrences($db), [], 'and the class is not listed';
};

subtest 'a parent gets 403 from makeup-booking' => sub {
    my ( $credit, $name, $parent ) = credit();
    my $when = occurrence(24);
    my $t = client($parent);
    $t->get_ok('/makeup-booking')->status_is(403);
    $t->post_ok( '/makeup-booking' => form => { credit_id => $credit->id } )->status_is(403);
    is $when->free_units($db), $when->capacity, 'nothing is booked';
    client()->get_ok('/makeup-booking')->status_is(302);
};

subtest 'a make-up credit cannot be changed through entitlement-change' => sub {
    # Even an offer whose change policy is a window: a credit holds no seat to move.
    fresh_class( change => { kind => 'window', window_hours => 48, fee_cents => 0, targets => 'same_offer' } );
    my ( $credit, $name, $parent ) = credit();
    my $t = client($parent);
    $t->get_ok('/entitlement-change')->status_is(200);
    $t->post_ok( post_form($t)->attr('action') => form => { entitlement_id => $credit->id } )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->status_is(200)->content_like(qr/cannot be changed/i);
};

done_testing;
