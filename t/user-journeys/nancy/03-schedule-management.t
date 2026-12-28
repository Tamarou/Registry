#!/usr/bin/env perl
# ABOUTME: Nancy user journey: schedule management -- view parent dashboard, upcoming events, recent attendance
# ABOUTME: Tests authenticated parent dashboard routes, and the bookings, upcoming days and marks they show

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers;
use Test::Registry::Helpers qw(join_tenant);
use Test::Registry::Fixtures;

use Registry::DAO::User;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::FamilyMember;
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Registry::DAO::Entitlement;
use Registry::DAO::Family;

my $tdb = Test::Registry::DB->new;
my $db  = $tdb->db;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $db } );

# Create tenant
my $tenant = Test::Registry::Fixtures::create_tenant( $db, {
    name => 'Nancy Schedule School',
    slug => 'nancy_schedule',
} );

$db->schema( $tenant->slug );

# Build test data: a session of three days, the first of them tomorrow, at a location
my $location = Test::Registry::Fixtures::create_location( $db, {
    name => 'Oak Park School',
    slug => 'oak-park',
} );

my $teacher = Test::Registry::Fixtures::create_user( $db, {
    username  => 'nancy_sched_teacher',
    name      => 'Ms Nguyen',
    email     => 'ms.nguyen@oakpark.edu',
    user_type => 'staff',
} );

my $session = make_session( $db,
    name        => 'Fall 2025 Drama',
    location_id => $location->id,
    teacher_id  => $teacher->id,
    days        => [ map { DateTime->now( time_zone => 'America/New_York' )->add( days => $_ )->ymd } 1 .. 3 ],
);

# Create Nancy as parent and enroll her child
my $nancy = Registry::DAO::User->create( $db->db, {
    username  => 'nancy.sched',
    name      => 'Nancy Schedule',
    email     => 'nancy.sched@family.example',
    user_type => 'parent',
} );
# A parent member of the platform tenant, whose host these requests use.
join_tenant( $db, $nancy );

my $child = Registry::DAO::FamilyMember->create( $db->db, {
    family_id  => $nancy->id,
    child_name => 'Mia Schedule',
    birth_date => '2015-07-20',
    grade      => '4th',
} );

my $booking = book_child( $db->db, $session, session_offer( $db->db, $session ), $nancy->id, $child->id );

# Helper: log Nancy in via magic link
my sub login_nancy () {
    my ( $token_obj, $plaintext ) = Registry::DAO::MagicLinkToken->generate( $db->db, {
        user_id => $nancy->id,
        purpose => 'login',
    } );

    $t->get_ok("/auth/magic/$plaintext");
    $t->post_ok("/auth/magic/$plaintext/complete")->status_is(302);
}

login_nancy();

subtest 'Unauthenticated access to dashboard is rejected' => sub {
    # Use a fresh Test::Registry::Mojo instance with no session
    my $t2 = Test::Registry::Mojo->new('Registry');
    $t2->app->helper( dao => sub { $db } );

    $t2->get_ok('/parent/dashboard')
       ->status_is(302, 'Unauthenticated user is redirected to login');
};

subtest 'Unauthenticated access to upcoming events is rejected' => sub {
    my $t2 = Test::Registry::Mojo->new('Registry');
    $t2->app->helper( dao => sub { $db } );

    $t2->get_ok('/parent/dashboard/upcoming_events')
       ->status_is(302, 'Unauthenticated user is redirected');
};

subtest 'Authenticated parent can load the dashboard' => sub {
    $t->get_ok('/parent/dashboard')
      ->status_is(302, 'The old dashboard redirects to the family home');
    # Nancy is a parent on the platform host, where / serves registry-storefront,
    # so her family home is tenant-storefront at its own slug.
    my $home = $t->tx->res->headers->location;
    is $home, '/tenant-storefront', 'which is the storefront at its own slug';
    $t->get_ok($home)
      ->status_is(200, 'The family home returns 200')
      ->element_exists('[data-home-panel="bookings"]', 'with the bookings panel');
    $t->get_ok('/parent/dashboard/bookings')
      ->status_is(200, 'Bookings panel returns 200');
};

subtest 'Authenticated parent can load upcoming events endpoint' => sub {
    $t->get_ok('/parent/dashboard/upcoming_events')
      ->status_is(200, 'Upcoming events endpoint returns 200');
};

subtest 'Authenticated parent can load recent attendance endpoint' => sub {
    $t->get_ok('/parent/dashboard/recent_attendance')
      ->status_is(200, 'Recent attendance endpoint returns 200');
};

subtest 'Authenticated parent can load unread messages count' => sub {
    $t->get_ok('/parent/dashboard/unread_messages_count')
      ->status_is(200, 'Unread messages count endpoint returns 200')
      ->json_is('/unread_count', 0, 'New parent has zero unread messages');
};

subtest 'The dashboard shows the booking and its days' => sub {
    $t->get_ok('/parent/dashboard/bookings')->status_is(200)
      ->content_like( qr/Fall 2025 Drama/, 'the session is on the dashboard' )
      ->content_like( qr/Mia Schedule/, 'under the child' );
    $t->get_ok('/parent/dashboard/upcoming_events?days=7')->status_is(200)
      ->content_like( qr/Fall 2025 Drama/, 'its coming days are listed' )
      ->content_like( qr/Oak Park School/, 'at the location' );
};

subtest 'Child holds a booking' => sub {
    my $held = Registry::DAO::Entitlement->find( $db->db, { id => $booking->id } );
    is( $held->state, 'active', 'The booking is active' );
    is( $held->payer_user_id, $nancy->id, 'Paid by Nancy' );
    is( $held->holder_family_member_id, $child->id, 'Held for Mia' );
};

subtest 'Children are linked to parent' => sub {
    my $children = Registry::DAO::FamilyMember->get_children_for_parent( $db->db, $nancy->id );
    ok( scalar(@$children) >= 1, 'At least one child found for parent' );
    my ($mia) = grep { $_->{child_name} eq 'Mia Schedule' } @$children;
    ok( $mia, 'Mia appears in children list' );
};

subtest 'Another family never appears' => sub {
    my $other = Registry::DAO::User->create( $db->db, { username => 'nancy.other', name => 'Other', email => 'nancy.other@family.example', user_type => 'parent' } );
    my $kid   = Registry::DAO::FamilyMember->create( $db->db, { family_id => $other->id, child_name => 'Zed Other', birth_date => '2015-01-01', grade => '4th' } );
    book_child( $db->db, $session, session_offer( $db->db, $session ), $other->id, $kid->id );
    $t->get_ok('/parent/dashboard/bookings')->status_is(200)->content_unlike( qr/Zed Other/, 'the other family\'s child is not shown' );
};

done_testing;
