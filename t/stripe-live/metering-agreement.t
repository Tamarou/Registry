#!/usr/bin/env perl
# ABOUTME: Live check that Stripe's meter totals for a studio equal Registry's own count of its metered uses, per meter.
# ABOUTME: Real Stripe test mode, real Minion jobs; every price is $0, backfilled history is never forwarded, and END cleans up.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::StripeConnect;

plan skip_all => 'STRIPE_SECRET_KEY (sk_test_) not set'
    unless Test::Registry::StripeConnect::available();

use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Metering qw( events_for );
use Test::Registry::SoloVersion qw( accept_solo );
use Test::Registry::Async qw( settle );
use Registry;
use Registry::DAO::Entitlement;
use Registry::DAO::Notification;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::Service::Stripe;

my $stripe = Registry::Service::Stripe->new( api_key => Test::Registry::StripeConnect::_key() );
my %made;    # ids to clean up in END

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $app = Test::Registry::Mojo->new('Registry')->app;
$app->log->level('fatal');
sub run_task ($task) {
    my $id = $app->minion->enqueue($task);
    $app->minion->perform_jobs_in_foreground( { id => $id } );
    return $app->minion->job($id)->info;
}

# A studio on Solo's current version, as signup leaves it.
my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'agree_admin', name => 'Agree Admin', email => 'admin@agree.test', user_type => 'admin' } );
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Agreement Studio', slug => 'agreement', users => [$admin] } );
accept_solo( $db, $tenant );
my $tdb = $dao->connect_schema('agreement')->db;

subtest 'the sweep makes the studio\'s meters, $0 prices, Customer and subscription in Stripe' => sub {
    my $info = run_task('meter_billing_setup');
    is $info->{state}, 'finished', 'the sweep finished' or diag explain $info;
    is_deeply $info->{result}{tenants_skipped} // [], [], 'nothing was skipped';
    my $customer = Registry::DAO::Tenant->find( $db, { slug => 'agreement' } )->stripe_customer_id;
    like $customer, qr/^cus_/, 'the studio has a Customer';
    $made{customer} = $customer;
    my ($e) = Registry::DAO::Entitlement->held_by( $db, $tenant->id );
    like $e->stripe_subscription_id, qr/^sub_/, 'and a subscription';
    $made{subscription} = $e->stripe_subscription_id;
    my @meters = $e->offer_version($db)->meters($db)->@*;
    is_deeply [ sort map { $_->{meter_key} } @meters ], [qw( email_sends workflow_runs )], 'on both meters';
    ok !grep( { $_->{unit_price_cents} != 0 } @meters ), 'every price is $0';
    like $_->{stripe_meter_id}, qr/^mtr_/, "$_->{meter_key} has its Stripe meter" for @meters;
    push @{ $made{prices} }, grep {defined} map { $_->{stripe_price_id} } @meters;
};

# 3 email sends and 2 runs, through the real send and the real new_run, and one backfilled use that must never be forwarded.
my $n = 0;
for ( 1 .. 3 ) {
    my $user = Registry::DAO::User->create( $tdb,
        { username => 'agree_' . ++$n, name => "Agree $n", email => "agree_$n\@agree.test", user_type => 'parent' } );
    my $note = Registry::DAO::Notification->create( $tdb, {
        user_id => $user->id, type => 'message_announcement', channel => 'email', subject => "Note $n", message => 'body' } );
    ok $note->send_email($tdb), "email $n sent";
}
my $checkout = Registry::DAO::Workflow->find( $tdb, { slug => 'session-checkout' } );
$checkout->new_run( $tdb, { started_by => 'parent' } ) for 1 .. 2;
my ($held) = Registry::DAO::Entitlement->held_by( $db, $tenant->id );
$db->insert( 'registry.metering_events', {
    entitlement_id => $held->id, holder_tenant_id => $tenant->id,
    resource_id => $db->query( q{SELECT id FROM registry.resources WHERE name = 'email sending'} )->array->[0],
    meter_key => 'email_sends', quantity => 1, labels => { -json => {} }, source_kind => 'notification',
    source_id => $db->query('SELECT gen_random_uuid()')->array->[0], backfilled => 1,
    occurred_at => \q{now() - interval '1 day'} } );

my %ours = ( email_sends => 3, workflow_runs => 2 );
subtest 'our ledger holds the uses' => sub {
    my @mine = grep { !$_->{backfilled} } events_for( $db, holder_tenant_id => $tenant->id )->@*;
    for my $meter ( sort keys %ours ) {
        is scalar( grep { $_->{meter_key} eq $meter } @mine ), $ours{$meter}, "$ours{$meter} $meter";
    }
};

my $reported = 0;
subtest 'forwarding leaves nothing unreported, and the backfilled use alone unforwarded' => sub {
    my $info = run_task('report_meter_events');
    is $info->{state}, 'finished', 'the sweep finished' or diag explain $info;
    my @all = events_for( $db, holder_tenant_id => $tenant->id )->@*;
    is_deeply [ grep { !$_->{backfilled} && !$_->{stripe_reported_at} } @all ], [], 'every use is reported';
    is_deeply [ grep { $_->{backfilled} && $_->{stripe_reported_at} } @all ], [], 'no backfilled use was forwarded';
    $reported = 1 if !grep { !$_->{backfilled} && !$_->{stripe_reported_at} } @all;
};

subtest 'stripe\'s totals equal ours, per meter' => sub {
    return fail('Stripe is not asked: a use was not reported') unless $reported;
    my ($e) = Registry::DAO::Entitlement->held_by( $db, $tenant->id );
    my %meter = map { $_->{meter_key} => $_->{stripe_meter_id} } $e->offer_version($db)->meters($db)->@*;
    my $now   = time;
    my ( $start, $end ) = ( $now - $now % 60 - 2 * 86400, $now - $now % 60 + 180 );    # whole minutes, around every use
    my $deadline = time + 600;    # one shared wait for both meters
    for my $key ( sort keys %ours ) {
        my $total = 0;
        while (1) {
            $total = 0;
            my $sum = settle( $stripe->meter_event_summaries_async( $meter{$key},
                { customer => $made{customer}, start_time => $start, end_time => $end } ) );
            $total += $_->{aggregated_value} for @{ $sum->{data} };
            last if $total >= $ours{$key} || time >= $deadline;
            sleep 10;
        }
        is $total, $ours{$key}, "Stripe's $key total for the studio equals our count";
    }
};

END {
    return unless Test::Registry::StripeConnect::available() && $stripe;
    local $?;
    eval { settle( $stripe->cancel_subscription_async( $made{subscription} ) ) } if $made{subscription};
    eval { settle( $stripe->delete_customer_async( $made{customer} ) ) }          if $made{customer};
    for my $price ( @{ $made{prices} // [] } ) {    # archive the $0 price and its product, as billing-meter-api.t does
        eval {
            my $p = settle( $stripe->_request_async( 'GET', "prices/$price", {}, undef, 1 ) );
            settle( $stripe->_request_async( 'POST', "prices/$price", { active => 'false' }, undef, 1 ) );
            settle( $stripe->_request_async( 'POST', "products/$p->{product}", { active => 'false' }, undef, 1 ) ) if $p->{product};
        };
    }
}

$test_db->cleanup_test_database;
done_testing;
