#!/usr/bin/env perl
# ABOUTME: A change an admin approved but whose place has since filled ends refused at done, with a link to start a new change.
# ABOUTME: Over HTTP, with the real workflows: the pay link in the approval email must never lead to a 500 on a run that ended.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Change qw( paid_for );
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Test::Registry::Offers qw( offer_terms );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::EntitlementRequest;
use Registry::DAO::Offer;
use Registry::DAO::Resource;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::PriceOps::Hold;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
Test::Registry::Fixtures::platform_seller($db);
my $minion = Test::Registry::Mojo->new('Registry')->app->minion;

my $made = 0;
sub member ( $role ) {
    my $n    = ++$made;
    my $user = Test::Registry::Fixtures::create_user( $dao, {
        username => "cap_${role}_$n", name => "CAP $role $n", email => "cap_${role}_$n\@pages.test", user_type => $role } );
    join_tenant( $dao, $user, $role );
    return $user;
}
sub client ($user) { my $t = Test::Registry::Mojo->new('Registry'); authenticate_as( $t, $user ); return $t }
sub form_of ($t) { $t->tx->res->dom->at('#workflow-content form') }

my $teacher = member('staff');
my $class = $db->insert( 'projects', { name => 'Class 1', slug => 'cap-class' }, { returning => 'id' } )->hash->{id};
my @places = map {
    my $room = $db->insert( 'locations', { time_zone => 'America/New_York', name => "Room $_", slug => "cap-room-$_" },
        { returning => 'id' } )->hash->{id};
    my $event = $db->insert( 'events', { project_id => $class, location_id => $room, teacher_id => $teacher->id,
        time => \"now() + interval '$_ hours'", duration => 90, status => 'published', capacity => 1 }, { returning => 'id' } )->hash->{id};
    Registry::DAO::Resource->for_occurrence( $db, $event );
} 72, 96;
my $version = Registry::DAO::Offer->create( $db, { name => 'Wheel class' } )->draft( $db, offer_terms( undef, class_project_id => $class,
    policies => { refund => { kind => 'none' }, expiry => { kind => 'end_of_occurrence' },
        change => { kind => 'window', window_hours => 48, fee_cents => 0, targets => 'same_offer', approval => 'required' } } ) )->publish($db);
my ( $from, $to ) = @places;

my $holder = member('parent');
my ( undef, $ends ) = $from->occurrence_window($db);
my $e = Registry::DAO::Entitlement->grant( $db, {
    holder_user_id => $holder->id, paid_for( $db, 'registry', $holder->id, $version->price_cents ),
    offer_version_id => $version->id, payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z',
    ends_at => $ends, resource_id => $from->id, units => 1 } );

# The holder asks for the move; it parks at await-approval with a pending request.
my $t = client($holder);
$t->get_ok( '/entitlement-change?entitlement_id=' . $e->id )->status_is(200);
for my $fields ( { target_occurrence_id => $to->id }, {} ) {
    $t->post_ok( form_of($t)->attr('action') => form => $fields )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->status_is(200);
}
my ($run_id) = $t->tx->req->url->path =~ m{/entitlement-change/([0-9a-f-]{36})/};
my $run = Registry::DAO::WorkflowRun->find( $db, { id => $run_id } );
is $run->next_step($db)->slug, 'await-approval', 'the run waits for the studio';

# An admin approves; the place fills before the driver gets to the run.
Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->decide( $db, 'approved', member('admin')->id );
my $other = Registry::DAO::Workflow->find( $db, { slug => 'entitlement-change' } )->new_run($db);
Registry::PriceOps::Hold->place( $db, { resource_id => $to->id, units => 1, workflow_run_id => $other->id,
    expires_at => \"clock_timestamp() + interval '1 hour'" } );
$minion->enqueue( continue_workflow_run => [ { tenant => 'registry', run_id => $run->id } ], { attempts => 1 } );
$minion->perform_jobs;
$run = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } );

subtest 'a place that filled while pending ends the run refused at done' => sub {
    ok $run->completed($db), 'the run ends';
    is $run->data->{change_refused}, 'That session has no room now; choose another', 'refused, with the reason';
    $t->get_ok("/entitlement-change/$run_id/done")->status_is(200)
        ->content_like( qr/no room now/, 'the done page says why' )
        ->content_like( qr{href="/entitlement-change\?entitlement_id=\Q@{[ $e->id ]}\E"}, 'and links to start a new change' );
};

subtest 'the pay link in the email does not break on a run that ended' => sub {
    $t->get_ok("/entitlement-change/$run_id/pay");
    isnt $t->tx->res->code, 500, 'viewing pay is not a 500';
    $t->post_ok( "/entitlement-change/$run_id/pay" => form => {} );
    isnt $t->tx->res->code, 500, 'posting pay is not a 500';
    is $db->query( q{SELECT count(*) FROM payments WHERE metadata->>'workflow_run_id' = ?}, $run_id )->array->[0], 0, 'and nothing was charged';
};

done_testing;
