#!/usr/bin/env perl
# ABOUTME: Proves the parent dashboard names each booking's offer, session and location days, one row per booking.
# ABOUTME: A session of several days, held by several children, must not multiply rows, and upcoming days carry the location's name and zone.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer book_child );

use Registry::DAO::Event;
use Registry::DAO::Family;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;

my $teacher = Test::Registry::Fixtures::create_user( $db, { username => 'dash_teacher' } );
my $parent  = Test::Registry::Fixtures::create_user( $db, { username => 'dash_parent' } );
my $liam    = Registry::DAO::Family->add_child( $db, $parent->id, { child_name => 'Liam Parent', birth_date => '2016-04-10', grade => '3' } );
my $noor    = Registry::DAO::Family->add_child( $db, $parent->id, { child_name => 'Noor Parent', birth_date => '2017-04-10', grade => '2' } );

# Three days, a few days from now, so they are upcoming; the location is in Chicago.
my $location = Test::Registry::Fixtures::create_location( $db,
    { name => 'Maple Street School', slug => 'maple-street', time_zone => 'America/Chicago',
      address_info => { street_address => '7 Maple St', city => 'Springfield', state => 'IL', postal_code => '62701' } } );
my $session = make_session( $db, name => 'Summer Coding', location_id => $location->id, teacher_id => $teacher->id,
    days => [ map { DateTime->now( time_zone => 'America/Chicago' )->add( days => $_ )->ymd } 2 .. 4 ] );
my $version = session_offer( $db, $session );
my $e       = book_child( $db, $session, $version, $parent->id, $liam->id );
book_child( $db, $session, $version, $parent->id, $noor->id );

my $dash = Registry::DAO::Family->dashboard( $db, $parent->id );
my ($liam_row) = grep { $_->{name} eq 'Liam Parent' } $dash->{children}->@*;

is scalar $liam_row->{bookings}->@*, 1, 'one booking for the child, not one per day of the session';
my ($b) = $liam_row->{bookings}->@*;
is $b->{session}, 'Summer Coding', 'the session is named';
ok length $b->{offer}, 'the offer is named';
is $b->{first_day}, DateTime->now( time_zone => 'America/Chicago' )->add( days => 2 )->ymd, 'first day, in the location\'s zone';
is $b->{last_day},  DateTime->now( time_zone => 'America/Chicago' )->add( days => 4 )->ymd, 'last day';
is $dash->{stats}{bookings}, 2, 'two children, two bookings counted';

my $upcoming = Registry::DAO::Event->get_upcoming_for_parent( $db, $parent->id, 7 );
is scalar @$upcoming, 6, 'three days for each of the two children, not multiplied by the join';
is $upcoming->[0]{location_name}, 'Maple Street School', 'the location is named';
is $upcoming->[0]{location_address}, '7 Maple St, Springfield, IL 62701', 'and its address given';
is $upcoming->[0]{session_name},  'Summer Coding',       'the session is named';
like $upcoming->[0]{start}, qr/\A09:00 AM\z/, 'the start is 09:00 in Chicago, not in UTC';
is $upcoming->[0]{days_away}, 2, 'two of the location\'s days away';

is scalar @{ Registry::DAO::Event->get_upcoming_for_parent( $db, $parent->id, 1 ) }, 0, 'a one day window holds none of them';
is scalar @{ Registry::DAO::Event->get_upcoming_for_parent( $db, $parent->id, 'x; DROP TABLE events' ) }, 6, 'a window that is not a number falls back to seven days';

# A booking holding two seats of the session lists each day once for the child.
$e->take_units( $db, $session->id, 2 );
is scalar @{ Registry::DAO::Event->get_upcoming_for_parent( $db, $parent->id, 7 ) }, 6,
    'a booking of two seats lists each day once, not once per seat';

done_testing;
