#!/usr/bin/env perl
# ABOUTME: PeopleLanding, user-creation's landing step class: the request tenant's people for an admin or staff requester.
# ABOUTME: Anyone else, or a requester from another tenant, gets a refusal and nothing read; process changes nothing.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::Refusal;
use Registry::WorkflowStepClasses;

my $CLASS = 'Registry::DAO::WorkflowSteps::PeopleLanding';
use_ok $CLASS;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

import_all_workflows($dao);

# A provisioned tenant, and a handle on its schema.
sub tenant_named ($slug) {
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => "Tenant $slug", slug => $slug, users => [] } );
    accept_solo( $db, $tenant );
    return ( $tenant, $dao->connect_schema($slug)->db );
}

# A person who is a member of $tenant with $role, copied into its schema as the platform does.
sub member_of ( $tenant, $username, $user_type, $role ) {
    my $user = Registry::DAO::User->create( $db,
        { username => $username, name => ucfirst($username), user_type => $user_type, email => "$username\@people.test",
          password => 'not-a-secret-but-hashed' } );
    $tenant->add_user( $db, $user, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $tenant->slug, $user->id );
    return $user;
}

sub requester ( $user, $role, $slug ) {
    return { user => ( $user ? { id => $user->id } : undef ), role => $role, tenant => $slug };
}

my ( $acme, $adb ) = tenant_named('acme_people');
my $admin  = member_of( $acme, 'zelda_admin', 'admin',  'admin' );
my $staff  = member_of( $acme, 'amos_staff',  'staff',  'staff' );
my $parent = member_of( $acme, 'pat_parent',  'parent', 'parent' );
my $kid    = member_of( $acme, 'sam_student', 'student', 'student' );

my ( $other, $odb ) = tenant_named('other_people');
my $other_admin = member_of( $other, 'olga_admin', 'admin', 'admin' );

my ( $empty, $edb ) = tenant_named('empty_people');
my $empty_admin = Registry::DAO::User->create( $db,
    { username => 'ed_admin', name => 'Ed', user_type => 'admin', email => 'ed@people.test' } );
$empty->add_user( $db, $empty_admin, 0, 'admin' );

my $as_admin = requester( $admin, 'admin', 'acme_people' );

subtest 'is an admitted step class' => sub {
    ok Registry::WorkflowStepClasses::is_allowed($CLASS), 'the shipped tree admits it';
    ok $CLASS->isa('Registry::DAO::WorkflowStep'), 'a WorkflowStep';
};

subtest 'lists the tenant people for an admin or staff requester' => sub {
    my $data = $CLASS->landing_data( $adb, {}, requester => $as_admin );
    ok !( $data isa Registry::Refusal ), 'not refused';
    is_deeply [ map { $_->{id} } $data->{people}->@* ],
        [ map { $_->id } Registry::DAO::User->people($adb) ],
        'the same rows, in the same order, as the people page';
    is_deeply [ map { $_->{username} } $data->{people}->@* ], [qw( amos_staff zelda_admin )],
        'admins and staff, by name; families are not listed';
    my %role = map { $_->{username} => $_->{role} } $data->{people}->@*;
    is_deeply \%role, { zelda_admin => 'admin', amos_staff => 'staff' }, 'each with their role in the tenant';

    my $for_staff = $CLASS->landing_data( $adb, {}, requester => requester( $staff, 'staff', 'acme_people' ) );
    is scalar $for_staff->{people}->@*, 2, 'staff see the list too';
};

subtest 'refuses absent and family requesters' => sub {
    my %ask = (
        'no requester'         => [],
        'an undefined one'     => [ requester => undef ],
        'an anonymous one'     => [ requester => requester( undef, undef, 'acme_people' ) ],
        'a parent'             => [ requester => requester( $parent, 'parent', 'acme_people' ) ],
        'a student'            => [ requester => requester( $kid, 'student', 'acme_people' ) ],
    );
    for my $who ( sort keys %ask ) {
        my $data = $CLASS->landing_data( $adb, {}, $ask{$who}->@* );
        isa_ok $data, 'Registry::Refusal', $who;
        ok !( ref $data eq 'HASH' && $data->{people} ), "$who gets no people";
    }
};

subtest 'refuses a requester from another tenant' => sub {
    my $theirs = requester( $other_admin, 'admin', 'other_people' );
    isa_ok $CLASS->landing_data( $adb, {}, requester => $theirs ), 'Registry::Refusal',
        "another tenant's admin, asking of this tenant's schema";
    isa_ok $CLASS->landing_data( $odb, {}, requester => $as_admin ), 'Registry::Refusal',
        "this tenant's admin, asking of another tenant's schema";
    isa_ok $CLASS->landing_data( $db, {}, requester => $as_admin ), 'Registry::Refusal',
        "this tenant's admin, asking of registry's schema";

    my $own = $CLASS->landing_data( $odb, {}, requester => $theirs );
    is_deeply [ map { $_->{username} } $own->{people}->@* ], ['olga_admin'], 'each tenant sees only its own people';
};

subtest 'people rows carry no secrets' => sub {
    my $data = $CLASS->landing_data( $adb, {}, requester => $as_admin );
    ok scalar $data->{people}->@*, 'there are rows to look at';
    like +( Registry::DAO::User->people($adb) )[0]->passhash, qr/\A\$argon2/, 'the users behind them have a password hash';
    for my $person ( $data->{people}->@* ) {
        is ref $person, 'HASH', 'a plain hash, not the user object';
        my @secret = grep { /pass|hash|token|secret|session|reset/i } keys %$person;
        is_deeply \@secret, [], "$person->{username} carries no secret field";
        unlike join( ' ', map { $_ // '' } values %$person ), qr/\$argon2|\$2[aby]\$|\$pbkdf2/,
            'and no hash under another name';
    }
};

subtest 'process creates nothing' => sub {
    my $workflow = Registry::DAO::Workflow->find( $adb, { slug => 'user-creation' } );
    my $landing  = $workflow->first_step($adb);
    my $step = $CLASS->new(
        id => $landing->id, slug => $landing->slug, workflow_id => $workflow->id,
        description => $landing->description, class => $CLASS,
    );
    my $count = sub ($h) { $h->query('SELECT (SELECT COUNT(*) FROM users) + (SELECT COUNT(*) FROM user_profiles)')->array->[0] };
    my %before = ( tenant => $count->($adb), registry => $count->($db) );

    my $result = $step->process( $adb,
        { username => 'sneaky', name => 'Sneaky', email => 'sneaky@people.test', user_type => 'admin', password => 'x' } );
    is_deeply $result, {}, 'nothing carried into the run';
    is $count->($adb), $before{tenant},   'no user made in the tenant';
    is $count->($db),  $before{registry}, 'no user made in registry';
};

subtest 'empty tenant returns an empty list' => sub {
    my $data = $CLASS->landing_data( $edb, {}, requester => requester( $empty_admin, 'admin', 'empty_people' ) );
    ok !( $data isa Registry::Refusal ), 'not refused';
    is ref $data->{people}, 'ARRAY', 'a list';
    is scalar $data->{people}->@*, 0, 'and it is empty';
};

done_testing;
