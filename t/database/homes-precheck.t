#!/usr/bin/env perl
# ABOUTME: homes-precheck stops the deploy on every edited copy of a home template and names each schema whose home metadata differs.
# ABOUTME: A clean database deploys; schemas without the tables pass; deploy and revert change no data; homes-precheck-remedy's advice stamps one copy.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::File qw( tempfile );
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE = 'homes-precheck';
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

my %HOME = (
    'admin-dashboard'   => 'dashboard-overview',
    'tenant-storefront' => 'program-listing',
);
my %TEMPLATE = (
    'admin-dashboard/dashboard-overview'  => '<h1>Dashboard</h1>',
    'admin-dashboard/todays_events'       => '<ul>events</ul>',
    'tenant-storefront/program-listing'   => '<h1>Programs</h1>',
    'session-checkout/payment'            => '<form>pay</form>',
);

sub tenant ($slug) {
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES (?, ?)}, "Tenant $slug", $slug );
    $db->query( q{SELECT registry.clone_schema(?)}, $slug );
}

# The two home workflows, each with today's NULL first-step metadata.
sub homes ($schema) {
    for my $wf ( sort keys %HOME ) {
        my $id = $db->query( qq{INSERT INTO "$schema".workflows (name, slug, description, first_step, roles, authored_by)
                                VALUES (?, ?, 'fixture', ?, '{admin}', 'registry') RETURNING id}, $wf, $wf, $HOME{$wf} )
            ->array->[0];
        $db->query( qq{INSERT INTO "$schema".workflow_steps (workflow_id, slug, description, class)
                       VALUES (?, ?, 'x', 'Registry::DAO::WorkflowStep')}, $id, $HOME{$wf} );
    }
}

sub set_home_metadata ( $schema, $wf, $json ) {
    $db->query( qq{UPDATE "$schema".workflow_steps st SET metadata = ?::jsonb FROM "$schema".workflows w
                   WHERE w.id = st.workflow_id AND w.slug = ? AND st.slug = w.first_step}, $json, $wf );
}

# A template row stamped as imported from $content, holding $content: an unedited copy.
# Registry's migrations already seed the storefront's template, which this replaces.
sub template ( $schema, $name, $content = $TEMPLATE{$name} ) {
    $db->query( qq{INSERT INTO "$schema".templates (name, slug, content, metadata)
                   VALUES (?, ?, ?, jsonb_build_object('imported_sha256', encode(sha256(convert_to(?, 'UTF8')), 'hex')))
                   ON CONFLICT (name) DO UPDATE SET content = excluded.content, metadata = excluded.metadata},
        $name, $name =~ s{/}{_}gr, $content, $content );
}

# An edit leaves the import stamp naming the content it replaced.
sub edit_template ( $schema, $name, $content ) {
    $db->query( qq{UPDATE "$schema".templates SET content = ? WHERE name = ?}, $content, $name );
}

sub restore_template ( $schema, $name ) {
    $db->query( qq{UPDATE "$schema".templates
                      SET content = ?, metadata = jsonb_build_object('imported_sha256', encode(sha256(convert_to(?, 'UTF8')), 'hex'))
                    WHERE name = ?}, $TEMPLATE{$name}, $TEMPLATE{$name}, $name );
}

# Every row of templates, workflows and workflow_steps in every schema that has them.
sub snapshot () {
    my %rows;
    for my $s ( @{ $db->query( q{SELECT nspname FROM pg_namespace WHERE nspname = 'registry' OR nspname LIKE 'hp\_%'
                                 ORDER BY nspname} )->arrays } ) {
        my $schema = $s->[0];
        for my $table (qw( templates workflows workflow_steps )) {
            next unless $db->query( 'SELECT to_regclass(?)', qq{"$schema".$table} )->array->[0];
            $rows{"$schema.$table"} = $db->query( qq{SELECT coalesce(json_agg(t ORDER BY t.id), '[]')::text FROM "$schema".$table t} )
                ->array->[0];
        }
    }
    return \%rows;
}

sub deployed () {
    $db->query( q{SELECT count(*) FROM sqitch.changes WHERE change = ? AND project = 'registry'}, $CHANGE )->array->[0];
}

# Runs a sqitch command with its output captured: stderr is where psql prints
# NOTICEs and errors, and stdout carries sqitch's own "not ok" on a failed
# verify, which would otherwise read as TAP. Returns ( ok, output ).
sub sqitch_captured (@args) {
    my $file = tempfile;
    open my $out, '>&', \*STDOUT or die $!;
    open my $err, '>&', \*STDERR or die $!;
    open STDOUT, '>', "$file" or die $!;
    open STDERR, '>&', \*STDOUT or die $!;
    my $ok    = eval { $sqitch->run( 'sqitch', @args ); 1 };
    my $error = $@;
    open STDOUT, '>&', $out or die $!;
    open STDERR, '>&', $err or die $!;
    return ( $ok, $file->slurp . ( $ok ? '' : "$error" ) );
}

sub deploy () { sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE ) }
sub revert () { sqitch_captured( 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" ) }

homes('registry');
template( 'registry', $_ ) for sort keys %TEMPLATE;

tenant($_) for qw( hp_copy hp_stale hp_other hp_empty hp_none );
for my $t (qw( hp_copy hp_stale hp_other hp_empty )) {
    homes($t);
    template( $t, $_ ) for sort keys %TEMPLATE;
}
set_home_metadata( 'hp_empty', 'admin-dashboard', '{}' );

# An unedited copy of an older registry version: deploy refreshes it, so it is no edit.
$db->query( q{DELETE FROM hp_stale.templates WHERE name = 'admin-dashboard/dashboard-overview'} );
template( 'hp_stale', 'admin-dashboard/dashboard-overview', '<h1>Old dashboard</h1>' );

# A tenant's edit of a template that belongs to no home is not this check's business.
edit_template( 'hp_copy', 'session-checkout/payment', '<form>our own pay</form>' );

# A tenant row whose schema has no tables at all.
$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'hp_bare')} );
$db->query( q{CREATE SCHEMA hp_bare} );

my $before = snapshot();
my ( $ok, $out ) = deploy();

subtest 'a clean database deploys' => sub {
    ok $ok, 'deploys' or diag $out;
    ok deployed(), 'and the change is recorded';
    unlike $out, qr/homes-precheck:/, 'reporting nothing';
    is_deeply snapshot(), $before, 'having changed no row';
    my ( $vok, $vout ) = sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE );
    ok $vok, 'which verifies' or diag $vout;
};

subtest 'schemas without the tables deploy' => sub {
    ok $ok, 'with a schema lacking the tables and one lacking the home workflows' or diag $out;
    unlike $out, qr/hp_(?:bare|none)/, 'neither is named';
};

subtest 'null metadata is the default' => sub {
    unlike $out, qr/(?:registry|hp_copy)\.(?:admin-dashboard|tenant-storefront)/, 'NULL home metadata is not reported';
    unlike $out, qr/hp_empty/, 'nor is an empty object';
};

subtest 'revert changes no data' => sub {
    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    ok !deployed(), 'the change is no longer recorded';
    is_deeply snapshot(), $before, 'every row is as it was';
};

subtest 'a tenant with differing home metadata deploys with a NOTICE naming it' => sub {
    set_home_metadata( 'hp_other', 'tenant-storefront', '{"home_for": ["parent"]}' );
    my $snap = snapshot();
    my ( $dok, $dout ) = deploy();
    ok $dok, 'deploys' or diag $dout;
    like $dout, qr/NOTICE:.*homes-precheck:.*hp_other\.tenant-storefront/, 'naming the schema and workflow';
    unlike $dout, qr/hp_other\.admin-dashboard/, 'not its other home, still on the default';
    unlike $dout, qr/(?:registry|hp_copy|hp_stale)\./, 'nor any schema on the default';
    is_deeply snapshot(), $snap, 'having changed no row';
    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    set_home_metadata( 'hp_other', 'tenant-storefront', undef );
};

subtest 'an unstamped copy identical to registry\'s deploys with a NOTICE naming it' => sub {
    # refresh_tenant_copies moves only a copy whose stamp matches its content,
    # so these two would keep today's body once registry's changes.
    $db->query( q{UPDATE hp_other.templates SET metadata = NULL WHERE name = 'admin-dashboard/dashboard-overview'} );
    $db->query( q{UPDATE hp_empty.templates SET metadata = jsonb_build_object('imported_sha256', 'stale')
                   WHERE name = 'tenant-storefront/program-listing'} );
    my $snap = snapshot();
    my ( $dok, $dout ) = deploy();
    ok $dok, 'deploys: the copy is no edit' or diag $dout;
    like $dout, qr/NOTICE:.*homes-precheck:.*hp_other\.admin-dashboard\/dashboard-overview/, 'naming the unstamped copy';
    like $dout, qr/NOTICE:.*homes-precheck:.*hp_empty\.tenant-storefront\/program-listing/,
        'and the copy whose stamp names other content';
    like $dout, qr/dashboard-overview is unstamped.*`registry template import hp_other`/, 'saying how to stamp the unstamped one';
    like $dout, qr/program-listing has a stamp naming other content.*remove its imported_sha256.*`registry template import hp_empty`/,
        'and that the other stamp has to go first';
    unlike $dout, qr/(?:hp_copy|hp_stale|registry)\.[a-z-]+\//, 'nor any stamped copy';
    is_deeply snapshot(), $snap, 'having changed no row';
    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    restore_template( 'hp_other', 'admin-dashboard/dashboard-overview' );
    restore_template( 'hp_empty', 'tenant-storefront/program-listing' );
};

subtest 'raise leaves nothing behind' => sub {
    edit_template( 'hp_copy', 'admin-dashboard/dashboard-overview', '<h1>Our dashboard</h1>' );
    my $snap = snapshot();
    my ( $dok, $dout ) = deploy();
    ok !$dok, 'an edited home template stops the deploy';
    like $dout, qr/hp_copy\.admin-dashboard\/dashboard-overview/, 'naming the schema and template';
    unlike $dout, qr/(?:hp_stale|hp_other|hp_empty|registry)\.admin-dashboard/, 'and no unedited copy';
    unlike $dout, qr/session-checkout/, 'nor an edited template outside the homes';
    ok !deployed(), 'the change is not recorded';
    is_deeply snapshot(), $snap, 'no row changed in any schema';
};

subtest 'raise names every edited row' => sub {
    edit_template( 'hp_copy', 'admin-dashboard/todays_events', '<ul>our events</ul>' );
    $db->query( q{UPDATE hp_other.templates SET content = '<h1>Our programs</h1>', metadata = NULL
                   WHERE name = 'tenant-storefront/program-listing'} );
    my ( $dok, $dout ) = deploy();
    ok !$dok, 'stops the deploy';
    like $dout, qr/\Q$_\E/, "naming $_"
        for 'hp_copy.admin-dashboard/dashboard-overview', 'hp_copy.admin-dashboard/todays_events',
        'hp_other.tenant-storefront/program-listing';
    my @raises = $dout =~ /ERROR:.*homes-precheck/g;
    is scalar @raises, 1, 'in one raise';
    ok !deployed(), 'the change is not recorded';
};

subtest 'restored copies deploy' => sub {
    restore_template( 'hp_copy',  $_ ) for 'admin-dashboard/dashboard-overview', 'admin-dashboard/todays_events';
    restore_template( 'hp_other', 'tenant-storefront/program-listing' );
    my ( $dok, $dout ) = deploy();
    ok $dok, 'deploys' or diag $dout;
    ok deployed(), 'and the change is recorded';
};

# homes-precheck's advice, a bare `registry template import <tenant>`, overwrites every unstamped
# copy in the tenant that differs from its file. homes-precheck-remedy, deployed after the homes,
# names the same copies again with the command that stamps the named one alone.
my $REMEDY = 'homes-precheck-remedy';

sub templates_only ($snap) { +{ map { $_ => $snap->{$_} } grep {/\.templates\z/} keys %$snap } }

subtest 'the remedy stamps the named copy alone' => sub {
    $db->query( q{UPDATE hp_other.templates SET metadata = NULL WHERE name = 'admin-dashboard/dashboard-overview'} );
    $db->query( q{UPDATE hp_empty.templates SET metadata = jsonb_build_object('imported_sha256', 'stale')
                   WHERE name = 'tenant-storefront/program-listing'} );
    # A JSON null stamp: import_from_file reads it as no stamp and stamps the copy directly.
    $db->query( q{UPDATE hp_stale.templates SET metadata = '{"imported_sha256": null}'
                   WHERE name = 'tenant-storefront/program-listing'} );
    # The tenant's own unstamped edit, which a bare import would overwrite: no remedy names it.
    $db->query( q{UPDATE hp_copy.templates SET metadata = NULL WHERE name = 'session-checkout/payment'} );
    # A home copy edited since homes-precheck ran is the tenant's: a named import would overwrite it.
    $db->query( q{UPDATE hp_other.templates SET content = '<ul>our events</ul>', metadata = NULL
                   WHERE name = 'admin-dashboard/todays_events'} );
    my $snap = templates_only( snapshot() );

    my ( $dok, $dout ) = sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $REMEDY );
    ok $dok, 'deploys' or diag $dout;
    like $dout,
        qr/homes-precheck-remedy: hp_other\.admin-dashboard\/dashboard-overview is unstamped, so no refresh will move it; run `registry template import hp_other admin-dashboard\/dashboard-overview` to stamp this copy alone \(a bare `registry template import hp_other` would also overwrite every unstamped copy in hp_other that differs from its file\)/,
        'an unstamped copy gets the named import, and the bare import\'s wider effect is stated';
    like $dout,
        qr/homes-precheck-remedy: hp_empty\.tenant-storefront\/program-listing has a stamp naming other content, so no refresh will move it; remove its imported_sha256, then run `registry template import hp_empty tenant-storefront\/program-listing` to stamp this copy alone/,
        'a copy whose stamp names other content has the stamp removed first';
    like $dout,
        qr/homes-precheck-remedy: hp_stale\.tenant-storefront\/program-listing is unstamped.*`registry template import hp_stale tenant-storefront\/program-listing`/,
        'a JSON null stamp is advised like an absent one';
    unlike $dout, qr/homes-precheck-remedy: hp_stale\.tenant-storefront\/program-listing has a stamp/,
        'not told to remove a stamp it does not have';
    unlike $dout, qr/homes-precheck-remedy: [^\n]*session-checkout/, 'a template outside the homes is not named';
    unlike $dout, qr/homes-precheck-remedy: hp_other\.admin-dashboard\/todays_events/, 'nor a home copy edited since';
    unlike $dout, qr/homes-precheck-remedy: (?:registry|hp_copy)\./, 'nor any stamped copy, nor registry';
    my @named = $dout =~ /homes-precheck-remedy: (\S+)/g;
    is scalar @named, 3, 'naming exactly the three copies';
    is_deeply templates_only( snapshot() ), $snap, 'having changed no template';
    my ( $vok, $vout ) = sqitch_captured( 'verify', '-t', $pg->uri, '--from', $REMEDY, '--to', $REMEDY );
    ok $vok, 'which verifies' or diag $vout;

    my ( $rok, $rout ) = sqitch_captured( 'revert', '-y', '-t', $pg->uri, '--to', "$REMEDY^" );
    ok $rok, 'reverts' or diag $rout;
    is_deeply templates_only( snapshot() ), $snap, 'and the revert changes no template';
};

done_testing;
