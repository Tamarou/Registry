#!/usr/bin/env perl
# ABOUTME: sql/test-schema.sql must match what sql/deploy/ actually produces.
# ABOUTME: Every bare `prove` run grades the committed dump, not the migrations.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Postgres;
use Test::Registry::DB ();
use App::Sqitch;
use File::Temp qw(tempdir);
use File::Spec;
use Mojo::Pg;
use Registry::DAO::Tenant;

# The dump is a generated artefact that goes stale in silence. `make test`
# regenerates it through its sql/deploy/*.sql dependency, but CI runs a bare
# `carton exec prove -lr t/` and every documented single-file invocation is bare
# too -- so the schema under test is whatever was last committed. That is not
# hypothetical: this file exists because the committed dump once carried
# `WHERE (status <> 'cancelled')` for several commits after the deploy script
# had moved to `IS DISTINCT FROM`, and was missing a table, while the suite ran
# green against it.
#
# BOTH sides are re-dumped here, by the same binary against the same server, in
# this run. Comparing a fresh dump against the committed FILE looks simpler and
# is wrong: pg_dump's output is version-specific, so a dump written on 18.4
# begins `SET transaction_timeout = 0`, a parameter that does not exist on 14,
# and the comparison diverges at line 4 of the preamble on a schema that is
# perfectly current. That is not hypothetical either -- it is how this file
# first failed in CI, which runs postgres:14 while this workstation runs 18.4.
# Round-tripping the committed dump through a database cancels every
# version-specific rendering difference and leaves only real divergence.
#
# The obvious gate -- `make test-schema && git diff --exit-code` -- cannot work,
# because generate_dump dumps seed rows whose UUIDs and timestamps are fresh on
# every run. So compare the DDL only, plus a stable projection of the money seed.

# Borrowed, not copied. This file must dump with whatever `make test-schema`
# writes with; a second search order that drifts from that one makes every
# comparison below a permanent false failure on the host where they disagree.
sub pg_tool ($tool) { Test::Registry::DB::_find_pg_tool($tool) }

sub ddl_only ($path) {
    open my $fh, '<', $path or die "open $path: $!";
    my @ddl;
    my $in_copy = 0;
    while ( my $line = <$fh> ) {
        # COPY payloads carry gen_random_uuid()/now() values that differ on
        # every regeneration. The DDL is what this comparison is about; the
        # money seed is graded separately below.
        if ($in_copy) { $in_copy = 0 if $line =~ /\A\\\.\s*\z/; next }
        $in_copy = 1, next if $line =~ /\ACOPY .* FROM stdin;/;

        # Also dropped here: \restrict carries a per-dump random nonce, so the
        # two sides never match on it, and transaction_timeout is absent from
        # the committed artefact but present in a fresh dump.
        next if Test::Registry::DB::is_nonportable_line($line);

        # Column 0 for comments, for the same reason the portability filter is
        # anchored: pg_dump's own annotations are unindented, while plpgsql
        # bodies carry indented comment lines that are content. Stripping those
        # from both sides makes drift on them invisible here.
        next if $line =~ /\A--/;
        # Blank lines stay unanchored -- a blank line is blank wherever it sits,
        # and pg_dump's spacing between statements is not drift worth grading.
        next if $line =~ /\A\s*\z/;
        push @ddl, $line;
    }
    return \@ddl;
}

my $committed = File::Spec->catfile(qw(sql test-schema.sql));
ok -s $committed, 'the committed dump exists and is not empty' or do { done_testing; exit };

my $pg_dump = pg_tool('pg_dump');
my $psql    = pg_tool('psql');
my $tmp     = tempdir( CLEANUP => 1 );

sub dump_to ($uri, $name) {
    my $out = File::Spec->catfile( $tmp, $name );
    system("$pg_dump '$uri' > '$out' 2>/dev/null") == 0 or die "pg_dump failed";
    return $out;
}

my $load_seq = 0;

sub load_into ($uri, $file) {
    # ON_ERROR_STOP, or the `or die` below is decoration: psql exits 0 even when
    # every statement in the file failed. Without it a dump that will not load
    # shows up as the DDL comparison failing with "run `make test-schema`" --
    # the wrong instruction for the wrong cause, on the one test whose job is to
    # diagnose exactly this artefact.
    #
    # Which then requires dropping pg_dump's preamble SETs. They are session
    # settings that cannot affect the resulting schema, and they are the one
    # part of a dump that is not portable across majors: a dump written on 18.4
    # opens with `SET transaction_timeout = 0`, and PostgreSQL 14 -- which CI
    # runs -- rejects it as an unrecognized parameter. Measured against 14, that
    # line is the ONLY statement in the committed dump that fails; every piece
    # of DDL loads. Both sides get their preamble from the re-dump anyway, so
    # discarding it here costs the comparison nothing.
    my $portable = File::Spec->catfile( $tmp, 'portable-' . $load_seq++ . '.sql' );
    open my $in,  '<', $file     or die "open $file: $!";
    open my $out, '>', $portable or die "open $portable: $!";
    while ( my $line = <$in> ) {
        next if Test::Registry::DB::is_nonportable_line($line);
        print {$out} $line;
    }
    close $out;

    system( "$psql -v ON_ERROR_STOP=1 '$uri' < '$portable' >/dev/null" ) == 0
        or die "loading $file failed (see stderr above)";
}

# Both sides are compared after the SAME number of parse cycles, because
# Postgres re-renders some expressions when it re-reads them. A CHECK written
# once as
#     ANY ((ARRAY['pending'::character varying, ...])::text[])
# comes back as
#     ANY (ARRAY[('pending'::character varying)::text, ...])
# after a load-and-dump. Both spellings mean the same thing, so a side that has
# been through one more round trip than the other diverges on a schema that is
# perfectly current.
#
# Side A: the migrations, dumped, reloaded, dumped again.
my $migrated = test_postgresql();
App::Sqitch->new->run( 'sqitch', 'deploy', '-t', $migrated->uri );

my $migrated_rt = test_postgresql();
load_into( $migrated_rt->uri, dump_to( $migrated->uri, 'from-migrations.sql' ) );

# Side B: the committed dump -- itself already a first-generation dump -- loaded
# and dumped once, which is the same one cycle side A just took.
my $restored = test_postgresql();
load_into( $restored->uri, $committed );

my $fresh = ddl_only( dump_to( $migrated_rt->uri, 'migrations-rt.sql' ) );
my $have  = ddl_only( dump_to( $restored->uri,    'committed-rt.sql' ) );

is scalar @$have, scalar @$fresh,
    'the committed dump has as many DDL lines as a fresh deploy produces';

my $first_diff;
for my $i ( 0 .. ( @$fresh > @$have ? $#$fresh : $#$have ) ) {
    my ( $a, $b ) = ( $fresh->[$i], $have->[$i] );
    next if defined $a && defined $b && $a eq $b;
    $first_diff = $i;
    last;
}

ok !defined $first_diff,
    'sql/test-schema.sql is current with sql/deploy/ -- run `make test-schema`'
    or diag sprintf
        "first divergence at DDL line %d\n  deploy produces: %s  committed has:  %s",
        $first_diff + 1,
        $fresh->[$first_diff] // "(nothing -- committed dump is longer)\n",
        $have->[$first_diff]  // "(nothing -- committed dump is shorter)\n";

# DDL is not the whole artefact. The seeded offers live in a COPY block, which
# ddl_only discards by design -- and the platform's revenue-share rate is one of
# those rows. Registry's rule is that rate assertions read the DB and never a
# literal, so t/priceops/revenue-share.t reads THIS FILE. A migration that
# moves the launch rate without `make test-schema` therefore leaves both that
# test and the DDL comparison above green while the deployed rate differs:
#
#     migration says 0.025, committed dump says 0.02
#     staleness detector: PASS      rate test: PASS
#
# Measured, in that direction. So compare the money seed too -- a narrow, stable
# projection with no ids and no timestamps, which is exactly the subset the COPY
# skip exists to avoid. The rates are the offers' payment plans now; the
# pricing_plans table they once lived in is gone.
subtest 'the seeded money configuration matches what the migrations produce' => sub {
    my $projection = q{
        SELECT o.name AS offer, r.name AS resource, v.version, v.price_cents, v.currency,
               v.units_per_acceptance, v.per_booking_cap,
               (v.published_at IS NOT NULL) AS published, (v.superseded_at IS NOT NULL) AS superseded,
               v.policies::text AS policies, v.conditions::text AS conditions,
               p.id AS payment_plan, p.kind, p.fraction::text AS fraction
          FROM registry.offer_versions v
          JOIN registry.offers o    ON o.id = v.offer_id
          JOIN registry.resources r ON r.id = v.resource_id
          LEFT JOIN registry.offer_version_payment_plans p ON p.offer_version_id = v.id
         ORDER BY o.name, v.version, r.name, p.id
    };

    my $from_migrations =
        Mojo::Pg->new( $migrated->uri )->db->query($projection)->hashes->to_array;
    my $from_dump =
        Mojo::Pg->new( $restored->uri )->db->query($projection)->hashes->to_array;

    ok scalar @$from_migrations, 'the migrations seed at least one offer version'
        or return;
    ok scalar( grep { defined $_->{fraction} } @$from_migrations ),
        'and at least one of them carries a revenue-share rate';
    is_deeply $from_dump, $from_migrations,
        'the committed dump seeds the same offers, rates and prices as sql/deploy/'
        or diag 'run `make test-schema` -- a rate assertion that reads the DB is '
              . 'reading this dump, not the migrations';
};

# A data-only migration changes no DDL and seeds no offer, so neither check
# above sees a dump regenerated before it. Its sqitch.changes row does: the
# dump records every change a fresh deploy does.
subtest 'the committed dump records every change a fresh deploy records' => sub {
    my $changes = q{SELECT change FROM sqitch.changes WHERE project = 'registry' ORDER BY change};
    my $from_migrations = Mojo::Pg->new( $migrated->uri )->db->query($changes)->arrays->flatten->to_array;
    my $from_dump       = Mojo::Pg->new( $restored->uri )->db->query($changes)->arrays->flatten->to_array;
    ok scalar @$from_migrations, 'a fresh deploy records its changes';
    my %dumped = map { $_ => 1 } @$from_dump;
    is_deeply [ grep { !$dumped{$_} } @$from_migrations ], [],
        'the committed dump lacks none of them -- run `make test-schema`';
};

# Step 3 of the PriceOps model: the tenant's entitlement is the one record of
# what a tenant holds, so registry.pricing_relationships is gone, and with it
# everything that hung off it -- its event log, the view over that log and
# billing_periods. clone_schema copied all of them into every tenant schema, so
# a newly provisioned tenant must not carry them either.
my @DROPPED = qw(
    pricing_relationships pricing_relationship_events
    pricing_relationship_current_state billing_periods
);
my $DROPPED_RE = join '|', @DROPPED;

my $mpg        = Mojo::Pg->new( $migrated->uri );    # held: a db outlives its Pg only weakly
my $mdb        = $mpg->db;
my $new_tenant = 'after_pricing_drop';

subtest 'tenant creation succeeds after the drop' => sub {
    my $ok = eval {
        Registry::DAO::Tenant->create( $mdb, { name => 'After Pricing Drop', slug => $new_tenant } );
        $mdb->query( 'SELECT registry.clone_schema(?)', $new_tenant );
        1;
    };
    ok $ok, 'a tenant is created and its schema cloned' or diag $@;
    ok $mdb->query( 'SELECT to_regnamespace(?) IS NOT NULL AS ok', $new_tenant )->hash->{ok},
        'and the tenant schema exists';
};

subtest 'pricing relationship tables are dropped' => sub {
    for my $schema ( 'registry', $new_tenant ) {
        for my $rel (@DROPPED) {
            ok !$mdb->query( 'SELECT to_regclass(?) IS NOT NULL AS present',
                    $mdb->dbh->quote_identifier($schema) . ".$rel" )->hash->{present},
                "$schema.$rel is gone";
        }
    }
};

# A function, trigger function or view that still names a dropped table
# deploys fine and fails only when something calls it. public is included:
# the event log's sequence guard and its point-in-time reader were created
# there, unqualified.
subtest 'no routine references a dropped pricing table' => sub {
    my $stale = $mdb->query( q{
        SELECT n.nspname || '.' || p.proname AS name
          FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = ANY (?) AND p.prosrc ~ ?
        UNION ALL
        SELECT schemaname || '.' || viewname
          FROM pg_views
         WHERE schemaname = ANY (?) AND definition ~ ?
         ORDER BY 1
    }, [ 'registry', 'public', $new_tenant ], $DROPPED_RE,
       [ 'registry', 'public', $new_tenant ], $DROPPED_RE )->arrays->map( sub { $_->[0] } )->to_array;
    is_deeply $stale, [], 'no function or view body names a dropped table'
        or diag "still referenced by: @$stale";
};


# The ten old-model tables (drop-old-after-school-tables) are gone from registry
# and, through clone_schema, from a tenant provisioned after the drop. A
# function left behind would name a table that is no longer there.
subtest 'the old after-school tables are not in a tenant created after the drop' => sub {
    my @OLD = qw(
        drop_requests transfer_requests waitlist attendance_records payment_items
        enrollments session_events session_teachers sessions pricing_plans
    );
    for my $schema ( 'registry', $new_tenant ) {
        my @left = grep {
            $mdb->query( 'SELECT to_regclass(?) IS NOT NULL AS present',
                $mdb->dbh->quote_identifier($schema) . ".$_" )->hash->{present}
        } @OLD;
        is_deeply \@left, [], "$schema has none of the ten old tables";
    }
    is_deeply $mdb->query( q{SELECT n.nspname || '.' || p.proname FROM pg_proc p
                              JOIN pg_namespace n ON n.oid = p.pronamespace
                             WHERE p.proname IN ('get_next_waitlist_position', 'pricing_plan_family_default',
                                                 'pricing_plan_terms_immutable')
                             ORDER BY 1} )->arrays->flatten->to_array,
        [], 'and no schema keeps their functions';
};


done_testing;
