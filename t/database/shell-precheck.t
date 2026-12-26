#!/usr/bin/env perl
# ABOUTME: shell-precheck stops the deploy on every edited template copy that names a layout the shell removes or uses an app.css section 13 class.
# ABOUTME: Seeds edited, skipped, unstamped and other-stamp copies across tenant schemas; a clean database deploys and nothing changes.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Test::Registry::UtilityClasses qw( utility_classes );
use Mojo::File qw( tempfile );
use Mojo::Pg;
use POSIX ();
use experimental 'signatures';

my $CHANGE = 'shell-precheck';
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

# Registry's templates as the old layouts have them: most name a layout the shell
# removes and some use section 13's utility classes. Unedited copies of these are
# what the refresh of the time moves onto the shell, so they are no edit.
my %TEMPLATE = (
    'admin-dashboard/dashboard-overview' => <<~'EP',
        % layout 'dashboard';
        % title 'Dashboard';
        <section class="dashboard-grid">
          <div class="d-flex justify-between mb-4"><h1>Overview</h1></div>
        </section>
        EP
    'teacher/attendance' => <<~'EP',
        % layout 'teacher', title => 'Attendance';
        <div class="attendance-list"><%= include 'teacher/_roster' %></div>
        EP
    'tenant-storefront/program-listing' => <<~'EP',
        % layout 'default';
        <div class="card"><h1>Programs</h1></div>
        EP
    'messages/index' => <<~'EP',
        % layout 'default';
        <ul class="message-list"></ul>
        EP
    'session-checkout/payment' => <<~'EP',
        % extends 'layouts/workflow';
        <form class="workflow-form">pay</form>
        EP
);

my @TENANTS = qw( sp_north sp_south sp_east );

# What followed each import of registry's templates when this change was deployed: a tenant's
# copy that still holds what its stamp names takes registry's content, and its stamp.
sub refresh_tenant_copies () {
    my $sha = sub ($col) {"encode(sha256(convert_to($col, 'UTF8')), 'hex')"};
    $db->query( qq{
        UPDATE "$_".templates t
           SET content = r.content, metadata = t.metadata || jsonb_build_object('imported_sha256', ${\ $sha->('r.content') })
          FROM registry.templates r
         WHERE r.name = t.name AND r.content <> t.content AND t.metadata->>'imported_sha256' = ${\ $sha->('t.content') }
    } ) for @TENANTS;
}

sub tenant ($slug) {
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES (?, ?)}, "Tenant $slug", $slug );
    $db->query( q{SELECT registry.clone_schema(?)}, $slug );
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

sub set_metadata ( $schema, $name, $json ) {
    $db->query( qq{UPDATE "$schema".templates SET metadata = ?::jsonb WHERE name = ?}, $json, $name );
}

sub restore_template ( $schema, $name ) { template( $schema, $name ) }

# Every row of templates in every schema the test made, and registry's.
sub snapshot () {
    my %rows;
    for my $s ( @{ $db->query( q{SELECT nspname FROM pg_namespace WHERE nspname = 'registry' OR nspname LIKE 'sp\_%'
                                 ORDER BY nspname} )->arrays } ) {
        my $schema = $s->[0];
        next unless $db->query( 'SELECT to_regclass(?)', qq{"$schema".templates} )->array->[0];
        $rows{"$schema.templates"} = $db->query( qq{SELECT coalesce(json_agg(t ORDER BY t.id), '[]')::text FROM "$schema".templates t} )
            ->array->[0];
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

# Asserts a deploy stops, naming $row (schema.template) in its one raise, and leaves nothing behind.
sub stops_naming ( $row, $why ) {
    my $snap = snapshot();
    my ( $ok, $out ) = deploy();
    ok !$ok, 'stops the deploy';
    like $out, qr/ERROR:.*shell-precheck:.*\Q$row\E \Q$why\E/, "naming $row $why";
    ok !deployed(), 'the change is not recorded';
    is_deeply snapshot(), $snap, 'no row changed in any schema';
    return $out;
}

# ---- A realistic database: several tenants, each with its own history ----

template( 'registry', $_ ) for sort keys %TEMPLATE;
tenant($_) for @TENANTS, 'sp_none';
for my $t (@TENANTS) { template( $t, $_ ) for sort keys %TEMPLATE }

# Skipped: an edit that already left the old layout, keeping the stamp of what it replaced.
edit_template( 'sp_north', 'tenant-storefront/program-listing', <<~'EP' );
    % extends 'layouts/workflow';
    <div class="card"><h1>Our programs</h1></div>
    EP

# Skipped: an edit of a template that names no removed layout and no section 13 class.
edit_template( 'sp_north', 'session-checkout/payment', qq{% extends 'layouts/workflow';\n<form class="workflow-form">our pay</form>\n} );

# Stale: an unedited copy of an older registry version, stamped as such; refresh moves it.
template( 'sp_south', 'admin-dashboard/dashboard-overview', qq{% layout 'dashboard';\n<div class="d-flex"><h1>Old dashboard</h1></div>\n} );

# The tenant's own template, which registry has no row for, on the workflow layout.
template( 'sp_south', 'sp-south/welcome', qq{% extends 'layouts/workflow';\n<p class="welcome">Hello</p>\n} );
set_metadata( 'sp_south', 'sp-south/welcome', undef );

# Skipped: an unstamped edit (stamping predates it) off the old layout.
edit_template( 'sp_east', 'messages/index', qq{% extends 'layouts/workflow';\n<ul class="message-list compact"></ul>\n} );
set_metadata( 'sp_east', 'messages/index', undef );

# An unstamped copy identical to registry's that uses no removed layout: nothing to name.
set_metadata( 'sp_east', 'session-checkout/payment', undef );

# A tenant whose schema has no tables, and sp_none's cloned schema with its templates table gone.
$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'sp_bare')} );
$db->query( q{CREATE SCHEMA sp_bare} );
$db->query( q{DROP TABLE sp_none.templates CASCADE} );

my $before = snapshot();
my ( $ok, $out ) = deploy();

subtest 'a clean database deploys' => sub {
    ok $ok, 'deploys' or diag $out;
    ok deployed(), 'and the change is recorded';
    unlike $out, qr/shell-precheck:/, 'reporting nothing';
    is_deeply snapshot(), $before, 'having changed no row';
    my ( $vok, $vout ) = sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE );
    ok $vok, 'which verifies' or diag $vout;
};

subtest 'schemas without templates deploy' => sub {
    ok $ok, 'with a schema lacking every table and one lacking templates' or diag $out;
    unlike $out, qr/sp_(?:bare|none)/, 'neither is named';
};

subtest 'an unedited copy does not stop the deploy' => sub {
    ok $ok, 'stamped copies, a stale stamped copy and skipped edits deploy' or diag $out;
    unlike $out, qr/sp_south\.admin-dashboard/, 'the stale copy, which refresh moves, is not named';
    unlike $out, qr/sp_north\.(?:tenant-storefront|session-checkout)/, 'nor an edit off the old layout';
};

subtest 'revert changes no data' => sub {
    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    ok !deployed(), 'the change is no longer recorded';
    is_deeply snapshot(), $before, 'every row is as it was';
};

subtest 'an unstamped copy identical to registry\'s is stamped, so the refresh moves it onto the shell' => sub {
    # refresh_tenant_copies moves only a copy whose stamp matches its content. Unstamped, these
    # would keep a layout whose row remove-old-layout-rows deletes and whose file is gone.
    my %copy = (
        'sp_north.admin-dashboard/dashboard-overview' => [ undef,                       q{layout 'dashboard'; classes d-flex, justify-between, mb-4} ],
        'sp_south.teacher/attendance'                 => [ undef,                       q{layout 'teacher'} ],
        'sp_north.messages/index'                     => [ '{"imported_sha256": null}', q{layout 'default'} ],
        'sp_east.admin-dashboard/dashboard-overview'  => [ '{"imported_sha256": "stale"}', q{layout 'dashboard'; classes d-flex, justify-between, mb-4} ],
    );
    for my $row ( sort keys %copy ) {
        my ( $schema, $name ) = split /\./, $row, 2;
        set_metadata( $schema, $name, $copy{$row}[0] );
    }
    my $snap = snapshot();
    my ( $dok, $dout ) = deploy();
    ok $dok, 'deploys: the copies are no edit' or diag $dout;
    for my $row ( sort keys %copy ) {
        like $dout, qr/NOTICE:.*shell-precheck: \Q$row\E uses \Q$copy{$row}[1]\E and equals registry's; stamped it, so the refresh moves it onto the shell/,
            "names $row as stamped";
    }
    unlike $dout, qr/sp_east\.session-checkout/, 'an unstamped copy on no removed layout is not named';
    unlike $dout, qr/shell-precheck: registry\./, 'nor registry';
    my @named = $dout =~ /shell-precheck: (\S+)/g;
    is scalar @named, 4, 'naming exactly the four copies';

    my $after = snapshot();
    for my $row ( sort keys %copy ) {
        my ( $schema, $name ) = split /\./, $row, 2;
        my $r = $db->query( qq{SELECT content = ? AS same, metadata->>'imported_sha256' = encode(sha256(convert_to(content, 'UTF8')), 'hex') AS stamped
                                 FROM "$schema".templates WHERE name = ?}, $TEMPLATE{$name}, $name )->hash;
        ok $r->{same},    "$row keeps its content";
        ok $r->{stamped}, "$row is stamped with it";
    }
    my ( $vok, $vout ) = sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE );
    ok $vok, 'which verifies' or diag $vout;
    set_metadata( 'sp_south', 'teacher/attendance', undef );
    ( $vok, $vout ) = sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE );
    ok !$vok, 'verify fails on an unstamped copy that names a removed layout';
    like $vout, qr{unstamped copies would keep a removed layout: sp_south\.teacher/attendance}, 'naming it';
    $db->query( q{UPDATE sp_south.templates SET metadata = jsonb_build_object('imported_sha256', encode(sha256(convert_to(content, 'UTF8')), 'hex'))
                   WHERE name = 'teacher/attendance'} );

    # Registry's import moves its rows onto the shell, then refreshes the tenants' copies.
    my $tx = $db->begin;
    for my $name ( 'admin-dashboard/dashboard-overview', 'teacher/attendance', 'messages/index' ) {
        $db->query( q{UPDATE registry.templates SET content = ? WHERE name = ?}, qq{% layout 'app';\n<h1>$name</h1>\n}, $name );
    }
    refresh_tenant_copies();
    for my $row ( sort keys %copy ) {
        my ( $schema, $name ) = split /\./, $row, 2;
        is $db->query( qq{SELECT content FROM "$schema".templates WHERE name = ?}, $name )->array->[0], qq{% layout 'app';\n<h1>$name</h1>\n},
            "the refresh moves $row onto the shell";
    }
    undef $tx;

    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    is_deeply snapshot(), $after, 'leaving the stamps, each naming its own row\'s content';
    restore_template( split /\./, $_, 2 ) for sort keys %copy;
};

subtest 'an edited copy naming layout \'dashboard\' stops the deploy' => sub {
    edit_template( 'sp_north', 'admin-dashboard/dashboard-overview', qq{% layout 'dashboard';\n<h1>Our overview</h1>\n} );
    my $dout = stops_naming( 'sp_north.admin-dashboard/dashboard-overview', q{(layout 'dashboard')} );
    unlike $dout, qr/sp_(?:south|east)\.admin-dashboard/, 'and no unedited copy';
    restore_template( 'sp_north', 'admin-dashboard/dashboard-overview' );
};

subtest 'an edited copy using a section 13 class stops the deploy' => sub {
    edit_template( 'sp_north', 'tenant-storefront/program-listing', <<~'EP' );
        % extends 'layouts/workflow';
        <div class="card text-center"><h1>Our programs</h1></div>
        <p class='lead sr-only'>Programs</p>
        EP
    stops_naming( 'sp_north.tenant-storefront/program-listing', q{(classes sr-only, text-center)} );
    edit_template( 'sp_north', 'tenant-storefront/program-listing', <<~'EP' );
        % extends 'layouts/workflow';
        <%= link_to 'Programs' => '/programs', class => 'btn d-inline-block' %>
        <script>document.querySelector('.card').classList.toggle('d-none')</script>
        EP
    stops_naming( 'sp_north.tenant-storefront/program-listing', q{(classes d-inline-block, d-none)} );
    edit_template( 'sp_north', 'tenant-storefront/program-listing', qq{% extends 'layouts/workflow';\n<div class="card"><h1>Our programs</h1></div>\n} );
};

subtest 'catches layout spelling variants' => sub {
    for my $variant (
        [ qq{% layout "dashboard";\n}                     => 'dashboard' ],
        [ qq{% layout('teacher');\n}                      => 'teacher' ],
        [ qq{% extends 'layouts/default';\n}              => 'default' ],
        [ qq{% extends "layouts/dashboard";\n}            => 'dashboard' ],
        [ qq{% layout  'teacher', title => 'Roster';\n}   => 'teacher' ],
        [ qq{% stash layout => 'default';\n}              => 'default' ],
    ) {
        my ( $line, $layout ) = @$variant;
        edit_template( 'sp_east', 'messages/index', qq{$line<ul class="message-list compact"></ul>\n} );
        subtest $line =~ s/\n//r => sub { stops_naming( 'sp_east.messages/index', "(layout '$layout')" ) };
    }
    edit_template( 'sp_east', 'messages/index', qq{% extends 'layouts/workflow';\n<ul class="message-list compact"></ul>\n} );
};

subtest 'catches class spelling variants' => sub {
    for my $variant (
        [ qq{<p class="<%= \$hidden ? "d-none" : "" %> card">Hi</p>\n}       => 'd-none' ],
        [ qq{<p class='lead <%= \$x ? 'mb-4' : '' %>'>Hi</p>\n}              => 'mb-4' ],
        [ qq{<p class=sr-only>Hi</p>\n}                                       => 'sr-only' ],
        [ qq{<script>el.className += ' text-center';</script>\n}             => 'text-center' ],
    ) {
        my ( $line, $class ) = @$variant;
        edit_template( 'sp_east', 'messages/index', qq{% extends 'layouts/workflow';\n$line} );
        subtest $line =~ s/\n//r => sub { stops_naming( 'sp_east.messages/index', "(classes $class)" ) };
    }
    edit_template( 'sp_east', 'messages/index', qq{% extends 'layouts/workflow';\n<ul class="message-list compact"></ul>\n} );
};

subtest 'no substring false positives' => sub {
    edit_template( 'sp_east', 'messages/index', <<~'EP' );
        % extends 'layouts/workflow';
        % my $layout = 'default';
        % layout 'dashboard-wide';
        <body data-layout="dashboard">
        <ul class="message-list mb-30 text-center-wide my-d-flex sr-only-focusable p-10"></ul>
        <p>Rows use d-flex and mb-4 in the old layout.</p>
        EP
    my $snap = snapshot();
    my ( $dok, $dout ) = deploy();
    ok $dok, 'deploys' or diag $dout;
    unlike $dout, qr/shell-precheck:/, 'naming nothing';
    is_deeply snapshot(), $snap, 'having changed no row';
    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    edit_template( 'sp_east', 'messages/index', qq{% extends 'layouts/workflow';\n<ul class="message-list compact"></ul>\n} );
};

subtest 'every section 13 class is caught' => sub {
    # Section 13 is gone from app.css; its classes are frozen as it listed them.
    my @classes = sort( utility_classes() );
    is scalar @classes, 85, 'section 13 had 85';
    edit_template( 'sp_south', 'sp-south/welcome', qq{% extends 'layouts/workflow';\n<p class="welcome @classes">Hello</p>\n} );
    stops_naming( 'sp_south.sp-south/welcome', '(classes ' . join( ', ', @classes ) . ')' );
    edit_template( 'sp_south', 'sp-south/welcome', qq{% extends 'layouts/workflow';\n<p class="welcome">Hello</p>\n} );
};

subtest 'names every offending row' => sub {
    # registry's own row, edited after its import: import leaves it, so it keeps the layout.
    edit_template( 'registry', 'teacher/attendance', qq{% layout 'teacher';\n<div class="attendance-list">edited</div>\n} );
    edit_template( 'sp_north', 'admin-dashboard/dashboard-overview', qq{% layout 'dashboard';\n<h1>Our overview</h1>\n} );
    edit_template( 'sp_south', 'sp-south/welcome', qq{% extends 'layouts/workflow';\n<p class="welcome d-none">Hello</p>\n} );
    $db->query( q{UPDATE sp_east.templates SET content = ?, metadata = '{"imported_sha256": "stale"}' WHERE name = 'teacher/attendance'},
        qq{% layout 'teacher';\n<div class="attendance-list mt-2">ours</div>\n} );
    # An unedited, unstamped copy alongside them, which a deploy that went through would stamp.
    set_metadata( 'sp_south', 'messages/index', undef );
    my $snap = snapshot();
    my ( $dok, $dout ) = deploy();
    ok !$dok, 'stops the deploy';
    like $dout, qr/\Q$_\E/, "naming $_"
        for q{registry.teacher/attendance (layout 'teacher')}, q{sp_north.admin-dashboard/dashboard-overview (layout 'dashboard')},
        q{sp_south.sp-south/welcome (classes d-none)}, q{sp_east.teacher/attendance (layout 'teacher'; classes mt-2)};
    like $dout, qr/shell-precheck: 4 edited template copies/, 'counting four';
    my @raises = $dout =~ /ERROR:.*shell-precheck/g;
    is scalar @raises, 1, 'in one raise';
    unlike $dout, qr/sp_(?:south|east)\.admin-dashboard|sp_north\.(?:tenant-storefront|session-checkout)|sp_east\.messages/,
        'and no unedited copy or skipped edit';
    ok !deployed(), 'the change is not recorded';
    is_deeply snapshot(), $snap, 'no row changed in any schema';
    is $db->query(q{SELECT metadata FROM sp_south.templates WHERE name = 'messages/index'})->array->[0], undef,
        'the unedited copy is still unstamped after the raise';
};

subtest 'restored copies deploy' => sub {
    restore_template( 'sp_south', 'messages/index' );
    restore_template( 'registry', 'teacher/attendance' );
    restore_template( 'sp_north', 'admin-dashboard/dashboard-overview' );
    restore_template( 'sp_east',  'teacher/attendance' );
    edit_template( 'sp_south', 'sp-south/welcome', qq{% extends 'layouts/workflow';\n<p class="welcome">Hello</p>\n} );
    my ( $dok, $dout ) = deploy();
    ok $dok, 'deploys' or diag $dout;
    unlike $dout, qr/shell-precheck:/, 'reporting nothing';
    ok deployed(), 'and the change is recorded';
    my ( $vok, $vout ) = sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE );
    ok $vok, 'which verifies' or diag $vout;
};

# Deploys while another session edits sp_south's unstamped, unedited teacher/attendance to $ours:
# the edit holds its row while the deploy reads the copy as unedited, then commits before the
# deploy's stamp. Returns ( deployed ok, output ).
sub deploy_during_edit ($ours) {
    set_metadata( 'sp_south', 'teacher/attendance', undef );
    my $edit = Mojo::Pg->new( $pg->uri )->db;
    my $tx   = $edit->begin;
    $edit->query( q{UPDATE sp_south.templates SET content = ? WHERE name = 'teacher/attendance'}, $ours );

    my $log = tempfile;
    my $pid = fork // die "fork: $!";
    unless ($pid) {
        my ( $ok, $out ) = deploy();
        $log->spew($out);
        POSIX::_exit( $ok ? 0 : 1 );
    }
    # Until the deploy waits on the edit's row lock.
    my $edit_pid = $edit->query('SELECT pg_backend_pid()')->array->[0];
    my $waiting;
    for ( 1 .. 600 ) {
        $waiting = $db->query( q{SELECT count(*) FROM pg_stat_activity WHERE ? = ANY (pg_blocking_pids(pid))}, $edit_pid )
            ->array->[0];
        last if $waiting;
        select undef, undef, undef, 0.1;
    }
    ok $waiting, 'the deploy read the copy and waits to stamp it';
    $tx->commit;
    waitpid $pid, 0;
    return ( $? == 0, $log->slurp );
}

sub attendance_row () {
    $db->query( q{SELECT content, metadata->>'imported_sha256' AS stamp,
                         encode(sha256(convert_to(content, 'UTF8')), 'hex') AS sha
                    FROM sp_south.templates WHERE name = 'teacher/attendance'} )->hash;
}

subtest 'a copy edited while the deploy reads it, still naming a removed layout, stops the deploy' => sub {
    my ( $rok, $rout ) = revert();
    ok $rok, 'from before the change' or diag $rout;
    my $ours = qq{% layout 'teacher';\n<div class="attendance-list">edited during the deploy</div>\n};
    my ( $ok, $out ) = deploy_during_edit($ours);
    ok !$ok, 'stops the deploy';
    like $out, qr/ERROR:.*shell-precheck:.*\Qsp_south.teacher\/attendance (layout 'teacher'; edited while the deploy read it)\E/,
        'naming the copy as edited';
    ok !deployed(), 'the change is not recorded';
    my $row = attendance_row();
    is $row->{content}, $ours, 'the edit stands';
    is $row->{stamp}, undef, 'and is not stamped';
    restore_template( 'sp_south', 'teacher/attendance' );
};

subtest 'a copy edited while the deploy reads it onto the shell is left unstamped' => sub {
    my $ours = qq{% layout 'app';\n<div class="attendance-list">moved during the deploy</div>\n};
    my ( $ok, $out ) = deploy_during_edit($ours);
    ok $ok, 'the deploy goes through' or diag $out;
    like $out, qr/shell-precheck: sp_south\.teacher\/attendance changed while the deploy read it/, 'with a NOTICE naming it';
    ok deployed(), 'the change is recorded';
    my $row = attendance_row();
    is $row->{content}, $ours, 'the edit stands';
    isnt $row->{stamp} // '', $row->{sha}, 'and is not stamped as unedited';
    restore_template( 'sp_south', 'teacher/attendance' );
};

done_testing;
