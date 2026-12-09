#!/usr/bin/env perl
# ABOUTME: metering-backfill turns every sent email and workflow run already on record, in registry and every tenant schema, into a backfilled event.
# ABOUTME: They carry no Stripe report, bulk mail before a verified domain counts toward the allowance, and revert removes only them.

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Capture::Tiny qw( capture_stderr );
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::Pg;
use Test::Registry::Metering qw( events_for );
use experimental 'signatures';

my $CHANGE   = 'metering-backfill';
my $SOLO     = '00000000-0000-0000-0002-000000000001';
my $PLATFORM = '00000000-0000-0000-0000-000000000000';
my $sqitch   = App::Sqitch->new();

sub at_parent () {
    my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
    return ( $pg, Mojo::Pg->new( $pg->uri )->db );
}
sub deploy ($pg) { $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE ) }

sub tenant ( $db, $slug ) {
    my $id = $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?) RETURNING id', "T $slug", $slug )->array->[0];
    $db->query( 'SELECT registry.clone_schema(?)', $slug );
    return $id;
}

# Solo's current version, held by $tenant from $from (a SQL interval before now) until $until, or open.
sub hold ( $db, $tenant, $from, $until = undef ) {
    my $v = $db->query( q{SELECT id FROM registry.offer_versions
                           WHERE offer_id = ? AND published_at IS NOT NULL AND superseded_at IS NULL}, $SOLO )->array->[0];
    return $db->query( q{INSERT INTO registry.entitlements
                             (holder_tenant_id, offer_version_id, payment_plan_id, in_effect, terms_version)
                         VALUES (?, ?, 'revenue_share',
                                 tstzrange(now() - ?::interval, CASE WHEN ?::text IS NULL THEN NULL ELSE now() - ?::interval END, '[)'),
                                 '2026-11-01') RETURNING id}, $tenant, $v, $from, $until, $until )->array->[0];
}

# A notification in $schema sent (or not) $ago before now.
sub notif ( $db, $schema, $type, $channel, $ago ) {
    my $user = $db->query( qq{INSERT INTO "$schema".users (username) VALUES (?) ON CONFLICT (username) DO UPDATE SET username = EXCLUDED.username RETURNING id}, "u-$schema" )->array->[0];
    return $db->query( qq{INSERT INTO "$schema".notifications (user_id, type, channel, subject, message, sent_at)
                          VALUES (?, ?, ?, 's', 'm', CASE WHEN ?::text IS NULL THEN NULL ELSE now() - ?::interval END) RETURNING id},
        $user, $type, $channel, $ago, $ago )->array->[0];
}

sub run_in ( $db, $schema, $slug, $ago ) {
    my $wf = $db->query( qq{SELECT id FROM "$schema".workflows WHERE slug = ?}, $slug )->array
        // $db->query( qq{INSERT INTO "$schema".workflows (slug, name, first_step) VALUES (?, ?, 'one') RETURNING id}, $slug, $slug )->array;
    return $db->query( qq{INSERT INTO "$schema".workflow_runs (workflow_id, created_at) VALUES (?, now() - ?::interval) RETURNING id},
        $wf->[0], $ago )->array->[0];
}

sub backfilled ( $db, $meter ) { [ grep { $_->{backfilled} } events_for( $db, meter_key => $meter )->@* ] }
sub by_source ($events) { +{ map { $_->{source_id} => $_ } $events->@* } }

# registry and two studios, with the history each subtest reads.
sub history ($db) {
    my %h;
    $h{a} = tenant( $db, 'bf_a' );
    $h{b} = tenant( $db, 'bf_b' );
    # A verified its domain ten days ago; B never did.
    $db->query( q{INSERT INTO registry.tenant_domains (tenant_id, domain, status, verified_at)
                  VALUES (?, 'a.example.com', 'verified', now() - interval '10 days')}, $h{a} );
    $db->query( q{INSERT INTO registry.tenant_domains (tenant_id, domain, status) VALUES (?, 'b.example.com', 'pending')}, $h{b} );
    $h{before} = notif( $db, 'bf_a', 'message_announcement', 'email', '20 days' );
    $h{after}  = notif( $db, 'bf_a', 'message_announcement', 'email', '5 days' );
    $h{magic}  = notif( $db, 'bf_a', 'magic_link_login',     'email', '20 days' );
    $h{unsent} = notif( $db, 'bf_a', 'message_announcement', 'email', undef );
    $h{inapp}  = notif( $db, 'bf_a', 'general',              'in_app', '3 days' );
    $h{b_bulk} = notif( $db, 'bf_b', 'message_update',        'email', '5 days' );
    $h{reg}    = notif( $db, 'registry', 'general',          'email', '2 days' );
    return \%h;
}

subtest 'sent emails in every schema become backfilled events' => sub {
    my ( $pg, $db ) = at_parent();
    my $h = history($db);
    lives_ok { deploy($pg) } 'the deploy runs';
    lives_ok { $sqitch->run( 'sqitch', 'verify', '-t', $pg->uri, '--to', $CHANGE ) } 'verify passes';

    my $sent = backfilled( $db, 'email_sends' );
    is_deeply [ sort map { $_->{source_id} } $sent->@* ], [ sort @$h{qw( before after magic b_bulk reg )} ],
        'every sent email, in registry and both studios, and no unsent or in-app one';
    my $by = by_source($sent);
    is $by->{ $h->{before} }{holder_tenant_id}, $h->{a},   'the holder is the schema\'s tenant';
    is $by->{ $h->{b_bulk} }{holder_tenant_id}, $h->{b},   'in each schema';
    is $by->{ $h->{reg} }{holder_tenant_id},    $PLATFORM, 'and registry\'s is the platform\'s';
    for my $e ( values %$by ) {
        is $e->{entitlement_id}, undef, 'no entitlement';
        is $e->{reason}, 'no_entitlement', 'reason no_entitlement';
        is $e->{resource_name}, 'email sending', 'of email sending';
        is $e->{source_kind}, 'notification', 'sourced from the notification';
        is $e->{quantity}, 1, 'one use';
    }
    is_deeply $by->{ $h->{before} }{labels}, { type => 'message_announcement', bulk => Mojo::JSON::true, counts_toward_allowance => Mojo::JSON::true },
        'labels are type, bulk and counts_toward_allowance';
    is $db->query( q{SELECT count(*) FROM registry.metering_events e
                      WHERE e.source_id = ? AND e.occurred_at = (SELECT sent_at FROM bf_a.notifications WHERE id = ?)},
        $h->{before}, $h->{before} )->array->[0], 1, 'occurred_at is sent_at';
    undef $db;
};

subtest 'bulk mail before verification counts toward the allowance, after does not' => sub {
    my ( $pg, $db ) = at_parent();
    my $h = history($db);
    deploy($pg);
    my $by = by_source( backfilled( $db, 'email_sends' ) );
    my %counts = map { $_ => $by->{ $h->{$_} }{labels}{counts_toward_allowance} ? 1 : 0 } qw( before after magic b_bulk reg );
    is_deeply \%counts, { before => 1, after => 0, magic => 0, b_bulk => 1, reg => 0 },
        'bulk before the domain verified, and bulk with no verified domain, count; bulk after and a magic link do not';
    is $by->{ $h->{magic} }{labels}{bulk}, Mojo::JSON::false, 'a magic link is not bulk';
    undef $db;
};

subtest 'runs are recorded against the right in effect when they started' => sub {
    my ( $pg, $db ) = at_parent();
    my $a = tenant( $db, 'bf_a' );
    my $e = hold( $db, $a, '10 days', '2 days' );    # in effect from ten days ago to two days ago
    $db->query( q{INSERT INTO registry.workflows (slug, name, first_step) VALUES ('session-checkout', 's', 'one')} );
    my $in    = run_in( $db, 'bf_a', 'session-checkout', '5 days' );    # a registry workflow, run while held
    my $own   = run_in( $db, 'bf_a', 'studio-only',      '5 days' );    # the studio's own, so workflow-creation
    my $reg   = run_in( $db, 'registry', 'session-checkout', '1 day' ); # registry's, held by no one then
    deploy($pg);

    my $by = by_source( backfilled( $db, 'workflow_runs' ) );
    is_deeply [ sort keys %$by ], [ sort $in, $own, $reg ], 'every run is an event';
    is $by->{$in}{resource_name},  'run:session-checkout',  'a registry workflow is its own run: right';
    is $by->{$in}{entitlement_id}, $e,                       'against the entitlement in effect then';
    is $by->{$in}{reason},         undef,                    'with no reason';
    is_deeply $by->{$in}{labels},  { workflow => 'session-checkout' }, 'labelled by its workflow';
    is $by->{$own}{resource_name}, 'run:workflow-creation', 'a studio\'s own workflow is workflow-creation';
    is $by->{$own}{entitlement_id}, $e, 'against the same entitlement, which grants that too';
    is $by->{$reg}{holder_tenant_id}, $PLATFORM, 'registry\'s run is the platform\'s';
    is $db->query( q{SELECT count(*) FROM registry.metering_events e JOIN bf_a.workflow_runs r ON r.id = e.source_id
                      WHERE e.occurred_at = r.created_at AND e.source_id = ?}, $in )->array->[0], 1, 'occurred_at is created_at';
    undef $db;
};

subtest 'a run no right granted is recorded no_entitlement' => sub {
    my ( $pg, $db ) = at_parent();
    my $a = tenant( $db, 'bf_a' );
    hold( $db, $a, '10 days', '2 days' );
    $db->query( q{INSERT INTO registry.workflows (slug, name, first_step) VALUES ('session-checkout', 's', 'one')} );
    my $before = run_in( $db, 'bf_a', 'session-checkout', '20 days' );   # before the right began
    my $after  = run_in( $db, 'bf_a', 'session-checkout', '1 day' );     # after it ended
    my $none   = run_in( $db, tenant( $db, 'bf_b' ) && 'bf_b', 'session-checkout', '5 days' );    # never held
    deploy($pg);
    my $by = by_source( backfilled( $db, 'workflow_runs' ) );
    for my $id ( $before, $after, $none ) {
        is $by->{$id}{entitlement_id}, undef, 'no entitlement';
        is $by->{$id}{reason}, 'no_entitlement', 'reason no_entitlement';
        is $by->{$id}{resource_name}, 'run:session-checkout', 'still of the resource it used';
    }
    undef $db;
};

subtest 'nothing backfilled is ever sent to stripe' => sub {
    my ( $pg, $db ) = at_parent();
    history($db);
    my $a = tenant( $db, 'bf_c' );
    hold( $db, $a, '10 days' );
    run_in( $db, 'bf_c', 'studio-only', '5 days' );
    deploy($pg);
    ok $db->query(q{SELECT count(*) FROM registry.metering_events WHERE backfilled})->array->[0] > 0, 'something was backfilled';
    is $db->query(q{SELECT count(*) FROM registry.metering_events WHERE backfilled AND stripe_reported_at IS NOT NULL})->array->[0],
        0, 'none has stripe_reported_at';
    is $db->query(q{SELECT count(*) FROM registry.metering_events WHERE backfilled AND NOT stripe_ambiguous
                     AND stripe_report_error IS NULL AND stripe_first_attempt_at IS NULL})->array->[0],
        $db->query(q{SELECT count(*) FROM registry.metering_events WHERE backfilled})->array->[0], 'nor any attempt';
    undef $db;
};

subtest 'revert removes only backfilled rows' => sub {
    my ( $pg, $db ) = at_parent();
    my $h = history($db);
    # A use recorded live, before the deploy: it must survive both.
    my $live = $db->query( q{INSERT INTO registry.metering_events
                                 (holder_tenant_id, resource_id, reason, meter_key, quantity, source_kind, source_id)
                             SELECT ?, id, 'no_entitlement', 'email_sends', 1, 'notification', gen_random_uuid()
                               FROM registry.resources WHERE name = 'email sending' RETURNING source_id}, $h->{a} )->array->[0];
    my $signup = $db->query(q{SELECT count(*) FROM registry.metering_events WHERE NOT backfilled})->array->[0];
    deploy($pg);
    ok $db->query(q{SELECT count(*) FROM registry.metering_events WHERE backfilled})->array->[0] > 0, 'the deploy backfilled';

    lives_ok { $sqitch->run( 'sqitch', 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" ) } 'the revert runs';
    is $db->query(q{SELECT count(*) FROM registry.metering_events WHERE backfilled})->array->[0], 0, 'no backfilled row remains';
    is $db->query(q{SELECT count(*) FROM registry.metering_events WHERE NOT backfilled})->array->[0], $signup, 'every live one remains';
    is $db->query( q{SELECT count(*) FROM registry.metering_events WHERE source_id = ?}, $live )->array->[0], 1, 'including the one just made';

    # The ledger is append-only again.
    throws_ok { $db->query(q{DELETE FROM registry.metering_events}) } qr/append-only/, 'delete is refused again';
    throws_ok { $db->query(q{TRUNCATE registry.metering_events}) } qr/append-only/, 'truncate is refused again';
    is $db->query(q{SELECT tgenabled FROM pg_trigger WHERE tgname = 'metering_events_append_only'
                     AND tgrelid = 'registry.metering_events'::regclass})->array->[0], 'O', 'the trigger is enabled';

    # And it redeploys cleanly, finding the same history.
    lives_ok { deploy($pg) } 'a deploy after the revert runs';
    undef $db;
};

subtest 'deploying over already recorded uses adds nothing for them' => sub {
    my ( $pg, $db ) = at_parent();
    my $h = history($db);
    my $a = $h->{a};
    hold( $db, $a, '10 days' );
    $db->query( q{INSERT INTO registry.workflows (slug, name, first_step) VALUES ('session-checkout', 's', 'one')} );
    my $run = run_in( $db, 'bf_a', 'session-checkout', '5 days' );
    # Both were recorded live, with a priced entitlement-less email and a stripe report.
    $db->query( q{INSERT INTO registry.metering_events
                      (holder_tenant_id, resource_id, reason, meter_key, quantity, source_kind, source_id, stripe_reported_at)
                  SELECT ?, id, 'no_entitlement', 'email_sends', 1, 'notification', ?, now() FROM registry.resources WHERE name = 'email sending'},
        $a, $h->{after} );
    $db->query( q{INSERT INTO registry.metering_events
                      (holder_tenant_id, resource_id, reason, meter_key, quantity, source_kind, source_id, labels)
                  SELECT ?, id, 'no_entitlement', 'workflow_runs', 1, 'workflow_run', ?, '{"workflow": "live"}' FROM registry.resources WHERE name = 'run:session-checkout'},
        $a, $run );
    lives_ok { deploy($pg) } 'the deploy runs';
    for my $id ( $h->{after}, $run ) {
        my $rows = $db->query( q{SELECT * FROM registry.metering_events WHERE source_id = ?}, $id )->hashes;
        is $rows->size, 1, 'one event for the source';
        ok !$rows->first->{backfilled}, 'still the live one';
    }
    is $db->query( q{SELECT stripe_reported_at IS NOT NULL FROM registry.metering_events WHERE source_id = ?}, $h->{after} )->array->[0],
        1, 'with its report kept';
    is $db->query(q{SELECT labels->>'workflow' FROM registry.metering_events WHERE source_id = ?}, $run )->array->[0], 'live', 'and its labels';
    undef $db;
};

subtest 'a run is recorded only against an entitlement whose version grants its resource' => sub {
    my ( $pg, $db ) = at_parent();
    my $a = tenant( $db, 'bf_a' );
    # In effect, but of Solo v1, which grants no run:session-checkout.
    $db->query( q{INSERT INTO registry.entitlements (holder_tenant_id, offer_version_id, payment_plan_id, in_effect, terms_version)
                  VALUES (?, '00000000-0000-0000-0003-000000000001', 'revenue_share',
                          tstzrange(now() - interval '10 days', NULL, '[)'), '2026-11-01')}, $a );
    $db->query( q{INSERT INTO registry.workflows (slug, name, first_step) VALUES ('session-checkout', 's', 'one')} );
    my $run = run_in( $db, 'bf_a', 'session-checkout', '5 days' );
    deploy($pg);
    my $e = by_source( backfilled( $db, 'workflow_runs' ) )->{$run};
    is $e->{entitlement_id}, undef, 'an entitlement that does not grant the run right is not used';
    is $e->{reason}, 'no_entitlement', 'reason no_entitlement';
    undef $db;
};

subtest 'an expired entitlement still matches, a refunded one does not' => sub {
    my ( $pg, $db ) = at_parent();
    my ( $x, $r ) = ( tenant( $db, 'bf_x' ), tenant( $db, 'bf_r' ) );
    my $ex = hold( $db, $x, '10 days', '2 days' );
    my $rf = hold( $db, $r, '10 days', '2 days' );
    $db->query( q{UPDATE registry.entitlements SET state = 'expired', ended_at = upper(in_effect), ended_reason = 'ran its course' WHERE id = ?}, $ex );
    $db->query( q{UPDATE registry.entitlements SET state = 'refunded', ended_at = upper(in_effect), ended_reason = 'refunded' WHERE id = ?}, $rf );
    $db->query( q{INSERT INTO registry.workflows (slug, name, first_step) VALUES ('session-checkout', 's', 'one')} );
    my $during_x = run_in( $db, 'bf_x', 'session-checkout', '5 days' );
    my $during_r = run_in( $db, 'bf_r', 'session-checkout', '5 days' );
    deploy($pg);
    my $by = by_source( backfilled( $db, 'workflow_runs' ) );
    is $by->{$during_x}{entitlement_id}, $ex, 'a run during an expired entitlement gets it';
    is $by->{$during_r}{entitlement_id}, undef, 'a run during a refunded one gets none';
    is $by->{$during_r}{reason}, 'no_entitlement', 'with reason no_entitlement';
    undef $db;
};

done_testing;
