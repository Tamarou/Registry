#!/usr/bin/env perl
# ABOUTME: The report_meter_events sweep tells Stripe of each metered use once, by the use's id, and alarms before Stripe will not take one.
# ABOUTME: Real Minion on real Postgres; Stripe is stood in only through local *Registry::Service::Stripe::*_async.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'defer';
use Mojo::Promise;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo publish_solo_version );
use Registry::DAO::Offer;
use Registry::DAO::OfferVersion;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Entitlement;
use Registry::DAO::Tenant;
use Registry::PriceOps::PlatformTerms;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
import_all_workflows($dao);
my $db  = $dao->db;
my $t   = Test::Registry::Mojo->new('Registry');
my $app = $t->app;
$app->log->level('fatal');

my $SOLO = $Registry::PriceOps::PlatformTerms::SOLO_OFFER_ID;

sub run_task ($task) {
    my $id = $app->minion->enqueue($task);
    $app->minion->perform_jobs_in_foreground( { id => $id } );
    return $app->minion->job($id)->info;
}
sub ago ($interval) { $db->query( q{SELECT (now() - ?::interval)::text}, $interval )->array->[0] }
sub uuid () { $db->query('SELECT gen_random_uuid()')->array->[0] }

my $platform_admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'platform_root', name => 'Root', email => 'root@meter.test', user_type => 'admin' } );
sub admins () { $db->query( q{SELECT count(*) FROM registry.users WHERE user_type = 'admin' AND deactivated_at IS NULL} )->array->[0] }

sub new_holder ($slug) {
    my $admin = Test::Registry::Fixtures::create_user( $dao,
        { username => "${slug}_admin", name => "$slug Admin", email => "$slug\@meter.test", user_type => 'admin' } );
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => "Studio $slug", slug => $slug, users => [$admin] } );
    accept_solo( $db, $tenant );
    return $tenant;
}

# record($slug, %override): one use in tenant $slug's schema, against the entitlement that grants it.
sub record ( $slug, %o ) {
    my $tdb = $dao->connect_schema($slug)->db;
    return Registry::DAO::MeteringEvent->record( $tdb, {
        meter_key => 'workflow_runs', resource => 'run:session-checkout', source_kind => 'workflow_run',
        source_id => uuid(), labels => { workflow => 'session-checkout', started_by => 'parent' }, %o } );
}
sub row ($id) { $db->select( 'registry.metering_events', '*', { id => $id } )->hash }
sub due_ids () { [ map { $_->{id} } Registry::DAO::MeteringEvent->due_for_stripe($db)->@* ] }
sub platform_alerts () {
    return $db->query( q{SELECT count(*) FROM registry.notifications WHERE subject = 'Metered uses Stripe has not been told of'} )->array->[0] / admins();
}
sub last_alert () {
    return $db->query( q{SELECT message FROM registry.notifications WHERE subject = 'Metered uses Stripe has not been told of'
                          ORDER BY created_at DESC LIMIT 1} )->array->[0];
}

my ( @posted, @accounts );
{
    no warnings 'redefine';
    my ( $n, $c, $sn ) = ( 0, 0, 0 );
    local *Registry::Service::Stripe::list_billing_meters_async  = sub { Mojo::Promise->resolve( { data => [] } ) };
    local *Registry::Service::Stripe::create_billing_meter_async = sub ( $self, $p ) {
        Mojo::Promise->resolve( { id => 'mtr_' . $p->{event_name}, status => 'active' } ) };
    local *Registry::Service::Stripe::list_prices_async          = sub { Mojo::Promise->resolve( { data => [] } ) };    # no price holds the lookup key yet
    local *Registry::Service::Stripe::create_price_async         = sub ( $self, $p ) { Mojo::Promise->resolve( { id => 'price_' . ++$n } ) };
    local *Registry::Service::Stripe::search_customers_async     = sub { Mojo::Promise->resolve( { data => [] } ) };    # Stripe holds no customer or subscription yet
    local *Registry::Service::Stripe::list_subscriptions_async   = sub { Mojo::Promise->resolve( { data => [], has_more => 0 } ) };
    local *Registry::Service::Stripe::create_customer_async      = sub ( $self, $p ) { Mojo::Promise->resolve( { id => 'cus_' . ++$c } ) };
    local *Registry::Service::Stripe::create_subscription_async  = sub ( $self, $p ) { Mojo::Promise->resolve( { id => 'sub_' . ++$sn, status => 'active' } ) };
    my $post_ok = sub ( $self, $p ) { push @posted, {%$p}; push @accounts, $self->stripe_account // 'platform'; Mojo::Promise->resolve( { identifier => $p->{identifier} } ) };
    local *Registry::Service::Stripe::create_meter_event_async = $post_ok;
    my $reject_with = sub ($msg) { sub ( $self, $p ) { push @posted, {%$p}; Mojo::Promise->reject( ref $msg ? $msg->($p) : $msg ) } };

    my $holder = new_holder('metered');
    run_task('meter_billing_setup');    # a customer and a $0 subscription, as a studio has after signup
    my $customer = Registry::DAO::Tenant->find( $db, { slug => 'metered' } )->stripe_customer_id;
    is $customer, 'cus_1', 'the holder has a customer to report against';

    my ( @due, @settle, $e1, $e2, $e3 );
    subtest 'each due use is posted once with its id as identifier, oldest first' => sub {
        $e2 = record( 'metered', occurred_at => ago('2 hours') );
        $e1 = record( 'metered', occurred_at => ago('3 hours') );
        $e3 = record( 'metered', meter_key => 'email_sends', resource => 'email sending', source_kind => 'notification',
            labels => { bulk => JSON::PP::true }, quantity => 3 );
        is_deeply due_ids(), [ map { $_->id } $e1, $e2, $e3 ], 'the uses are due, oldest first';
        @posted = ();
        my $info = run_task('report_meter_events');
        is $info->{state}, 'finished', 'the sweep finished' or diag explain $info;
        is_deeply $info->{result}, { reported => 3, refused => 0, ambiguous => 0, alerted => 0 }, 'counted';
        is_deeply [ map { $_->{identifier} } @posted ], [ map { $_->id } $e1, $e2, $e3 ], 'by id, oldest first';
        is_deeply [ map { $_->{event_name} } @posted ], [qw( workflow_runs workflow_runs email_sends )], 'under the meter key';
        is $posted[0]{timestamp}, $db->query( q{SELECT extract(epoch FROM occurred_at)::bigint FROM registry.metering_events WHERE id = ?}, $e1->id )->array->[0],
            'at the epoch second the use happened';
        is $posted[0]{'payload[stripe_customer_id]'}, $customer, 'for the holder\'s customer';
        is_deeply [ map { $_->{'payload[value]'} } @posted ], [ 1, 1, 3 ], 'with the quantity as the value';
        is_deeply \@accounts, [ ('platform') x 3 ], 'on the platform account';
        ok $_->{stripe_reported_at}, 'stamped reported' for map { row( $_->id ) } $e1, $e2, $e3;
        run_task('report_meter_events');
        is scalar @posted, 3, 'a reported use is not posted again';
    };

    subtest 'backfilled, ungranted, registry and unpriced uses are never posted' => sub {
        my $ent = $db->query( q{SELECT id FROM registry.entitlements WHERE holder_tenant_id = ?}, $holder->id )->array->[0];
        my $back = $db->insert( 'registry.metering_events', {
            entitlement_id => $ent, holder_tenant_id => $holder->id,
            resource_id => $db->query( q{SELECT id FROM registry.resources WHERE name = 'run:session-checkout'} )->array->[0],
            meter_key => 'workflow_runs', quantity => 1, labels => { -json => {} }, source_kind => 'workflow_run',
            source_id => uuid(), backfilled => 1, occurred_at => \q{now() - interval '1 day'} }, { returning => 'id' } )->hash->{id};
        my $ungranted = record( 'metered', resource => 'new studio signup', meter_key => 'tenant_signups', source_kind => 'tenant' );
        my $registry  = Registry::DAO::MeteringEvent->record( $db, { meter_key => 'email_sends', resource => 'email sending',
            source_kind => 'notification', source_id => uuid(), labels => {} } );
        my $other = new_holder('nocustomer');    # a subscription is not made until the sweep runs
        my $early = record( 'nocustomer' );
        push @settle, $early->id;    # the next sweep gives that studio a customer; it is not what the tests below are about
        is $registry->entitlement_id, '00000000-0000-0000-0004-000000000003', 'registry\'s use is against its own, unmetered entitlement';
        is_deeply due_ids(), [], 'none is due';
        @posted = ();
        run_task('report_meter_events');
        is_deeply \@posted, [], 'and none is posted';
        ok !row($back)->{stripe_reported_at}, 'the backfilled use stays unreported';
    };

    subtest 'a label filter forwards only matching uses' => sub {
        my $current = Registry::DAO::Offer->find( $db, { id => $SOLO } )->current_version($db);
        Registry::DAO::OfferVersion->draft( $db, $SOLO, {
            resource_ids => $db->query( 'SELECT array_agg(resource_id) FROM registry.offer_version_resources
                                          WHERE offer_version_id = ?', $current->id )->array->[0],
            ( map { $_ => $current->$_ } qw( price_cents currency units_per_acceptance per_booking_cap policies ) ),
            payment_plans => [ { id => 'revenue_share', kind => 'percentage_of_sales', fraction => 0.05 } ],
            meters => [ { meter_key => 'workflow_runs', labels => { started_by => 'staff' }, unit_price_cents => 0 } ] } )->publish($db);
        new_holder('staffonly');
        $db->update( 'registry.metering_events', { stripe_reported_at => \'now()' }, { id => { -in => \@settle } } );
        run_task('meter_billing_setup');
        my $staff  = record( 'staffonly', labels => { workflow => 'session-checkout', started_by => 'staff' } );
        my $parent = record( 'staffonly', labels => { workflow => 'session-checkout', started_by => 'parent' } );
        is_deeply due_ids(), [ $staff->id ], 'only the use whose labels contain the meter\'s is due';
        @posted = ();
        run_task('report_meter_events');
        is_deeply [ map { $_->{identifier} } @posted ], [ $staff->id ], 'and posted';
        ok !row( $parent->id )->{stripe_reported_at}, 'the other is not';
    };

    subtest 'a clear refusal is stamped and retried next run' => sub {
        my $use = record('metered');
        {
            local *Registry::Service::Stripe::create_meter_event_async = $reject_with->('Stripe invalid_request_error: No such customer: cus_1');
            my $info = run_task('report_meter_events');
            is_deeply $info->{result}, { reported => 0, refused => 1, ambiguous => 0, alerted => 0 }, 'a refusal';
        }
        like row( $use->id )->{stripe_report_error}, qr/No such customer/, 'the error is stamped';
        ok !row( $use->id )->{stripe_ambiguous}, 'not ambiguous';
        is_deeply due_ids(), [ $use->id ], 'still due';
        @posted = ();
        run_task('report_meter_events');
        is scalar @posted, 1, 'posted again next run';
        ok row( $use->id )->{stripe_reported_at}, 'and reported';
        is row( $use->id )->{stripe_report_error}, undef, 'the old error is cleared';
    };

    subtest 'Stripe\'s duplicate answer means reported; a reworded one is ambiguous; another 400 is a refusal' => sub {
        my $dup = record('metered');
        my $reworded = record('metered');
        my $other = record('metered');
        my $wrong_id = record('metered');
        local *Registry::Service::Stripe::create_meter_event_async = sub ( $self, $p ) {
            my $id = $p->{identifier};
            my %say = (
                $dup->id      => "Stripe invalid_request_error: An event already exists with identifier $id. at /app/lib/Registry/Service/Stripe.pm line 99.\n",
                $reworded->id => "Stripe invalid_request_error: Duplicate meter event $id\n",
                $other->id    => "Stripe invalid_request_error: Timestamp is too far in the past\n",
                $wrong_id->id => "Stripe invalid_request_error: An event already exists with identifier " . $dup->id . ".\n" );
            Mojo::Promise->reject( $say{$id} );
        };
        my $info = run_task('report_meter_events');
        is_deeply $info->{result}, { reported => 1, refused => 2, ambiguous => 1, alerted => 0 }, 'one of each';
        ok row( $dup->id )->{stripe_reported_at}, 'the duplicate is reported';
        ok !row( $dup->id )->{stripe_report_error}, 'with no refusal stamped on it';
        ok row( $reworded->id )->{stripe_ambiguous}, 'a reworded duplicate is ambiguous';
        ok !row( $other->id )->{stripe_ambiguous} && row( $other->id )->{stripe_report_error}, 'another 400 is a refusal';
        ok !row( $wrong_id->id )->{stripe_ambiguous} && row( $wrong_id->id )->{stripe_report_error},
            'a duplicate of some other use says nothing of this one: a refusal';
        # Settle them for the tests below.
        $db->update( 'registry.metering_events', { stripe_reported_at => \'now()' }, { id => { -in => [ map { $_->id } $reworded, $other, $wrong_id ] } } );
    };

    subtest 'an ambiguous failure is retried within 20 hours and never after' => sub {
        my $use = record('metered');
        my $before = platform_alerts();
        {
            local *Registry::Service::Stripe::create_meter_event_async = $reject_with->('Stripe api_error: oops');
            my $info = run_task('report_meter_events');
            is $info->{result}{ambiguous}, 1, 'ambiguous';
        }
        ok row( $use->id )->{stripe_ambiguous}, 'stamped ambiguous';
        ok row( $use->id )->{stripe_first_attempt_at}, 'with its first attempt';
        is_deeply due_ids(), [ $use->id ], 'retried at once';
        my $first = row( $use->id )->{stripe_first_attempt_at};
        {
            local *Registry::Service::Stripe::create_meter_event_async = $reject_with->('Stripe api_error: still down');
            run_task('report_meter_events');
        }
        is row( $use->id )->{stripe_first_attempt_at}, $first, 'the first attempt is kept';
        $db->query( q{UPDATE registry.metering_events SET stripe_first_attempt_at = now() - interval '21 hours' WHERE id = ?}, $use->id );
        is_deeply due_ids(), [], 'past 20 hours it is parked';
        @posted = ();
        my $info = run_task('report_meter_events');
        is_deeply \@posted, [], 'and never posted again';
        is $info->{result}{alerted}, 1, 'the operator is alerted';
        is platform_alerts(), $before + 1, 'once';
        like last_alert(), qr/parked after an ambiguous failure/, 'saying why';
        like last_alert(), qr/metered: workflow_runs .*\Q@{[ $use->id ]}\E/, 'and which';
        run_task('report_meter_events');
        is platform_alerts(), $before + 1, 'told once, not every run';
    };

    subtest 'a use unreported for 30 days raises one alert; one past 35 days is never posted' => sub {
        my $before = platform_alerts();
        my $old  = record( 'metered', occurred_at => ago('31 days') );
        my $stale = record( 'metered', occurred_at => ago('36 days') );
        is_deeply due_ids(), [ $old->id ], 'the 36-day-old use is not due, the 31-day-old one is';
        {
            local *Registry::Service::Stripe::create_meter_event_async = $reject_with->('Stripe invalid_request_error: No such customer');
            my $info = run_task('report_meter_events');
            is $info->{result}{alerted}, 2, 'both are named';
        }
        is platform_alerts(), $before + 1, 'in one alert';
        like last_alert(), qr/\Q@{[ $old->id ]}\E/, 'the 31-day-old use';
        like last_alert(), qr/\Q@{[ $stale->id ]}\E/, 'and the 36-day-old one';
        like last_alert(), qr/unreported for 30 days/, 'saying why';
        run_task('report_meter_events');
        is platform_alerts(), $before + 1, 'never again';
    };

    subtest 'a use whose first attempt crosses 20 hours between selection and post is not posted' => sub {
        my $first  = record( 'metered', occurred_at => ago('5 hours') );
        my $second = record( 'metered', occurred_at => ago('4 hours') );
        $db->query( q{UPDATE registry.metering_events SET stripe_ambiguous = true, stripe_first_attempt_at = now() - interval '19 hours 59 minutes'
                       WHERE id = ?}, $second->id );
        is_deeply due_ids(), [ $first->id, $second->id ], 'both are due when the batch is picked';
        @posted = ();
        local *Registry::Service::Stripe::create_meter_event_async = sub ( $self, $p ) {
            push @posted, {%$p};
            $db->query( q{UPDATE registry.metering_events SET stripe_first_attempt_at = now() - interval '21 hours' WHERE id = ?}, $second->id );
            Mojo::Promise->resolve( {} );
        };
        run_task('report_meter_events');
        is_deeply [ map { $_->{identifier} } @posted ], [ $first->id ], 'only the first is posted: the second is claimed at its own post, and is past the cap';
        ok !row( $second->id )->{stripe_reported_at}, 'the second is left unreported';
        $db->query( q{UPDATE registry.metering_events SET stripe_reported_at = now() WHERE stripe_reported_at IS NULL AND id = ?}, $second->id );
    };

    subtest 'a use claimed but never stamped (a crash) is capped at 20 hours too' => sub {
        my $use = record('metered');
        ok Registry::DAO::MeteringEvent->mark_attempted( $db, $use->id ), 'claimed';
        ok row( $use->id )->{stripe_ambiguous}, 'until Stripe answers it may have landed';
        is_deeply due_ids(), [ $use->id ], 'retried within 20 hours';
        $db->query( q{UPDATE registry.metering_events SET stripe_first_attempt_at = now() - interval '21 hours' WHERE id = ?}, $use->id );
        is_deeply due_ids(), [], 'and parked after';
        ok !Registry::DAO::MeteringEvent->mark_attempted( $db, $use->id ), 'a claim past the cap gets nothing';
        $db->query( q{UPDATE registry.metering_events SET stripe_reported_at = now() WHERE stripe_reported_at IS NULL AND id = ?}, $use->id );
    };

    subtest 'a clear refusal is not capped at 20 hours, as the plan says' => sub {
        my $use = record('metered');
        {
            local *Registry::Service::Stripe::create_meter_event_async = $reject_with->('Stripe invalid_request_error: No such customer');
            run_task('report_meter_events');
        }
        ok !row( $use->id )->{stripe_ambiguous}, 'a refusal proves it did not land';
        $db->query( q{UPDATE registry.metering_events SET stripe_first_attempt_at = now() - interval '30 hours' WHERE id = ?}, $use->id );
        is_deeply due_ids(), [ $use->id ], 'still due after 30 hours';
        @posted = ();
        run_task('report_meter_events');
        is_deeply [ map { $_->{identifier} } @posted ], [ $use->id ], 'and posted';
    };

    subtest 'a database failure after a successful post is not counted ambiguous' => sub {
        my $use = record('metered');
        my $broken = 0;
        # The database refuses to stamp a report: a real constraint, put there by the first post and always dropped.
        defer { $db->query( q{ALTER TABLE registry.metering_events DROP CONSTRAINT IF EXISTS t_no_report} ) if $broken }
        local *Registry::Service::Stripe::create_meter_event_async = sub ( $self, $p ) {
            $db->query( q{ALTER TABLE registry.metering_events ADD CONSTRAINT t_no_report CHECK (stripe_reported_at IS NULL) NOT VALID} );
            $broken = 1;
            Mojo::Promise->resolve( {} );
        };
        my $info = run_task('report_meter_events');
        is $info->{state}, 'failed', 'the sweep fails loudly';
        $db->query( q{ALTER TABLE registry.metering_events DROP CONSTRAINT t_no_report} );
        $broken = 0;
        ok row( $use->id )->{stripe_ambiguous}, 'left claimed, so capped as ambiguous';
        is row( $use->id )->{stripe_report_error}, undef, 'with no Stripe error stamped on it';
        ok !row( $use->id )->{stripe_reported_at}, 'and not reported';
        $db->query( q{UPDATE registry.metering_events SET stripe_reported_at = now() WHERE stripe_reported_at IS NULL AND id = ?}, $use->id );
    };

    subtest 'a refusal does not lift the ambiguity another claim has since made' => sub {
        my $use = record('metered');
        my $mine = Registry::DAO::MeteringEvent->mark_attempted( $db, $use->id );
        ok !$mine->{was_ambiguous}, 'the first claim found it clean';
        my $theirs = Registry::DAO::MeteringEvent->mark_attempted( $db, $use->id );
        ok $theirs->{was_ambiguous}, 'a second claim finds the first\'s';
        Registry::DAO::MeteringEvent->mark_refused( $db, $use->id, 'Stripe invalid_request_error: No such customer', $mine );
        ok row( $use->id )->{stripe_ambiguous}, 'the first claim\'s refusal leaves it ambiguous: the second post may have landed';
        like row( $use->id )->{stripe_report_error}, qr/No such customer/, 'though its error is stamped';
        Registry::DAO::MeteringEvent->mark_refused( $db, $use->id, 'Stripe invalid_request_error: No such customer', $theirs );
        ok row( $use->id )->{stripe_ambiguous}, 'and the latest claim restores what it found, which was ambiguous';
        $db->query( q{UPDATE registry.metering_events SET stripe_reported_at = now() WHERE stripe_reported_at IS NULL AND id = ?}, $use->id );
    };

    subtest 'a crash, then a claim, then a refusal leaves the use ambiguous and capped' => sub {
        my $use = record('metered');
        Registry::DAO::MeteringEvent->mark_attempted( $db, $use->id );    # the crash: claimed, never answered
        {
            local *Registry::Service::Stripe::create_meter_event_async = $reject_with->('Stripe invalid_request_error: No such customer');
            run_task('report_meter_events');
        }
        ok row( $use->id )->{stripe_ambiguous}, 'the refusal cannot lift what the crashed post may have done';
        $db->query( q{UPDATE registry.metering_events SET stripe_first_attempt_at = now() - interval '21 hours' WHERE id = ?}, $use->id );
        is_deeply due_ids(), [], 'so past 20 hours it is parked';
        $db->query( q{UPDATE registry.metering_events SET stripe_reported_at = now() WHERE stripe_reported_at IS NULL AND id = ?}, $use->id );
    };

    subtest 'a meter row with no price yet posts nothing' => sub {
        publish_solo_version( $db, 0.03 );    # its meters have no Stripe price until the setup sweep makes them
        my $fresh = new_holder('unpriced');
        my $ent   = ( Registry::DAO::Entitlement->find( $db, { holder_tenant_id => $fresh->id } ) )[0];
        # A customer and a subscription made by hand, so only the missing price keeps its use back.
        Registry::DAO::Tenant->find( $db, { slug => 'unpriced' } )->set_stripe_customer_id( $db, 'cus_unpriced' );
        Registry::DAO::Entitlement->set_meter_subscription( $db, $ent->id, 'sub_unpriced' );
        my $use = record( 'unpriced', labels => { workflow => 'session-checkout', started_by => 'staff' } );    # the label the version's meter asks for
        is $db->query( q{SELECT count(*) FROM registry.offer_version_meters WHERE offer_version_id = ? AND stripe_price_id IS NULL},
            $ent->offer_version_id )->array->[0], 1, 'its version\'s meter has no price';
        is_deeply due_ids(), [], 'not due';
        @posted = ();
        run_task('report_meter_events');
        is_deeply \@posted, [], 'not posted';
        run_task('meter_billing_setup');
        is_deeply due_ids(), [ $use->id ], 'due once priced';
        $db->query( q{UPDATE registry.metering_events SET stripe_reported_at = now() WHERE stripe_reported_at IS NULL AND id = ?}, $use->id );
    };

    subtest 'a Stripe outage never stops a use being recorded, and the sweep finishes' => sub {
        local *Registry::Service::Stripe::create_meter_event_async = $reject_with->('Stripe api_error: down');
        my $use = record('metered');
        ok $use->id, 'the use is recorded';
        my $info = run_task('report_meter_events');
        is $info->{state}, 'finished', 'the sweep finished';
        is $info->{result}{ambiguous}, 1, 'the use is left to be retried';
    };
}

done_testing;
