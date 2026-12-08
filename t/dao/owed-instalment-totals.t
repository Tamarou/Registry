#!/usr/bin/env perl
# ABOUTME: owed_instalment_totals totals what families still owe by program, due month and currency, with no names.
# ABOUTME: It covers the same rows as outstanding_instalments and defines past due the same way.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use List::Util qw( sum0 );
use Test::Registry::DB;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking instalment_row );
use Registry::DAO::AdminDashboard;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;

# booking($tz, $currency): a paid booking in a fresh session (so a fresh program) in that zone.
sub booking ( $tz = 'America/Chicago', $cur = undef ) {
    my $s = make_session( $db, time_zone => $tz );
    my ( $p, $c ) = family_with_child($db);
    my ($e) = paid_booking( $db, $s, session_offer( $db, $s ), $p, $c, 10000, ends_at => '2099-01-01T00:00:00Z', ( $cur ? ( currency => $cur ) : () ) );
    return ( $e, $p, $s );
}
sub owed () { Registry::DAO::AdminDashboard->owed_instalment_totals($db) }

my ( $e1, $p1, $s1 ) = booking();
# A zone whose local date differs from the UTC date now: UTC+14 from 10:00 UTC, else UTC-12.
my $far = ( gmtime )[2] >= 10 ? 'Pacific/Kiritimati' : 'Etc/GMT+12';
my ( $e2, $p2, $s2 ) = booking($far);
my ( $e3, $p3, $s3 ) = booking( 'America/Chicago', 'eur' );
my ( $e4, $p4 )      = booking();
$db->delete( 'entitlement_units', { entitlement_id => $e4->id } );    # a booking with no event

subtest 'pending and failed instalments are owed; completed and cancelled are not' => sub {
    is_deeply owed(), [], 'nothing owed yet';
    # A second booking in the same session, whose instalments are paid or cancelled.
    my ( $pb, $cb ) = family_with_child($db);
    my ($eb) = paid_booking( $db, $s1, session_offer( $db, $s1 ), $pb, $cb, 10000, ends_at => '2099-01-01T00:00:00Z' );
    instalment_row( $db, $eb, $pb, 1, 'completed', due => '2098-01-05', cents => 111 );
    instalment_row( $db, $eb, $pb, 2, 'cancelled', due => '2098-01-05', cents => 222 );
    instalment_row( $db, $e1, $p1, 1, 'pending',   due => '2098-01-20', cents => 3000 );
    instalment_row( $db, $e1, $p1, 2, 'failed',    due => '2098-01-25', cents => 500 );
    my ($row) = owed()->@*;
    is $row->{cents}, 3500, 'only the pending and the failed';
    is $row->{count}, 2, 'two of them';
    is $row->{due_month}, '2098-01', 'in their due month';
    is $row->{currency}, 'USD', 'in USD';
    my $prog = $db->select( 'projects', 'name', { id => $row->{program_id} } )->hash->{name};
    is $row->{program_name}, $prog, 'under the program of the booking\'s first event';
};

subtest 'past due is failed or due before today at the booking\'s location' => sub {
    my ($row) = owed()->@*;
    is $row->{past_due_cents}, 500, 'the failed one, though due in the future';
    is $row->{past_due_count}, 1, 'one';
    instalment_row( $db, $e1, $p1, 3, 'pending', due => '2020-01-05', cents => 40 );
    ( $row ) = grep { $_->{due_month} eq '2020-01' } owed()->@*;
    is_deeply [ @$row{qw( cents count past_due_cents past_due_count )} ], [ 40, 1, 40, 1 ], 'a pending one due in the past is past due';
    # Due today in its own zone is not past due; the zone's date differs from UTC's, so a UTC test would say otherwise.
    my $today_far = $db->query( q{SELECT (now() AT TIME ZONE ?)::date::text}, $far )->array->[0];
    my $yest_far  = $db->query( q{SELECT ((now() AT TIME ZONE ?)::date - 1)::text}, $far )->array->[0];
    isnt $today_far, $db->query(q{SELECT (now() AT TIME ZONE 'UTC')::date::text})->array->[0], 'the far zone\'s date is not UTC\'s';
    instalment_row( $db, $e2, $p2, 1, 'pending', due => $today_far, cents => 7 );
    my ($today_row) = grep { $_->{due_month} eq substr( $today_far, 0, 7 ) && $_->{program_name} ne ( $row->{program_name} ) && $_->{cents} == 7 } owed()->@*;
    is $today_row->{past_due_count}, 0, 'due today in its own zone is not yet past due';
    instalment_row( $db, $e2, $p2, 2, 'pending', due => $yest_far, cents => 9 );
    my $past = sum0 map { $_->{past_due_cents} } grep { $_->{program_name} eq $today_row->{program_name} } owed()->@*;
    is $past, 9, 'due yesterday there is past due';
};

subtest 'several programs, currencies and an unscheduled booking are kept apart' => sub {
    my $euro = instalment_row( $db, $e3, $p3, 1, 'pending', due => '2098-01-10', cents => 800 );
    $db->update( 'payments', { currency => 'eur' }, { id => $euro->id } );
    instalment_row( $db, $e4, $p4, 1, 'pending', due => '2098-01-10', cents => 600 );
    my @rows = owed()->@*;
    my ($eur) = grep { $_->{currency} eq 'EUR' } @rows;
    is $eur->{cents}, 800, 'euros are their own row';
    my ($un) = grep { !defined $_->{program_id} } @rows;
    is $un->{program_name}, 'Unscheduled', 'a booking with no event is Unscheduled';
    is $un->{cents}, 600, 'with its money';
    is scalar( uniq_programs(@rows) ), 4, 'four programs: three real and Unscheduled';
};
sub uniq_programs (@rows) { my %s = map { ( $_->{program_name} => 1 ) } @rows; keys %s }

subtest 'totals agree with the rows outstanding_instalments lists' => sub {
    my $listed = Registry::DAO::AdminDashboard->outstanding_instalments( $db, limit => 1e6 );
    is sum0( map { $_->{cents} } owed()->@* ), sum0( map { $_->{amount_cents} } @$listed ), 'the same money';
    is sum0( map { $_->{count} } owed()->@* ), scalar @$listed, 'the same count';
    is sum0( map { $_->{past_due_count} } owed()->@* ), scalar( grep { $_->{past_due} } @$listed ), 'the same past due count';
    is sum0( map { $_->{past_due_cents} } owed()->@* ), sum0( map { $_->{amount_cents} } grep { $_->{past_due} } @$listed ), 'and past due money';
};

subtest 'no payer or child names are selected' => sub {
    ok !grep( { /name|email/ && !/\Aprogram_name\z/ } map { keys %$_ } owed()->@* ), 'only program_name';
    my $dump = join ' ', map { grep { defined } values %$_ } owed()->@*;
    unlike $dump, qr/Dash (?:Parent|Child)|\@test\.example/, 'and no payer or child text anywhere';
};

done_testing;
