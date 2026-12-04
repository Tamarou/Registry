#!/usr/bin/env perl
# ABOUTME: Playwright test helper that seeds teacher attendance test data.
# ABOUTME: Creates a teacher user with magic link and a session of today with three children holding places in it.
# ABOUTME: With SCHEMA, TEACHER_ID, CHILD_ID, PAYER_ID set, plants one booking for that child in that tenant instead.

use strict;
use warnings;
use 5.34.0;
use experimental 'signatures';

use lib qw(lib t/lib);

use Registry::DAO;
use Registry::DAO::User;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::Tenant;
use Registry::DAO::Family;
use Test::Registry::Sessions qw( make_session session_offer makeup_use book_child );
use JSON::PP qw(encode_json);
use DateTime;

my $db_url = $ENV{DB_URL}
    or die "DB_URL environment variable must be set\n";

my $schema = $ENV{SCHEMA};
my $dao = Registry::DAO->new( url => $db_url, ( $schema ? ( schema => $schema ) : () ) );
my $db  = $dao->db;

my $ts = time() . '_' . $$;

# Tenant mode: the people already exist (the lifecycle journey made them), so
# plant only the session day and the child's booking of it.
if ($schema) {
    my ( $teacher_id, $child_id, $payer_id ) = @ENV{qw( TEACHER_ID CHILD_ID PAYER_ID )};
    my $sess = make_session( $db,
        name       => "Lifecycle Painting Class $ts",
        teacher_id => $teacher_id,
        days       => [ DateTime->now->subtract( days => 1 )->ymd, DateTime->now->ymd ],
    );
    my $version = session_offer( $db, $sess, policies => { refund => { kind => 'none' }, use => makeup_use($db) } );
    my $ent     = book_child( $db, $sess, $version, $payer_id, $child_id );
    print encode_json({
        event_id       => $sess->session_days($db)->[0]{id},
        session_id     => $sess->id,
        entitlement_id => $ent->id,
    }), "\n";
    exit 0;
}

# Teacher user
my $teacher = Registry::DAO::User->create($db, {
    username  => "amara_pw_$ts",
    email     => "amara_pw_${ts}\@test.com",
    name      => 'Amara Chen',
    user_type => 'staff',
});

# The browser signs in on the platform host, where authority is the
# membership role (ADR 005, ruling 4): make the account a platform member.
Registry::DAO::Tenant->platform($db)->add_user( $db, $teacher, 0, $teacher->user_type );

my (undef, $teacher_token) = Registry::DAO::MagicLinkToken->generate($db, {
    user_id    => $teacher->id,
    purpose    => 'login',
    expires_in => 24,
});

# A session whose second day is today (so the dashboard links it) and whose first, already begun, is the register taken;
# and the children who hold a place in it.
my $today = DateTime->now->ymd;
my $sess  = make_session( $db,
    name       => "Today's Painting Class $ts",
    teacher_id => $teacher->id,
    days       => [ DateTime->now->subtract( days => 1 )->ymd, $today ],
);
my $evt     = $sess->session_days($db)->[0];
my $version = session_offer( $db, $sess, policies => { refund => { kind => 'none' }, use => makeup_use($db) } );

my $parent = Registry::DAO::User->create($db, {
    username  => "att_parent_$ts",
    name      => 'Test Parent',
    user_type => 'parent',
    email     => "att_parent_${ts}\@test.com",
});

my @student_names = ('Student Alpha', 'Student Beta', 'Student Gamma');
my @entitlement_ids;
for my $name (@student_names) {
    my $child = Registry::DAO::Family->add_child($db, $parent->id, {
        child_name        => $name,
        birth_date        => '2017-01-01',
        grade             => '3',
        medical_info      => {},
        emergency_contact => { name => 'Test Parent', phone => '555-0000' },
    });
    push @entitlement_ids, book_child( $db, $sess, $version, $parent->id, $child->id )->id;
}

print encode_json({
    teacher_token    => $teacher_token,
    teacher_id       => $teacher->id,
    event_id         => $evt->{id},
    session_id       => $sess->id,
    entitlement_ids  => \@entitlement_ids,
});
print "\n";
