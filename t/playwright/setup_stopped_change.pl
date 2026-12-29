#!/usr/bin/env perl
# ABOUTME: Playwright test helper that seeds a change of booking in tenant SCHEMA whose refund failed until its job gave up; prints an admin's login and the alert.
# ABOUTME: Usage: SCHEMA=<tenant> setup_stopped_change.pl, and with `drive RUN_ID` performs that run's queued job. Stripe is never reached: no key is set.

use 5.42.0;
use warnings;

use lib qw(lib t/lib);

BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT LOG_LEVEL )} = qw( Test fatal ); delete $ENV{STRIPE_SECRET_KEY} }

use Mojo::JSON qw( encode_json );
use Registry;
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Test::Registry::Async qw( settle );
use Test::Registry::Change qw( paid_for );
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Sessions qw( make_session session_offer );

my $schema = $ENV{SCHEMA} or die "SCHEMA (the tenant's slug) environment variable must be set\n";
my $db     = Registry::DAO->new( url => $ENV{DB_URL} // die("DB_URL must be set\n"), schema => $schema )->db;
my $minion = Registry->new->minion;

sub drive ($run_id) {
    my ($job) = grep { $_->{args}[0]{run_id} eq $run_id } $minion->backend->list_jobs( 0, 1000, { tasks => ['continue_workflow_run'], states => ['inactive'] } )->{jobs}->@*;
    $minion->perform_jobs_in_foreground( { id => $job->{id} } ) if $job;
}

if ( ( $ARGV[0] // '' ) eq 'drive' ) {
    drive( $ARGV[1] );
    say encode_json( { finished => Registry::DAO::WorkflowRun->find( $db, { id => $ARGV[1] } )->completed($db) ? 1 : 0 } );
    exit;
}

my $ts    = time() . "_$$";
my @days  = map { days_from_now($_) } 20 .. 22;
my $admin = Registry::DAO::User->create( $db, { username => "stopped_admin_$ts", email => "stopped_admin_$ts\@example.com", name => 'Stopped Admin', user_type => 'admin' } );
my $person = Registry::DAO::User->create( $db, { username => "stopped_person_$ts", email => "stopped_person_$ts\@example.com", name => "Robin $ts", user_type => 'parent' } );

my $to = session_offer( $db, scalar make_session( $db, days => \@days ), price_cents => 27000 );
my $session = make_session( $db, days => \@days );
my $from = session_offer( $db, $session, price_cents => 30000, policies => { refund => { kind => 'none' }, missed_payment => { kind => 'end' },
    change => { kind => 'window', window_hours => 48, fee_cents => 0, targets => { offer_ids => [ $to->offer_id ] }, price_difference => 'charge_and_refund' } } );
my $booking = Registry::DAO::Entitlement->grant( $db, { holder_user_id => $person->id, offer_version_id => $from->id, payment_plan_id => 'pay',
    starts_at => '2020-01-01T00:00:00Z', resource_id => $session->id, units => 1, paid_for( $db, $schema, $person->id, 30000 ) } );

my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'entitlement-change' } );
my $run      = $workflow->new_run($db);
$run->update_data( $db, { user => { id => $person->id }, user_id => $person->id, __tenant_slug => $schema } );
for my $pair ( [ 'choose-target' => { entitlement_id => $booking->id } ], [ 'choose-destination' => { target_occurrence_id => $to->covered_resources($db)->[0]->id } ],
    [ decide => {} ], [ 'await-approval' => {} ], [ 'hold-target' => {} ], [ pay => {} ], [ 'complete-change' => {} ] ) {
    my $given = settle( $run->process( $db, $workflow->get_step( $db, { slug => $pair->[0] } ), $pair->[1] ) );
    die "$pair->[0] refused: $given->{errors}[0]\n" if $given->{errors};
}

# One attempt, the last: it fails, and its admins are told.
$minion->enqueue( continue_workflow_run => [ { tenant => $schema, run_id => $run->id } ], { attempts => 1 } );
drive( $run->id );

my ( undef, $token ) = Registry::DAO::MagicLinkToken->generate( $db, { user_id => $admin->id, purpose => 'login', expires_in => 24 } );
say encode_json( {
    admin_token => $token, run_id => $run->id, person => $person->name,
    alert => $db->query( q{SELECT message FROM notifications WHERE user_id = ? AND metadata->>'workflow_run_id' = ?}, $admin->id, $run->id )->array->[0],
} );
