# ABOUTME: Test helper planting a session day starting at a chosen offset from now, with children booked into it.
# ABOUTME: For the attendance check: the register has holders and, optionally, a mark for each.
use 5.42.0;
use warnings;

package Test::Registry::AttendanceCheck;

use Exporter 'import';
our @EXPORT_OK = qw( plant_day );

use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer makeup_use book_child );
use Registry::DAO::Entitlement;
use Registry::DAO::Family;
use Registry::DAO::Event;

my $made = 0;

# plant_day($db, teacher_id => $id, %o): a session day taught by the teacher,
# starting minutes_ago minutes ago (default 10) and lasting minutes (default
# 5), with holders children booked (default 1; the register's holders) under
# use policy use (default a make-up policy). title names the day in
# notifications. marked => 1 records every holder present.
# Returns { event_id, bookings }.
sub plant_day ( $db, %o ) {
    my $n       = ++$made;
    my $session = make_session( $db, teacher_id => $o{teacher_id}, days => ['2027-06-07'], name => "Check session $n" );
    my ($day)   = $session->session_days($db)->@*;
    my $ago     = $o{minutes_ago} // 10;
    Registry::DAO::Event->new( %$day )->update( $db, {
        time     => \[ 'now() - make_interval(mins => ?)', $ago ],
        duration => $o{minutes} // 5,
        metadata => { -json => { title => $o{title} // "Check day $n" } },
    } );

    my $parent  = Test::Registry::Fixtures::create_user( $db, { username => "check-parent-$n" } );
    my $version = session_offer( $db, $session, policies => { refund => { kind => 'none' }, use => $o{use} // makeup_use($db) } );
    my @bookings;
    for my $i ( 1 .. $o{holders} // 1 ) {
        my $child = Registry::DAO::Family->add_child( $db, $parent->id, {
            child_name => "Check child $n.$i", birth_date => '2018-01-01', grade => '3',
            medical_info => {}, emergency_contact => { name => 'Parent', phone => '555' },
        } );
        push @bookings, book_child( $db, $session, $version, $parent->id, $child->id );
    }
    if ( $o{marked} ) {
        $_->mark_day( $db, $day->{id}, 'present', $o{teacher_id} ) for @bookings;
    }
    return { event_id => $day->{id}, bookings => \@bookings };
}

1;
