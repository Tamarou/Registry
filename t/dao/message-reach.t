#!/usr/bin/env perl
# ABOUTME: Who a program or session message reaches follows the tenant's setting: payers, attendees, or both (the default).
# ABOUTME: Each person is listed once, a family member with no account is skipped, a message only narrows it, and no tenant sees another's.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Registry::DAO::Entitlement;
use Registry::DAO::Family;
use Registry::DAO::Message;
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;

sub tenant ($slug) {
    my $tenant = Registry::DAO::Tenant->create( $dao->db, { name => "\u$slug", slug => $slug } );
    $dao->db->query( 'SELECT clone_schema(dest_schema => ?)', $slug );
    return ( $tenant, $tenant->dao($dao)->db );
}
my ( $tenant, $db )             = tenant('reach_tenant');
my ( $other_tenant, $other_db ) = tenant('reach_other');

my $made = 0;
sub person ( $tdb, $name, $type ) {
    ++$made;
    return Test::Registry::Fixtures::create_user( $tdb, { username => "reach-$made", email => "reach$made\@test.com", name => $name, user_type => $type } );
}

# A booking $holder holds, paid for by $payer, or by themselves when $payer is undef.
sub held ( $tdb, $session, $holder, $payer = undef ) {
    Registry::DAO::Entitlement->grant( $tdb, {
        holder_user_id => $holder->id, ( $payer ? ( payer_user_id => $payer->id ) : () ),
        offer_version_id => session_offer( $tdb, $session )->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($tdb) )[1],
        resource_id => $session->id, units => 1,
    } );
}

sub ids ($recipients) { [ sort map { $_->{id} } @$recipients ] }
sub who (@people)     { [ sort map { $_->id } @people ] }

my $teacher = person( $db, 'Reach Teacher', 'staff' );
my $session = make_session( $db, teacher_id => $teacher->id );
my $project = $db->select( 'events', 'project_id', { session_resource_id => $session->id } )->hash->{project_id};

# A parent paying for their child (a family member, no account) and for a student's booking;
# a student paying for their own.
my $parent = person( $db, 'Pat Payer', 'parent' );
my $kid    = Registry::DAO::Family->add_child( $db, $parent->id, {
    child_name => 'Kit', birth_date => '2018-01-01', grade => '3', medical_info => {}, emergency_contact => { name => 'P', phone => '555' } } );
book_child( $db, $session, session_offer( $db, $session ), $parent->id, $kid->id );
my $paid_for  = person( $db, 'Ana Attendee', 'student' );
my $self_paid = person( $db, 'Sol Selfpaid', 'student' );
held( $db, $session, $paid_for, $parent );
held( $db, $session, $self_paid );

sub recipients ( $scope, $id, $reach = undef ) {
    Registry::DAO::Message->recipients_for( $db, { scope => $scope, id => $id, ( $reach ? ( reach => $reach ) : () ) } );
}
sub set_reach ($value) { $tenant = $tenant->set_message_reach( $dao->db, $value ) }

subtest 'a tenant with no setting reaches payers and attendees' => sub {
    is $tenant->message_reach, undef, 'nothing is stored';
    is Registry::DAO::Message->reach($db), 'payers_and_attendees', 'the default is payers and attendees';
    is_deeply ids( recipients( session => $session->id ) ), who( $parent, $paid_for, $self_paid ),
        'the session reaches the payer and the attendee whose booking they pay for';
    is_deeply ids( recipients( program => $project ) ), who( $parent, $paid_for, $self_paid ), 'and so does its program';
};

subtest 'recipients_for honours each setting' => sub {
    my %expect = (
        payers               => [ who( $parent, $self_paid ) ],
        attendees            => [ who( $paid_for, $self_paid ) ],
        payers_and_attendees => [ who( $parent, $paid_for, $self_paid ) ],
    );
    for my $setting ( sort keys %expect ) {
        set_reach($setting);
        is Registry::DAO::Message->reach($db), $setting, "the tenant reads $setting";
        is_deeply ids( recipients( session => $session->id ) ), $expect{$setting}->[0], "$setting: the session";
        is_deeply ids( recipients( program => $project ) ),     $expect{$setting}->[0], "$setting: the program";
        is_deeply ids( recipients( 'tenant-wide', undef ) ),    $expect{$setting}->[0], "$setting: the tenant";
    }
    set_reach(undef);
    is Registry::DAO::Message->reach($db), 'payers_and_attendees', 'unset, it is the default again';
};

subtest 'recipients_for removes duplicates' => sub {
    my @rows = recipients( session => $session->id )->@*;
    is scalar( grep { $_->{id} eq $self_paid->id } @rows ), 1, 'a student who holds and pays is listed once';

    # The parent also holds a booking of their own, beside the two they pay for.
    my $own = held( $db, $session, $parent );
    @rows = recipients( session => $session->id )->@*;
    is scalar( grep { $_->{id} eq $parent->id } @rows ), 1, 'a parent who pays and holds is listed once';
    is scalar(@rows), 3, 'and nobody else is added';
    $own->end( $db, 'refunded', 're_reach_1' );
};

subtest 'a family member with no account is skipped' => sub {
    my $only_child = make_session( $db, teacher_id => $teacher->id );
    book_child( $db, $only_child, session_offer( $db, $only_child ), $parent->id, $kid->id );
    is_deeply ids( recipients( session => $only_child->id, 'attendees' ) ), [], 'the child has no account, so attendees reach nobody';
    is_deeply ids( recipients( session => $only_child->id ) ), who($parent), 'the default reaches the parent alone';
    is Registry::DAO::Message->held_without_account($db), 2, "the child's two bookings are held without an account";
    is Registry::DAO::Message->held_without_account($other_db), 0, "and the other tenant's count is its own";
};

subtest 'a message narrows the setting and never widens it' => sub {
    is_deeply Registry::DAO::Message->reach_choices($db), [qw( payers_and_attendees payers attendees )],
        'payers and attendees first, then either alone';
    is_deeply ids( recipients( session => $session->id, 'payers' ) ),    who( $parent, $self_paid ),   'narrowed to payers';
    is_deeply ids( recipients( session => $session->id, 'attendees' ) ), who( $paid_for, $self_paid ), 'narrowed to attendees';

    set_reach('payers');
    is_deeply Registry::DAO::Message->reach_choices($db), ['payers'], 'a payers tenant offers payers alone';
    ok !eval { recipients( session => $session->id, 'attendees' ); 1 }, 'a message cannot widen it to attendees';
    like $@, qr/not one this tenant allows/, 'saying why';
    ok !eval { recipients( session => $session->id, 'everyone' ); 1 }, 'nor name a reach that does not exist';
    set_reach(undef);
};

subtest 'an unknown setting is refused' => sub {
    ok !eval { $tenant->set_message_reach( $dao->db, 'everyone' ); 1 }, 'the DAO refuses it';
    like $@, qr/message reach must be one of/, 'naming the choices';
    ok !eval { $dao->db->query( q{UPDATE registry.tenants SET message_reach = 'everyone' WHERE id = ?}, $tenant->id ); 1 },
        'and so does the table';
    is Registry::DAO::Tenant->find( $dao->db, { id => $tenant->id } )->message_reach, undef, 'nothing was stored';
};

subtest 'recipients_for stays within the tenant' => sub {
    my $there    = make_session( $other_db, teacher_id => person( $other_db, 'Other Teacher', 'staff' )->id );
    my $o_parent = person( $other_db, 'Other Payer', 'parent' );
    my $o_kid    = person( $other_db, 'Other Attendee', 'student' );
    held( $other_db, $there, $o_kid, $o_parent );

    set_reach('payers');
    is $other_tenant->message_reach, undef, "one tenant's setting is not another's";
    is Registry::DAO::Message->reach($other_db), 'payers_and_attendees', 'the other tenant keeps the default';
    is_deeply ids( Registry::DAO::Message->recipients_for( $other_db, { scope => 'session', id => $there->id } ) ),
        who( $o_parent, $o_kid ), 'and reaches its own payer and attendee';
    is_deeply Registry::DAO::Message->recipients_for( $other_db, { scope => 'session', id => $session->id } ), [],
        "another tenant cannot address this tenant's session";
    is_deeply recipients( session => $there->id ), [], "nor this tenant the other's";
    my %theirs = map { $_ => 1 } $o_parent->id, $o_kid->id;
    ok !( grep { $theirs{$_} } ids( recipients( 'tenant-wide', undef ) )->@* ), "this tenant's tenant-wide message reaches none of theirs";
    set_reach(undef);
};

done_testing;
