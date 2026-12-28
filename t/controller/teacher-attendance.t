#!/usr/bin/env perl
# ABOUTME: Controller tests for the teacher attendance view: the roster is a session's holders, marks go through mark_day.
# ABOUTME: Covers make-up credits earned by an absence, refusals shown to the teacher, and who may mark.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( join_tenant days_from_now );
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer makeup_use makeup_occurrence book_child );

use Registry::DAO::Entitlement;
use Registry::DAO::Family;
use Registry::DAO::MagicLinkToken;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

my $made = 0;
sub person (%o) { Test::Registry::Fixtures::create_user( $db, { username => 'ta-' . ++$made, email => "ta$made\@test.com", name => "Person $made", %o } ) }

my $teacher = person( user_type => 'staff', name => 'Ms Okoye' );
my $other   = person( user_type => 'staff', name => 'Mr Elsewhere' );
my $admin   = person( user_type => 'admin', name => 'Admin' );
my $parent  = person( user_type => 'parent' );
join_tenant( $dao, $_ ) for $teacher, $other, $admin;

sub child ($name) {
    return Registry::DAO::Family->add_child( $db, $parent->id, {
        child_name => $name, birth_date => '2018-01-01', grade => '3',
        medical_info => {}, emergency_contact => { name => 'Parent', phone => '555' },
    } );
}

# A session taught by $teacher that makes up absences, and the day the register is for.
my $session = make_session( $db, teacher_id => $teacher->id, days => [ map { days_from_now($_) } -3 .. -1 ] );
my ($day)   = map { $_->{id} } $session->session_days($db)->@*;
my $use     = makeup_use($db);
my $version = session_offer( $db, $session, policies => { refund => { kind => 'none' }, use => $use } );

my %kid     = map { $_ => child($_) } qw( Ada Bo Cy );
my %booking = map { $_ => book_child( $db, $session, $version, $parent->id, $kid{$_}->id ) } qw( Ada Bo );

# Cy holds a place in a different session, so is not on this register.
my $elsewhere = make_session( $db, teacher_id => $other->id, days => [ map { days_from_now($_) } -3 .. -1 ] );
my $elsewhere_version = session_offer( $db, $elsewhere, policies => { refund => { kind => 'none' }, use => $use } );
book_child( $db, $elsewhere, $elsewhere_version, $parent->id, $kid{Cy}->id );

sub login ($user) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    my ( undef, $token ) = Registry::DAO::MagicLinkToken->generate( $db, { user_id => $user->id, purpose => 'login', expires_in => 24 } );
    $t->get_ok("/auth/magic/$token")->status_is(200);
    $t->post_ok("/auth/magic/$token/complete")->status_is(302);
    return $t;
}

sub mark_of ( $name, $event_id = $day ) {
    return $db->select( 'entitlement_uses', 'mark', { entitlement_id => $booking{$name}->id, event_id => $event_id } )->hash->{mark};
}

my $t = login($teacher);

subtest 'unauthenticated requests are redirected to login' => sub {
    my $anon = Test::Registry::Mojo->new('Registry');
    $anon->app->helper( dao => sub { $dao } );
    $anon->get_ok('/teacher/')->status_is(302);
    $anon->get_ok("/teacher/attendance/$day")->status_is(302);
};

subtest 'the roster is the session holders' => sub {
    $t->get_ok("/teacher/attendance/$day")->status_is(200);
    my $dom = $t->tx->res->dom;
    is_deeply [ sort map { $_->attr('data-entitlement-id') } $dom->find('[data-entitlement-id]')->each ],
        [ sort map { $_->id } @booking{qw( Ada Bo )} ], 'one row for each child holding a place in the session';
    $t->content_like(qr/Ada/)->content_like(qr/Bo/)->content_unlike(qr/\bCy\b/);
    $t->text_like( 'main p', qr/\d{4}-\d\d-\d\d 09:00 \(America\/New_York\)/, "the day's time is in the location's zone" );
    ok !$dom->at('[data-entitlement-id] input:checked'), 'and nobody is marked yet';

    $t->get_ok('/teacher/attendance/00000000-0000-0000-0000-000000000000')->status_is(404);
};

subtest 'marking absent creates a make-up credit' => sub {
    $t->get_ok("/teacher/attendance/$day");
    $t->post_ok( "/teacher/attendance/$day", form => {
        'marks[' . $booking{Ada}->id . ']' => 'absent',
        'marks[' . $booking{Bo}->id . ']'  => 'present',
    } )->status_is(200);

    is mark_of('Ada'), 'absent',  'Ada is recorded absent';
    is mark_of('Bo'),  'present', 'Bo is recorded present';
    is $db->select( 'entitlement_uses', 'recorded_by', { entitlement_id => $booking{Ada}->id } )->hash->{recorded_by},
        $teacher->id, 'by the teacher';
    my @credits = $booking{Ada}->makeup_credits($db)->@*;
    is scalar @credits, 1, 'the absence earned Ada one make-up credit';
    is $credits[0]->holder_family_member_id, $kid{Ada}->id, 'held by Ada';
    is_deeply $booking{Bo}->makeup_credits($db), [], 'and Bo, who was present, earned none';
    $t->content_like(qr/Ada.*absent/s, 'the page says what was marked');
};

subtest 'a refused mark is shown to the teacher' => sub {
    # Ada's credit is booked into a make-up class, so correcting her absence is refused.
    my ($credit) = $booking{Ada}->makeup_credits($db)->@*;
    $credit->book_makeup( $db, makeup_occurrence( $db, $use, $teacher->id )->id, $teacher->id );

    $t->get_ok("/teacher/attendance/$day");
    $t->post_ok( "/teacher/attendance/$day", form => {
        'marks[' . $booking{Ada}->id . ']' => 'present',    # refused
        'marks[' . $booking{Bo}->id . ']'  => 'absent',     # its own transaction: still saved
    } )->status_is(200);

    $t->content_like(qr/Ada/)->content_like(qr/make-up credit is booked/);
    $t->element_exists('.alert-error', 'shown as an error');
    is mark_of('Ada'), 'absent', 'Ada stays absent';
    is mark_of('Bo'),  'absent', "and the refusal did not lose Bo's mark";
    my $row = $t->tx->res->dom->at( '[data-entitlement-id="' . $booking{Ada}->id . '"]' );
    ok $row && $row->at('input[value="absent"][checked]'), 'the register shows what is recorded for Ada';
};

subtest 'a mark for a child not on the register is refused, not applied' => sub {
    my $dee = book_child( $db, $elsewhere, $elsewhere_version, $parent->id, child('Dee')->id );
    $t->get_ok("/teacher/attendance/$day");
    $t->post_ok( "/teacher/attendance/$day", form => { 'marks[' . $dee->id . ']' => 'present', 'marks[not-an-id]' => 'present' } )
        ->status_is(200)->element_exists('.alert-error');
    is $db->select( 'entitlement_uses', 'count(*)', { entitlement_id => $dee->id } )->array->[0], 0, 'nothing was recorded for them';
};

# A session of $days (days from now), taught by $teacher, with one child booked under use policy $use_policy.
sub booked_session ( $days, $use_policy, $name ) {
    my $s = make_session( $db, teacher_id => $teacher->id, days => [ map { days_from_now($_) } @$days ] );
    my $v = session_offer( $db, $s, policies => { refund => { kind => 'none' }, use => $use_policy } );
    my $b = book_child( $db, $s, $v, $parent->id, child($name)->id );
    return ( $s, $b, [ map { $_->{id} } $s->session_days($db)->@* ] );
}

sub roster_ids ($event_id) {
    $t->get_ok("/teacher/attendance/$event_id")->status_is(200);
    return [ map { $_->attr('data-entitlement-id') } $t->tx->res->dom->find('[data-entitlement-id]')->each ];
}

subtest 'the last day can be marked after the class ends' => sub {
    my ( $s, $b, $days ) = booked_session( [ -3, -2 ], $use, 'Eve' );
    $b->end( $db, 'expired', 'occurrence ended' );
    ok !$b->is_in_effect($db), 'the booking has ended';
    is_deeply roster_ids( $days->[-1] ), [ $b->id ], "it is still on the last day's register";
    $t->post_ok( "/teacher/attendance/$days->[-1]", form => { 'marks[' . $b->id . ']' => 'absent' } )->status_is(200);
    is_deeply $b->day_marks($db), { $days->[-1] => 'absent' }, 'and the day is marked';
    is scalar $b->makeup_credits($db)->@*, 1, 'earning its credit';
};

subtest 'a future day cannot be marked absent' => sub {
    my ( $s, $b, $days ) = booked_session( [ -1, 2 ], $use, 'Fay' );
    is_deeply roster_ids( $days->[1] ), [ $b->id ], 'a future day lists its holders';
    ok !eval { $b->mark_day( $db, $days->[1], 'absent', $teacher->id ); 1 } && $@ isa Registry::DAO::Entitlement::Refused,
        'but mark_day refuses an absence on it';
    is_deeply $b->day_marks($db), {}, 'nothing was marked';
    is scalar $b->makeup_credits($db)->@*, 0, 'and no credit made';
    ok eval { $b->mark_day( $db, $days->[1], 'present', $teacher->id ); 1 }, 'present is allowed ahead of the class';
    is_deeply $b->day_marks($db), { $days->[1] => 'present' }, 'and recorded';
};

subtest "a refunded booking's past day cannot be marked" => sub {
    my ( $s, $b, $days ) = booked_session( [ -3, -2 ], $use, 'Gus' );
    $b->end( $db, 'refunded', 'refunded' );
    is_deeply roster_ids( $days->[0] ), [], 'it is not on the register';
    ok !eval { $b->mark_day( $db, $days->[0], 'absent', $teacher->id ); 1 } && $@ isa Registry::DAO::Entitlement::Refused,
        'mark_day refuses it';
    is scalar $b->makeup_credits($db)->@*, 0, 'and no credit is made on money that went back';
};

subtest 'a booking that records no attendance is not on the roster' => sub {
    my ( $s, $b, $days ) = booked_session( [ -3, -2 ], { kind => 'none' }, 'Hal' );
    is_deeply roster_ids( $days->[0] ), [], 'it is not listed';
};

subtest 'another teacher gets 403' => sub {
    my $o = login($other);
    $o->get_ok("/teacher/attendance/$day")->status_is(403);
    $o->post_ok( "/teacher/attendance/$day", form => { 'marks[' . $booking{Bo}->id . ']' => 'present' } )->status_is(403);
    is mark_of('Bo'), 'absent', 'and the mark is unchanged';
};

subtest 'an admin may mark' => sub {
    my $a = login($admin);
    $a->get_ok("/teacher/attendance/$day")->status_is(200);
    $a->post_ok( "/teacher/attendance/$day", form => { 'marks[' . $booking{Bo}->id . ']' => 'present' } )->status_is(200);
    is mark_of('Bo'), 'present', 'the correction is recorded';
    is $db->select( 'entitlement_uses', 'recorded_by', { entitlement_id => $booking{Bo}->id } )->hash->{recorded_by},
        $admin->id, 'by the admin';
};

done_testing;
