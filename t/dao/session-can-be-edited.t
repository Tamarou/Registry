# ABOUTME: A session resource's capacity and waitlist can be changed after it is made, and its days published or hidden.
# ABOUTME: Capacity never goes below the seats already held; unpublishing takes the session off sale.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer book_child cart_at_hold );
use Registry::DAO::Family;
use Registry::DAO::Resource;
use Registry::DAO::WaitlistEntry;
use Registry::DAO::WorkflowSteps::SessionCart;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $n      = 0;
my $parent = Test::Registry::Fixtures::create_user( $db, { username => "se-parent-$$" } );

sub held_child ( $session, $version ) {
    my $child = Registry::DAO::Family->add_child( $db, $parent->id, {
        child_name => 'SE Kid ' . ++$n, birth_date => '2015-01-01', grade => '4',
        medical_info => {}, emergency_contact => { name => 'x', phone => '5' } } );
    return book_child( $db, $session, $version, $parent->id, $child->id );
}

sub reload ($session) { Registry::DAO::Resource->find( $db, { id => $session->id } ) }

subtest 'the waitlist can be edited' => sub {
    my $session = make_session($db);
    $session->update_session_settings( $db, { capacity => 20, waitlist => { kind => 'queue', offer_hold_hours => 12 } } );
    my $fresh = reload($session);
    is $fresh->capacity, 20, 'capacity written';
    is_deeply $fresh->waitlist, { kind => 'queue', offer_hold_hours => 12 }, 'the queue and its hold hours written';

    $fresh->update_session_settings( $db, { waitlist => { kind => 'none' } } );
    is_deeply reload($session)->waitlist, { kind => 'none' }, 'and turned off again';
    is reload($session)->capacity, 20, 'a setting not given is left alone';
};

subtest 'capacity can be cut as far as the seats held, but not past them' => sub {
    my $session = make_session($db);
    my $version = session_offer( $db, $session );
    held_child( $session, $version ) for 1 .. 3;

    $session->update_session_settings( $db, { capacity => 3 } );
    is reload($session)->capacity, 3, 'exactly full is allowed';

    $session->update_session_settings( $db, { capacity => 12 } );
    is reload($session)->capacity, 12, 'and raising it is always allowed';
};

subtest 'unpublishing hides the session from the storefront' => sub {
    my $session = make_session($db);
    my $on_sale = sub { Registry::DAO::WorkflowSteps::SessionCart->session_on_sale( $db, $session->id ) ? 1 : 0 };
    my $days    = sub { $db->select( 'events', 'status', { session_resource_id => $session->id } )->hashes->map( sub { $_->{status} } )->to_array };

    $session->set_session_published( $db, 0 );
    is_deeply $days->(), [ ('draft') x 3 ], 'every day is a draft';
    ok !$session->on_sale($db), 'the session is off sale';
    ok !$on_sale->(), 'and the storefront does not list it';

    $session->set_session_published( $db, 1 );
    is_deeply $days->(), [ ('published') x 3 ], 'every day is published';
    ok $on_sale->(), 'and the storefront lists it again';
};

subtest 'capacity below held units is refused' => sub {
    my $session = make_session($db);
    my $version = session_offer( $db, $session );
    held_child( $session, $version ) for 1 .. 3;

    my $err = do { local $@; eval { $session->update_session_settings( $db, { capacity => 2 } ) }; $@ };
    like $err, qr/Capacity cannot go below 3, the seats already held or offered\./, 'refused with a sentence naming the held seats';
    is reload($session)->capacity, 12, 'the capacity is unchanged';

    $err = do { local $@; eval { $session->update_session_settings( $db, { capacity => 2, waitlist => { kind => 'queue', offer_hold_hours => 5 } } ) }; $@ };
    ok $err, 'refused with a waitlist change alongside';
    is_deeply reload($session)->waitlist, { kind => 'none' }, 'and nothing of it was written';

    for my $bad ( 0, -1, 'many', '' ) {
        ok do { local $@; eval { $session->update_session_settings( $db, { capacity => $bad } ) }; $@ }, "capacity '$bad' is refused";
    }
};

subtest 'capacity below held or offered seats is refused' => sub {
    # Entitlements are not the only seats spoken for: a live hold is one too.
    my $session = make_session($db);
    my $version = session_offer( $db, $session );
    held_child( $session, $version ) for 1 .. 2;
    my $kid = Registry::DAO::Family->add_child( $db, $parent->id, {
        child_name => 'SE Holder', birth_date => '2015-01-01', grade => '4',
        medical_info => {}, emergency_contact => { name => 'x', phone => '5' } } );
    my ( $run, $hold ) = cart_at_hold( $dao, $parent->id, [ $kid->id, $session->id, $version->id, 'pay' ] );
    ok !$run->process( $db, $hold, {} )->{errors}, 'a third seat is held in a checkout';
    is $session->committed_units($db), 3, 'three seats are committed: two booked, one held';

    my $err = do { local $@; eval { $session->update_session_settings( $db, { capacity => 2 } ) }; $@ };
    like $err, qr/Capacity cannot go below 3, the seats already held or offered\./, 'refused below the held seat too';
    $session->update_session_settings( $db, { capacity => 3 } );
    is reload($session)->capacity, 3, 'exactly the committed seats is allowed';
};

subtest 'the waitlist cannot be turned off while children are waiting' => sub {
    my $session = make_session( $db, capacity => 1, waitlist => { kind => 'queue', offer_hold_hours => 24 } );
    my $version = session_offer( $db, $session );
    held_child( $session, $version );
    for my $name ( 'SE Wait A', 'SE Wait B' ) {
        my $kid = Registry::DAO::Family->add_child( $db, $parent->id, {
            child_name => $name, birth_date => '2015-01-01', grade => '4',
            medical_info => {}, emergency_contact => { name => 'x', phone => '5' } } );
        Registry::DAO::WaitlistEntry->join( $db, { resource_id => $session->id, family_member_id => $kid->id, payer_user_id => $parent->id } );
    }

    my $err = do { local $@; eval { $session->update_session_settings( $db, { waitlist => { kind => 'none' } } ) }; $@ };
    like $err, qr/The waitlist cannot be turned off while 2 children are waiting or have been offered a seat\./, 'refused with the count';
    is_deeply reload($session)->waitlist, { kind => 'queue', offer_hold_hours => 24 }, 'and it is still a queue';

    $session->update_session_settings( $db, { waitlist => { kind => 'queue', offer_hold_hours => 6 } } );
    is reload($session)->waitlist->{offer_hold_hours}, 6, 'changing the hold hours of a queue is allowed';

    Registry::DAO::WaitlistEntry->find( $db, { resource_id => $session->id, state => 'waiting' }, { -asc => 'id' } )->leave($db) for 1 .. 2;
    $session->update_session_settings( $db, { waitlist => { kind => 'none' } } );
    is_deeply reload($session)->waitlist, { kind => 'none' }, 'once nobody is in line it can be turned off';
};

subtest 'a waitlist is a queue with whole hold hours, or none' => sub {
    my $session = make_session($db);
    for my $bad ( { kind => 'queue' }, { kind => 'queue', offer_hold_hours => 0 }, { kind => 'queue', offer_hold_hours => 'x' }, { kind => 'line' } ) {
        ok do { local $@; eval { $session->update_session_settings( $db, { waitlist => $bad } ) }; $@ }, 'refused: ' . join ',', map { "$_=" . ( $bad->{$_} // '' ) } sort keys %$bad;
    }
    is_deeply reload($session)->waitlist, { kind => 'none' }, 'none was written';
};

done_testing;
