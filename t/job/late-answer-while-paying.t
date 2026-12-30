#!/usr/bin/env perl
# ABOUTME: An answer to an earlier step, by a request that read the run before its payment began, does not keep what is paid from being booked.
# ABOUTME: For the session cart and for in-studio booking, paid by Stripe's webhook and finished by the run's job.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now import_all_workflows );
use Test::Registry::Mojo;
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::SessionCheckout qw( drive post_succeeded started_charge );
use Test::Registry::Sessions qw( make_session session_offer );
use Registry::DAO::FamilyMember;
use Registry::DAO::Offer;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::WorkflowRun;
use Registry::Terms;

local @ENV{qw( STRIPE_SECRET_KEY STRIPE_WEBHOOK_SECRET STRIPE_CONNECT_WEBHOOK_SECRET )} = qw( sk_test_placeholder_late whsec_late whsec_late_connect );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
my $seller = Test::Registry::Fixtures::platform_seller($db);
$db->query( 'UPDATE registry.tenants SET stripe_charges_enabled = TRUE, stripe_details_submitted = TRUE WHERE slug = ?', $seller );
state_platform_terms( $db, $seller, { rate => '0.025' } );

my $t = Test::Registry::Mojo->new('Registry');
$t->app->log->level('fatal');
my $payer = Test::Registry::Fixtures::create_user( $db, { username => 'late_payer', name => 'Late Payer', email => 'late@test.example' } );
my $kid   = Registry::DAO::FamilyMember->create( $db, { family_id => $payer->id, child_name => 'Late Kid', birth_date => '2016-01-01' } );
my %agree = ( agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION );
my %person = ( user_id => $payer->id, user => { id => $payer->id, name => 'Late Payer' }, __tenant_slug => 'registry' );

sub reread ($run) { return Registry::DAO::WorkflowRun->find( $db, { id => $run->id } ) }

# Walks $run through @steps, each [ slug, answers ], begins its payment, answers step $late again with the run as it was
# read while it waited there, and has the payment go through.
sub booked_ok ( $run, $late, @steps ) {
    my $workflow = $run->workflow($db);
    my ( $early, $answers );
    for (@steps) {
        my ( $slug, $sent ) = @$_;
        ( $early, $answers ) = ( reread($run), $sent ) if $slug eq $late;
        my $said = $run->process( $db, $workflow->get_step( $db, { slug => $slug } ), $sent );
        die "$slug: $said->{errors}[0]\n" if $said->{errors};
    }
    my $payment = started_charge( $db, reread($run), $workflow->get_step( $db, { slug => 'payment' } ) );
    ok !$early->process( $db, $workflow->get_step( $db, { slug => $late } ), $answers )->{errors}, 'the late answer is taken';
    is reread($run)->next_step($db)->slug, 'payment', '... and the run still waits for its payment';

    post_succeeded( $t, $payment, 'acct_platform_test' )->status_is(200);
    drive( $t->app->minion );
    ok reread($run)->completed($db), 'once it is paid, the run is finished';
    is $db->query( 'SELECT count(*) FROM entitlements WHERE payment_id = ?', $payment->id )->array->[0], 1, '... and the place is booked';
    return;
}

for my $late (qw( account children )) {
    subtest "the cart, late at $late" => sub {
        my $session = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ] );
        my $version = session_offer( $db, $session, price_cents => 30000 );
        my $run     = $dao->find( Workflow => { slug => 'session-checkout' } )->new_run($db);
        $run->update_data( $db, \%person );
        booked_ok( $run, $late, [ account => { action => 'continue_logged_in' } ], [ children => { action => 'continue', 'child_' . $kid->id => 1 } ],
            [ cart => { action => 'add_line', family_member_id => $kid->id, resource_id => $session->id, choice => $version->id . '/pay' } ],
            [ cart => { action => 'checkout', %agree } ], [ hold => {} ] );
    };
}

subtest 'in-studio booking, late at account' => sub {
    my ( $location, $teacher ) = $db->query( 'SELECT location_id, teacher_id FROM events LIMIT 1' )->array->@*;
    my $class = Registry::DAO::Project->create( $db, { name => 'Late class', seats_per_occurrence => 3, metadata => { location_id => $location } } );
    my $event = $db->query( q{INSERT INTO events (project_id, location_id, teacher_id, time, duration, capacity, status)
        VALUES (?, ?, ?, now() + interval '7 days', 90, 3, 'published') RETURNING id}, $class->id, $location, $teacher )->array->[0];
    my $version = Registry::DAO::Offer->create( $db, { name => 'Late seat' } )->draft( $db, offer_terms( undef, class_project_id => $class->id ) )->publish($db);
    my $run = $dao->find( Workflow => { slug => 'in-studio-booking' } )->new_run($db);
    $run->update_data( $db, \%person );
    booked_ok( $run, 'account', [ occurrence => { occurrence_id => Registry::DAO::Resource->for_occurrence( $db, $event )->id } ],
        [ offer => { offer_version_id => $version->id, count => 1, %agree } ], [ account => { action => 'continue_logged_in' } ], [ hold => {} ] );
};

done_testing;
