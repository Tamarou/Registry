#!/usr/bin/env perl
# ABOUTME: A POST to a step that is not the run's next step redirects to the next step.
# ABOUTME: The replay (back button, double submit) must not 500 and must not change the run.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw(authenticate_as join_tenant import_all_workflows);

use Registry::DAO qw(Workflow);

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );

my $admin = $dao->create( User => {
    username  => 'replay_admin',
    name      => 'Replay Admin',
    email     => 'replay_admin@test.local',
    user_type => 'admin',
} );
join_tenant( $dao, $admin );
authenticate_as( $t, $admin );

my ($workflow) = $dao->find( Workflow => { slug => 'location-creation' } );
ok $workflow, 'location-creation workflow exists' or BAIL_OUT('no workflow');

$t->post_ok( '/location-creation' => form => {} )->status_is(302);
my $run      = $workflow->latest_run( $dao->db );
my ($next)   = $run->next_step( $dao->db );
my $before   = $run->data;

# The last step is never the run's next step this early.
my @steps = $workflow->get_ordered_steps( $dao->db )->@*;
my $other = ( grep { $_->{slug} ne $next->slug } @steps )[-1]{slug};

$t->post_ok( "/location-creation/${\$run->id}/$other" => form => {} )
  ->status_is( 302, 'a replayed POST redirects, not a 500' )
  ->header_like( Location => qr{/location-creation/${\$run->id}/${\$next->slug}$},
    'to the run\'s current step' );

my $after = Registry::DAO::WorkflowRun->find( $dao->db, { id => $run->id } );
is_deeply $after->data, $before, 'and the run data is unchanged';
is $after->next_step( $dao->db )->slug, $next->slug, 'and the run did not move';

done_testing;
