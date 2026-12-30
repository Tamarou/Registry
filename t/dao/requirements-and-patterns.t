#!/usr/bin/env perl
# ABOUTME: The requirements step of program-creation refuses in words what is no number and no time, which only an app can send.
# ABOUTME: What a browser sends for each of its fields is taken, with the defaults for what is left blank.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
import_all_workflows( $test_db->db );
my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'program-creation' } );
my $step     = $workflow->get_step( $db, { slug => 'requirements-and-patterns' } );
my $run      = $workflow->new_run( $db, { started_by => 'staff' } );
my %good     = ( min_age => '5', max_age => '12', duration_weeks => '8', sessions_per_week => '2', session_duration_minutes => '90', default_start_time => '09:30' );

sub answer (%more) { return $step->process( $db, { %good, %more }, $run ) }
sub wrong ( $field, $message ) { return { field => $field, message => $message } }

subtest 'what is no number and no time is refused in words' => sub {
    my %says = (
        min_age                  => 'Minimum age must be a whole number from 0 to 99',
        max_age                  => 'Maximum age must be a whole number from 0 to 99',
        duration_weeks           => 'Duration in weeks must be a whole number from 1 to 999',
        sessions_per_week        => 'Sessions per week must be a whole number from 1 to 7',
        session_duration_minutes => 'Session duration in minutes must be a whole number from 15 to 1440',
        default_start_time       => 'Default start time must be a time like 15:30',
    );
    my %also = ( min_age => ['100'], max_age => ['100'], duration_weeks => ['0'], sessions_per_week => [ '0', '8' ], session_duration_minutes => [ '14', '1441' ],
        default_start_time => [ '24:00', '9:30', '09:60', "09:30\n" ] );
    for my $field ( sort keys %says ) {
        for my $bad ( 'five', '1.5', '-1', '5 ', "5\n", "\x{665}", '1e1', ['5'], $also{$field}->@* ) {
            is_deeply answer( $field => $bad ), { errors => [ wrong( $field => $says{$field} ) ] }, "$field: " . ( ref $bad ? 'a list' : $bad =~ s/\n/\\n/r =~ s/[^ -~]/?/gr );
        }
    }
    is_deeply answer( min_age => 'five', default_start_time => 'noon' ), { errors => [ map { wrong( $_ => $says{$_} ) } qw( min_age default_start_time ) ] }, 'everything that is wrong is told at once';
    is_deeply answer( min_age => '13' ), { errors => [ wrong( min_age => 'Minimum age cannot be greater than maximum age' ) ] }, 'and ages that are the wrong way round';
};

subtest 'the review says an age of 0' => sub {
    my $review = $workflow->get_step( $db, { slug => 'review-and-create' } );
    my $range  = sub (%ages) {
        $run->update_data( $db, { requirements => \%ages } );
        return $review->prepare_template_data( $db, $run )->{age_range};
    };
    is $range->( min_age => 0,     max_age => 5 ),     '0 - 5 years',     'from 0';
    is $range->( min_age => 0,     max_age => undef ), '0 - Any years',   'from 0 without an end';
    is $range->( min_age => undef, max_age => 0 ),     'Any - 0 years',   'up to 0';
    is $range->( min_age => undef, max_age => undef ), '',                'and nothing without ages';
};

subtest 'what a browser sends is taken' => sub {
    my $given = answer();
    is_deeply [ $given->{requirements}->@{qw( min_age max_age )} ], [ 5, 12 ], 'ages';
    is_deeply $given->{schedule_pattern}, { type => 'weekly', duration_weeks => 8, sessions_per_week => 2, session_duration_minutes => 90, default_start_time => '09:30' }, 'and the schedule';
    is answer( min_age => '0' )->{requirements}{min_age}, 0, 'a child may be less than a year old';
    $given = answer( map { $_ => '' } keys %good );
    is_deeply [ $given->{requirements}->@{qw( min_age max_age )} ], [ undef, undef ], 'blank ages are none';
    is_deeply $given->{schedule_pattern}, { type => 'weekly', duration_weeks => 1, sessions_per_week => 1, session_duration_minutes => 60, default_start_time => '15:00' }, 'and a blank schedule has the defaults';
};

done_testing;
