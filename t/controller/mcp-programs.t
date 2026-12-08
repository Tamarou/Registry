#!/usr/bin/env perl
# ABOUTME: Tests the list_programs and get_program MCP tools over the real endpoint: programs and in-studio classes, and one program in detail.
# ABOUTME: Real sessions, class occurrences, bookings, a waitlist and a second studio; revenue is for finances only and no argument reaches the log.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant connected_client mcp );
use Test::Registry::Fixtures;
use Test::Registry::AdminData qw( family_with_child paid_booking );
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Test::Registry::Offers qw( offer_terms );
use Registry::DAO::Offer;
use Mojo::JSON;
use Registry;
use Registry::MCP;
use Registry::DAO::AdminDashboard;
use Registry::DAO::Resource;
use Registry::DAO::WaitlistEntry;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p  = connector_tenant( $dao, 'progp' );
my $q  = connector_tenant( $dao, 'progq' );
my $db = $dao->connect_schema('progp')->db;
my $h  = 'progp.localhost';
sub day ( $n ) { $db->query( q{SELECT ((now() AT TIME ZONE 'America/New_York')::date + ?::int)::text}, $n )->array->[0] }

# An upcoming session with two booked children and one waiting, a current one and a past one, and two class occurrences.
my $upcoming = make_session( $db, name => 'Upcoming Probe', days => [ day(10), day(11) ], capacity => 2, waitlist => { kind => 'queue', offer_hold_hours => 24 } );
my $version  = session_offer( $db, $upcoming, price_cents => 30000 );
my ( $pay, $kid ) = family_with_child($db);
paid_booking( $db, $upcoming, $version, $pay, $kid, 30000, ends_at => '2099-01-01T00:00:00Z' );
my ( $pay2, $kid2 ) = family_with_child($db);
book_child( $db, $upcoming, $version, $pay2->id, $kid2->id );
my ( $pay3, $kid3 ) = family_with_child($db);
Registry::DAO::WaitlistEntry->join( $db, { resource_id => $upcoming->id, family_member_id => $kid3->id, payer_user_id => $pay3->id } );
# A second offer on it: version 1 superseded by 2, with a draft 3 never published; and a sibling price on the first offer's session.
my $two = Registry::DAO::Offer->create( $db, { name => 'Revised Offer' } );
$two->draft( $db, offer_terms( $upcoming->id, price_cents => 11100 ) )->publish($db);
my $two_v2 = $two->draft( $db, offer_terms( $upcoming->id, price_cents => 22200, conditions => [ { kind => 'family_holds_entitlement' } ] ) )->publish($db);
$two->draft( $db, offer_terms( $upcoming->id, price_cents => 33300 ) );
my $current = make_session( $db, name => 'Current Probe', days => [ day(-1), day(1) ], capacity => 4 );
my $past    = make_session( $db, name => 'Past Probe', days => [ day(-30) ], capacity => 4 );

my $teacher = Test::Registry::Fixtures::create_user( $db, { username => 'prog-teacher' } );
my $loc     = Test::Registry::Fixtures::create_location( $db, { name => 'Class room', slug => 'class-room', time_zone => 'America/New_York' } );
my $klass   = Test::Registry::Fixtures::create_project( $db, { name => 'Probe Class', slug => 'probe-class' } );
my @occ     = map {
    my $ev = $db->insert( 'events', { project_id => $klass->id, teacher_id => $teacher->id, location_id => $loc->id, duration => 60,
        capacity => $_->[1], status => 'published', time => \[ q{(((now() AT TIME ZONE 'America/New_York')::date + ?::int + time '15:00') AT TIME ZONE 'America/New_York')}, $_->[0] ] },
        { returning => 'id' } )->hash->{id};
    Registry::DAO::Resource->for_occurrence( $db, $ev );
} [ 3, 4 ], [ 5, 6 ];
my ( $pay4, $kid4 ) = family_with_child($db);
book_child( $db, $occ[0], session_offer( $db, $occ[0] ), $pay4->id, $kid4->id );
# One child in line for the first occurrence.
$db->update( 'resources', { waitlist => { -json => { kind => 'queue', offer_hold_hours => 24 } } }, { id => $occ[0]->id } );
my ( $pay5, $kid5 ) = family_with_child($db);
Registry::DAO::WaitlistEntry->join( $db, { resource_id => $occ[0]->id, family_member_id => $kid5->id, payer_user_id => $pay5->id } );
# An offer buying only the current session, another program's resource.
Registry::DAO::Offer->create( $db, { name => 'Elsewhere Offer' } )->draft( $db, offer_terms( $current->id, price_cents => 4400 ) )->publish($db);
# Auckland classes near its midnight: one at 23:50 on its date today, one at 00:10 on its tomorrow.
my $akl = Test::Registry::Fixtures::create_location( $db, { name => 'Auckland room', slug => 'auckland-room', time_zone => 'Pacific/Auckland' } );
for my $c ( [ 'Auckland Today', 0, '23:50' ], [ 'Auckland Tomorrow', 1, '00:10' ] ) {
    my $proj = Test::Registry::Fixtures::create_project( $db, { name => $c->[0], slug => lc( $c->[0] =~ s/ /-/gr ) } );
    my $ev = $db->insert( 'events', { project_id => $proj->id, teacher_id => $teacher->id, location_id => $akl->id, duration => 30, capacity => 3, status => 'published',
        time => \[ q{(((now() AT TIME ZONE 'Pacific/Auckland')::date + ?::int + ?::time) AT TIME ZONE 'Pacific/Auckland')}, $c->[1], $c->[2] ] }, { returning => 'id' } )->hash->{id};
    Registry::DAO::Resource->for_occurrence( $db, $ev );
}

my $m = Test::Registry::Mojo->new('Registry');
$m->ua->max_redirects(0);
my $buf = '';
open my $fh, '>', \$buf or die $!;
$m->app->log->handle($fh)->level('info');
sub connect_as ($user) { connected_client( Test::Registry::Mojo->new('Registry'), $h, $user )->{access_token} }
my $admin_at   = connect_as( $p->{admin} );
my $staff_at   = connect_as( $p->{staff} );
my $finance_at = connect_as( $p->{finance_staff} );
sub tool ( $name, $at, $args = {} ) { mcp( $m, $h, $at, 'tools/call', { name => $name, arguments => $args } ) }
sub programs ( $at, $args = {} ) { tool( 'list_programs', $at, $args )->{result} }
sub named ( $list, $name ) { ( grep { $_->{program_name} eq $name } @$list )[0] }
sub names ( $r ) { [ map { $_->{program_name} } $r->{structuredContent}{programs}->@* ] }

subtest 'staff with finances get program_overview\'s programs and revenue' => sub {
    for my $range (qw( current upcoming all )) {
        my $r = programs( $admin_at, { range => $range } );
        ok !$r->{isError}, "$range answered" or diag explain $r;
        is_deeply $r->{structuredContent}{programs}, Mojo::JSON::decode_json( Mojo::JSON::encode_json( Registry::DAO::AdminDashboard->program_overview( $db, $range, finances => 1 ) ) ),
            "$range is the overview's programs, revenue and all";
    }
    my $default = programs($admin_at);
    my @default = sort map { $_->{program_name} } $default->{structuredContent}{programs}->@*;
    my @upcoming = sort map { $_->{program_name} } programs( $admin_at, { range => 'upcoming' } )->{structuredContent}{programs}->@*;
    is_deeply \@default, \@upcoming, 'the default range is upcoming';
    my $mine = ( grep { $_->{sessions}->@* && $_->{sessions}[0]{id} eq $upcoming->id } $default->{structuredContent}{programs}->@* )[0];
    is_deeply [ @$mine{qw( active_enrollments waitlist_count total_capacity )} ], [ 2, 1, 2 ], 'filled seats and children waiting';
    is_deeply [ $mine->{revenue}->@* ], [ { currency => 'USD', cents => 30000 } ], 'and the revenue where money is seen';
};

subtest 'the ranges tell current, upcoming and all apart' => sub {
    my %has = map { my $r = $_; ( $r => { map { $_ => 1 } names( programs( $admin_at, { range => $r } ) )->@* } ) } qw( current upcoming all );
    my ( $up, $cur, $pst ) = map { $db->query( q{SELECT p.name FROM events ev JOIN projects p ON p.id = ev.project_id WHERE ev.session_resource_id = ? LIMIT 1}, $_->id )->hash->{name} } $upcoming, $current, $past;
    ok $has{upcoming}{$up} && !$has{upcoming}{$cur} && !$has{upcoming}{$pst}, 'upcoming is the session not yet begun';
    ok $has{current}{$cur} && !$has{current}{$up} && !$has{current}{$pst}, 'current is the session running today';
    ok $has{all}{$up} && $has{all}{$cur} && $has{all}{$pst}, 'all is every program';
};

subtest 'an invalid range is refused by the schema' => sub {
    for my $range ( 'soon', 5 ) {
        is tool( 'list_programs', $admin_at, { range => $range } )->{error}{message}, 'Invalid arguments', "'$range' is invalid";
    }
};

subtest 'in-studio classes are listed with their occurrences\' capacity and fill' => sub {
    for my $range (qw( upcoming all )) {
        my $c = named( programs( $admin_at, { range => $range } )->{structuredContent}{classes}, 'Probe Class' );
        ok $c, "$range lists the class" or next;
        is_deeply [ @$c{qw( occurrence_count total_capacity filled waitlist_count earliest_start latest_start program_status )} ],
            [ 2, 10, 1, 1, day(3), day(5), $klass->status // 'draft' ], "$range: its two occurrences, seats and dates";
    }
    ok !named( programs( $admin_at, { range => 'current' } )->{structuredContent}{classes}, 'Probe Class' ), 'no occurrence today, so not current';
    is_deeply programs($admin_at)->{structuredContent}{classes}, Mojo::JSON::decode_json( Mojo::JSON::encode_json( Registry::DAO::AdminDashboard->class_overview( $db, 'upcoming' ) ) ),
        'the default is the DAO\'s upcoming';
};

subtest 'a class is current or upcoming by its own zone\'s date' => sub {
    my $akl_today = $db->query( q{SELECT (now() AT TIME ZONE 'Pacific/Auckland')::date::text} )->array->[0];
    my %in = map { my $r = $_; ( $r => { map { $_->{program_name} => $_ } programs( $admin_at, { range => $r } )->{structuredContent}{classes}->@* } ) } qw( current upcoming all );
    ok $in{current}{'Auckland Today'} && !$in{current}{'Auckland Tomorrow'}, 'current is the class on Auckland\'s date today';
    ok $in{upcoming}{'Auckland Tomorrow'} && !$in{upcoming}{'Auckland Today'}, 'upcoming is the one on Auckland\'s tomorrow';
    ok $in{all}{'Auckland Today'} && $in{all}{'Auckland Tomorrow'}, 'all has both';
    is $in{current}{'Auckland Today'}{earliest_start}, $akl_today, 'dated in Auckland';
};

subtest 'plain staff get no revenue fields' => sub {
    my $r = programs($staff_at, { range => 'all' });
    ok !$r->{isError}, 'answered' or diag explain $r;
    ok $r->{structuredContent}{programs}->@*, 'with programs';
    unlike Mojo::JSON::encode_json($r), qr/revenue|cents/i, 'no revenue anywhere for plain staff';
    my $f = programs($finance_at, { range => 'all' });
    like Mojo::JSON::encode_json($f), qr/"revenue":\[\{"cents":30000,"currency":"USD"\}\]|"revenue":\[\{"currency":"USD","cents":30000\}\]/, 'staff with finances see it';
};

subtest 'get_program returns sessions, days, capacity, filled seats, waitlist and published offers' => sub {
    my $id = $db->query( q{SELECT project_id FROM events WHERE session_resource_id = ? LIMIT 1}, $upcoming->id )->hash->{project_id};
    my $r  = tool( 'get_program', $admin_at, { program_id => $id } )->{result};
    ok !$r->{isError}, 'answered' or diag explain $r;
    my $d = $r->{structuredContent} or BAIL_OUT('get_program gave no data');
    my ($s) = $d->{sessions}->@*;
    is_deeply [ @$s{qw( resource_id name first_day last_day days capacity filled waitlist )} ],
        [ $upcoming->id, 'Upcoming Probe', day(10), day(11), [ day(10), day(11) ], 2, 2, 1 ], 'the session, its days, seats, filled seats and waitlist';
    is_deeply $d->{occurrences}, [], 'no occurrences';
    is_deeply [ map { $_->{name} } $d->{offers}->@* ], [ 'Revised Offer', Registry::DAO::Offer->find( $db, { id => $version->offer_id } )->name ], 'its two offers';
    my %v = map { ( $_->{offer_version_id} => $_ ) } map { $_->{versions}->@* } $d->{offers}->@*;
    is_deeply [ sort keys %v ], [ sort $two_v2->id, $version->id ], 'only the published, unsuperseded versions';
    is_deeply [ @{ $v{ $two_v2->id } }{qw( version currency price_cents conditions )} ], [ 2, 'USD', 22200, ['family_holds_entitlement'] ], 'with price and conditions';
    my $plain = tool( 'get_program', $staff_at, { program_id => $id } )->{result};
    ok !( grep { $_->{name} eq 'Elsewhere Offer' } $d->{offers}->@* ), 'an offer buying only another program\'s session is not listed';
    my ($po) = grep { $_->{name} eq 'Revised Offer' } $plain->{structuredContent}{offers}->@*;
    is_deeply [ @{ $po->{versions}[0] }{qw( offer_version_id version conditions )} ], [ $two_v2->id, 2, ['family_holds_entitlement'] ], 'plain staff still see the offers and their conditions';
    unlike Mojo::JSON::encode_json($plain), qr/price|cents|potential|revenue|currency/i, 'plain staff see no money field in get_program';
    like Mojo::JSON::encode_json( tool( 'get_program', $finance_at, { program_id => $id } )->{result} ), qr/"price_cents":22200/, 'staff with finances see price_cents';
    my $cid = $klass->id;
    my $c   = tool( 'get_program', $staff_at, { program_id => $cid } )->{result}{structuredContent};
    is_deeply [ map { [ @$_{qw( local_start time_zone capacity filled waitlist )} ] } $c->{occurrences}->@* ],
        [ [ day(3) . 'T15:00', 'America/New_York', 4, 1, 1 ], [ day(5) . 'T15:00', 'America/New_York', 6, 0, 0 ] ], 'the occurrences';
    is_deeply $c->{sessions}, [], 'and no sessions';
};

subtest 'get_program with another tenant\'s program id finds nothing' => sub {
    my $theirs = Test::Registry::Fixtures::create_project( $dao->connect_schema('progq')->db, { name => 'Their Class', slug => 'their-class' } );
    my $before = $buf;
    $buf = '';
    for my $id ( $theirs->id, '00000000-0000-4000-8000-000000000000' ) {
        my $r = tool( 'get_program', $admin_at, { program_id => $id } )->{result};
        ok $r->{isError}, 'an error result';
        is $r->{content}[0]{text}, 'No program with that id in this studio.', 'with the one sentence';
        ok !$r->{structuredContent}, 'and no data';
        unlike $buf, qr/\Q$id\E/, 'the id is not logged';
    }
    like $buf, qr/tool=get_program .*outcome=refused/, 'logged as refused';
};

subtest 'get_program with a non-uuid is refused by the schema' => sub {
    for my $id ( 'not-a-uuid', 5, '' ) {
        is tool( 'get_program', $admin_at, { program_id => $id } )->{error}{message}, 'Invalid arguments', "'$id' is invalid";
    }
    is tool( 'get_program', $admin_at, {} )->{error}{message}, 'Invalid arguments', 'and so is no id';
};

done_testing;
