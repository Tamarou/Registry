#!/usr/bin/env perl
# ABOUTME: Message recipients are the payers of active entitlements holding units of the addressed program, session or location.
# ABOUTME: A payer is listed once, past due counts, and an ended booking, a make-up credit alone or another program does not.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Sessions qw( make_session session_offer makeup_use makeup_occurrence book_child );
use Registry::DAO::Entitlement;
use Registry::DAO::Family;
use Registry::DAO::Message;
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $tenant  = Registry::DAO::Tenant->create( $dao->db, { name => 'Message studio', slug => 'message_studio' } );
$dao->db->query( 'SELECT clone_schema(dest_schema => ?)', 'message_studio' );
my $db = $tenant->dao($dao)->db;

my $made = 0;
sub parent ($name) {
    return Test::Registry::Fixtures::create_user( $db, { username => 'mr-' . ++$made, email => "mr$made\@test.com", name => $name, user_type => 'parent' } );
}

sub child ( $parent, $name ) {
    return Registry::DAO::Family->add_child( $db, $parent->id, {
        child_name => $name, birth_date => '2018-01-01', grade => '3',
        medical_info => {}, emergency_contact => { name => 'Parent', phone => '555' },
    } );
}

sub ids ($recipients) { [ sort map { $_->{id} } @$recipients ] }
sub who (@parents)    { [ sort map { $_->id } @parents ] }

my $teacher = Test::Registry::Fixtures::create_user( $db, { username => 'mr-teacher', user_type => 'staff' } );
my $policies = sub { { refund => { kind => 'none' }, use => makeup_use($db) } };

my $session = make_session( $db, teacher_id => $teacher->id );
my $version = session_offer( $db, $session, policies => $policies->() );
my $project = $db->select( 'events', 'project_id', { session_resource_id => $session->id } )->hash->{project_id};

my $ada_mum = parent('Ada Mum');
my ( $ada, $bo ) = ( child( $ada_mum, 'Ada' ), child( $ada_mum, 'Bo' ) );
my $dad = parent('Cy Dad');
my $cy  = child( $dad, 'Cy' );
my %booking = (
    ada => book_child( $db, $session, $version, $ada_mum->id, $ada->id ),
    bo  => book_child( $db, $session, $version, $ada_mum->id, $bo->id ),
    cy  => book_child( $db, $session, $version, $dad->id,     $cy->id ),
);

sub recipients ( $scope, $id = undef ) { Registry::DAO::Message->recipients_for( $db, { scope => $scope, id => $id } ) }

subtest 'payers of two children are listed once' => sub {
    is_deeply ids( recipients( session => $session->id ) ), who( $ada_mum, $dad ), 'the session reaches each payer once';
    is_deeply ids( recipients( program => $project ) ),     who( $ada_mum, $dad ), 'and so does its program';
    is_deeply ids( recipients('tenant') ),                  who( $ada_mum, $dad ), 'and the tenant';
    my ($row) = grep { $_->{id} eq $ada_mum->id } recipients( session => $session->id )->@*;
    is $row->{email}, $ada_mum->email, 'each carries the name and email to write to';
};

subtest 'a past due payer is a recipient' => sub {
    my $late = parent('Late Payer');
    my $e    = book_child( $db, $session, $version, $late->id, child( $late, 'Di' )->id );
    $e->mark_past_due( $db, 'in_msg_1' );
    ok $e->is_past_due, 'the booking is past due';
    ok( ( grep { $_ eq $late->id } ids( recipients( session => $session->id ) )->@* ), 'its payer is addressed' );
    $e->end( $db, 'unpaid', 'in_msg_1' );
};

subtest 'an ended entitlement payer is not a recipient' => sub {
    my $gone = parent('Gone Payer');
    my $e    = book_child( $db, $session, $version, $gone->id, child( $gone, 'Ed' )->id );
    ok( ( grep { $_ eq $gone->id } ids( recipients( session => $session->id ) )->@* ), 'listed while the booking is active' );
    $e->end( $db, 'refunded', 're_msg_1' );
    is_deeply ids( recipients( session => $session->id ) ), who( $ada_mum, $dad ), 'not once it is refunded';
    is_deeply ids( recipients( program => $project ) ),     who( $ada_mum, $dad ), 'at program level either';
    is_deeply ids( recipients('tenant') ),                  who( $ada_mum, $dad ), 'nor tenant level';

    # A payer with one ended and one active booking is still a recipient, once.
    my $mixed = parent('Mixed Payer');
    my $old   = book_child( $db, $session, $version, $mixed->id, child( $mixed, 'Fay' )->id );
    book_child( $db, $session, $version, $mixed->id, child( $mixed, 'Gus' )->id );
    $old->end( $db, 'refunded', 're_msg_2' );
    is_deeply ids( recipients( session => $session->id ) ), who( $ada_mum, $dad, $mixed ), 'the payer still holding one is listed once';
    $_->end( $db, 'refunded', 're_msg_3' ) for Registry::DAO::Entitlement->find( $db, { payer_user_id => $mixed->id, state => 'active' } );
};

subtest 'another program payers are not recipients' => sub {
    my $other   = make_session( $db, teacher_id => $teacher->id );
    my $other_v = session_offer( $db, $other, policies => $policies->() );
    my $other_p = $db->select( 'events', 'project_id', { session_resource_id => $other->id } )->hash->{project_id};
    my $them    = parent('Other Program Payer');
    book_child( $db, $other, $other_v, $them->id, child( $them, 'Hal' )->id );

    is_deeply ids( recipients( program => $project ) ),   who( $ada_mum, $dad ), 'the first program does not reach them';
    is_deeply ids( recipients( session => $session->id ) ), who( $ada_mum, $dad ), 'nor does its session';
    is_deeply ids( recipients( program => $other_p ) ),   who($them), 'their program reaches only them';
    is_deeply ids( recipients( session => $other->id ) ), who($them), 'and their session';
    is_deeply ids( recipients( program => '00000000-0000-0000-0000-000000000000' ) ), [], 'an unknown program reaches nobody';

    # The same ids asked of another tenant's schema find nobody: its rows are not ours.
    my $elsewhere = Registry::DAO::Tenant->create( $dao->db, { name => 'Other studio', slug => 'other_message_studio' } );
    $dao->db->query( 'SELECT clone_schema(dest_schema => ?)', 'other_message_studio' );
    my $other_db = $elsewhere->dao($dao)->db;
    is_deeply Registry::DAO::Message->recipients_for( $other_db, { scope => 'session', id => $session->id } ), [],
        'another tenant cannot address this tenant session';
    is_deeply Registry::DAO::Message->recipients_for( $other_db, { scope => 'tenant' } ), [], 'and its tenant scope is its own';
};

subtest q{a location reaches the payers of its sessions, and no one else} => sub {
    my $here  = $db->select( q{events}, q{location_id}, { session_resource_id => $session->id } )->hash->{location_id};
    my $there = make_session( $db, teacher_id => $teacher->id );
    my $there_at = $db->select( q{events}, q{location_id}, { session_resource_id => $there->id } )->hash->{location_id};
    isnt $there_at, $here, q{the second session is at another location};
    my $them = parent(q{Other Location Payer});
    book_child( $db, $there, session_offer( $db, $there, policies => $policies->() ), $them->id, child( $them, q{Jo} )->id );

    is_deeply ids( recipients( location => $here ) ),     who( $ada_mum, $dad ), q{the location reaches each payer of its session once};
    is_deeply ids( recipients( location => $there_at ) ), who($them),             q{the other location reaches only its own payer};
    is_deeply ids( recipients( location => q{00000000-0000-0000-0000-000000000000} ) ), [], q{an unknown location reaches nobody};
};


subtest 'a payer with no email is still a recipient' => sub {
    # A user with no profile row has no email on file.
    my $bare = $db->insert( 'users', { username => 'mr-bare', user_type => 'parent' }, { returning => 'id' } )->hash->{id};
    my $kid  = Registry::DAO::Family->add_child( $db, $bare, {
        child_name => 'Kay', birth_date => '2018-01-01', grade => '3',
        medical_info => {}, emergency_contact => { name => 'Parent', phone => '555' } } );
    my $e = book_child( $db, $session, $version, $bare, $kid->id );
    my ($row) = grep { $_->{id} eq $bare } recipients( session => $session->id )->@*;
    ok $row && !defined $row->{email}, 'they are listed without an email';
    $e->end( $db, 'refunded', 're_msg_4' );
};

subtest 'a make-up credit alone does not make a family a recipient' => sub {
    my $mum    = parent('Credit Mum');
    my $kid    = child( $mum, 'Ivy' );
    my $use    = makeup_use($db);
    my $sess   = make_session( $db, teacher_id => $teacher->id, days => [ map { days_from_now($_) } -3 .. -1 ] );
    my $v      = session_offer( $db, $sess, policies => { refund => { kind => 'none' }, use => $use } );
    my $sess_p = $db->select( 'events', 'project_id', { session_resource_id => $sess->id } )->hash->{project_id};
    my $e      = book_child( $db, $sess, $v, $mum->id, $kid->id );
    my ($day)  = map { $_->{id} } $sess->session_days($db)->@*;
    $e->mark_day( $db, $day, 'absent', $teacher->id );
    my ($credit) = Registry::DAO::Entitlement->find( $db, { payer_user_id => $mum->id, id => { '!=' => $e->id } } );
    ok $credit && !$credit->unit_count($db), 'the absence earned a credit that holds no units';

    # The booking ends by the session running its course: only the credit is left.
    $e->end( $db, 'expired', 'ran its course' );
    ok $credit->is_in_effect($db), 'the credit is still in effect';
    is_deeply ids( recipients( session => $sess->id ) ), [], 'the credit does not hold the session';
    is_deeply ids( recipients( program => $sess_p ) ),    [], 'nor its program';
    ok( !( grep { $_ eq $mum->id } ids( recipients('tenant') )->@* ), 'nor the tenant' );

    # Booked into a class occurrence, it holds that class's unit: its payer is addressed there.
    my $occurrence = makeup_occurrence( $db, $use, $teacher->id );
    $credit->book_makeup( $db, $occurrence->id );
    my $class_p = $db->select( 'events', 'project_id', { id => $occurrence->event_id } )->hash->{project_id};
    is_deeply ids( recipients( session => $occurrence->id ) ), who($mum), 'booked, it reaches that occurrence';
    is_deeply ids( recipients( program => $class_p ) ),        who($mum), 'and the class program';
    is_deeply ids( recipients( program => $sess_p ) ),         [],        'but still not the session it was earned in';
};

subtest 'a student holding their own booking reads what is sent to them' => sub {
    my $own     = make_session( $db, teacher_id => $teacher->id );
    my $student = Test::Registry::Fixtures::create_user( $db, { username => 'mr-student', email => 'mrs@test.com', name => 'Sol Student', user_type => 'student' } );
    Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $student->id, offer_version_id => session_offer( $db, $own )->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $own->occurrence_window($db) )[1], resource_id => $own->id, units => 1,
    } );
    is_deeply ids( recipients( session => $own->id ) ), who($student), 'the session reaches the student who holds and pays for it';

    my $message = Registry::DAO::Message->send_message( $db,
        { sender_id => $teacher->id, subject => 'For the student', body => 'b', message_type => 'update', scope => 'session', scope_id => $own->id },
        [ map { $_->{id} } recipients( session => $own->id )->@* ], send_now => 1 );
    is_deeply [ map { $_->{id} } Registry::DAO::Message->get_messages_for_parent( $db, $student->id )->@* ], [ $message->id ],
        'the student reads it as a family reader';
    is Registry::DAO::Message->get_unread_count( $db, $student->id ), 1, 'unread';
    is_deeply [ map { $_->{id} } Registry::DAO::Message->get_messages_for_parent( $db, $ada_mum->id )->@* ], [],
        'and no parent reads it';
};

done_testing;
