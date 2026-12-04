#!/usr/bin/env perl
# ABOUTME: The program overview lists each program's sessions with status, days, seats held, children waiting and revenue per currency.
# ABOUTME: Days are dates in each session's own zone, so the current and upcoming ranges depend on where a session is.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use DateTime;
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking );
use Registry::DAO::AdminDashboard;
use Registry::DAO::WaitlistEntry;

my $tdb = Test::Registry::DB->new;
my $db  = $tdb->db->db;
my $FAR = '2099-01-01T00:00:00Z';

my $program = Test::Registry::Fixtures::create_project( $db, { name => 'Multi-Session Program', slug => 'multi-session-program', status => 'published' } );
my $ny_today = DateTime->now( time_zone => 'America/New_York' )->ymd;
my $nz_today = DateTime->now( time_zone => 'Pacific/Auckland' )->ymd;

my $current  = make_session( $db, project_id => $program->id, name => 'Published Session', days => [$ny_today], capacity => 20,
    waitlist => { kind => 'queue', offer_hold_hours => 24 } );
my $draft    = make_session( $db, project_id => $program->id, name => 'Draft Session', days => ['2098-06-01'], capacity => 15 );
my $auckland = make_session( $db, project_id => $program->id, name => 'Auckland Session', days => [$nz_today], capacity => 5,
    time_zone => 'Pacific/Auckland', waitlist => { kind => 'queue', offer_hold_hours => 24 } );
$db->update( 'events', { status => 'draft' }, { session_resource_id => $draft->id } );

my $version = session_offer( $db, $current );
my $euro    = session_offer( $db, $auckland );
my ( $p1, $c1 ) = family_with_child($db);
my ( $p2, $c2 ) = family_with_child($db);
my ( $p3, $c3 ) = family_with_child($db);
paid_booking( $db, $current, $version, $p1, $c1, 10000, ends_at => $FAR );
paid_booking( $db, $current, $version, $p2, $c2, 4000,  ends_at => $FAR );
paid_booking( $db, $auckland, $euro, $p3, $c3, 7000, ends_at => $FAR, currency => 'EUR' );
my ( $wp, $wc ) = family_with_child($db);
Registry::DAO::WaitlistEntry->join( $db, { resource_id => $auckland->id, family_member_id => $wc->id, payer_user_id => $wp->id } );

sub program_in ($range) {
    my ($mp) = grep { $_->{program_name} eq 'Multi-Session Program' } Registry::DAO::AdminDashboard->program_overview( $db, $range )->@*;
    return $mp;
}
sub named ( $program, $name ) { ( grep { $_->{name} eq $name } $program->{sessions}->@* )[0] }

subtest 'program overview returns sessions per program' => sub {
    my $mp = program_in('all');
    ok $mp, 'program found in overview';
    is scalar @{ $mp->{sessions} }, 3, 'every session listed';

    is named( $mp, 'Published Session' )->{status}, 'published', 'a published session says so';
    is named( $mp, 'Draft Session' )->{status},     'draft',     'a session with a draft day is a draft';
    ok named( $mp, 'Published Session' )->{id}, 'a session has its id for the publish form';
};

subtest 'each session has its days as dates in its own zone' => sub {
    my $mp = program_in('all');
    is named( $mp, 'Published Session' )->{first_day}, $ny_today, 'New York: today in New York';
    is named( $mp, 'Auckland Session' )->{first_day},  $nz_today, 'Auckland: today in Auckland';
    is named( $mp, 'Auckland Session' )->{time_zone}, 'Pacific/Auckland', 'and says which zone';
};

subtest 'ranges are judged where each session is' => sub {
    my $current_names = [ sort map { $_->{name} } program_in('current')->{sessions}->@* ];
    is_deeply $current_names, [ 'Auckland Session', 'Published Session' ], 'a day that is today where it is makes a session current';
    is_deeply [ map { $_->{name} } program_in('upcoming')->{sessions}->@* ], ['Draft Session'], 'a session not begun is upcoming';
};

subtest 'seats, waiting children and revenue per currency' => sub {
    my $mp = program_in('all');
    my $pub = named( $mp, 'Published Session' );
    is $pub->{held},    2, 'two seats held';
    is $pub->{waiting}, 0, 'no one waiting';
    is_deeply [ map { "$_->{currency} $_->{cents}" } $pub->{revenue}->@* ], ['USD 14000'], 'paid cents in its currency';

    my $auck = named( $mp, 'Auckland Session' );
    is $auck->{held}, 1, 'one seat held in Auckland';
    is $auck->{waiting}, 1, 'one child waiting';
    is_deeply [ map { "$_->{currency} $_->{cents}" } $auck->{revenue}->@* ], ['EUR 7000'], 'in euros';

    is_deeply [ map { "$_->{currency} $_->{cents}" } $mp->{revenue}->@* ], [ 'EUR 7000', 'USD 14000' ], 'the program keeps each currency apart';
    is $mp->{active_enrollments}, 3, 'and counts three seats held';
};

done_testing();
