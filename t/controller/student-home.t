#!/usr/bin/env perl
# ABOUTME: A student's family home on a tenant host: the bookings they hold and the messages addressed to them, nothing else.
# ABOUTME: No other family's booking or pay link, no other tenant's data, no compose, no refund or change; staff gain no family data.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo );
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::EntitlementRequest;
use Registry::DAO::Family;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::Guard;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

# Two tenants holding Solo, each with its own schema.
sub tenant ($slug) {
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => "\u$slug", slug => $slug, users => [] } );
    accept_solo( $db, $tenant );
    return ( $tenant, Registry::DAO->new( url => $test_db->uri, schema => $slug )->db );
}
my ( $tenant_a, $adb ) = tenant('sh_tenant');
my ( $tenant_b, $bdb ) = tenant('sh_other');
my %host = ( a => { Host => 'sh_tenant.localhost' }, b => { Host => 'sh_other.localhost' } );

# A member of $tenant in $role, copied into its schema as signup copies a team.
sub member ( $tenant, $role, $user ) {
    $tenant->add_user( $db, $user, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $tenant->slug, $user->id );
    return $user;
}
sub person ( $username, $name, $type ) {
    Registry::DAO::User->create( $db, { username => $username, name => $name, user_type => $type, email => "$username\@sh.test" } );
}

my $admin    = member( $tenant_a, admin   => person( 'sh_admin',    'Avery Admin',     'admin' ) );
my $staff    = member( $tenant_a, staff   => person( 'sh_staff',    'Sasha Staff',     'staff' ) );
my $parent   = member( $tenant_a, parent  => person( 'sh_parent',   'Pat Parentname',  'parent' ) );
my $student  = member( $tenant_a, student => person( 'sh_student',  'Stevie Student',  'student' ) );
my $student2 = member( $tenant_a, student => person( 'sh_student2', 'Robin Secondone', 'student' ) );
# The first student studies at the other tenant too.
member( $tenant_b, student => $student );

# The parent's child, booked into Clay Week, and a second child paying in instalments, past due.
my $child = Registry::DAO::Family->add_child( $adb, $parent->id,
    { child_name => 'Kit Childname', birth_date => '2017-01-01', grade => '4', medical_info => {}, emergency_contact => { name => 'P', phone => '555' } } );
my $clay = make_session( $adb, name => 'Clay Week' );
my $child_booking = book_child( $adb, $clay, session_offer( $adb, $clay ), $parent->id, $child->id );
my $owed = instalment_checkout( $adb, parent => $parent->id, slug => $tenant_a->slug );
$owed->{entitlement}->mark_past_due( $adb, 'in_sh_parent_owed' );

# A booking the student holds and paid for themselves, in Drawing Week.
sub held_booking ( $tdb, $session, $holder ) {
    Registry::DAO::Entitlement->grant( $tdb, {
        holder_user_id => $holder->id, offer_version_id => session_offer( $tdb, $session )->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($tdb) )[1],
        resource_id => $session->id, units => 1,
    } );
}
my $drawing     = make_session( $adb, name => 'Drawing Week' );
my $own_booking = held_booking( $adb, $drawing, $student );
# And one they hold at the other tenant.
my $elsewhere         = make_session( $bdb, name => 'Elsewhere Week' );
my $elsewhere_booking = held_booking( $bdb, $elsewhere, $student );

# Messages, each sent, to one recipient.
sub message_to ( $tdb, $subject, $user ) {
    my $id = $tdb->insert( 'messages', { sender_id => $admin->id, subject => $subject, body => "Body of $subject",
        message_type => 'update', scope => 'tenant-wide', sent_at => \'now()' }, { returning => 'id' } )->hash->{id};
    $tdb->insert( 'message_recipients', { message_id => $id, recipient_id => $user->id, recipient_type => 'parent' } );
    return $id;
}
my %msg = (
    student   => message_to( $adb, 'Hello Stevie',      $student ),
    parent    => message_to( $adb, 'Hello Pat',         $parent ),
    student2  => message_to( $adb, 'Hello Robin',       $student2 ),
    elsewhere => message_to( $bdb, 'Hello from Other',  $student ),
);

sub app_as ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}
sub get_on ( $t, $which, $url, %headers ) { $t->get_ok( $url => { $host{$which}->%*, %headers } ) }
sub bookings ( $t, $which = 'a', $query = '' ) {
    get_on( $t, $which, "/parent/dashboard/bookings$query", 'HX-Request' => 'true' );
}
sub listed ( $t, $attr ) { [ sort $t->tx->res->dom->find("[$attr]")->map( attr => $attr )->to_array->@* ] }

# Nothing of the parent's family: the child, the booking, the missed payment.
sub nothing_of_the_family ( $t, $who ) {
    $t->content_unlike( qr/\Q$_\E/, "$who: no $_" ) for 'Kit Childname', 'Clay Week', 'Instalment child', 'Pat Parentname';
    $t->content_unlike( qr/payment has been missed|in_sh_parent_owed|Pay now/, "$who: no missed payment or pay link" );
}

my $requests = sub ($id) { $adb->query( 'SELECT count(*) FROM entitlement_requests WHERE entitlement_id = ?', $id )->array->[0] };
my $state    = sub ($id) { $adb->query( 'SELECT state FROM entitlements WHERE id = ?', $id )->array->[0] };

subtest 'student lands on the family home with their own bookings' => sub {
    my $t = app_as($student);
    get_on( $t, a => '/' )->status_is(200)->element_exists( '[data-home="tenant-storefront"]', 'the family home' );
    my $panels = $t->tx->res->dom->find('[data-home-panel][hx-get]')->map( attr => 'hx-get' )->to_array;
    is_deeply $panels, [qw( /parent/dashboard/bookings /parent/dashboard/messages )], 'with their bookings and messages panels';

    bookings($t)->status_is(200)->content_unlike( qr/<html/i, 'a fragment' );
    is_deeply listed( $t, 'data-booking' ), [ $own_booking->id ], 'the bookings panel shows exactly their booking';
    $t->content_like( qr/Drawing Week/, 'by its session' );
    nothing_of_the_family( $t, 'student' );
};

subtest 'student with no booking sees nothing' => sub {
    my $t = app_as($student2);
    bookings($t)->status_is( 200, 'the panel answers' );
    is_deeply listed( $t, 'data-booking' ), [], 'with no booking';
    $t->content_unlike( qr/Drawing Week|Elsewhere Week/, "and none of another student's" )
      ->content_unlike( qr/error|exception/i, 'and no error' )
      ->content_like( qr/aren't booked/, 'saying there is none' );
    nothing_of_the_family( $t, 'second student' );
};

subtest 'student cannot act on other bookings' => sub {
    my $theirs = $child_booking->id;
    my ( $before_requests, $before_state ) = ( $requests->($theirs), $state->($theirs) );
    for my $who ( [ student => $student ], [ 'second student' => $student2 ] ) {
        my ( $name, $user ) = @$who;
        for my $wf (qw( entitlement-change entitlement-refund )) {
            my $t = app_as($user);
            get_on( $t, a => "/$wf?entitlement_id=$theirs" )->status_is( 403, "$name: $wf on the child's booking is refused" );
            nothing_of_the_family( $t, "$name at $wf" );
        }
        # The pay link for the parent's past-due booking, asked for by its ids.
        my $t = app_as($user);
        bookings( $t, a => "?entitlement_id=@{[ $owed->{entitlement}->id ]}&invoice_id=in_sh_parent_owed" )->status_is(200);
        nothing_of_the_family( $t, "$name asking for the pay link" );
    }
    is_deeply Registry::DAO::Family->held_past_due_invoice_ids( $adb, $student->id ), [],
        "the parent's invoice is never asked of Stripe for a student";
    is $requests->($theirs), $before_requests, 'no request was opened on the booking';
    is $state->($theirs),    $before_state,    'and it is unchanged';
};

subtest 'student refund and change refused' => sub {
    my $mine = $own_booking->id;
    my ( $before_requests, $before_state ) = ( $requests->($mine), $state->($mine) );
    my $t = app_as($student);
    bookings($t)->status_is(200)
      ->element_exists( qq{[data-booking="$mine"]}, 'the student sees their booking' )
      ->element_exists_not( 'a[href^="/entitlement-change"]', 'with no Transfer' )
      ->element_exists_not( 'a[href^="/entitlement-refund"]', 'and no Drop' );
    for my $wf (qw( entitlement-change entitlement-refund )) {
        get_on( app_as($student), a => "/$wf?entitlement_id=$mine" )->status_is( 403, "$wf on their own booking is refused" );
        get_on( app_as($student), a => "/$wf" )->status_is( 403, "and $wf itself" );
    }
    is $requests->($mine), $before_requests, 'no request was opened';
    is $state->($mine),    $before_state,    'and the booking is unchanged';
};

subtest 'student bookings stay within the tenant' => sub {
    my $t = app_as($student);
    bookings($t)->status_is(200);
    is_deeply listed( $t, 'data-booking' ), [ $own_booking->id ], "tenant A's home shows only tenant A's booking";
    $t->content_unlike( qr/Elsewhere Week/, "and nothing of tenant B's" );

    my $b = app_as($student);
    bookings( $b, 'b' )->status_is(200);
    is_deeply listed( $b, 'data-booking' ), [ $elsewhere_booking->id ], "tenant B's home shows only tenant B's booking";
    $b->content_unlike( qr/Drawing Week|Clay Week/, "and nothing of tenant A's" );
};

subtest 'student reads only own messages' => sub {
    my $t = app_as($student);
    get_on( $t, a => '/parent/dashboard/messages', 'HX-Request' => 'true' )->status_is(200)
      ->element_exists( '[data-messages-unread="1"]', 'one unread: their own' );
    is_deeply listed( $t, 'data-message-id' ), [ $msg{student} ], 'the panel lists only the message addressed to them';
    $t->content_unlike( qr/Hello Pat|Hello Robin|Hello from Other/, "nothing addressed to the parent, another student or elsewhere" );

    get_on( $t, a => '/messages' )->status_is( 200, 'the inbox answers' )->content_like( qr/Hello Stevie/, 'with their message' )
      ->content_unlike( qr/Hello Pat|Hello Robin|Hello from Other/, 'and no one else\'s' );
    get_on( app_as($student), a => "/messages/$msg{student}" )->status_is( 200, 'their message opens' );
    for my $whose (qw( parent student2 )) {
        get_on( app_as($student), a => "/messages/$msg{$whose}" )->status_is( 403, "the message to $whose is refused" )
          ->content_unlike( qr/Body of Hello/, 'showing nothing of it' );
        app_as($student)->post_ok( "/messages/$msg{$whose}/mark_read" => $host{a} )->status_is( 403, "and cannot be marked read" );
    }
    get_on( app_as($student), a => '/messages/unread_count' )->status_is(200)->json_is( '/unread_count' => 0, 'their own is read now' );
};

subtest 'student messages stay within the tenant' => sub {
    my $t = app_as($student);
    get_on( $t, a => '/messages' )->status_is(200)->content_unlike( qr/Hello from Other/, "tenant A's inbox has none of tenant B's" );
    get_on( app_as($student), a => "/messages/$msg{elsewhere}" )->status_is( 404, "tenant B's message is not found on tenant A" );
    my $b = app_as($student);
    get_on( $b, b => '/parent/dashboard/messages', 'HX-Request' => 'true' )->status_is(200);
    is_deeply listed( $b, 'data-message-id' ), [ $msg{elsewhere} ], "tenant B's panel lists only tenant B's";
};

subtest 'student cannot compose' => sub {
    my $count = sub { $adb->query('SELECT count(*) FROM messages')->array->[0] };
    my $before = $count->();
    my $t = app_as($student);
    $t->post_ok( '/messages' => $host{a} => form => { subject => 'From a student', message => 'Hi', message_type => 'update', scope => 'tenant-wide' } )
      ->status_is( 403, 'a POST to /messages is refused' );
    is $count->(), $before, 'and writes no message';
    get_on( app_as($student), a => '/messages/preview_recipients?scope=tenant-wide' )->status_is( 403, 'nor may they preview recipients' );
};

subtest 'family guards admit no staff' => sub {
    for my $who ( [ admin => $admin ], [ staff => $staff ] ) {
        my ( $role, $user ) = @$who;
        my $requester = { user => { id => $user->id }, role => $role, tenant => $tenant_a->slug };
        is $Registry::Guard::GUARD{family}->( $db, $requester ), 0, "the family guard does not admit $role";
        for my $url (qw( /parent/dashboard/bookings /parent/dashboard/messages )) {
            my $t = app_as($user);
            get_on( $t, a => $url, 'HX-Request' => 'true' )->status_is( 403, "$role is refused $url" );
            nothing_of_the_family( $t, "$role at $url" );
            $t->content_unlike( qr/Hello Stevie|Hello Pat|Drawing Week/, "$role at $url: no family message or booking" );
        }
        for my $url (qw( /parent/dashboard/upcoming_events /parent/dashboard/recent_attendance )) {
            my $t = app_as($user);
            get_on( $t, a => $url, 'HX-Request' => 'true' );
            nothing_of_the_family( $t, "$role at $url" );
            $t->content_unlike( qr/Drawing Week|Stevie Student/, "$role at $url: nothing of the student's" );
        }
        my $t = app_as($user);
        get_on( $t, a => '/' )->status_is(200)->element_exists_not( '[data-home-panel]', "$role sees no family panel at /" );
    }
    for my $role (qw( parent student )) {
        is $Registry::Guard::GUARD{family}->( $db, { user => { id => 'x' }, role => $role, tenant => 'sh_tenant' } ), 1,
            "the family guard admits a $role";
    }
};

# The payer opens drop and transfer requests; the student holding the booking
# did not, so the note names no one's request.
subtest "the payer's request reads neutrally to the student" => sub {
    my $session = make_session( $adb, name => 'Paid For Week' );
    my $booking = Registry::DAO::Entitlement->grant( $adb, {
        holder_user_id => $student2->id, payer_user_id => $parent->id,
        offer_version_id => session_offer( $adb, $session )->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($adb) )[1],
        resource_id => $session->id, units => 1,
    } );
    my $refund = Registry::DAO::Workflow->find( $adb, { slug => 'entitlement-refund' } );
    Registry::DAO::EntitlementRequest->open( $adb, {
        entitlement_id => $booking->id, kind => 'refund', workflow_run_id => $refund->new_run($adb)->id,
        outcome => {}, requested_by => $parent->id,
    } );

    my $t = app_as($student2);
    bookings($t)->status_is(200)->element_exists( qq{[data-booking="@{[ $booking->id ]}"]}, 'the student sees the booking' )
      ->content_like( qr/A drop request is waiting for the tenant's decision/, 'and that a drop request waits' )
      ->content_unlike( qr/Your (?:drop|transfer) request/, 'not as their own request' );
};

# The tenant's reach defaults to payers and attendees, so a message to a session reaches the
# student whose booking the parent pays for, and the student reads it on their home.
subtest 'the default reaches an attendee someone else pays for' => sub {
    my $session = make_session( $adb, name => 'Attended Week' );
    Registry::DAO::Entitlement->grant( $adb, {
        holder_user_id => $student2->id, payer_user_id => $parent->id,
        offer_version_id => session_offer( $adb, $session )->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($adb) )[1],
        resource_id => $session->id, units => 1,
    } );
    is $tenant_a->message_reach, undef, 'the tenant has no setting of its own';

    my $t = app_as($admin);
    $t->post_ok( '/messages' => { $host{a}->%*, Accept => 'application/json' } => form => {
        subject => 'Bring an apron', body => 'Body of Bring an apron', message_type => 'update',
        scope => 'session', session_id => $session->id, send_now => 1 } )->status_is(200);
    my $sent = $t->tx->res->json->{message_id};
    is_deeply [ sort map { $_->{recipient_id} } $adb->select( 'message_recipients', 'recipient_id', { message_id => $sent } )->hashes->each ],
        [ sort $parent->id, $student2->id ], 'it reaches the payer and the attendee, each once';

    my $home = app_as($student2);
    get_on( $home, a => '/parent/dashboard/messages', 'HX-Request' => 'true' )->status_is(200)
      ->content_like( qr/Bring an apron/, 'the student sees it on their home' );
    ok( ( grep { $_ eq $sent } listed( $home, 'data-message-id' )->@* ), 'listed on the messages panel' );
    $home->content_unlike( qr/Hello Pat|Hello Stevie|Hello from Other/, "and still nobody else's" );
    get_on( app_as($student2), a => "/messages/$sent" )->status_is( 200, 'it opens' );

    my $other = app_as($student);
    get_on( $other, a => '/parent/dashboard/messages', 'HX-Request' => 'true' )->status_is(200)
      ->content_unlike( qr/Bring an apron/, 'a student who does not attend does not see it' );
    get_on( app_as($student), a => "/messages/$sent" )->status_is( 403, 'nor may they open it' );
    get_on( app_as($student), b => '/parent/dashboard/messages', 'HX-Request' => 'true' )->status_is(200)
      ->content_unlike( qr/Bring an apron/, 'and it is not on any home at the other tenant' );
};

done_testing;
