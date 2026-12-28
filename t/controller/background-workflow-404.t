#!/usr/bin/env perl
# ABOUTME: A workflow whose first step's metadata has background: true answers 404 to every browser request and creates no run.
# ABOUTME: Its job still starts and finishes it, and a workflow without the flag (or with it false) stays reachable.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Mojo::JSON qw( encode_json );
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows authenticate_as join_tenant );
use Registry::DAO;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my @BACKGROUND = qw( attendance-check entitlement-stripe-move );

sub runs ($slug) {
    $db->query( q{SELECT count(*) FROM registry.workflow_runs r JOIN registry.workflows w ON w.id = r.workflow_id
                   WHERE w.slug = ?}, $slug )->array->[0];
}

sub all_runs () { +{ map { $_ => runs($_) } @BACKGROUND } }

sub metadata ($slug) {
    return $db->query( q{SELECT s.metadata FROM registry.workflow_steps s JOIN registry.workflows w
                          ON w.id = s.workflow_id AND s.slug = w.first_step WHERE w.slug = ?}, $slug )->expand->hash->{metadata};
}

sub set_metadata ( $slug, $value ) {
    $db->query( q{UPDATE registry.workflow_steps s SET metadata = ?::jsonb FROM registry.workflows w
                   WHERE w.id = s.workflow_id AND s.slug = w.first_step AND w.slug = ?},
        defined $value ? encode_json($value) : undef, $slug );
}

my $made = 0;

# A client signed in as a registry member with $role, or nobody for undef.
sub client ( $role = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    $t->app->log->level('fatal');
    return $t unless $role;
    my $n    = ++$made;
    my $user = Registry::DAO::User->create( $db, {
        username => "bg404_$role$n", name => "Background \u$role", user_type => $role, email => "bg404_$role$n\@bg.test",
    } );
    join_tenant( $db, $user, $role, 'registry' );
    authenticate_as( $t, $user );
    return $t;
}

subtest 'the YAML marks both background' => sub {
    for my $slug (@BACKGROUND) {
        my $metadata = metadata($slug);
        ok ref $metadata eq 'HASH' && $metadata->{background}, "$slug: the imported first step has background: true";
    }
};

my $admin = client('admin');

subtest 'background workflows answer 404 to a browser' => sub {
    my $before = all_runs();
    for my $slug (@BACKGROUND) {
        $admin->get_ok("/$slug")->status_is( 404, "admin GET /$slug" );
    }
    is_deeply all_runs(), $before, 'no run is created for either';
};

subtest 'posts to background workflows are 404' => sub {
    my $before = all_runs();
    for my $slug (@BACKGROUND) {
        $admin->post_ok( "/$slug", form => {} )->status_is( 404, "admin POST /$slug" );
    }
    is_deeply all_runs(), $before, 'no run is created by a POST';

    # A run its job started, and a POST to one of its step URLs.
    for my $slug (@BACKGROUND) {
        my $workflow = Registry::DAO::Workflow->find( $db, { slug => $slug } );
        my $run      = $workflow->new_run( $db, { system => 1, data => { started_by_job => 1 } } );
        my $step     = $workflow->first_step($db)->slug;
        my $data     = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data;
        my $count    = runs($slug);
        $admin->post_ok( "/$slug/@{[ $run->id ]}/$step", form => { started_by_job => 0, tampered => 1 } )
          ->status_is( 404, "POST to $slug\'s step with a job-created run id" );
        $admin->get_ok("/$slug/@{[ $run->id ]}/$step")->status_is( 404, 'and a GET of it' );
        my $after = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } );
        is_deeply $after->data, $data, 'the run data is unchanged';
        is runs($slug), $count, 'and no run is added';
    }
};

subtest '404 for every role' => sub {
    my $before = all_runs();
    my %clients = ( anonymous => client(), map { $_ => client($_) } qw( admin staff parent student ) );
    for my $who ( sort keys %clients ) {
        for my $slug (@BACKGROUND) {
            $clients{$who}->get_ok("/$slug")->status_is( 404, "$who GET /$slug" );
            $clients{$who}->get_ok( "/$slug" => { 'HX-Request' => 'true' } )->status_is( 404, "$who htmx GET /$slug" );
            $clients{$who}->post_ok( "/$slug", form => {} )->status_is( 404, "$who POST /$slug" );
        }
    }
    is_deeply all_runs(), $before, 'no run is created for anyone';
};

subtest 'a callcc into a background workflow is 404' => sub {
    my $source = Registry::DAO::Workflow->find( $db, { slug => 'user-creation' } );
    my $run    = $source->new_run( $db, {} );
    my $before = all_runs();
    for my $slug (@BACKGROUND) {
        $admin->post_ok( "/user-creation/@{[ $run->id ]}/callcc/$slug", form => {} )
          ->status_is( 404, "callcc to $slug" );
    }
    is_deeply all_runs(), $before, 'no run is created by a continuation';
};

subtest 'only background true hides' => sub {
    my $slug     = 'entitlement-stripe-move';
    my $original = metadata($slug);
    for my $case ( [ 'no metadata', undef ], [ 'no background key', { other => 1 } ],
        [ 'background false', { background => Mojo::JSON::false } ], [ 'background "true", a string', { background => 'true' } ] )
    {
        my ( $name, $metadata ) = @$case;
        set_metadata( $slug, $metadata );
        my $count = runs($slug);
        # A fresh session each time: a GET resumes the session's own run rather than starting one.
        client('admin')->get_ok("/$slug")->status_is( 200, "$name: admin reaches /$slug" );
        is runs($slug), $count + 1, "$name: and starts a run, as any workflow does";
    }
    set_metadata( $slug, { background => Mojo::JSON::true } );
    $admin->get_ok("/$slug")->status_is( 404, 'background true: 404 again' );
    set_metadata( $slug, $original );
};

subtest 'the job still starts and finishes its workflow' => sub {
    my $t      = client();
    my $minion = $t->app->minion;
    $minion->reset( { all => 1 } );
    my $before = runs('attendance-check');
    my $id     = $minion->enqueue('attendance_check');
    $minion->perform_jobs_in_foreground( { id => $id } );
    is $minion->job($id)->info->{state}, 'finished', 'attendance_check finished';
    is runs('attendance-check'), $before + 1, 'having started one attendance-check run';
    $minion->reset( { all => 1 } );

    my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'entitlement-stripe-move' } );
    ok $workflow->background($db), 'entitlement-stripe-move is background';
    my $run = $workflow->new_run( $db, { system => 1, data => { stripe_event_id => "evt_bg404_$$" } } );
    ok $run, 'and the Stripe endpoint\'s start (new_run) still creates its run';
};

done_testing;
