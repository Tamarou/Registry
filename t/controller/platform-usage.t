#!/usr/bin/env perl
# ABOUTME: The operator's usage view counts each tenant's metered uses per meter, with what waits to be sent to Stripe and what is parked.
# ABOUTME: Served only to an admin of the operator tenant, and on the shell.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::JSON qw( true );

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Mojo;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::MeteringEvent;
use Test::Registry::Metering qw( backfilled_event signups_at );
use Registry::DAO::Resource;
use Registry::DAO::WaitlistEntry;
use Registry::DAO::Entitlement;
use Registry::DAO::OfferVersion;
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
import_all_workflows($dao);
my $db      = $dao->db;

my $alex  = Registry::DAO::Tenant->platform($db)->primary_user($db);
my $owner = Test::Registry::Fixtures::create_user( $dao,
    { username => 'pu_owner', name => 'PU Owner', email => 'owner@pu.test', user_type => 'admin' } );

my %studio;
for my $slug (qw( pu_beta pu_alpha )) {
    Registry::DAO::Tenant->provision( $db, { name => "Studio $slug", slug => $slug, users => [$owner] } );
    $studio{$slug} = $dao->connect_schema($slug)->db;
}

sub use_event ( $slug, $meter, $resource, %o ) {
    Registry::DAO::MeteringEvent->record( $studio{$slug}, {
        meter_key => $meter, resource => $resource, source_kind => 'notification',
        source_id => $db->query('SELECT gen_random_uuid()')->array->[0], %o } );
}
# pu_alpha: 3 email sends (one reported, one ambiguous for 21h), a fourth from 2020, and 1 workflow run.
my @e = map { use_event( 'pu_alpha', 'email_sends', 'email sending', labels => { bulk => true } ) } 1 .. 3;
$db->query( q{UPDATE registry.metering_events SET stripe_reported_at = now() WHERE id = ?}, $e[0]->id );
$db->query( q{UPDATE registry.metering_events SET stripe_ambiguous = true, stripe_first_attempt_at = now() - interval '21 hours' WHERE id = ?}, $e[1]->id );
use_event( 'pu_alpha', 'email_sends', 'email sending', occurred_at => '2020-01-01T00:00:00Z' );
use_event( 'pu_alpha', 'workflow_runs', 'new studio signup' );
# pu_beta: one email send, one backfilled (never forwarded), one ambiguous for 1h (not parked yet),
# and one ambiguous for 21h that Stripe has since taken (not parked).
use_event( 'pu_beta', 'email_sends', 'email sending' );
backfilled_event( $db, 'pu_beta', 'email_sends', 'email sending' );
my $fresh = use_event( 'pu_beta', 'email_sends', 'email sending' );
$db->query( q{UPDATE registry.metering_events SET stripe_ambiguous = true, stripe_first_attempt_at = now() - interval '1 hour' WHERE id = ?}, $fresh->id );
my $taken = use_event( 'pu_beta', 'email_sends', 'email sending' );
$db->query( q{UPDATE registry.metering_events SET stripe_ambiguous = true, stripe_first_attempt_at = now() - interval '21 hours', stripe_reported_at = now() WHERE id = ?}, $taken->id );

subtest 'usage_by_tenant: one row per tenant per meter, by slug then meter key' => sub {
    my %by = map { ( "$_->{slug}/$_->{meter_key}" => $_ ) } Registry::DAO::MeteringEvent->usage_by_tenant($db)->@*;
    my @mine = grep { /^pu_/ } map { "$_->{slug}/$_->{meter_key}" } Registry::DAO::MeteringEvent->usage_by_tenant($db)->@*;
    is_deeply \@mine, [ 'pu_alpha/email_sends', 'pu_alpha/workflow_runs', 'pu_beta/email_sends' ];
    my $a = $by{'pu_alpha/email_sends'};
    is $a->{name}, 'Studio pu_alpha';
    is $a->{total}, 4, 'every event';
    is $a->{last_30_days}, 3, 'the 40-day-old one is outside';
    is $a->{waiting}, 0, 'none is waiting: this tenant has no customer or priced meter to send against';
    is $a->{parked}, 1, 'ambiguous for over 20 hours';
    my $b = $by{'pu_beta/email_sends'};
    is $b->{total}, 4, 'tenants are counted separately';
    is $b->{parked}, 0, 'ambiguous under 20 hours, or already reported, is not parked';
};

subtest 'waiting is what due_for_stripe would send' => sub {
    my $admin = Test::Registry::Fixtures::create_user( $dao,
        { username => 'pu_gamma_admin', name => 'PU Gamma', email => 'gamma@pu.test', user_type => 'admin' } );
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Studio pu_gamma', slug => 'pu_gamma', users => [$admin] } );
    accept_solo( $db, $tenant );
    my $ent = ( Registry::DAO::Entitlement->find( $db, { holder_tenant_id => $tenant->id } ) )[0];
    my $ver = Registry::DAO::OfferVersion->find( $db, { id => $ent->offer_version_id } );
    my ($runs) = grep { $_->{meter_key} eq 'workflow_runs' } $ver->meters($db)->@*;
    my $gamma = $dao->connect_schema('pu_gamma')->db;
    my $run   = sub (%o) {
        Registry::DAO::MeteringEvent->record( $gamma, { meter_key => 'workflow_runs', resource => 'run:session-checkout',
            source_kind => 'workflow_run', source_id => $db->query('SELECT gen_random_uuid()')->array->[0],
            labels => $runs->{labels}, %o } ) };
    my $waiting = sub ( $meter = 'workflow_runs' ) { ( grep { $_->{slug} eq 'pu_gamma' && $_->{meter_key} eq $meter } Registry::DAO::MeteringEvent->usage_by_tenant($db)->@* )[0]{waiting} };

    $run->();
    is $waiting->(), 0, 'no customer, subscription or priced meter yet: nothing waits';
    $tenant->set_stripe_customer_id( $db, 'cus_pu_gamma' );
    Registry::DAO::Entitlement->set_meter_subscription( $db, $ent->id, 'sub_pu_gamma' );
    is $waiting->(), 0, 'a customer and subscription, but the meter has no price: nothing waits';
    Registry::DAO::OfferVersion->set_meter_stripe_ids( $db, $ver->id, 'workflow_runs', 'mtr_pu_gamma', 'price_pu_gamma' );
    is $waiting->(), 1, 'priced: the use waits';

    $db->insert( 'registry.metering_events', {
        entitlement_id => $ent->id, holder_tenant_id => $tenant->id,
        resource_id => $db->query( q{SELECT id FROM registry.resources WHERE name = 'run:session-checkout'} )->array->[0],
        meter_key => 'workflow_runs', quantity => 1, labels => { -json => $runs->{labels} }, source_kind => 'workflow_run',
        source_id => $db->query('SELECT gen_random_uuid()')->array->[0], backfilled => 1 } );
    is $waiting->(), 1, 'a backfilled use is not waiting';
    $run->( meter_key => 'tenant_signups', resource => 'new studio signup', source_kind => 'tenant', labels => {} );
    is $waiting->(), 1, 'a use of a meter the version does not price is not waiting';
    is $waiting->('tenant_signups'), 0, 'whichever row it is on';
    $run->();
    is $waiting->(), 2, 'another eligible use is';
    is scalar Registry::DAO::MeteringEvent->due_for_stripe($db)->@*, 2, 'and due_for_stripe would send those same two';
};

subtest 'a limit shows what was used in its own window' => sub {
    my $used = sub ( $resource, $meter ) {
        ( grep { $_->{resource} eq $resource && $_->{meter} eq $meter } Registry::DAO::MeteringEvent->resource_limits($db)->@* )[0]{used} };
    my $set  = sub ( $resource, $limits ) { $db->update( 'registry.resources', { limits => { -json => $limits } }, { name => $resource } ) };
    my $before_midnight = sub ($zone) {    # a minute before today began in $zone
        $db->query( q{SELECT (((now() AT TIME ZONE ?)::date)::timestamp AT TIME ZONE ? - interval '1 minute')::text}, $zone, $zone )->array->[0] };
    my $signup = sub ($zone) { [ { meter => 'tenant_signups', counts => 'everyone', units => 10, when_full => 'refuse',
        period => { kind => 'day', zone => $zone } } ] };

    # A day limit counts today in its own zone: yesterday's last minute is outside, whichever zone.
    for my $zone ( 'America/New_York', 'Pacific/Kiritimati' ) {
        $set->( 'new studio signup', $signup->($zone) );
        my $base = $used->( 'new studio signup', 'tenant_signups' );
        signups_at( $db, 'now', 2 );
        signups_at( $db, $before_midnight->($zone), 3 );
        is $used->( 'new studio signup', 'tenant_signups' ), $base + 2, "$zone: today's two, not the three from just before it began";
    }

    $studio{pu_gamma} //= $dao->connect_schema('pu_gamma')->db;
    # No period is all time: a use from 2020 counts.
    $set->( 'email sending', [ { meter => 'email_sends', counts => 'everyone', units => 5, when_full => 'refuse' } ] );
    my $base = $used->( 'email sending', 'email_sends' );
    use_event( 'pu_gamma', 'email_sends', 'email sending', occurred_at => '2020-01-01T00:00:00Z' ) for 1 .. 2;
    is $used->( 'email sending', 'email_sends' ), $base + 2, 'all time: uses from any date count';

    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $alex );
    $t->get_ok('/platform-usage')
      ->text_like( 'tr[data-limit-resource="email sending"] .used', qr/^\d+$/ )
      ->content_like(qr/<th>Used<\/th>/)->content_unlike(qr/Used today/);

    $set->( 'new studio signup', $signup->('America/New_York') );
    $set->( 'email sending', [] );
};

subtest 'a waitlist place counts toward the signup limit only' => sub {
    my $zone = 'America/New_York';
    my $limit = sub ($meter) { [ { meter => $meter, counts => 'everyone', units => 10, when_full => 'waitlist',
        offer_hold_hours => 48, period => { kind => 'day', zone => $zone } } ] };
    my $used = sub ( $resource, $meter ) {
        ( grep { $_->{resource} eq $resource && $_->{meter} eq $meter } Registry::DAO::MeteringEvent->resource_limits($db)->@* )[0]{used} };
    my %before;
    for my $r ( [ 'new studio signup', 'tenant_signups' ], [ 'email sending', 'email_sends' ] ) {
        $db->update( 'registry.resources', { limits => { -json => $limit->( $r->[1] ) } }, { name => $r->[0] } );
        $before{ $r->[0] } = $used->(@$r);
        my $id = Registry::DAO::Resource->find( $db, { name => $r->[0] } )->id;
        # join_signup refuses a resource without a tenant_signups limit, so the other resource's place is written directly.
        my $entry_id = $r->[1] eq 'tenant_signups'
            ? Registry::DAO::WaitlistEntry->join_signup( $db, { resource_id => $id, name => 'Waiter', email => 'w@signup.test', studio_name => 'W' } )->id
            : $db->insert( 'registry.waitlist_entries', { resource_id => $id, name => 'Waiter', email => 'w@other.test', studio_name => 'W' },
                  { returning => 'id' } )->hash->{id};
        $db->query( q{UPDATE waitlist_entries SET state = 'offered', offered_at = now(), offer_token_hash = ?,
                      place_day = (now() AT TIME ZONE ?)::date, offer_expires_at = now() + interval '48 hours' WHERE id = ?},
            "pu-$r->[1]", $zone, $entry_id );
    }
    is $used->( 'new studio signup', 'tenant_signups' ), $before{'new studio signup'} + 1, 'an open place counts toward the signup limit';
    is $used->( 'email sending', 'email_sends' ), $before{'email sending'}, 'but not toward another resource\'s limit';

    $db->update( 'registry.resources', { limits => { -json => [] } }, { name => 'email sending' } );
    $db->update( 'registry.resources', { limits => { -json => [ { meter => 'tenant_signups', counts => 'everyone', units => 10,
        when_full => 'waitlist', offer_hold_hours => 48, period => { kind => 'day', zone => $zone } } ] } }, { name => 'new studio signup' } );
};

subtest 'the page' => sub {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $alex );
    $t->get_ok('/platform-usage')->status_is(200)->element_exists('header.shell-bar')
      ->text_like( 'tr[data-slug="pu_alpha"][data-meter="email_sends"] .total', qr/^4$/ )
      ->text_like( 'tr[data-slug="pu_beta"][data-meter="email_sends"] .total',  qr/^4$/ )
      ->text_like( 'tr[data-slug="pu_alpha"][data-meter="email_sends"] .parked', qr/^1$/ )
      ->text_like( 'tr[data-slug="pu_gamma"][data-meter="workflow_runs"] .waiting', qr/^2$/ )
      ->content_like(qr/<th>Waiting to send<\/th>/);
};

subtest 'a user without the operator right gets 403' => sub {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $owner );
    $t->get_ok('/platform-usage')->status_is(403);
};

subtest 'the operator changes the daily signup limit' => sub {
    my $signup = Registry::DAO::Resource->find( $db, { name => 'new studio signup' } );
    my $id     = $signup->id;
    my $url    = "/platform/usage/limits/$id/tenant_signups";
    my $t      = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    authenticate_as( $t, $alex );
    $t->get_ok('/platform-usage')->status_is(200)
      ->text_like( 'tr[data-limit-resource="new studio signup"][data-limit-meter="tenant_signups"] .units', qr/^10$/ )
      ->text_like( 'tr[data-limit-resource="new studio signup"] .period', qr/day/ )
      ->element_exists( 'tr[data-limit-resource="new studio signup"] .used' );
    $t->post_ok( $url => form => { units => 12 } )->status_is(302);
    $t->get_ok('/platform-usage')
      ->text_like( 'tr[data-limit-resource="new studio signup"] .units', qr/^12$/ );
    $t->post_ok( $url => form => { units => -1 } )->status_is(400)
      ->content_like( qr/whole number/ )->content_unlike( qr/ at \S+ line \d+/ );
    is Registry::DAO::Resource->find( $db, { name => 'new studio signup' } )->limit_for('tenant_signups')->{units}, 12,
        'a refused value changes nothing';
    $t->post_ok( "/platform/usage/limits/$id/no_such_meter" => form => { units => 3 } )->status_is(400)
      ->content_like( qr/no limit/ );
    $t->post_ok( "/platform/usage/limits/not-a-uuid/tenant_signups" => form => { units => 3 } )->status_is(400)
      ->content_like( qr/no such resource/ )->content_unlike( qr/DBD::Pg|invalid input syntax/ );
    $t->post_ok( $url => form => { units => 12, csrf_token => '' } )->status_is(403)->content_like(qr/Nothing was saved/);

    my $u = Test::Registry::Mojo->new('Registry');
    $u->app->helper( dao => sub { $dao } );
    authenticate_as( $u, $owner );
    $u->post_ok( $url => form => { units => 99 } )->status_is(403);
    is Registry::DAO::Resource->find( $db, { name => 'new studio signup' } )->limit_for('tenant_signups')->{units}, 12,
        'a tenant admin changes nothing';
};

done_testing;
