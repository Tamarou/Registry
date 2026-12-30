#!/usr/bin/env perl
# ABOUTME: solo-grants-offer-withdrawal publishes Solo v8, which is v7 with the right to take back an offer, and moves each v7 holder onto it.
# ABOUTME: Verify and revert are held to the data, and a signup that is open during the deploy ends on the new version.
use 5.42.0;
use lib qw(lib t/lib);
use App::Sqitch;
use Capture::Tiny qw( capture );
use Mojo::File qw( path );
use Mojo::JSON qw( encode_json );
use Mojo::Pg;
use Mojo::URL;
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::PriceOps::RevenueShare qw( revenue_share_fraction_for_tenant );
use Test::More;
use Test::Registry::Postgres;
use Time::HiRes qw( sleep time );

my $CHANGE = 'solo-grants-offer-withdrawal';
my $SOLO   = '00000000-0000-0000-0002-000000000001';
my $RIGHT  = 'run:offer-withdrawal';
my $pg     = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;

# Whether sqitch did it, and all that it said.
my sub sqitch ( $uri, $command, @args ) {
    my ( $out, $err, $ok ) = capture { eval { App::Sqitch->new->run( 'sqitch', $command, '-t', "$uri", @args ); 1 } };
    return ( $ok, "$out$err" );
}
my sub sqitch_ok ( $what, @args ) {
    my ( $ok, $said ) = sqitch(@args);
    ok $ok, $what or diag $said;
}
my @TO_BEFORE = ( '--to', "$CHANGE^" );
my @TO_CHANGE = ( '--to', $CHANGE );
my @ONLY_THIS = ( '--from', $CHANGE, '--to', $CHANGE );

# A database as it is before the change, for each subtest, copied from one.
sqitch_ok( 'the changes before it deploy', $pg->uri, 'deploy', @TO_BEFORE );
my @pgs;    # a handle holds its Mojo::Pg weakly
my sub before ($name) {
    my $uri   = Mojo::URL->new( $pg->uri );
    my $admin = Mojo::Pg->new( $uri->clone->path('/postgres')->to_unsafe_string )->db;
    $admin->query( sprintf 'CREATE DATABASE %s TEMPLATE %s', map { $admin->dbh->quote_identifier($_) } $name, $uri->path->parts->[-1] );
    $admin->disconnect;
    $uri = $uri->path("/$name")->to_unsafe_string;
    push @pgs, Mojo::Pg->new($uri);
    return ( $uri, $pgs[-1]->db );
}

my sub tenant ( $db, $slug ) {
    return $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES ($1, $1) RETURNING id', $slug )->array->[0];
}
my sub current ($db) {
    return $db->query( 'SELECT * FROM registry.offer_versions WHERE offer_id = ? AND published_at IS NOT NULL AND superseded_at IS NULL', $SOLO )->hash;
}

# An entitlement to $version, in effect over $range, for the holder in $but.
my $OPEN = q{tstzrange(now() - interval '1 day', NULL, '[)')};
my sub holds ( $db, $version, $range, %but ) {
    my %row = ( offer_version_id => $version, payment_plan_id => 'revenue_share', terms_version => '2026-11-01', in_effect => \$range, %but );
    return $db->insert( 'registry.entitlements', \%row, { returning => 'id' } )->hash->{id};
}
my sub entitlements ( $db, $column, $holder ) {
    return $db->query( "SELECT e.*, lower(in_effect) AS starts, upper(in_effect) AS ends FROM registry.entitlements e WHERE $column = ?
                         ORDER BY state = 'active', created_at, lower(in_effect)", $holder )->hashes->to_array;
}

# All that $version is, without what a new version differs in: its own id, number and times, and the ids that Stripe gave.
my sub terms ( $db, $version ) {
    my %of = $db->query( 'SELECT * FROM registry.offer_versions WHERE id = ?', $version )->hash->%*;
    delete @of{qw( id version published_at superseded_at created_at )};
    for my $table (qw( payment_plans meters )) {
        $of{$table} = $db->query( "SELECT (to_jsonb(x) - ARRAY['offer_version_id', 'stripe_meter_id', 'stripe_price_id'])::text FROM registry.offer_version_$table x
                                    WHERE offer_version_id = ? ORDER BY 1", $version )->arrays->flatten->to_array;
    }
    return \%of;
}
my sub rights ( $db, $version ) {
    return $db->query( 'SELECT r.name FROM registry.offer_version_resources s JOIN registry.resources r ON r.id = s.resource_id
                         WHERE s.offer_version_id = ? ORDER BY 1', $version )->arrays->flatten->to_array;
}
my sub resources ($db) { return $db->query('SELECT id, name FROM registry.resources ORDER BY name')->hashes->to_array }

# The workflow as the import adds it, which gives the platform the right.
my sub import_workflow ($db) {
    $db->query(q{INSERT INTO registry.workflows (name, slug, description, first_step, authored_by) VALUES ('Take back an offer', 'offer-withdrawal', 'x', 'choose', 'registry')});
    return;
}

subtest 'Solo gets the workflow and keeps the rest' => sub {
    my ( $uri, $db ) = before('solo_fresh');
    my $v7        = current($db);
    my $was       = rights( $db, $v7->{id} );
    my $resources = resources($db);
    ok !( grep { $_ eq $RIGHT } @$was ), 'the version before has not the right';
    cmp_ok scalar @$was, '>', 25, '... among many';
    # As the billing job leaves them, once it has told Stripe.
    $db->query( q{UPDATE registry.offer_version_meters SET stripe_meter_id = 'mtr_' || meter_key, stripe_price_id = 'price_' || meter_key WHERE offer_version_id = ?}, $v7->{id} );

    sqitch_ok( 'it deploys before the workflow was imported', $uri, 'deploy', '--verify', @TO_CHANGE );
    my $v8 = current($db);
    is $v8->{version}, $v7->{version} + 1, 'the next version is current';
    is_deeply rights( $db, $v8->{id} ), [ sort $RIGHT, @$was ], 'its rights are those before, and the one';
    is_deeply terms( $db, $v8->{id} ), terms( $db, $v7->{id} ), 'and its terms are the same';
    is scalar terms( $db, $v8->{id} )->{$_}->@*, { payment_plans => 1, meters => 2 }->{$_}, "... with its $_" for qw( payment_plans meters );
    is $db->query( 'SELECT count(*) FROM registry.offer_version_meters WHERE offer_version_id = ? AND num_nonnulls(stripe_meter_id, stripe_price_id) > 0', $v8->{id} )->array->[0], 0,
        q{... which the billing job has yet to tell Stripe of};
    is_deeply rights( $db, $v7->{id} ), $was, 'the version before is as it was';
    is_deeply [ grep { $_->{name} ne $RIGHT } resources($db)->@* ], $resources, 'and no right is gone';
    import_workflow($db);
    is scalar( grep { $_->{name} eq $RIGHT } resources($db)->@* ), 1, 'the import uses the right that the deploy made';
    $db->disconnect;

    ( $uri, $db ) = before('solo_imported');
    import_workflow($db);
    $resources = resources($db);
    is scalar( grep { $_->{name} eq $RIGHT } @$resources ), 1, 'where the workflow was imported there is the right';
    sqitch_ok( 'it deploys there', $uri, 'deploy', '--verify', @TO_CHANGE );
    is_deeply resources($db), $resources, 'and uses it';
    ok +( grep { $_ eq $RIGHT } rights( $db, current($db)->{id} )->@* ), 'so Solo has it';
    $db->disconnect;
};

subtest 'each holder moves and keeps terms and rate' => sub {
    my ( $uri, $db ) = before('holders');
    my $v7     = current($db)->{id};
    my %id     = map { $_ => tenant( $db, $_ ) } qw( holds_one holds_two holds_later holds_until ended_before over_already holds_none );
    my $person = $db->query(q{INSERT INTO registry.users (username) VALUES ('holder') RETURNING id})->array->[0];
    my %range  = (
        holds_later  => q{tstzrange(now() + interval '1 week', now() + interval '1 year', '[)')},
        holds_until  => q{tstzrange(now() - interval '1 week', now() + interval '1 week', '[)')},
        over_already => q{tstzrange(now() - interval '2 weeks', now() - interval '1 week', '[)')},
    );
    holds( $db, $v7, $range{$_} // $OPEN, holder_tenant_id => $id{$_} ) for qw( holds_one holds_later holds_until over_already );
    holds( $db, $v7, $OPEN, holder_tenant_id => $id{holds_two}, terms_version => '2026-12-01', stripe_subscription_id => 'sub_of_two' );
    holds( $db, $v7, $OPEN, holder_user_id => $person );
    holds( $db, $v7, q{tstzrange(now() - interval '2 days', now() - interval '1 day', '[)')},
        holder_tenant_id => $id{ended_before}, state => 'refunded', ended_reason => 'refunded', ended_at => \q{now() - interval '1 day'} );
    my %was  = map { $_ => entitlements( $db, holder_tenant_id => $id{$_} ) } keys %id;
    my %rate = map { $_ => scalar revenue_share_fraction_for_tenant( $db, $_ ) } qw( holds_one holds_two holds_until );
    cmp_ok $rate{holds_one}, '>', 0, 'a holder has a rate';

    # A payment cannot be moved along.
    my $payment = $db->query( q{INSERT INTO registry.payments (user_id, amount_cents, status) VALUES (?, 100, 'completed') RETURNING id}, $person )->array->[0];
    my $row     = holds( $db, $v7, $OPEN, holder_tenant_id => tenant( $db, 'has_paid' ), payment_id => $payment, payment_share_cents => 100 );
    my ( $ok, $said ) = sqitch( $uri, 'deploy', @TO_CHANGE );
    ok !$ok, 'it does not deploy while an entitlement of a holder links a payment';
    like $said, qr/cannot move Solo v7 holders \[has_paid\] to v8: their entitlements link a payment/, 'and names the holder';
    is current($db)->{id}, $v7, 'nothing has changed';
    $db->query( 'DELETE FROM registry.entitlements WHERE id = ?', $row );

    sqitch_ok( 'it deploys', $uri, 'deploy', '--verify', @TO_CHANGE );
    my $v8 = current($db)->{id};
    isnt $v8, $v7, 'a new version is current';
    for my $slug (qw( holds_one holds_two holds_until )) {
        my ( $old, $new, @more ) = entitlements( $db, holder_tenant_id => $id{$slug} )->@*;
        my ($then) = $was{$slug}->@*;
        is_deeply [ $old->@{qw( id offer_version_id state starts ended_reason stripe_subscription_id )} ],
            [ $then->{id}, $v7, 'expired', $then->{starts}, 'superseded by Solo v8' . ( defined $then->{ends} ? ", was to end $then->{ends}" : '' ), $then->{stripe_subscription_id} ], "$slug: the old one ended";
        is_deeply [ $new->@{qw( offer_version_id state payment_plan_id terms_version ends stripe_subscription_id )} ],
            [ $v8, 'active', $then->@{qw( payment_plan_id terms_version ends )}, undef ], '... the new one goes on, as agreed, for as long';
        is $new->{starts}, $old->{ends}, '... from that instant';
        is_deeply \@more, [], '... and there is no third';
        is scalar revenue_share_fraction_for_tenant( $db, $slug ), $rate{$slug}, '... at the same rate';
    }
    my ( $old, $new ) = entitlements( $db, holder_tenant_id => $id{holds_later} )->@*;
    is $old->{state}, 'expired', 'one that has not begun ended before it began';
    is_deeply [ $new->@{qw( offer_version_id state starts ends )} ], [ $v8, 'active', $was{holds_later}[0]->@{qw( starts ends )} ], '... and the new one begins and ends when that would have';
    is_deeply [ map {"$_->{offer_version_id} $_->{state}"} entitlements( $db, holder_user_id => $person )->@* ], [ "$v7 expired", "$v8 active" ], 'a person who holds it moves too';
    is_deeply entitlements( $db, holder_tenant_id => $id{$_} ), $was{$_}, "$_: nothing has changed" for qw( ended_before over_already holds_none );
    $db->disconnect;
};

subtest 'verify finds what is missing' => sub {
    my ( $uri, $db ) = before('verified');
    my $v7     = current($db)->{id};
    my ( $tenant, $left ) = map { tenant( $db, $_ ) } qw( checked left_out );
    my $until = tenant( $db, 'has_until' );
    holds( $db, $v7, q{tstzrange(now() - interval '1 day', now() + interval '9 days', '[)')}, holder_tenant_id => $until );
    my $moved = holds( $db, $v7, $OPEN, holder_tenant_id => $tenant );
    sqitch_ok( 'it deploys', $uri, 'deploy', @TO_CHANGE );
    my $v8 = current($db)->{id};
    sqitch_ok( 'it passes as deployed', $uri, 'verify', @ONLY_THIS );

    # Without the guards that keep a published version and an entitlement as they are.
    my sub unguarded (@do) {
        my $tx = $db->begin;
        $db->query('SET LOCAL session_replication_role = replica');
        $db->query(@$_) for @do;
        $tx->commit;
        return;
    }
    my $version = 'UPDATE registry.offer_versions SET %s WHERE id = ?';
    my $new     = 'UPDATE registry.entitlements SET %s WHERE offer_version_id = ?';
    my $a_right = $db->query( 'SELECT resource_id FROM registry.offer_version_resources WHERE offer_version_id = ? ORDER BY 1 LIMIT 1', $v7 )->array->[0];
    my $right   = $db->query( 'SELECT id FROM registry.resources WHERE name = ?', $RIGHT )->array->[0];
    my $unsold  = $db->query( q{INSERT INTO registry.resources (name, kind) VALUES ('run:another', 'unbounded') RETURNING id} )->array->[0];
    my $list    = 'INSERT INTO registry.offer_version_resources (offer_version_id, resource_id) VALUES (?, ?)';
    my $unlist  = 'DELETE FROM registry.offer_version_resources WHERE offer_version_id = ? AND resource_id = ?';
    my $as_v7   = qr/Solo v8 differs from v7/;
    my $lost    = qr/\[checked(?:, has_until)?\] did not keep/;
    my $ends    = 'UPDATE registry.entitlements SET in_effect = tstzrange(lower(in_effect), %s, \'[)\') WHERE offer_version_id = ? AND holder_tenant_id = ?';
    my $end     = $db->query( 'SELECT upper(in_effect) FROM registry.entitlements WHERE offer_version_id = ? AND holder_tenant_id = ?', $v8, $until )->array->[0];
    my @broken  = (
        [ 'v8 is a draft', qr/Solo v8 is not published/, [ [ sprintf( $version, 'published_at = NULL' ), $v8 ] ], [ [ sprintf( $version, 'published_at = now()' ), $v8 ] ] ],
        [ 'v7 is on offer', qr/Solo v7 is not superseded/,
            [ [ sprintf( $version, 'superseded_at = now()' ), $v8 ], [ sprintf( $version, 'superseded_at = NULL' ), $v7 ] ],
            [ [ sprintf( $version, 'superseded_at = now()' ), $v7 ], [ sprintf( $version, 'superseded_at = NULL' ), $v8 ] ] ],
        [ 'the right is not there',   $as_v7, [ [ $unlist, $v8, $right ] ],   [ [ $list,   $v8, $right ] ] ],
        [ 'another right is missing', $as_v7, [ [ $unlist, $v8, $a_right ] ], [ [ $list,   $v8, $a_right ] ] ],
        [ 'a right came along',       $as_v7, [ [ $list,   $v8, $unsold ] ],  [ [ $unlist, $v8, $unsold ] ] ],
        [ 'it costs something',       $as_v7, [ [ sprintf( $version, 'price_cents = 1' ), $v8 ] ], [ [ sprintf( $version, 'price_cents = 0' ), $v8 ] ] ],
        [ 'a policy changed',         $as_v7, [ [ sprintf( $version, q{policies = policies || '{"x": 1}'} ), $v8 ] ], [ [ sprintf( $version, q{policies = policies - 'x'} ), $v8 ] ] ],
        [ 'a condition came',         $as_v7, [ [ sprintf( $version, q{conditions = conditions || '[{"kind": "x"}]'} ), $v8 ] ], [ [ sprintf( $version, 'conditions = conditions - -1' ), $v8 ] ] ],
        [ 'the rate changed',         $as_v7,
            [ [ 'UPDATE registry.offer_version_payment_plans SET fraction = fraction + 0.01 WHERE offer_version_id = ?', $v8 ] ],
            [ [ 'UPDATE registry.offer_version_payment_plans SET fraction = fraction - 0.01 WHERE offer_version_id = ?', $v8 ] ] ],
        [ 'a use costs something',    $as_v7,
            [ [ 'UPDATE registry.offer_version_meters SET unit_price_cents = 1 WHERE offer_version_id = ?', $v8 ] ],
            [ [ 'UPDATE registry.offer_version_meters SET unit_price_cents = 0 WHERE offer_version_id = ?', $v8 ] ] ],
        [ 'a holder of v7 is left', qr/\[left_out\] still hold Solo v7/,
            [ [ qq{INSERT INTO registry.entitlements (holder_tenant_id, offer_id, offer_version_id, payment_plan_id, plan_kind, in_effect) VALUES (?, ?, ?, 'revenue_share', 'percentage_of_sales', $OPEN)}, $left, $SOLO, $v7 ] ],
            [ [ q{UPDATE registry.entitlements SET in_effect = in_effect * tstzrange(NULL, now()) WHERE holder_tenant_id = ?}, $left ] ] ],
        [ 'a holder has another plan',       $lost, [ [ sprintf( $new, q{payment_plan_id = 'other'} ), $v8 ] ], [ [ sprintf( $new, q{payment_plan_id = 'revenue_share'} ), $v8 ] ] ],
        [ 'a holder agreed to other terms',  $lost, [ [ sprintf( $new, q{terms_version = 'other'} ), $v8 ] ],   [ [ sprintf( $new, q{terms_version = '2026-11-01'} ), $v8 ] ] ],
        [ 'a holder was without it a while', $lost, [ [ sprintf( $new, q{in_effect = tstzrange(lower(in_effect) + interval '1 hour', upper(in_effect), '[)')} ), $v8 ] ],
            [ [ sprintf( $new, q{in_effect = tstzrange(lower(in_effect) - interval '1 hour', upper(in_effect), '[)')} ), $v8 ] ] ],
        [ 'a limited term became endless', qr/\[has_until\] did not keep/, [ [ sprintf( $ends, 'NULL' ), $v8, $until ] ], [ [ sprintf( $ends, "'$end'" ), $v8, $until ] ] ],
        [ 'a limited term got longer',     qr/\[has_until\] did not keep/, [ [ sprintf( $ends, "'$end'::timestamptz + interval '1 day'" ), $v8, $until ] ], [ [ sprintf( $ends, "'$end'" ), $v8, $until ] ] ],
        [ 'an endless term became limited', $lost, [ [ sprintf( $ends, q{now() + interval '1 day'} ), $v8, $tenant ] ], [ [ sprintf( $ends, 'NULL' ), $v8, $tenant ] ] ],
        [ 'a holder got nothing', $lost, [ [ sprintf( $new, 'offer_version_id = gen_random_uuid()' ) . ' AND holder_tenant_id = ?', $v8, $tenant ] ],
            [ [ q{UPDATE registry.entitlements SET offer_version_id = ? WHERE holder_tenant_id = ? AND id <> ?}, $v8, $tenant, $moved ] ] ],
    );
    for my $break (@broken) {
        my ( $what, $says, $do, $undo ) = @$break;
        unguarded(@$do);
        my ( $ok, $said ) = sqitch( $uri, 'verify', @ONLY_THIS );
        ok !$ok, "$what: verify fails";
        like $said, $says, '... and says so';
        unguarded(@$undo);
        sqitch_ok( '... and passes once that is mended', $uri, 'verify', @ONLY_THIS );
    }

    # What may come later: Stripe's ids, a holder that ended, and the next version of Solo.
    $db->query( q{UPDATE registry.offer_version_meters SET stripe_meter_id = 'm', stripe_price_id = 'p_' || meter_key WHERE offer_version_id = ?}, $v8 );
    $db->query( q{UPDATE registry.entitlements SET state = 'expired', ended_at = now(), ended_reason = 'x', in_effect = in_effect * tstzrange(NULL, now()) WHERE offer_version_id = ?}, $v8 );
    unguarded( [ sprintf( $version, 'superseded_at = now()' ), $v8 ] );
    sqitch_ok( 'it passes after the billing job, an ending and a later version', $uri, 'verify', @ONLY_THIS );
    $db->disconnect;
};

# Sqitch could not take back a v8 that has holders, so nothing of one that fails may be there.
subtest 'a deploy whose outcome is wrong leaves nothing behind' => sub {
    my ($of_deploy, $of_verify) = map { my ($last) = reverse path("sql/$_/$CHANGE.sql")->slurp =~ /^(DO \$\$.*?^END \$\$;)$/msg; $last } qw( deploy verify );
    is $of_deploy, $of_verify, 'the deploy ends by asking what verify asks';

    my ( $uri, $db ) = before('fails');
    my $v7 = current($db)->{id};
    my ( $tenant, $odd ) = map { tenant( $db, $_ ) } qw( holds_it odd_record );
    holds( $db, $v7, $OPEN, holder_tenant_id => $tenant );
    # One that says it was moved, and was not.
    my $record = holds( $db, $v7, q{tstzrange(now() - interval '2 days', now() - interval '1 day', '[)')}, holder_tenant_id => $odd,
        state => 'expired', ended_reason => 'superseded by Solo v8', ended_at => \q{now() - interval '1 day'} );
    my @before = ( current($db), resources($db), map { entitlements( $db, holder_tenant_id => $_ ) } $tenant, $odd );

    my ( $ok, $said ) = sqitch( $uri, 'deploy', '--verify', @TO_CHANGE );
    ok !$ok, 'the deploy fails';
    like $said, qr/\[odd_record\] did not keep/, 'and says why';
    is_deeply [ current($db), resources($db), map { entitlements( $db, holder_tenant_id => $_ ) } $tenant, $odd ], \@before, 'all is as it was';
    is $db->query( 'SELECT count(*) FROM sqitch.changes WHERE change = ?', $CHANGE )->array->[0], 0, 'and sqitch has no record of it';

    $db->query( 'DELETE FROM registry.entitlements WHERE id = ?', $record );
    sqitch_ok( 'once that is mended the next deploy goes through', $uri, 'deploy', '--verify', @TO_CHANGE );
    isnt current($db)->{id}, $v7, 'with the new version on sale';
    $db->disconnect;
};

# The deploy committed and sqitch never came to note it: the container was stopped, the connection was lost, or the
# verify after it failed. Sqitch takes back the changes before it, and has no record of this one.
subtest 'a deploy that sqitch did not record goes through again' => sub {
    my ( $uri, $db ) = before('unrecorded');
    my $v7    = current($db)->{id};
    my %id    = map { $_ => tenant( $db, $_ ) } qw( holds_open holds_until came_between left_behind );
    my $until = q{tstzrange(now() - interval '1 week', now() + interval '1 week', '[)')};
    holds( $db, $v7, $OPEN,  holder_tenant_id => $id{holds_open} );
    holds( $db, $v7, $until, holder_tenant_id => $id{holds_until} );
    sqitch_ok( 'it deploys', $uri, 'deploy', '--verify', @TO_CHANGE );
    my $v8 = current($db);
    holds( $db, $v8->{id}, $OPEN, holder_tenant_id => $id{came_between} );

    my sub all_of_solo () {
        return [ resources($db), current($db), terms( $db, $v8->{id} ), rights( $db, $v8->{id} ), map { entitlements( $db, holder_tenant_id => $id{$_} ) } qw( holds_open holds_until came_between ) ];
    }
    my sub forget_record () {
        $db->query( 'DELETE FROM sqitch.dependencies WHERE change_id IN (SELECT change_id FROM sqitch.changes WHERE change = ?)', $CHANGE );
        $db->query( 'DELETE FROM sqitch.changes WHERE change = ?', $CHANGE );
        return;
    }
    my $was = all_of_solo();
    for my $time (qw( once twice )) {
        forget_record();
        sqitch_ok( 'the change before it reverts', $uri, 'revert', '-y', '--to', 'offers-removed-at^' );
        sqitch_ok( "it deploys again, $time", $uri, 'deploy', '--verify', @TO_CHANGE );
        is_deeply all_of_solo(), $was, 'and Solo and its holders are as they were';
    }

    # Nobody can accept v7 any more, so this one is written past the guard.
    my $tx = $db->begin;
    $db->query('SET LOCAL session_replication_role = replica');
    $db->query( qq{INSERT INTO registry.entitlements (holder_tenant_id, offer_id, offer_version_id, payment_plan_id, plan_kind, terms_version, in_effect)
                   VALUES (?, ?, ?, 'revenue_share', 'percentage_of_sales', '2026-11-01', $until)}, $id{left_behind}, $SOLO, $v7 );
    $tx->commit;
    my ($left) = entitlements( $db, holder_tenant_id => $id{left_behind} )->@*;
    forget_record();
    sqitch_ok( 'it deploys with a holder still on the version before', $uri, 'deploy', '--verify', @TO_CHANGE );
    my ( $old, $new ) = entitlements( $db, holder_tenant_id => $id{left_behind} )->@*;
    is_deeply [ $old->@{qw( state ends )}, $new->@{qw( offer_version_id state payment_plan_id terms_version ends )} ],
        [ 'expired', $new->{starts}, $v8->{id}, 'active', $left->@{qw( payment_plan_id terms_version ends )} ], 'who moves as the others did';
    is_deeply all_of_solo(), $was, 'and the others stay as they are';
    $db->disconnect;
};

subtest 'it stops when the version before is not on sale' => sub {
    my ( $uri, $db ) = before('solo_other');
    my $v7 = current($db);
    $db->query( q{INSERT INTO registry.offer_versions (offer_id, version, resource_id, price_cents, units_per_acceptance, per_booking_cap, policies)
                  SELECT offer_id, 99, (SELECT id FROM registry.resources WHERE name = 'payment processing'), 0, 1, 1, policies FROM registry.offer_versions WHERE id = ?}, $v7->{id} );
    $db->query(q{INSERT INTO registry.offer_version_payment_plans (offer_version_id, id, kind, fraction) SELECT id, 'revenue_share', 'percentage_of_sales', 0.05 FROM registry.offer_versions WHERE version = 99});
    my $tx = $db->begin;
    $db->query( 'UPDATE registry.offer_versions SET superseded_at = now() WHERE id = ?', $v7->{id} );
    $db->query('UPDATE registry.offer_versions SET published_at = now() WHERE version = 99');
    $tx->commit;

    my ( $ok, $said ) = sqitch( $uri, 'deploy', @TO_CHANGE );
    ok !$ok, 'it does not deploy over another version';
    like $said, qr/cannot supersede Solo v7: it is not Solo's current version/, 'and says why';
    is current($db)->{version}, 99, 'which stays';
    ok !( grep { $_->{name} eq $RIGHT } resources($db)->@* ), 'and no right was made';
    $db->disconnect;
};

subtest 'it reverts and deploys again' => sub {
    my ( $uri, $db ) = before('reverted');
    my $tenant = tenant( $db, 'was_there' );
    my sub rows () {
        return { map { my $table = $_; $table => $db->query("SELECT to_jsonb(x)::text FROM registry.$table x ORDER BY 1")->arrays->flatten->to_array }
            qw( resources offers offer_versions offer_version_resources offer_version_payment_plans offer_version_meters entitlements ) };
    }
    my $before = rows();
    for my $time (qw( once twice )) {
        sqitch_ok( 'it deploys', $uri, 'deploy', '--verify', @TO_CHANGE );
        isnt encode_json( rows() ), encode_json($before), 'which changes something';
        sqitch_ok( "it reverts $time", $uri, 'revert', '-y', @TO_BEFORE );
        is_deeply rows(), $before, 'and all is as it was';
    }

    # The import gives the platform the right by the resource that the deploy made, so it stays.
    sqitch_ok( 'it deploys', $uri, 'deploy', '--verify', @TO_CHANGE );
    import_workflow($db);
    sqitch_ok( 'it reverts after an import', $uri, 'revert', '-y', @TO_BEFORE );
    is scalar( grep { $_->{name} eq $RIGHT } resources($db)->@* ), 1, 'the right that the platform holds is still there';

    sqitch_ok( 'it deploys once more', $uri, 'deploy', '--verify', @TO_CHANGE );
    my $v8 = current($db)->{id};
    holds( $db, $v8, $OPEN, holder_tenant_id => $tenant );
    my ( $ok, $said ) = sqitch( $uri, 'revert', '-y', @TO_BEFORE );
    ok !$ok, 'it does not revert once somebody holds the version';
    like $said, qr/cannot revert $CHANGE: \[was_there\] hold Solo v8/, 'and says who';
    is current($db)->{id}, $v8, 'which stays';
    $db->disconnect;
};

subtest 'a signup that overlaps the deploy' => sub {
    my ( $uri, $watch ) = before('overlap');
    my $signup = Registry::DAO->new( url => $uri )->db;
    my $v7    = current($signup)->{id};
    my sub signs_up ( $slug, $version ) {
        return Registry::DAO::Tenant->provision( $signup, { name => $slug, slug => $slug, users => [],
            platform_entitlement => { offer_version_id => $version, payment_plan_id => 'revenue_share' } } );
    }
    my sub held_by ($tenant) { return [ map { $_->{offer_version_id} } grep { $_->{state} eq 'active' } entitlements( $watch, holder_tenant_id => $tenant->id )->@* ] }

    my $tx     = $signup->begin;
    my $tenant = signs_up( 'signing_up', $v7 );

    # A process of its own, which gives up when it waits too long for a lock.
    open my $deploy, '-|', qq{PGOPTIONS='-c lock_timeout=60s' exec "$^X" -MApp::Sqitch -e 'App::Sqitch->new->run(\@ARGV)' sqitch deploy --verify -t '$uri' --to $CHANGE 2>&1}
        or die "Cannot start sqitch: $!";
    my $end = time + 60;
    my $waits;
    until ( $waits = $watch->query(q{SELECT count(*) FROM pg_locks WHERE NOT granted AND relation = 'registry.tenants'::regclass})->array->[0] or time > $end ) { sleep 0.05 }
    ok $waits, 'the deploy waits for the signup';
    is current($watch)->{id}, $v7, '... while others are still offered the version before';
    $tx->commit;
    my $said = join '', <$deploy>;
    ok( close($deploy), 'then the deploy ends, and is verified' ) or diag $said;

    my $v8 = current($watch)->{id};
    isnt $v8, $v7, 'the new version is on sale';
    is_deeply held_by($tenant), [$v8], 'and the new tenant holds that alone';

    # The next one was shown v7 before the deploy, and accepts after it.
    my $refused = eval { signs_up( 'too_late', $v7 ); 0 } // $@;
    isa_ok $refused, 'Registry::DAO::Entitlement::Refused', 'a signup that was shown the version before is asked again';
    is $watch->query(q{SELECT count(*) FROM registry.tenants WHERE slug = 'too_late'})->array->[0], 0, '... and leaves no tenant behind';
    is_deeply held_by( signs_up( 'came_later', $v8 ) ), [$v8], 'one that is shown the new version holds it';
    $_->disconnect for $signup, $watch;
};

done_testing;
