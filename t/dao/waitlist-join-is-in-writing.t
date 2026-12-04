# ABOUTME: Joining a session's waitlist queues a message giving the child's place, and the drainer sends it.
# ABOUTME: One message per join, none for a repeat, and each says where the child stands and that nothing is charged.
#
# #421. Joining sent nothing, so the confirmation page was the whole record and
# it closed with the tab. Rewritten for the first-come queue (waitlist_entries):
# the message now carries the position, which the old per-class list withheld.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Sessions qw( make_session );
use Registry::DAO::FamilyMember;
use Registry::DAO::WaitlistEntry;
use Registry::Email::Template;
use Registry::Job::SendNotifications;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $parent = Test::Registry::Fixtures::create_user( $db, { username => 'wj_parent', name => 'Nancy Waiting',
    email => 'wj_parent@test.local' } );

my $n = 0;
sub a_child () {
    $n++;
    return Registry::DAO::FamilyMember->create( $db,
        { family_id => $parent->id, child_name => "WJ Kid $n", birth_date => '2015-01-01' } );
}

sub a_session () {
    return scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ],
        waitlist => { kind => 'queue', offer_hold_hours => 48 } );
}

sub join_queue ( $session, $child ) {
    return Registry::DAO::WaitlistEntry->join_and_tell( $db,
        { resource_id => $session->id, family_member_id => $child->id, payer_user_id => $parent->id } );
}

sub notifications_for ( $session, $type = 'waitlist_joined' ) {
    return $db->query(
        q{SELECT * FROM notifications
           WHERE user_id = ? AND type = ? AND metadata->>'resource_id' = ?
           ORDER BY created_at},
        $parent->id, $type, $session->id )->expand->hashes->to_array;
}

subtest 'joining a waitlist queues a message naming the child, the session and the place' => sub {
    my $session = a_session();
    my $child   = a_child();
    join_queue( $session, $child );

    my $queued = notifications_for($session);
    is scalar @$queued, 1, 'one notification is queued';
    my $note = $queued->[0];
    is $note->{channel}, 'email', 'to be emailed';
    like $note->{subject}, qr/\Q@{[ $session->name ]}\E/, 'the subject names the session';
    is $note->{metadata}{child_id}, $child->id, 'and it records which child';
    is $note->{metadata}{child_name}, $child->child_name, 'by name, so the email can use it';
    ok !defined $note->{sent_at}, 'not sent yet -- that is the drainer\'s job';
    is $note->{metadata}{position}, 1, 'the first to join is first in line';

    my $second = a_child();
    join_queue( $session, $second );
    is notifications_for($session)->[1]{metadata}{position}, 2, 'the next is second';
};

subtest 'joining twice does not queue a second message' => sub {
    my $session = a_session();
    my $child   = a_child();
    ok join_queue( $session, $child ), 'joined';
    is join_queue( $session, $child ), undef, 'a second join changes nothing';
    is scalar @{ notifications_for($session) }, 1, 'one email, not two';
};

subtest 'the message gives the place, and that nothing was charged' => sub {
    my $said = Registry::Email::Template->render( 'waitlist_joined',
        name => 'Nancy', child_name => 'Ada', event => 'X', location => 'Y', nothing_charged => 1, position => 3 );
    like $said->{text}, qr/Ada is number 3 in line/, 'the place appears when it is known';
    like $said->{text}, qr/Nothing has been charged/, 'with the line that nothing was charged';
    my $plain = Registry::Email::Template->render( 'waitlist_joined',
        name => 'Nancy', child_name => 'Ada', event => 'X', location => 'Y' );
    unlike $plain->{text}, qr/in line/, 'and is absent rather than wrong when it is not';
    unlike $plain->{text}, qr/Nothing has been charged/, 'as is the charge line';
};

subtest 'the queue is drained: a queued notification is actually sent' => sub {
    my $session = a_session();
    join_queue( $session, a_child() );
    ok !defined notifications_for($session)->[0]{sent_at}, 'unsent to begin with';

    my $counts = Registry::Job::SendNotifications->send_for_tenant( $dao, 'registry', _logger() );
    ok $counts->{sent} >= 1, 'the drainer sent at least one';
    ok defined notifications_for($session)->[0]{sent_at}, 'and stamped it, so the next run does not send it again';

    my $again = Registry::Job::SendNotifications->send_for_tenant( $dao, 'registry', _logger() );
    is $again->{sent}, 0, 'a second run sends nothing';
};

{
    package TestLogger;
    sub new   { bless { errors => [] }, shift }
    sub info  { }
    sub debug { }
    sub warn  { }
    sub error { push @{ $_[0]{errors} }, $_[1] }
    sub errors { @{ $_[0]{errors} } }
}
sub _logger () { return TestLogger->new }

done_testing;
