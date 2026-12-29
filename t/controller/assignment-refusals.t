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

subtest 'a place that is none is refused' => sub {
    begin();
    for my $bad ( 'junk', '00000000-0000-0000-0000-000000000000', "$kite\n", '<b>x</b>', [ $kite, 'junk' ] ) {
        send_form( location_ids => $bad );
        is_deeply error(), ['Choose only from the locations listed here'], 'in words';
        is page(), 'choose-locations', 'on the same page';
        ok !run()->data->{selected_locations}, 'and nothing is saved';
    }
    for my $none ( {}, { location_ids => '' } ) {
        send_form(%$none);
        is_deeply error(), ['Choose at least one location.'], 'nothing chosen is refused in words';
        is page(), 'choose-locations', 'on the same page';
    }
    send_form( location_ids => $kite );
    is page(), 'configure-location', 'one of the list is taken';
};

subtest 'a program that is none is refused' => sub {
    $t->post_ok('/program-location-assignment')->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->status_is(200);
    is_deeply error(), [], 'the page begins without an error';
    for my $bad ( 'junk', '', '00000000-0000-0000-0000-000000000000', $kite, [ 'junk', 'junk' ] ) {
        send_form( project_id => $bad );
        is_deeply error(), ['Choose one of the programs listed here'], 'in words';
        is page(), 'select-program', 'on the same page';
        ok !run()->data->{project_id}, 'and nothing is saved';
    }
};

subtest 'a capacity is a whole number of seats' => sub {
    my $field = "location_configs[$kite][capacity]";
    my $other = "location_configs[$robot][capacity]";
    my $wrong = sub ( $name, $typed = '' ) {
        return "Capacity can be at most 999999999 for location: $name" if $typed =~ /\A[1-9][0-9]{9,}\z/;
        return "Capacity must be a whole number, at least 1, for location: $name";
    };
    begin( { location_ids => [ $kite, $robot ] } );

    for my $bad ( '12abc', '0.5', '1e3', '-3', '0', '007', '', '1000000000', '99999999999999', 'abc', "\x{663}" ) {
        send_form( $field => $bad, $MONDAY => '15:00', "location_configs[$kite][notes]" => 'Bring <kites>', $other => 7 );
        is_deeply error(), [ $wrong->( 'Kite Hall', $bad ) ], "'" . ( $bad =~ s/([^ -~])/sprintf '\\x{%x}', ord $1/ger ) . "' is refused in words";
        is page(), 'configure-location', 'on the same page';
        my $shown = $t->tx->res->dom;
        is $shown->at(qq{[name="$field"]})->attr('value'), $bad, 'which has it as it was typed';
        is $shown->at(qq{[name="$other"]})->attr('value'), 7, 'and the other one';
        is $shown->at(qq{[name="location_configs[$kite][notes]"]})->text, 'Bring <kites>', 'and the notes';
    }
    ok !run()->data->{configured_locations}, 'nothing is saved';

    my @both = map { $wrong->($_) } 'Kite Hall', 'Robot Hall';
    for my $odd ( { "location_configs[$kite]" => 'x', "location_configs[$robot]" => 'y' }, { location_configs => 'x' }, { 'location_configs[0]' => 'x' },
        { "${field}[x]" => 5, $other => [ 5, 6 ] } ) {
        send_form(%$odd);
        is_deeply error(), \@both, join( ', ', sort keys %$odd ) =~ s/[0-9a-f-]{36}/id/gr . ' is refused for each location';
    }

    my $input = $t->tx->res->dom->at(qq{[name="$field"]});
    is $input->attr('min') . ' to ' . $input->attr('max'), '1 to 999999999', 'the form has the same limits';
    send_form( $field => 500, $MONDAY => '15:00', $other => 999_999_999 );
    is page(), 'generate-events', 'more than 100 seats, and the most there can be, are taken';
    is_deeply [ map { $_->{capacity} } run()->data->{configured_locations}->@* ], [ 500, 999_999_999 ], 'as they were typed';
};

subtest 'a schedule that was chosen is kept too' => sub {
    begin( { location_ids => $kite } );
    my $run = run();
    $run->update_data( $db, { program_type_config => { standard_times => { mornings => '09:00' } } } );
    send_form( "location_configs[$kite][capacity]" => 'x', "location_configs[$kite][schedule]" => 'mornings' );
    is_deeply $t->tx->res->dom->find('input[type=radio][checked]')->map( attr => 'value' )->to_array, ['mornings'], 'its choice is the one that is ticked';
};

done_testing;
