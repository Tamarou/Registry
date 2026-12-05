# ABOUTME: Morgan (program administrator) user journey test for session management.
# ABOUTME: Drives the session-setup workflow via HTTP to add sessions with days, then edits one's capacity.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;

use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Registry::DAO::Resource;

my $test_db = Test::Registry::DB->new();
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

# Prerequisite data shared across journey blocks
my $location = Test::Registry::Fixtures::create_location( $db,
    { name => 'Riverside Elementary', slug => 'riverside', time_zone => 'America/New_York' } );
my $teacher = Test::Registry::Fixtures::create_user( $dao,
    { username => 'session.teacher', name => 'Session Teacher', email => 'session.teacher@test.local', user_type => 'staff' } );
join_tenant( $dao, $teacher, 'staff' );

# Morgan schedules sessions, so she is an admin of the tenant.
my $morgan = Test::Registry::Fixtures::create_user( $dao,
    { username => 'morgan_scheduler', name => 'Morgan', email => 'morgan_scheduler@test.local', user_type => 'admin' } );
join_tenant( $dao, $morgan, 'admin' );
my $t = Test::Registry::Mojo->new('Registry');
authenticate_as( $t, $morgan );

# Posts %fields through the page's form, each of which it must offer, and
# follows the redirect or reads the page it stays on.
sub submit_step ( $screen, %fields ) {
    my $form = $t->tx->res->dom->at('#workflow-content form');
    ok $form, "$screen has a form" or return '';
    ok $form->at(qq{[name="$_"]}), "$screen asks for $_" for sort keys %fields;
    my $action = $form->attr('action');
    $t->post_ok( $action => form => \%fields );
    my $shown = $action;
    if ( $t->tx->res->code == 302 ) {
        $shown = $t->tx->res->headers->location;
        $t->get_ok($shown);
    }
    $t->status_is(200);
    return $shown;
}

sub session_named ($name) { Registry::DAO::Resource->find( $db, { name => $name } ) }

sub week ( $name, $first, $last ) {
    return (
        name => $name, first_day => $first, last_day => $last, weekdays => [ 1 .. 5 ], start => '09:00',
        minutes => 420, capacity => 12, waitlist => 'none', teacher_id => $teacher->id, action => 'add',
    );
}

{    # Journey: Create a program and schedule a session with five days
    $t->get_ok('/session-setup')->status_is(200);
    like submit_step( 'program', program_mode => 'create', program_name => 'STEM Program', location_id => $location->id ),
        qr{/sessions\z}, 'the program is created, on to its sessions';

    like submit_step( 'sessions', week( 'STEM Fall 2024', '2027-09-06', '2027-09-10' ) ), qr{/sessions\z},
        'adding a session stays on the step';
    my $stem = session_named('STEM Fall 2024');
    ok $stem, 'session created in database';
    is $stem->name, 'STEM Fall 2024', 'session name is correct';
    my $days = $stem->session_days($db);
    is scalar @$days, 5, 'session has five days';

    # Journey: Assign a second session to the same program
    like submit_step( 'sessions', week( 'Arts Fall 2024', '2027-09-13', '2027-09-17' ) ), qr{/sessions\z},
        'a second session is added to the program';
    my $arts = session_named('Arts Fall 2024');
    ok $arts, 'second session created';
    my $place = $db->query( q{SELECT DISTINCT l.name FROM events e JOIN locations l ON l.id = e.location_id
                               WHERE e.session_resource_id = ?}, $arts->id )->arrays->flatten->to_array;
    is_deeply $place, ['Riverside Elementary'], 'its days are at the program\'s location';
}

{    # Journey: Set session capacity
    my $stem = session_named('STEM Fall 2024');
    $t->get_ok("/admin/sessions/@{[ $stem->id ]}/edit")->status_is(200);
    $t->post_ok( "/admin/sessions/@{[ $stem->id ]}/settings" => form => { capacity => 20 } )->status_is(302);
    is session_named('STEM Fall 2024')->capacity, 20, 'session capacity set to 20';
}

{    # Journey: Verify sessions do not share days (no scheduling conflicts)
    my $stem = session_named('STEM Fall 2024');
    my $arts = session_named('Arts Fall 2024');

    my %days1 = map { $_->{id} => 1 } $stem->session_days($db)->@*;
    my $overlap = grep { $days1{ $_->{id} } } $arts->session_days($db)->@*;
    is $overlap, 0, 'sessions share no days - no scheduling conflict';
}

done_testing;
