#!/usr/bin/env perl
# ABOUTME: Tests for database constraint error handling.
# ABOUTME: Verifies that duplicate emails, duplicate waitlist entries and FK violations produce clear errors.

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;

use Registry::DAO;
use Registry::DAO::User;
use Registry::DAO::Family;
use Test::Registry::Sessions qw( make_session );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;

# ============================================================
# Test: Duplicate email produces error, not crash
# ============================================================
subtest 'duplicate email gives clear error' => sub {
    my %first = ( username => 'same_user', name => 'First', email => 'first@test.com', user_type => 'parent' );
    Registry::DAO::User->create( $dao->db, {%first} );

    my $dup;
    my @warnings;
    eval {
        local $SIG{__WARN__} = sub { push @warnings, @_ };
        $dup = Registry::DAO::User->create( $dao->db, {%first} );
    };

    like "@warnings", qr/Error creating Registry::DAO::User.*already exists/s,
        'Duplicate email failure is logged';
    like $@, qr/An account with this email address already exists/, 'and thrown';
    ok !$dup, 'No duplicate user created';

    ok( Registry::DAO::User->create( $dao->db, { %first, email => 'second@test.com' } ), 'the same username is no error' );
};

# ============================================================
# Test: Duplicate waitlist entry prevented
# ============================================================
my ( $session, $parent, $child );
subtest 'duplicate waitlist entry gives clear error' => sub {
    $session = make_session( $dao->db, waitlist => { kind => 'queue', offer_hold_hours => 24 } );

    $parent = $dao->create(User => {
        username => 'constraint_parent', name => 'Constraint Parent',
        user_type => 'parent', email => 'constraint@test.com',
    });

    $child = Registry::DAO::Family->add_child($dao->db, $parent->id, {
        child_name => 'Constraint Kid', birth_date => '2018-01-01', grade => '3',
        medical_info => {}, emergency_contact => { name => 'P', phone => '555' },
    });

    my %entry = ( resource_id => $session->id, family_member_id => $child->id, payer_user_id => $parent->id );

    # First entry succeeds
    ok $dao->db->insert( 'waitlist_entries', \%entry ), 'First waitlist entry succeeds';

    # A second entry for a child already waiting fails
    my $dup;
    eval { $dup = $dao->db->insert( 'waitlist_entries', \%entry ) };

    ok $@, 'Duplicate waitlist entry throws error';
    like $@, qr/duplicate|unique|constraint/i, 'Error indicates constraint violation';
    ok !$dup, 'No duplicate waitlist entry created';
};

# ============================================================
# Test: Foreign key violation on nonexistent session
# ============================================================
subtest 'waitlist entry for a nonexistent session gives clear error' => sub {
    my $bad;
    eval {
        $bad = $dao->db->insert('waitlist_entries', {
            resource_id      => '00000000-0000-0000-0000-000000000000',
            family_member_id => $child->id,
            payer_user_id    => $parent->id,
        });
    };

    ok $@, 'FK violation throws error';
    like $@, qr/foreign key|violates|constraint/i, 'Error indicates FK violation';
};

done_testing;
