#!/usr/bin/env perl
# ABOUTME: Each step of program-location-assignment shows the run it is given, also when a newer run is open or it refuses a form.
# ABOUTME: Its last step gives a session only to staff and admins of the tenant, and without a choice to who is acting.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now import_all_workflows join_tenant );
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
import_all_workflows($dao);

my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'program-location-assignment' } );
my %step     = map { $_ => $workflow->get_step( $db, { slug => $_ } ) } qw( choose-locations configure-location generate-events );

# Everyone but the operator is a member of the tenant.
my %person = map {
    my ( $name, $type ) = @$_;
    my $user = Test::Registry::Fixtures::create_user( $dao, { username => "own_$name", name => "Own \u$name", email => "$name\@own.test", user_type => $type } );
    join_tenant( $dao, $user, $type ) unless $name eq 'operator';
    ( $name => $user );
} [ admin => 'admin' ], [ staff => 'staff' ], [ parent => 'parent' ], [ operator => 'admin' ];

# A run of $who that has a program and a location of these names, and got as far as the last form.
sub run_with ( $program, $place, $who = $person{admin} ) {
    my $project  = Registry::DAO::Project->create( $db, { name => $program, status => 'published', metadata => {} } );
    my $location = Test::Registry::Fixtures::create_location( $db, { name => $place, slug => lc $place =~ s/\W+/-/gr } );
    my $run      = $workflow->new_run($db);
    my %place    = ( id => $location->id, name => $place );
    $run->update_data( $db, {
        project_id => $project->id, project_name => $program, user => { id => $who->id, role => 'admin' },
        selected_locations   => [ \%place ],
        configured_locations => [ { %place, capacity => 8, schedule => { monday => '10:00' } } ],
    } );
    return { run => $run, project => $project, location => $location };
}

subtest 'each step shows the run it is given' => sub {
    my $older = run_with( 'Kite Club',  'Kite Hall' );
    my $newer = run_with( 'Robot Club', 'Robot Hall' );
    is $workflow->latest_run($db)->id, $newer->{run}->id, 'the other run is the newest';

    # What each page has of the run's places, and a form that its step refuses.
    my %has = ( 'configure-location' => 'selected_locations', 'generate-events' => 'configured_locations' );
    my %bad = (
        'choose-locations'   => { location_ids => '00000000-0000-0000-0000-000000000000' },
        'configure-location' => { 'location_configs[' . $older->{location}->id . '][capacity]' => 0 },
        'generate-events'    => { confirm_generation => 1, 'generation_params[start_date]' => 'soon', 'generation_params[duration_weeks]' => 2 },
    );
    for my $slug ( sort keys %step ) {
        my $refused = $step{$slug}->process( $db, $bad{$slug}, $older->{run} );
        ok scalar $refused->{errors}->@*, "$slug refuses the form";
        my %given = (
            shown   => $step{$slug}->prepare_template_data( $db, $older->{run} )->{step_data},
            unsent  => $step{$slug}->process( $db, {}, $older->{run} )->{data},
            refused => $refused->{data},
        );
        for my $how ( sort keys %given ) {
            is $given{$how}{project_name}, 'Kite Club', "$slug, $how: the program of its run";
            is_deeply [ map { $_->{name} } $given{$how}{ $has{$slug} }->@* ], ['Kite Hall'], "$slug, $how: and its place" if $has{$slug};
        }
    }
};

subtest 'only staff and admins can be given a session' => sub {
    my $n    = 0;
    my $made = sub { [ map { $db->query("SELECT count(*) FROM $_")->array->[0] } qw( resources events ) ] };
    my $send = sub ( $assigned, $who = $person{admin} ) {
        $n++;
        my $about = run_with( "Taught $n", "Room $n", $who );
        my $where = $about->{location}->id;
        my $result = $step{'generate-events'}->process( $db, {
            confirm_generation => 1, 'generation_params[start_date]' => days_from_now(7), 'generation_params[duration_weeks]' => 1,
            $assigned->($where),
        }, $about->{run} );
        return ( $result, $about->{project} );
    };

    my $sentence = 'Choose a teacher from your staff and administrators';
    my $as       = sub ($id) { sub ($where) { ( "teacher_assignments[$where]" => $id ) } };
    my %refused  = (
        'a parent'                 => $as->( $person{parent}->id ),
        'nobody'                   => $as->('00000000-0000-0000-0000-000000000000'),
        'what is no id'            => $as->('the tall one'),
        'a zero'                   => $as->('0'),
        'two for one place'        => $as->( [ map { $person{$_}->id } qw( staff admin ) ] ),
        'a name inside the choice' => sub ($where) { ( "teacher_assignments[$where][id]" => $person{staff}->id ) },
        'a choice for no place'    => sub ($where) { ( teacher_assignments => $person{staff}->id ) },
        'a choice for a number'    => sub ($where) { ( 'teacher_assignments[0]' => $person{staff}->id ) },
    );
    for my $what ( sort keys %refused ) {
        my $before = $made->();
        my ($result) = $send->( $refused{$what} );
        is_deeply $result->{errors}, [$sentence], "$what is refused";
        is $result->{next_step}, $step{'generate-events'}->id, "$what: and the form is shown again";
        is_deeply $made->(), $before, "$what: no session or event is made";
    }

    my %teaches = (
        'a staff member'               => [ $as->( $person{staff}->id ), $person{staff} ],
        'an admin'                     => [ $as->( $person{admin}->id ), $person{admin} ],
        'no choice'                    => [ $as->(''), $person{admin} ],
        'no field at all'              => [ sub ($where) { () }, $person{admin} ],
        'no choice, and no member'     => [ $as->(''), $person{operator}, $person{operator} ],
    );
    for my $what ( sort keys %teaches ) {
        my ( $assigned, $teacher, @who ) = $teaches{$what}->@*;
        my ( $result, $project ) = $send->( $assigned, @who );
        is $result->{next_step}, 'complete', "$what works" or diag explain $result->{errors};
        is_deeply $db->query( 'SELECT DISTINCT teacher_id FROM events WHERE project_id = ?', $project->id )->arrays->flatten->to_array,
            [ $teacher->id ], "$what: " . $teacher->name . ' teaches';
    }
};

done_testing;
