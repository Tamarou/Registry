# ABOUTME: The platform web component family-home: a signed-in parent's or student's panels, each fetched from its own route.
# ABOUTME: Its HTML is in themes/1/components/family-home.html.ep. The family's menu is the shell's.
use 5.42.0;
use Object::Pad;

use Registry::Theme::Component;

class Registry::Theme::V1::FamilyHome :isa(Registry::Theme::Component) {
    use List::Util qw(any);

    method name     { return 'family-home' }
    method describe { return 'Shown only to a parent or student who is signed in. A parent sees bookings, events, attendance, waitlist and messages, and a student sees bookings and messages.' }
    method roles    { return [ 'parent', 'student' ] }

    # A student has only the panels that show what they hold themselves or what is addressed to them
    # (ADR 008, decision 10).
    my @PANELS = (
        { name => 'bookings',          title => 'My bookings',       url => '/parent/dashboard/bookings', for_student => 1 },
        { name => 'upcoming_events',   title => 'Upcoming events',   url => '/parent/dashboard/upcoming_events' },
        { name => 'recent_attendance', title => 'Recent attendance', url => '/parent/dashboard/recent_attendance' },
        { name => 'waitlist',          title => 'Waitlist',          url => '/waitlist/status' },
        { name => 'messages',          title => 'Messages',          url => '/parent/dashboard/messages', for_student => 1 },
    );

    method data ( $db, $options, $request ) {
        my $is_parent = any { $_ eq 'parent' } $request->{roles}->@*;
        return { panels => [ grep { $is_parent || $_->{for_student} } @PANELS ] };
    }

    # What each panel shows in an example, in place of what its route gives to a real family.
    my %SAMPLE = (
        bookings          => [ 'Sample booking: Saturday chess, 10 classes',      'Sample booking: Summer swimming camp, one week' ],
        upcoming_events   => [ 'Sample class: Saturday chess, 10:00 to 11:30',    'Sample class: Summer swimming camp, 9:00 to 15:00' ],
        recent_attendance => [ 'Sample class: Saturday chess, present',           'Sample class: Summer swimming camp, absent' ],
        waitlist          => [ 'Sample place: Chess for beginners, number 2 in line', 'Sample place: First dance steps, number 5 in line' ],
        messages          => [ 'Sample message: Please bring a towel on Saturday', 'Sample message: Welcome to the new season' ],
    );

    method example ( $db, $options, $request ) {
        return { panels => [ map { { %$_, sample => $SAMPLE{ $_->{name} } } } $self->data( $db, $options, $request )->{panels}->@* ] };
    }
}

1;
