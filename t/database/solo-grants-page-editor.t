#!/usr/bin/env perl
# ABOUTME: solo-grants-page-editor publishes Solo v7 with the page editor and without the template editor, and moves each v6 holder onto it.
# ABOUTME: Each default admin menu gets the entry Pages; one that was changed is kept and named; verify and revert are held to the data.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use App::Sqitch;
use Capture::Tiny qw(capture);
use File::Temp ();
use Mojo::File qw(path);
use Mojo::JSON qw( decode_json encode_json );
use Mojo::Pg;
use Mojo::URL;
use POSIX qw(WNOHANG);
use Test::More;
use Test::Registry::Postgres;
use Time::HiRes qw( sleep time );
use YAML::XS ();

my $CHANGE = 'solo-grants-page-editor';
my $SOLO   = '00000000-0000-0000-0002-000000000001';
my $EDITOR = 'run:page-editor';
my $OLD    = 'run:template-editor';
my $pg     = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;

# Whether sqitch did it, and all that it said, NOTICEs too.
my sub sqitch ( $uri, $command, @args ) {
    my ( $out, $err, $ok ) = capture { eval { App::Sqitch->new->run( 'sqitch', $command, '-t', "$uri", @args ); 1 } };
    return ( $ok, "$out$err" );
}
my sub sqitch_ok ( $what, @args ) {
    my ( $ok, $said ) = sqitch(@args);
    ok $ok, $what or diag $said;
    return $said;
}
my @TO_BEFORE = ( '--to', "$CHANGE^" );
my @TO_CHANGE = ( '--to', $CHANGE );
my @ONLY_THIS = ( '--from', $CHANGE, '--to', $CHANGE );

# A database as it is before the change, for each subtest, copied from one.
sqitch_ok( 'the changes before it deploy', $pg->uri, 'deploy', @TO_BEFORE );
my @pgs;    # a handle holds its Mojo::Pg weakly
my sub before ($name) {
    my $template = Mojo::URL->new( $pg->uri )->path->parts->[-1];
    my $uri      = Mojo::URL->new( $pg->uri );
    my $admin    = Mojo::Pg->new( $uri->clone->path('/postgres')->to_unsafe_string )->db;
    $admin->query( sprintf 'CREATE DATABASE %s TEMPLATE %s', map { $admin->dbh->quote_identifier($_) } $name, $template );
    $admin->disconnect;
    $uri = $uri->path("/$name")->to_unsafe_string;
    push @pgs, Mojo::Pg->new($uri);
    return ( $uri, $pgs[-1]->db );
}

# The home that the YAML gives a fresh install, and the default before this change: the same without the entry.
my $NEW_HOME = YAML::XS::LoadFile('workflows/admin-dashboard.yml')->{steps}[0]{metadata};
my @old_menu = grep { $_->{slug} ne 'page-editor' } $NEW_HOME->{menu}->@*;
my $OLD_HOME = { %$NEW_HOME, menu => \@old_menu };

# admin-dashboard in $schema, with a second step whose metadata is the same, and another workflow with the same first step.
my sub dashboard ( $db, $schema, $metadata = $OLD_HOME ) {
    for my $slug (qw( admin-dashboard another )) {
        my $id = $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description, first_step, roles, authored_by)
                                VALUES (\$1, \$1, 'x', 'landing', '{admin,staff}', 'registry') RETURNING id}, $slug )->array->[0];
        $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, description, class, metadata)
                       VALUES (?, ?, 'x', 'Registry::DAO::WorkflowStep', ?::jsonb)}, $id, $_, $metadata && encode_json($metadata) )
            for qw( landing later );
    }
    return;
}
my sub home ( $db, $schema, $workflow = 'admin-dashboard', $step = 'landing' ) {
    my $json = $db->query( qq{SELECT s.metadata::text FROM "$schema".workflow_steps s JOIN "$schema".workflows w ON w.id = s.workflow_id
                              WHERE w.slug = ? AND s.slug = ?}, $workflow, $step )->array->[0];
    return defined $json ? decode_json($json) : undef;
}
my sub set_home ( $db, $schema, $metadata ) {
    $db->query( qq{UPDATE "$schema".workflow_steps s SET metadata = ?::jsonb FROM "$schema".workflows w
                   WHERE w.id = s.workflow_id AND w.slug = 'admin-dashboard' AND s.slug = 'landing'}, $metadata && encode_json($metadata) );
    return;
}

my sub tenant ( $db, $slug, $has_schema = 1 ) {
    my $id = $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES ($1, $1) RETURNING id', $slug )->array->[0];
    $db->query( 'SELECT registry.clone_schema(?)', $slug ) if $has_schema;
    return $id;
}
my sub current ($db) {
    return $db->query( 'SELECT * FROM registry.offer_versions WHERE offer_id = ? AND published_at IS NOT NULL AND superseded_at IS NULL', $SOLO )->hash;
}

# An entitlement to $version, in effect over $range, for the holder in $but.
my sub holds ( $db, $version, $range, %but ) {
    my %row = ( offer_version_id => $version, payment_plan_id => 'revenue_share', terms_version => '2026-11-01', in_effect => \$range, %but );
    return $db->insert( 'registry.entitlements', \%row, { returning => 'id' } )->hash->{id};
}
my $OPEN = q{tstzrange(now() - interval '1 day', NULL, '[)')};

my sub entitlements ( $db, $column, $holder ) {
    return $db->query( "SELECT e.*, lower(in_effect) AS starts, upper(in_effect) AS ends FROM registry.entitlements e WHERE $column = ? ORDER BY created_at, lower(in_effect)", $holder )->hashes->to_array;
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

subtest 'Solo gets the page editor and loses the template editor' => sub {
    my ( $uri, $db ) = before('solo_fresh');
    my $v6        = current($db);
    my $was       = rights( $db, $v6->{id} );
    my $resources = resources($db);
    is_deeply [ grep { $_ eq $EDITOR || $_ eq $OLD } @$was ], [$OLD], 'the version before has the old editor, and not the new';
    cmp_ok scalar @$was, '>', 25, '... among many rights';

    sqitch_ok( 'it deploys before anything was imported', $uri, 'deploy', '--verify', @TO_CHANGE );
    my $v7 = current($db);
    is $v7->{version}, $v6->{version} + 1, 'the next version is current';
    is_deeply rights( $db, $v7->{id} ), [ sort $EDITOR, grep { $_ ne $OLD } @$was ], 'its rights are those before, with the one and without the other';
    is_deeply terms( $db, $v7->{id} ), terms( $db, $v6->{id} ), 'and its terms are the same';
    is scalar terms( $db, $v7->{id} )->{$_}->@*, { payment_plans => 1, meters => 2 }->{$_}, "... with its $_" for qw( payment_plans meters );
    is_deeply rights( $db, $v6->{id} ), $was, 'the version before is as it was';
    is_deeply [ grep { $_->{name} ne $EDITOR } resources($db)->@* ], $resources, 'and no right is gone';
    $db->disconnect;

    # Where the workflow was imported the platform has its right, and all share its name.
    ( $uri, $db ) = before('solo_imported');
    $db->query(q{INSERT INTO registry.workflows (name, slug, description, first_step, authored_by) VALUES ('Pages', 'page-editor', 'x', 'pages', 'registry')});
    $resources = resources($db);
    is scalar( grep { $_->{name} eq $EDITOR } @$resources ), 1, 'the import made the resource';
    sqitch_ok( 'it deploys after an import', $uri, 'deploy', '--verify', @TO_CHANGE );
    is_deeply resources($db), $resources, 'which is used';
    ok +( grep { $_ eq $EDITOR } rights( $db, current($db)->{id} )->@* ), 'and Solo has it';
    $db->disconnect;

    # It knows which version it follows.
    ( $uri, $db ) = before('solo_other');
    $db->query( q{INSERT INTO registry.offer_versions (id, offer_id, version, resource_id, price_cents, units_per_acceptance, per_booking_cap, policies)
                  SELECT gen_random_uuid(), offer_id, 99, (SELECT id FROM registry.resources WHERE name = 'payment processing'), 0, 1, 1, policies FROM registry.offer_versions WHERE id = ?}, $v6->{id} );
    $db->query(q{INSERT INTO registry.offer_version_payment_plans (offer_version_id, id, kind, fraction) SELECT id, 'revenue_share', 'percentage_of_sales', 0.05 FROM registry.offer_versions WHERE version = 99});
    {
        my $tx = $db->begin;
        $db->query( 'UPDATE registry.offer_versions SET superseded_at = now() WHERE id = ?', $v6->{id} );
        $db->query('UPDATE registry.offer_versions SET published_at = now() WHERE version = 99');
        $tx->commit;
    }
    my ( $ok, $said ) = sqitch( $uri, 'deploy', @TO_CHANGE );
    ok !$ok, 'it does not deploy over another version';
    like $said, qr/cannot supersede Solo v6: it is not Solo's current version/, 'and says why';
    is current($db)->{version}, 99, 'which stays';
    $db->disconnect;
};

subtest 'each holder moves to the new Solo' => sub {
    my ( $uri, $db ) = before('holders');
    my $v6   = current($db)->{id};
    my %id   = map { $_ => tenant( $db, $_ ) } qw( holds_one holds_two holds_later holds_until ended_before over_already holds_none );
    $id{no_schema} = tenant( $db, 'no_schema', 0 );
    my $person = $db->query(q{INSERT INTO registry.users (username) VALUES ('holder') RETURNING id})->array->[0];
    my %range  = (
        holds_later  => q{tstzrange(now() + interval '1 week', now() + interval '1 year', '[)')},
        holds_until  => q{tstzrange(now() - interval '1 week', now() + interval '1 week', '[)')},
        over_already => q{tstzrange(now() - interval '2 weeks', now() - interval '1 week', '[)')},
    );
    holds( $db, $v6, $range{$_} // $OPEN, holder_tenant_id => $id{$_} ) for qw( holds_one holds_two holds_later holds_until over_already no_schema );
    holds( $db, $v6, $OPEN, holder_user_id => $person );
    holds( $db, $v6, q{tstzrange(now() - interval '2 days', now() - interval '1 day', '[)')},
        holder_tenant_id => $id{ended_before}, state => 'refunded', ended_reason => 'refunded', ended_at => \q{now() - interval '1 day'} );
    my %was = map { $_ => entitlements( $db, holder_tenant_id => $id{$_} ) } keys %id;

    # A payment cannot be moved along.
    my $payment = $db->query( q{INSERT INTO registry.payments (user_id, amount_cents, status) VALUES (?, 100, 'completed') RETURNING id}, $person )->array->[0];
    my $paid    = tenant( $db, 'has_paid' );
    my $row     = holds( $db, $v6, $OPEN, holder_tenant_id => $paid, payment_id => $payment, payment_share_cents => 100 );
    my ( $ok, $said ) = sqitch( $uri, 'deploy', @TO_CHANGE );
    ok !$ok, 'it does not deploy while an entitlement of a holder links a payment';
    like $said, qr/cannot move Solo v6 holders \[has_paid\] to v7: their entitlements link a payment/, 'and names the holder';
    is current($db)->{id}, $v6, 'nothing has changed';
    $db->query( 'DELETE FROM registry.entitlements WHERE id = ?', $row );

    sqitch_ok( 'it deploys', $uri, 'deploy', '--verify', @TO_CHANGE );
    my $v7 = current($db)->{id};
    isnt $v7, $v6, 'a new version is current';
    for my $slug (qw( holds_one holds_two holds_until no_schema )) {
        my ( $old, $new, @more ) = entitlements( $db, holder_tenant_id => $id{$slug} )->@*;
        my ($then) = $was{$slug}->@*;
        is_deeply [ $old->@{qw( id offer_version_id state starts ended_reason )} ], [ $then->{id}, $v6, 'expired', $then->{starts}, 'superseded by Solo v7' ], "$slug: the old one ended";
        is_deeply [ $new->@{qw( offer_version_id state payment_plan_id terms_version ends )} ], [ $v7, 'active', $then->@{qw( payment_plan_id terms_version ends )} ], '... the new one goes on, as agreed, for as long';
        is $new->{starts}, $old->{ends}, '... from that instant';
        is_deeply \@more, [], '... and there is no third';
    }
    my ( $old, $new ) = entitlements( $db, holder_tenant_id => $id{holds_later} )->@*;
    ( $old, $new ) = ( $new, $old ) if $old->{state} eq 'active';
    is $old->{state}, 'expired', 'one that has not begun ended before it began';
    is_deeply [ $new->@{qw( offer_version_id state starts ends )} ], [ $v7, 'active', $was{holds_later}[0]->@{qw( starts ends )} ], '... and the new one begins and ends when that would have';
    my @theirs = entitlements( $db, holder_user_id => $person )->@*;
    is_deeply [ sort map {"$_->{offer_version_id} $_->{state}"} @theirs ], [ sort "$v6 expired", "$v7 active" ], 'a person who holds it moves too';
    is_deeply entitlements( $db, holder_tenant_id => $id{$_} ), $was{$_}, "$_: nothing has changed" for qw( ended_before over_already holds_none );
    is $db->query( 'SELECT count(*) FROM registry.entitlements WHERE offer_version_id = ? AND holder_tenant_id = (SELECT id FROM registry.tenants WHERE slug = ?)', $v7, 'registry' )->array->[0], 0,
        'and the platform holds no Solo';
    $db->disconnect;
};

subtest 'every admin menu gets the entry' => sub {
    is_deeply [ $NEW_HOME->{menu}[-1], scalar @old_menu ], [ { slug => 'page-editor', label => 'Pages', group => 'Site' }, 9 ], 'the YAML has it last';
    my ( $uri, $db ) = before('menus');
    tenant( $db, $_ ) for qw( holds_solo no_solo select no_workflows );    # one has a word of SQL for a name
    holds( $db, current($db)->{id}, $OPEN, holder_tenant_id => $db->query(q{SELECT id FROM registry.tenants WHERE slug = 'holds_solo'})->array->[0] );
    tenant( $db, 'no_schema', 0 );
    tenant( $db, 'no_tables', 0 );
    $db->query('CREATE SCHEMA no_tables');
    dashboard( $db, $_ ) for qw( registry holds_solo no_solo select );

    unlike sqitch_ok( 'it deploys', $uri, 'deploy', '--verify', @TO_CHANGE ), qr/NOTICE/, '... with nothing to say of a default menu, or of a tenant without one';
    for my $schema (qw( registry holds_solo no_solo select )) {
        is_deeply home( $db, $schema ), $NEW_HOME, "$schema: the menu is what the YAML gives a fresh install";
        is_deeply home( $db, $schema, 'admin-dashboard', 'later' ), $OLD_HOME, '... on the first step alone';
        is_deeply home( $db, $schema, 'another' ), $OLD_HOME, '... of this workflow alone';
    }
    $db->disconnect;
};

subtest 'a menu that was changed is kept and named' => sub {
    my ( $uri, $db ) = before('kept');
    my $entry = $NEW_HOME->{menu}[-1];
    my %kept  = (
        other_order => { %$OLD_HOME, menu => [ reverse @old_menu ] },
        one_less    => { %$OLD_HOME, menu => [ @old_menu[ 1 .. $#old_menu ] ] },
        one_more    => { %$OLD_HOME, menu => [ @old_menu, { slug => 'our-own', label => 'Ours', group => 'Site' } ] },
        other_word  => { %$OLD_HOME, menu => [ { $old_menu[0]->%*, label => 'Today' }, @old_menu[ 1 .. $#old_menu ] ] },
        other_key   => { %$OLD_HOME, home_rank => 11 },
        no_menu     => { home_for => ['admin'] },
        no_metadata => undef,
        has_entry   => { %$OLD_HOME, menu => [ $entry, @old_menu ] },
        is_new      => $NEW_HOME,
    );
    my %is_quiet = map { $_ => 1 } qw( has_entry is_new );
    for my $slug ( sort keys %kept ) { tenant( $db, $slug ); dashboard( $db, $slug, $kept{$slug} ) }
    dashboard( $db, 'registry', $kept{one_less} );

    my $said = sqitch_ok( 'it deploys', $uri, 'deploy', '--verify', @TO_CHANGE );
    for my $slug ( 'registry', sort keys %kept ) {
        is_deeply home( $db, $slug ), $kept{ $slug eq 'registry' ? 'one_less' : $slug }, "$slug: the menu is kept";
        my ($notice) = $said =~ /(NOTICE:.*$CHANGE: kept \Q$slug\E\.admin-dashboard.*)/;
        if ( $is_quiet{$slug} ) { is $notice, undef, '... and not named, because it has the entry'; next }
        like $notice // '', qr/registry home show \Q$slug\E admin-dashboard.*registry home set \Q$slug\E admin-dashboard <file>/, '... and named, with the commands that add the entry';
        like $notice // '', qr/\{ "slug": "page-editor", "label": "Pages", "group": "Site" \}/, '... and the entry';
    }

    # A revert takes the entry only out of a menu that is the new default.
    sqitch_ok( 'it reverts', $uri, 'revert', '-y', @TO_BEFORE );
    is_deeply home( $db, $_ ), $_ eq 'is_new' ? $OLD_HOME : $kept{$_}, "$_: " . ( $_ eq 'is_new' ? 'the default before' : 'still kept' ) for sort keys %kept;
    $db->disconnect;
};

subtest 'verify finds what is missing' => sub {
    my ( $uri, $db ) = before('verified');
    my $v6     = current($db)->{id};
    my $tenant = tenant( $db, 'checked' );
    dashboard( $db, $_ ) for qw( registry checked );
    sqitch_ok( 'it deploys', $uri, 'deploy', @TO_CHANGE );
    my $v7 = current($db)->{id};
    my sub verify_ok ($what) { sqitch_ok( $what, $uri, 'verify', @ONLY_THIS ); return }

    # Without the guards that keep a published version as it is.
    my sub unguarded ($do) {
        my $tx = $db->begin;
        $db->query('SET LOCAL session_replication_role = replica');
        $do->();
        $tx->commit;
        return;
    }

    # What $break broke is put back by $mend.
    my sub refused_ok ( $what, $says, $break, $mend ) {
        for ( [ $break, 0 ], [ $mend, 1 ] ) {
            my ( $do, $is_whole ) = @$_;
            unguarded($do);
            my ( $ok, $said ) = sqitch( $uri, 'verify', @ONLY_THIS );
            if ($is_whole) { ok $ok, '... and passes once that is mended' or diag $said; next }
            ok !$ok, "$what: verify fails";
            like $said, $says, '... and says so';
        }
        return;
    }
    my sub set_version ( $id, $column, $value ) { return sub { $db->query( "UPDATE registry.offer_versions SET $column = $value WHERE id = ?", $id ) } }
    my sub lists ( $name, $is_in ) {
        return sub {
            my $right = $db->query( 'SELECT id FROM registry.resources WHERE name = ?', $name )->array->[0];
            $db->query( $is_in ? 'INSERT INTO registry.offer_version_resources (offer_version_id, resource_id) VALUES (?, ?)'
                : 'DELETE FROM registry.offer_version_resources WHERE offer_version_id = ? AND resource_id = ?', $v7, $right );
        };
    }
    verify_ok('it passes as deployed');
    refused_ok( 'v7 is a draft', qr/Solo v7 is not published/, set_version( $v7, published_at => 'NULL' ), set_version( $v7, published_at => 'now()' ) );
    refused_ok( 'v6 is on offer', qr/Solo v6 is not superseded/, sub { set_version( $v7, superseded_at => 'now()' )->(); set_version( $v6, superseded_at => 'NULL' )->() },
        sub { set_version( $v6, superseded_at => 'now()' )->(); set_version( $v7, superseded_at => 'NULL' )->() } );
    refused_ok( 'no right to the editor', qr/must list \Q$EDITOR\E/, lists( $EDITOR, 0 ), lists( $EDITOR, 1 ) );
    refused_ok( 'the old right is there', qr/and not \Q$OLD\E/,     lists( $OLD,    1 ), lists( $OLD,    0 ) );
    my $left;
    refused_ok( 'a holder of v6 is left', qr/\[checked\] still hold Solo v6/, sub {
        $left = holds( $db, $v6, $OPEN, holder_tenant_id => $tenant, offer_id => $SOLO, plan_kind => 'percentage_of_sales' );
    }, sub { $db->query( q{UPDATE registry.entitlements SET in_effect = tstzrange(now() - interval '1 day', now(), '[)') WHERE id = ?}, $left ) } );
    for my $schema (qw( registry checked )) {
        refused_ok( "$schema has the old menu", qr/$schema\.admin-dashboard has the old default menu/, sub { set_home( $db, $schema, $OLD_HOME ) }, sub { set_home( $db, $schema, $NEW_HOME ) } );
    }
    for ( [ 'another menu', { %$OLD_HOME, menu => [ reverse @old_menu ] } ], [ 'no metadata', undef ] ) {
        my ( $what, $home ) = @$_;
        set_home( $db, 'checked', $home );
        verify_ok("it passes with $what, which the deploy kept");
    }

    # As a later version of Solo will leave it.
    unguarded( set_version( $v7, superseded_at => 'now()' ) );
    verify_ok('it passes after a later version');
    $db->disconnect;
};

subtest 'it reverts and deploys again' => sub {
    my ( $uri, $db ) = before('reverted');
    tenant( $db, $_ ) for qw( was_there came_later );
    dashboard( $db, $_ ) for qw( registry was_there );
    my $v6 = current($db);
    my sub rows () {
        return { map { my $table = $_; $table => $db->query("SELECT to_jsonb(x)::text FROM $table x ORDER BY 1")->arrays->flatten->to_array } map( {"registry.$_"}
            qw( resources offers offer_versions offer_version_resources offer_version_payment_plans offer_version_meters entitlements workflow_steps ) ), 'was_there.workflow_steps' };
    }
    my $before = rows();
    sqitch_ok( 'it deploys', $uri, 'deploy', '--verify', @TO_CHANGE );
    isnt encode_json( rows() ), encode_json($before), 'which changes something';
    sqitch_ok( 'it reverts', $uri, 'revert', '-y', @TO_BEFORE );
    is_deeply rows(), $before, 'and all is as it was';

    sqitch_ok( 'it deploys again', $uri, 'deploy', '--verify', @TO_CHANGE );
    is_deeply home( $db, $_ ), $NEW_HOME, "$_: the entry is in the menu again" for qw( registry was_there );
    dashboard( $db, 'came_later', $NEW_HOME );

    # The import gives the platform the right by the resource that the deploy made, so it stays.
    $db->query(q{INSERT INTO registry.workflows (name, slug, description, first_step, authored_by) VALUES ('Pages', 'page-editor', 'x', 'pages', 'registry')});
    sqitch_ok( 'it reverts after an import', $uri, 'revert', '-y', @TO_BEFORE );
    is scalar( grep { $_->{name} eq $EDITOR } resources($db)->@* ), 1, 'the right that the platform holds is still there';
    is_deeply home( $db, $_ ), $OLD_HOME, "$_: the entry is out of the menu" for qw( registry was_there came_later );

    sqitch_ok( 'it deploys once more', $uri, 'deploy', '--verify', @TO_CHANGE );
    holds( $db, current($db)->{id}, $OPEN, holder_tenant_id => $db->query(q{SELECT id FROM registry.tenants WHERE slug = 'was_there'})->array->[0] );
    my ( $ok, $said ) = sqitch( $uri, 'revert', '-y', @TO_BEFORE );
    ok !$ok, 'it does not revert once somebody holds the version';
    like $said, qr/cannot revert $CHANGE: \[was_there\] hold Solo v7/, 'and says who';
    isnt current($db)->{id}, $v6->{id}, 'which stays';
    is_deeply home( $db, 'was_there' ), $NEW_HOME, 'and so does the menu';
    $db->disconnect;
};

subtest 'a signup that overlaps the deploy' => sub {
    my $LIMIT = 60;    # seconds, for each wait here
    my ( $uri, $signup ) = before('overlap');
    my $watch = Mojo::Pg->new($uri)->db;
    my $v6    = current($signup)->{id};
    dashboard( $signup, 'registry' );

    # What Registry::DAO::Tenant->provision does, in its order. Its accept is still to come.
    my $tx = $signup->begin;
    $signup->query('LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE');
    my $tenant = tenant( $signup, 'signing_up' );
    $signup->query('SET LOCAL search_path = registry, public');    # clone_schema leaves another

    # A process of its own, which gives up when it waits too long for the lock.
    my $log = File::Temp->new;
    my $pid = fork // die "Cannot fork: $!";
    if ( !$pid ) {
        $ENV{PGOPTIONS} = "-c lock_timeout=${LIMIT}s";
        open STDOUT, '>',  "$log" or POSIX::_exit(1);
        open STDERR, '>&', \*STDOUT or POSIX::_exit(1);
        exec $^X, '-MApp::Sqitch', '-e', 'App::Sqitch->new->run(@ARGV)', 'sqitch', 'deploy', '--verify', '-t', $uri, @TO_CHANGE or POSIX::_exit(1);
    }

    # Asks again until $code gives something, the deploy ends or the time is up.
    my $status;
    my sub wait_for ($code) {
        my $end = time + $LIMIT;
        while ( time < $end ) {
            my $found = $code->();
            return $found if $found;
            return 0      if defined $status;
            $status = $? if waitpid( $pid, WNOHANG ) == $pid;
            sleep 0.05;
        }
        return 0;
    }
    ok wait_for( sub { $watch->query(q{SELECT count(*) FROM pg_locks WHERE relation = 'registry.tenants'::regclass AND NOT granted})->array->[0] } ), 'the deploy waits for the signup';
    is current($signup)->{id}, $v6, '... which finds the version that it was shown';
    holds( $signup, $v6, q{tstzrange(now(), NULL, '[)')}, holder_tenant_id => $tenant );
    $signup->query( q{SELECT registry.copy_workflow(dest_schema => 'signing_up', workflow_id => id) FROM registry.workflows WHERE slug = 'admin-dashboard'} );
    is_deeply home( $signup, 'signing_up' ), $OLD_HOME, '... and copies the old menu';
    $tx->commit;
    ok wait_for( sub { defined $status } ), 'then the deploy ends';
    if ( !defined $status ) {
        kill KILL => $pid;
        waitpid $pid, 0;
        $status = $?;
    }
    is( $status, 0, '... and is verified' ) or diag path("$log")->slurp;

    is_deeply home( $watch, 'signing_up' ), $NEW_HOME, 'the new tenant has the new menu';
    my $v7 = current($watch)->{id};
    isnt $v7, $v6, 'and of the new version';
    is_deeply [ map { $_->{offer_version_id} } grep { $_->{state} eq 'active' } entitlements( $watch, holder_tenant_id => $tenant )->@* ], [$v7], '... holds that alone';
    $_->disconnect for $signup, $watch;
};

done_testing;
