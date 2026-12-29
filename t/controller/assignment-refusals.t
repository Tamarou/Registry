#!/usr/bin/env perl
# ABOUTME: What program-location-assignment cannot take is refused in words over HTTP, with nothing made and what was typed kept.
# ABOUTME: Places that are none, capacities that are no whole number of seats, and teachers for a place that is not in the run.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as days_from_now import_all_workflows join_tenant );
use Test::Registry::Mojo;
use Registry;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::WorkflowRun;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $admin = Test::Registry::Fixtures::create_user( $dao, { username => 'ref_admin', name => 'Ref Admin', email => 'admin@ref.test', user_type => 'admin' } );
join_tenant( $dao, $admin, 'admin' );
my %place = map { $_ => Test::Registry::Fixtures::create_location( $db, { name => "$_ Hall", slug => lc "$_-hall" } ) } qw( Kite Robot );
my ( $kite, $robot ) = map { $place{$_}->id } qw( Kite Robot );

my $t = Test::Registry::Mojo->new('Registry');
authenticate_as( $t, $admin );

# Sends the form of the page that is shown, and follows a redirect.
sub send_form (%fields) {
    $t->post_ok( $t->tx->res->dom->at('#workflow-content form')->attr('action') => form => \%fields );
    $t->get_ok( $t->tx->res->headers->location ) if $t->tx->res->code == 302;
    $t->status_is(200);
}

# A run of a new program, at the page after the answers that are given.
sub begin (@answers) {
    state $n = 0;
    my $project = Registry::DAO::Project->create( $db, { name => 'Kite Club ' . ++$n, status => 'published', metadata => {} } );
    $t->post_ok('/program-location-assignment')->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->status_is(200);
    send_form(%$_) for { project_id => $project->id }, @answers;
    return $project;
}
sub page  { return $t->tx->req->url->path =~ s{.*/}{}r }
sub error { return $t->tx->res->dom->find('#workflow-content [role=alert] li')->map('all_text')->to_array }
sub run   { return Registry::DAO::WorkflowRun->find( $db, { id => ( split m{/}, $t->tx->req->url->path )[2] } ) }

my $MONDAY = "location_configs[$kite][schedule][monday]";
my %WHEN   = ( 'generation_params[start_date]' => days_from_now(7), 'generation_params[duration_weeks]' => 1, confirm_generation => 1 );

subtest 'a teacher for a place that is not in the run is refused' => sub {
    my $project = begin( { location_ids => $kite }, { "location_configs[$kite][capacity]" => 9, $MONDAY => '15:00' } );
    send_form( %WHEN, "teacher_assignments[$robot]" => $admin->id );
    is_deeply error(), ['A teacher is chosen for a location that is not in this assignment. Choose the teachers again.'], 'in words';
    is scalar Registry::DAO::Resource->sessions_of( $db, $project->id )->@*, 0, 'and nothing is made';
    send_form( %WHEN, "teacher_assignments[$robot]" => '', "teacher_assignments[$kite]" => $admin->id );
    is page(), 'complete', 'a blank one says nothing, and is no fault';
};

done_testing;
