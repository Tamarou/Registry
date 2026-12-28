#!/usr/bin/env perl
# ABOUTME: Tenant-aware helpers for the journey specs: mint tenant-schema login tokens, seed
# ABOUTME: members, families, make-up credits and messages, and run writes against a named schema.
use 5.42.0;
use experimental 'signatures';
use lib qw(lib t/lib);

my ($cmd, @args) = @ARGV;
my $url = $ENV{DB_URL} or die "DB_URL required\n";

# Loading Registry::DAO costs 6-9 seconds of module compilation per invocation,
# measured, and this script runs once per call -- which is why reads no longer
# come here at all: journey_helpers' queryJson uses psql, at ~0.2s (#428).
#
# What is left needs application code rather than SQL. login-token mints a token
# through the DAO. exec-sql writes, and keeps a connection built with the SAME
# semantics Registry::DAO gives it: Mojo::Pg (which is what the DAO uses
# underneath), the same search_path of [$schema, 'public'], and the same client
# encoding. Anything else would change which schema a statement resolves
# against, and so change what a journey asserts.
sub pg_for ($schema) {
    require Mojo::Pg;
    my $pg = Mojo::Pg->new($url);
    $pg->search_path( [ $schema, 'public' ] );
    $pg->on( connection => sub ( $p, $dbh ) {
        $dbh->do("SET client_encoding = 'UTF8'");
    } );
    return $pg;
}

# A new user on the platform, a member of tenant $slug in $role, copied into its schema as
# signup copies its team: the user, whose id is the same in both schemas.
sub add_member ($slug, $role, $username, $name, $email) {
    require Registry::DAO;
    require Registry::DAO::Tenant;
    require Registry::DAO::User;
    state $dao = Registry::DAO->new(url => $url); # keep alive
    my $db     = $dao->db;
    my $tenant = Registry::DAO::Tenant->find($db, { slug => $slug }) or die "no tenant $slug\n";
    my $user   = Registry::DAO::User->create($db,
        { username => $username, name => $name, email => $email, user_type => $role });
    $tenant->add_user($db, $user, 0, $role);
    $db->query('SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $user->id);
    return $user;
}

if ($cmd eq 'login-token') {
    my ($schema, $user_id) = @args;
    require Registry::DAO;
    require Registry::DAO::MagicLinkToken;
    my $dao = Registry::DAO->new(url => $url, schema => $schema); # keep alive
    my (undef, $plaintext) = Registry::DAO::MagicLinkToken->generate(
        $dao->db, { user_id => $user_id, purpose => 'login', expires_in => 24 }
    );
    print $plaintext;
}
elsif ($cmd eq 'mailed-code') {
    # mailed-code <schema> <email>
    # The code in the last sign-in mail for the address. No row holds it and the server's mail is
    # out of reach, so it is made again as the application makes it, with the same secret.
    my ($schema, $email) = @args;
    require Mojo::Server;
    require Registry::Controller::Auth;
    my $hash = pg_for($schema)->db->query( q{SELECT t.token_hash FROM magic_link_tokens t JOIN user_profiles p USING (user_id)
        WHERE p.email = ? AND t.purpose = 'login' ORDER BY t.created_at DESC LIMIT 1}, $email )->array->[0];
    my $app  = Mojo::Server->new->build_app('Registry');
    print Registry::Controller::Auth->new( app => $app )->_sign_in_code($hash);
}
elsif ($cmd eq 'exec-sql') {
    # exec-sql <schema> <sql-with-?-placeholders> <bind...>
    # Runs SQL at top level (supports data-modifying statements); prints 'ok'.
    my ($schema, $sql, @bind) = @args;
    my $pg = pg_for($schema); # keep alive
    $pg->db->query($sql, @bind);
    print 'ok';
}
elsif ($cmd eq 'add-member') {
    # add-member <tenant-slug> <role> <username> <name> <email>
    # A new user on the platform, a member of the tenant in <role>, copied into its schema
    # as signup copies its team. Prints the user's id, the same in both schemas.
    print add_member(@args)->id;
}
elsif ($cmd eq 'seed-family') {
    # seed-family <tenant-slug> <tag>
    # A parent with a child, and a student, each a member of the tenant in their role; the
    # student holds a place of their own in a session, paid by themselves, apart from the
    # parent's family. Prints { parent, child, student, booking, session } as JSON ids.
    my ($slug, $tag) = @args;
    require Mojo::JSON;
    require Registry::DAO::FamilyMember;
    require Registry::DAO::Entitlement;
    require Test::Registry::Sessions;
    my $parent  = add_member( $slug, 'parent', "parent_$tag", "Parent $tag", "parent_$tag\@test.com" );
    my $student = add_member( $slug, 'student', "student_$tag", "Student $tag", "student_$tag\@test.com" );
    my $dao     = Registry::DAO->new( url => $url, schema => $slug ); # keep alive
    my $db      = $dao->db;
    my $child   = Registry::DAO::FamilyMember->create( $db,
        { family_id => $parent->id, child_name => "Child $tag", birth_date => '2017-04-01' } );
    my $session = Test::Registry::Sessions::make_session($db);
    my $version = Test::Registry::Sessions::session_offer( $db, $session );
    my $booking = Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $student->id,    # no payer: the holder pays
        offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($db) )[1],
        resource_id => $session->id, units => 1,
    } );
    print Mojo::JSON::encode_json( { parent => $parent->id, child => $child->id, child_name => $child->child_name,
        student => $student->id, student_name => "Student $tag", booking => $booking->id, session => $session->id } );
}
elsif ($cmd eq 'seed-makeup-credit') {
    # seed-makeup-credit <tenant-slug> <payer-id> <child-id> <teacher-id>
    # The child's place in a past session whose first day the teacher marked missed, which
    # earned a make-up credit, and an occurrence tomorrow, taught by <teacher-id>, of the class
    # the credit buys, whose offer records attendance. Prints { credit, occurrence } as JSON ids.
    my ($slug, $payer, $child, $teacher) = @args;
    require Mojo::JSON;
    require Registry::DAO;
    require Registry::DAO::Offer;
    require Test::Registry::Fixtures;
    require Test::Registry::Offers;
    require Test::Registry::Sessions;
    my $dao     = Registry::DAO->new( url => $url, schema => $slug ); # keep alive
    my $db      = $dao->db;
    my $tag     = "$$-" . time;
    my $class   = Test::Registry::Fixtures::create_project( $db, { name => "Make-up class $tag", slug => "makeup-class-$tag" } );
    my $offer   = Registry::DAO::Offer->create( $db, { name => "Make-up class offer $tag" } )->draft( $db,
        Test::Registry::Offers::offer_terms( undef, class_project_id => $class->id,
            policies => { refund => { kind => 'none' }, use => { kind => 'optional_attendance' } } ) )->publish($db);
    my $use     = { kind => 'makeup', offer_id => $offer->offer_id, credit_days => 30 };
    my $session = Test::Registry::Sessions::make_session( $db, days => [qw( 2020-06-01 2020-06-02 2020-06-03 )] );
    my $version = Test::Registry::Sessions::session_offer( $db, $session,
        policies => { refund => { kind => 'none' }, use => $use } );
    my $place   = Test::Registry::Sessions::book_child( $db, $session, $version, $payer, $child );
    $place->mark_day( $db, $session->session_days($db)->[0]{id}, 'absent', $teacher );
    my $occurrence = Test::Registry::Sessions::makeup_occurrence( $db, $use, $teacher );
    print Mojo::JSON::encode_json( { credit => $place->makeup_credits($db)->[0]->id, occurrence => $occurrence->id } );
}
elsif ($cmd eq 'send-message') {
    # send-message <tenant-slug> <sender-id> <recipient-id> <subject>
    # A message the sender has sent to one family reader, without the email a send makes.
    # Prints its id.
    my ($slug, $sender, $recipient, $subject) = @args;
    require Registry::DAO;
    require Registry::DAO::Message;
    my $dao     = Registry::DAO->new( url => $url, schema => $slug ); # keep alive
    my $message = Registry::DAO::Message->send_message( $dao->db,
        { sender_id => $sender, subject => $subject, body => "About $subject.", message_type => 'update', scope => 'tenant-wide' },
        [$recipient] );
    $dao->db->update( 'messages', { sent_at => \'now()' }, { id => $message->id } );
    print $message->id;
}
else { die "unknown command: $cmd\n" }
