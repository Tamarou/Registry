# ABOUTME: The session edit screen acts on a session resource: capacity and the waitlist, role-guarded.
# ABOUTME: The id in its routes is the resource's; the price is an offer's and is not edited here.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as join_tenant );
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Registry::DAO::Family;
use Registry::DAO::Resource;
use Registry::DAO::WaitlistEntry;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $db = $dao->db;

my $admin = $dao->create( User => {
    username => 'ses_admin', name => 'Ses Admin', user_type => 'admin',
    email => 'ses_admin@test.local', password => 'x' } );
my $staff = $dao->create( User => {
    username => 'ses_staff', name => 'Ses Staff', user_type => 'staff',
    email => 'ses_staff@test.local', password => 'x' } );
my $parent = $dao->create( User => {
    username => 'ses_parent', name => 'Ses Parent', user_type => 'parent',
    email => 'ses_parent@test.local' } );

sub reload ($s) { Registry::DAO::Resource->find( $db, { id => $s->id } ) }

sub as ( $user, $role = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    join_tenant( $dao, $user, $role );
    authenticate_as( $t, $user );
    return $t;
}

my $n = 0;
sub hold_seats ( $session, $count ) {
    my $version = session_offer( $db, $session );
    for ( 1 .. $count ) {
        my $child = Registry::DAO::Family->add_child( $db, $parent->id, {
            child_name => 'SES Kid ' . ++$n, birth_date => '2015-01-01', grade => '4',
            medical_info => {}, emergency_contact => { name => 'x', phone => '5' } } );
        book_child( $db, $session, $version, $parent->id, $child->id );
    }
}

subtest 'the screen renders the editable fields' => sub {
    my $session = make_session( $db, capacity => 10 );
    as($admin)->get_ok("/admin/sessions/@{[ $session->id ]}/edit")->status_is(200)
      ->content_like( qr/name="capacity"/,         'capacity' )
      ->content_like( qr/name="waitlist_enabled"/, 'the waitlist toggle' )
      ->content_like( qr/name="offer_hold_hours"/, 'and how long an offered seat is held' )
      ->content_like( qr/\Q@{[ $session->name ]}\E/, 'under the session\'s name' );
};

subtest 'the waitlist can be edited' => sub {
    my $session = make_session( $db, capacity => 10 );
    my $t = as($admin);
    $t->post_ok( "/admin/sessions/@{[ $session->id ]}/settings" => form => {
        capacity => 25, waitlist_enabled => 1, offer_hold_hours => 6 } )->status_is(302);

    my $fresh = reload($session);
    is $fresh->capacity, 25, 'capacity saved';
    is_deeply $fresh->waitlist, { kind => 'queue', offer_hold_hours => 6 }, 'the waitlist is a queue holding offers six hours';

    $t->get_ok("/admin/sessions/@{[ $session->id ]}/edit")->status_is(200)
      ->content_like( qr/checked/, 'and the screen shows it ticked' );

    # perigrin's ruling: a POST that omits the field leaves the waitlist alone.
    $t->post_ok( "/admin/sessions/@{[ $session->id ]}/settings" => form => { capacity => 26 } )->status_is(302);
    is_deeply reload($session)->waitlist, { kind => 'queue', offer_hold_hours => 6 },
        'a post without the waitlist field leaves the waitlist unchanged';

    # The screen sends a hidden 0 before the checkbox, so unticking is a real 0.
    $t->get_ok("/admin/sessions/@{[ $session->id ]}/edit")
      ->element_exists( 'input[type="hidden"][name="waitlist_enabled"][value="0"]', 'the form sends a 0 beside the box' );
    $t->post_ok( "/admin/sessions/@{[ $session->id ]}/settings" => form => { capacity => 26, waitlist_enabled => 0 } )->status_is(302);
    is_deeply reload($session)->waitlist, { kind => 'none' }, 'a 0 turns the waitlist off';
};

subtest 'a ticked box arrives as 0 then 1 and turns the waitlist on' => sub {
    my $session = make_session( $db, capacity => 10 );
    as($admin)->post_ok( "/admin/sessions/@{[ $session->id ]}/settings" => form => {
        waitlist_enabled => [ 0, 1 ], offer_hold_hours => 12 } )->status_is(302);
    is_deeply reload($session)->waitlist, { kind => 'queue', offer_hold_hours => 12 }, 'the last value wins';
};

subtest 'the held seats are shown before they are hit' => sub {
    my $session = make_session( $db, capacity => 10 );
    hold_seats( $session, 3 );

    my $t = as($admin);
    $t->get_ok("/admin/sessions/@{[ $session->id ]}/edit")->status_is(200)
      ->content_like( qr/id="held-floor"/,   'the floor is stated on the page' )
      ->content_like( qr/cannot go below 3/, 'with the number' );

    # And refused if attempted anyway, with the sentence flashed.
    $t->post_ok( "/admin/sessions/@{[ $session->id ]}/settings" => form => { capacity => 1 } )->status_is(302);
    is reload($session)->capacity, 10, 'capacity unchanged';
    $t->get_ok("/admin/sessions/@{[ $session->id ]}/edit")
      ->content_like( qr/Capacity cannot go below 3, the seats already held or offered\./, 'the refusal is a sentence on the screen' );
};

subtest 'the waitlist cannot be turned off while children are waiting' => sub {
    my $session = make_session( $db, capacity => 1, waitlist => { kind => 'queue', offer_hold_hours => 24 } );
    hold_seats( $session, 1 );
    my $kid = Registry::DAO::Family->add_child( $db, $parent->id, {
        child_name => 'SES Waiter', birth_date => '2015-01-01', grade => '4',
        medical_info => {}, emergency_contact => { name => 'x', phone => '5' } } );
    Registry::DAO::WaitlistEntry->join( $db, { resource_id => $session->id, family_member_id => $kid->id, payer_user_id => $parent->id } );

    my $t = as($admin);
    $t->post_ok( "/admin/sessions/@{[ $session->id ]}/settings" => form => { capacity => 1, waitlist_enabled => 0 } )->status_is(302);
    is_deeply reload($session)->waitlist, { kind => 'queue', offer_hold_hours => 24 }, 'still a queue';
    $t->get_ok("/admin/sessions/@{[ $session->id ]}/edit")
      ->content_like( qr/cannot be turned off while 1 child is waiting/, 'and the screen says why' );
};

subtest 'an id that is not a session is not found' => sub {
    my $t = as($admin);
    $t->post_ok( '/admin/sessions/00000000-0000-0000-0000-000000000000/settings' => form => { capacity => 5 } )->status_is(404);
    $t->get_ok('/admin/sessions/00000000-0000-0000-0000-000000000000/edit')->status_is(404, 'the screen, like the post, finds nothing');
    my $other = Registry::DAO::Resource->create( $db, { name => 'Not a session', kind => 'finite', capacity => 4 } );
    $t->get_ok("/admin/sessions/@{[ $other->id ]}/edit")->status_is(404, 'a resource without days has no screen');
    $t->post_ok( "/admin/sessions/@{[ $other->id ]}/settings" => form => { capacity => 9 } )->status_is(404, 'a resource without days is no session');
    is reload($other)->capacity, 4, 'and is not changed';
};

subtest 'staff can edit it and a parent cannot reach it' => sub {
    my $session = make_session( $db, capacity => 10 );
    as( $staff, 'staff' )->post_ok( "/admin/sessions/@{[ $session->id ]}/settings" => form => { capacity => 14 } )->status_is(302);
    is reload($session)->capacity, 14, 'staff run a session';

    my $t = as($parent);
    $t->get_ok("/admin/sessions/@{[ $session->id ]}/edit")->status_isnt(200);
    $t->post_ok( "/admin/sessions/@{[ $session->id ]}/settings" => form => { capacity => 99 } );
    is reload($session)->capacity, 14, 'and cannot change it by posting past the screen';
};

done_testing;
