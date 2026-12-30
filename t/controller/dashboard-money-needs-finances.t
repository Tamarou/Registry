#!/usr/bin/env perl
# ABOUTME: Tests that the dashboard's money (monthly revenue, program and session revenue, export payments, owed instalments) reaches only admins and finance staff.
# ABOUTME: Money must be absent from the response, so every money-bearing path is asked as each of the four kinds of member.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as );
use Test::Registry::Connector qw( connector_tenant );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking instalment_row );
use Registry::DAO qw(Workflow);
use Registry::DAO::Tenant;
use Test::Registry::OperatorRight qw( grant_in_schema );
use Mojo::Home;
use YAML::XS qw(Load);

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $slug    = 'dashmoney';
$ENV{DB_URL} = $test_db->uri;
my $p    = connector_tenant( $dao, $slug );
my $host = { Host => "$slug.localhost" };
my $tdao = $dao->connect_schema($slug);
my $tdb  = $tdao->db;

# The platform's dashboard workflow, which the studio runs.
my $file = Mojo::Home->new->child('workflows/admin-dashboard.yml');
Workflow->from_yaml( $dao, $file->slurp );
grant_in_schema( $dao, 'registry', $p->{tenant}->id, 'run:admin-dashboard' );

my ( $payer, $child ) = family_with_child( $tdb, parent_name => 'Dana Owing', child_name => 'Owing Child' );
my $session = make_session($tdb);
my $version = session_offer( $tdb, $session );
my ($booking) = paid_booking( $tdb, $session, $version, $payer, $child, 12345, plan => 'pay' );
instalment_row( $tdb, $booking, $payer, 2, 'pending', cents => 4500, due => '2026-08-01' );

sub as ($user) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user );
    return $t;
}

# Each path and the pattern that is money on it.
my $overview = '/admin/dashboard/program_overview?range=all';

# The step's own reload: the section HTMX asks of the run its page started.
sub reload ( $t, $section = 'program_overview' ) {
    $t->get_ok( '/admin-dashboard' => $host )->status_is(200);
    my ($workflow) = $tdao->find( Workflow => { slug => 'admin-dashboard' } );
    my $run  = $workflow->latest_run( $tdb );
    my $step = $run->latest_step( $tdb ) || $workflow->first_step( $tdb );
    return "/admin-dashboard/${\$run->id}/${\$step->slug}?section=$section&range=all";
}

subtest 'plain staff see no revenue card and no revenue figure' => sub {
    as( $p->{staff} )->get_ok( '/admin-dashboard' => $host )->status_is(200)
      ->element_exists_not('#monthly-revenue')->content_unlike(qr/USD \d/);
};

subtest 'staff with finances and admins see this month\'s revenue' => sub {
    for my $who (qw( finance_staff admin )) {
        as( $p->{$who} )->get_ok( '/admin-dashboard' => $host )->status_is(200)
          ->element_exists('#monthly-revenue')->text_like( '#monthly-revenue .stat-value', qr/USD 123\.45/, $who );
    }
};

subtest 'plain staff see no program or session revenue in the program overview' => sub {
    my $t = as( $p->{staff} );
    for my $path ( $overview, reload($t) ) {
        $t->get_ok( $path => { %$host, 'HX-Request' => 'true' } )->status_is(200)->content_like( qr/Sessions:/, "$path lists the program" )
          ->element_exists_not('.session-revenue')->content_unlike(qr/Revenue:/)->content_unlike(qr/USD \d/);
    }
};

subtest 'an unknown section answers 404 with no money for plain staff' => sub {
    my $t = as( $p->{staff} );
    $t->get_ok( reload( $t, 'no_such_section' ) => { %$host, 'HX-Request' => 'true' } )->status_is(404)
      ->element_exists_not('#monthly-revenue')->content_unlike(qr/USD \d|Revenue:/);
};

subtest 'staff with finances see program and session revenue' => sub {
    for my $who (qw( finance_staff admin )) {
        my $t = as( $p->{$who} );
        for my $path ( $overview, reload($t) ) {
            $t->get_ok( $path => { %$host, 'HX-Request' => 'true' } )->status_is(200)->text_like( '.session-revenue', qr/USD 123\.45/ )
              ->content_like(qr/Revenue:/);
        }
    }
};

subtest 'the enrolment export has no paid_cents for plain staff' => sub {
    my $t = as( $p->{staff} );
    $t->get_ok( '/admin/dashboard/export?type=enrollments&format=json' => $host )->status_is(200);
    ok scalar $t->tx->res->json->@*, 'there are rows';
    ok !( grep { exists $_->{paid_cents} } $t->tx->res->json->@* ), 'none carries paid_cents';
    $t->get_ok( '/admin/dashboard/export?type=enrollments&format=csv' => $host )->status_is(200)
      ->content_unlike(qr/paid_cents/)->content_unlike(qr/\b12345\b/);
};

subtest 'staff with finances and admins get paid_cents in the export' => sub {
    for my $who (qw( finance_staff admin )) {
        my $t = as( $p->{$who} );
        $t->get_ok( '/admin/dashboard/export?type=enrollments&format=json' => $host )->status_is(200);
        is_deeply [ map { $_->{paid_cents} } $t->tx->res->json->@* ], [12345], $who;
        $t->get_ok( '/admin/dashboard/export?type=enrollments&format=csv' => $host )->content_like(qr/paid_cents/);
    }
};

subtest 'plain staff are refused the outstanding instalments panel' => sub {
    as( $p->{staff} )->get_ok( '/admin/dashboard/outstanding_instalments' => $host )->status_is(403)
      ->content_unlike(qr/45\.00/);
};

subtest 'staff with finances see the outstanding instalments panel' => sub {
    for my $who (qw( finance_staff admin )) {
        as( $p->{$who} )->get_ok( '/admin/dashboard/outstanding_instalments' => $host )->status_is(200)
          ->content_like(qr/45\.00 outstanding/);
    }
};

subtest 'a parent reaches none of it' => sub {
    my $t = as( $p->{parent} );
    for my $path ( '/admin-dashboard', $overview, reload( as( $p->{admin} ) ), '/admin/dashboard/export?type=enrollments&format=json',
        '/admin/dashboard/outstanding_instalments' )
    {
        $t->get_ok( $path => { %$host, 'HX-Request' => 'true' } );
        ok scalar( grep { $_ == $t->tx->res->code } 302, 403 ), "$path refused with 302 or 403";
        $t->content_unlike(qr/USD \d|paid_cents|45\.00/);
    }
};

subtest 'revoking finances hides both on the next request' => sub {
    $p->{finance_staff}->set_finances( $tdb, 0, $p->{admin} );
    my $t = as( $p->{finance_staff} );
    $t->get_ok( '/admin-dashboard' => $host )->status_is(200)->element_exists_not('#monthly-revenue');
    for my $path ( $overview, reload($t) ) {
        $t->get_ok( $path => { %$host, 'HX-Request' => 'true' } )->status_is(200)->content_like( qr/Sessions:/, 'the program is listed' )
          ->element_exists_not('.session-revenue')->content_unlike(qr/Revenue:/);
    }
    $t->get_ok( '/admin/dashboard/outstanding_instalments' => $host )->status_is(403);
    $t->get_ok( '/admin/dashboard/export?type=enrollments&format=json' => $host )->status_is(200);
    ok scalar $t->tx->res->json->@*, 'there are rows';
    ok !( grep { exists $_->{paid_cents} } $t->tx->res->json->@* ), 'and the export column';
};

done_testing;
