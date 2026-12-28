#!/usr/bin/env perl
# ABOUTME: A tenant admin who authors a workflow under a platform page's slug gains nothing (#566): 403, no data, no run.
# ABOUTME: The page's authority is declared by the shipped template and the code list, whatever first-step class the row names.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use File::Find ();
use Mojo::Cache ();
use Mojo::File ();
use Test::More;
use Test::Exception;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows tenant_authored_row );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Registry::DAO::WorkflowSteps;
use Registry::Guard;
use Registry::Refusal;
use Registry::Utility::WorkflowProcessor;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
# Hundreds of requests from one address: the limiter is not what this measures.
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;

import_all_workflows($dao);

my $slug   = 'shadowtenant';
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Shadow Tenant', slug => $slug, users => [] } );
accept_solo( $db, $tenant );
my $admin = Registry::DAO::User->create( $db,
    { username => 'shadow_admin', name => 'Shadow Admin', user_type => 'staff', email => 'shadow_admin@shadow.test' } );
$tenant->add_user( $db, $admin, 0, 'admin' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $admin->id );

my $tdb      = $dao->connect_schema($slug)->db;
my $platform = Registry::DAO::Tenant->platform($db);
my $alex     = $platform->primary_user($db);
my $host     = { Host => "$slug.localhost" };

# What the app logs, so a render within a render ("A response has already been rendered") shows.
my $log = '';

# A client for the app, signed in as $user or nobody, with probe routes that render a template
# by name or inline: a page reached without the run gate, so only the page's authority stands.
sub client ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    open my $fh, '>>', \$log or die $!;
    $t->app->log->handle($fh);
    $t->app->log->level('warn');
    my $routes = $t->app->routes;
    $routes->get('/page-probe/*name')->to( cb => sub ($c) { $c->render( template => $c->param('name') ) } );
    $routes->get('/inline-probe/:which')->to( cb => sub ($c) {
        my %inline = (
            dies    => qq{% die "an ordinary failure\\n";\nORDINARY-BODY\n},
            unknown => qq{% page_requires('no_such_guard');\nUNKNOWN-GUARD-BODY\n},
        );
        $c->render( inline => $inline{ $c->param('which') } );
    } );
    # Ahead of the /:workflow catch-alls.
    unshift $routes->children->@*, splice( $routes->children->@*, -2 );
    authenticate_as( $t, $user ) if $user;
    return $t;
}

my $as_admin = client($admin);
my $as_anon  = client();
my $as_alex  = client($alex);

# A tenant-authored row under $wf_slug, as #566's probe left one. workflow-creation refuses a shipped
# slug now (#569), so the row is written directly: these pages must hold whatever row is there.
sub author ( $wf_slug, @steps ) {
    return tenant_authored_row( $tdb, $wf_slug, map { { slug => $_->[0], class => $_->[1] } } @steps );
}

# Sets the class the tenant's row names for its first step.
sub set_first_class ( $workflow, $class ) {
    $tdb->query( 'UPDATE workflow_steps SET class = ? WHERE workflow_id = ? AND slug = ?',
        $class, $workflow->id, $workflow->first_step($tdb)->slug );
}

sub runs_of ($workflow) {
    return $tdb->query( 'SELECT count(*) FROM workflow_runs WHERE workflow_id = ?', $workflow->id )->array->[0];
}

# Every step class shipped, read from the tree, and the base class a row may name instead.
my @classes = ('Registry::DAO::WorkflowStep');
File::Find::find( { no_chdir => 1, wanted => sub {
    return unless m{\.pm\z};
    push @classes, ( $File::Find::name =~ s{\Alib/}{}r =~ s{\.pm\z}{}r =~ s{/}{::}gr );
} }, 'lib/Registry/DAO/WorkflowSteps' );
@classes = sort @classes;
cmp_ok scalar @classes, '>', 60, 'every shipped step class is read from the tree';

# The workflow slugs of the pages the code list marks, each with a first step named for one of its
# own shipped templates, so a run would render that page.
my %audited_slug;
for my $name ( sort keys %Registry::Guard::PAGE_AUTHORITY ) {
    my ( $wf, $page ) = split m{/}, $name, 2;
    next if $page =~ /\A_/;
    push $audited_slug{$wf}->@*, $page eq 'index' ? 'landing' : $page;
}

# A refused page: 403 and none of the page.
sub refused_ok ( $tx, $what ) {
    is $tx->res->code, 403, "$what: 403";
    my $body = $tx->res->body;
    $body =~ s{<form id="sign-out"[^>]*>}{};    # the shell's own, on every page
    unlike $body, qr/<form|Welcome to|\bplan\b/i, "$what: none of the page" or diag $body;
}

my $signup;

subtest 'the #566 probe: a tenant-authored tenant-signup row is refused' => sub {
    is $as_admin->ua->get( '/tenant-signup' => $host )->res->code, 403, 'before the row exists: 403';
    $signup = author( 'tenant-signup',
        [ landing => 'Registry::DAO::WorkflowSteps::SignupPlace' ], [ profile => 'Registry::DAO::WorkflowStep' ] );
    ok $signup, 'the tenant admin authored a tenant-signup row in the tenant schema';
    is $signup->authored_by, $slug, 'authored by the tenant';
    refused_ok( $as_admin->ua->get( '/tenant-signup' => $host ), 'first step SignupPlace' );
    set_first_class( $signup, 'Registry::DAO::WorkflowStep' );
    refused_ok( $as_admin->ua->get( '/tenant-signup' => $host ), 'first step the base WorkflowStep' );
};

subtest 'every first-step class is refused' => sub {
    for my $class (@classes) {
        set_first_class( $signup, $class );
        refused_ok( $as_admin->ua->get( '/tenant-signup' => $host ), $class );
    }
    is runs_of($signup), 0, 'no run was started for any of them';
};

subtest 'every audited page refuses every class' => sub {
    ok exists $audited_slug{$_}, "the code list marks $_"
        for qw( tenant-signup platform-fee-refund-exception
                platform-tenants platform-revenue platform-usage platform-runbook platform-settings );
    for my $wf ( sort keys %audited_slug ) {
        # A tenant whose plan copied the platform's row has it under another slug, as a tenant
        # without the copy would: the slug is then free for the tenant to author.
        $tdb->query( q{UPDATE workflows SET slug = slug || '-held' WHERE slug = ? AND authored_by IS DISTINCT FROM ?}, $wf, $slug );
        my ($row) = Registry::DAO::Workflow->find( $tdb, { slug => $wf } );
        $row //= author( $wf, map { [ $_ => 'Registry::DAO::WorkflowStep' ] } $audited_slug{$wf}->@* );
        ok $row && $row->authored_by eq $slug, "a tenant-authored $wf row";
        for my $class (@classes) {
            set_first_class( $row, $class );
            refused_ok( $as_admin->ua->get( "/$wf" => $host ), "$wf with $class" );
        }
        is runs_of($row), 0, "no run of the tenant's $wf row";
    }
};

subtest 'tenant-authored platform-dashboard is refused' => sub {
    ok exists $audited_slug{'platform-dashboard'}, 'the code list marks the platform home';
    my ($row) = Registry::DAO::Workflow->find( $tdb, { slug => 'platform-dashboard' } );
    $row //= author( 'platform-dashboard', [ landing => 'Registry::DAO::WorkflowSteps::Home' ] );
    is $row->authored_by, $slug, 'a tenant-authored platform-dashboard row';
    set_first_class( $row, 'Registry::DAO::WorkflowSteps::Home' );
    # Claiming the tenant's admins as a home, with a menu, as the platform's row does.
    $tdb->query( q{UPDATE workflow_steps SET metadata = ?::jsonb WHERE workflow_id = ? AND slug = ?},
        { json => { home_for => ['admin'], home_rank => -1, menu => [ { slug => 'user-creation', label => 'People' } ] } },
        $row->id, $row->first_step($tdb)->slug );
    my $tx = $as_admin->ua->get( '/platform-dashboard' => $host );
    refused_ok( $tx, 'platform-dashboard with Home' );
    unlike $tx->res->body, qr/data-home|home-menu|data-home-panel/, 'none of the home';
    is runs_of($row), 0, 'no run of it';
};

# Stores $content as the template $name in registry and in the tenant, as an operator's edit or an old copy would.
sub store_row ( $name, $content ) {
    for my $schema ( 'registry', $slug ) {
        my $q = $db->dbh->quote_identifier($schema);
        $db->query( "INSERT INTO $q.templates (name, slug, content) VALUES (?, ?, ?) ON CONFLICT (name) DO UPDATE SET content = EXCLUDED.content",
            $name, lc( $name =~ s/\W+/-/gr ), $content );
        is $db->query( "SELECT content FROM $q.templates WHERE name = ?", $name )->array->[0], $content, "$schema holds a row $name";
    }
}

# Runs $code with these template files, { name => text }, ahead of the shipped ones.
sub with_files ( $files, $code ) {
    my $folder = Mojo::File::tempdir;
    $folder->child("$_.html.ep")->tap( sub { $_->dirname->make_path } )->spew( $files->{$_}, 'UTF-8' ) for keys %$files;
    my @renderers = map { $_->app->renderer } $as_admin, $as_anon, $as_alex;

    # A renderer keeps the names it found and each page it compiled.
    my sub look_again () { $_->cache( Mojo::Cache->new )->warmup for @renderers }
    unshift $_->paths->@*, "$folder" for @renderers;
    look_again();
    $code->();
    shift $_->paths->@* for @renderers;
    look_again();
}

subtest 'refusal from a page itself is a clean 403' => sub {
    store_row( 'probe/declares', "STORED-ROW-BODY\n" );
    with_files( { 'probe/declares' => "% page_requires('operator');\nFILE-BODY\n" }, sub {
        my $before = length $log;

        $as_alex->get_ok('/page-probe/probe/declares')->status_is(200)->content_is( "FILE-BODY\n", 'the operator is served the file, and nothing of the row' );

        my $tx = $as_anon->ua->get('/page-probe/probe/declares');
        is $tx->res->code, 403, 'page_requires in a page that is not listed refuses with 403';
        like $tx->res->body, qr/data-refusal/, 'the refusal page, not an empty body';
        unlike $tx->res->body, qr/FILE-BODY|STORED-ROW-BODY/, 'none of the page, nor of the row';
        unlike substr( $log, $before ), qr/already been rendered/, 'no render within a render';
    } );
};

subtest 'a page without the declaration is refused, and a row that shadows it is ignored' => sub {
    my %page = (
        'tenant-signup/index'                        => [ $as_admin, $host, $as_anon, '/tenant-signup' ],
        'platform-fee-refund-exception/find-payment' => [ $as_anon, {}, $as_alex, '/platform-fee-refund-exception' ],
    );
    for my $name ( sort keys %page ) {
        my ( $refused, $at, $admitted, $path ) = $page{$name}->@*;
        ( my $bare = Mojo::File->new("templates/$name.html.ep")->slurp('UTF-8') ) =~ s/^% page_requires.*\n//m;
        unlike $bare, qr/page_requires/, "$name: its declaration is removed";

        store_row( $name, "SHADOW-ROW\n$bare" );
        my $tx = $refused->ua->get( "/page-probe/$name" => $at );
        is $tx->res->code, 403, "$name: with such a row, 403";
        unlike $tx->res->body, qr/SHADOW-ROW/, "$name: none of the row";
        $admitted->get_ok($path)->status_is(200)->element_exists('form')->content_unlike( qr/SHADOW-ROW/, "$name: whoever may see the page sees the file" );

        with_files( { $name => "SHADOW-FILE\n$bare" }, sub {
            my $tx = $refused->ua->get( "/page-probe/$name" => $at );
            is $tx->res->code, 403, "$name: a file without the declaration is refused through the code list";
            unlike $tx->res->body, qr/SHADOW-FILE/, "$name: none of the file";
            $admitted->get_ok($path)->status_is(200)->content_like( qr/SHADOW-FILE/, "$name: the file was there to be shown" );
        } );
    }
};

subtest 'only the refusal class becomes 403' => sub {
    my $tx = $as_admin->ua->get( '/inline-probe/dies' => $host );
    is $tx->res->code, 500, 'an ordinary error in a template is still a 500, not a refusal';
    unlike $tx->res->body, qr/data-refusal/, 'the exception page, not the refusal';
};

subtest 'unknown predicate fails closed' => sub {
    my $tx = $as_alex->ua->get('/inline-probe/unknown');
    is $tx->res->code, 403, 'an unknown guard name refuses even the platform admin';
    unlike $tx->res->body, qr/UNKNOWN-GUARD-BODY/, 'and never renders the page';
    isa_ok Registry::Guard::refusal( $db, { tenant => 'registry' }, 'no_such_guard' ), 'Registry::Refusal';
    isa_ok Registry::Guard::refusal( $db, { tenant => 'registry' }, undef ), 'Registry::Refusal';
};

my $SIGNUP = 'Registry::DAO::WorkflowSteps::SignupPlace';

subtest 'landing_data without a requester refuses' => sub {
    isa_ok $SIGNUP->landing_data( $db, {} ), 'Registry::Refusal', 'no requester';
    isa_ok $SIGNUP->landing_data( $db, {}, requester => undef ), 'Registry::Refusal', 'an undefined requester';
    my $tenants_admin = { user => { id => $admin->id }, role => 'admin', tenant => $slug };
    isa_ok $SIGNUP->landing_data( $db, {}, requester => $tenants_admin ), 'Registry::Refusal',
        "a requester whose tenant is not the schema's";
    isa_ok $SIGNUP->landing_data( $tdb, {}, requester => $tenants_admin ), 'Registry::Refusal',
        'a requester on a tenant that is not the platform';
    is ref $SIGNUP->landing_data( $db, {}, requester => { user => undef, role => undef, tenant => 'registry' } ), 'HASH',
        'the platform request gets its page data';
};

subtest 'refused requester gets no data' => sub {
    my $refused = $SIGNUP->landing_data( $tdb, {}, requester => { user => { id => $admin->id }, role => 'admin', tenant => $slug } );
    isa_ok $refused, 'Registry::Refusal', 'SignupPlace landing_data';
    isnt ref $refused, 'HASH', 'which carries no data keys';

    my $run = $signup->new_run( $tdb, {} );
    for my $class ( $SIGNUP, map {"Registry::DAO::WorkflowSteps::$_"} qw( TenantPayment RegisterTenant ) ) {
        set_first_class( $signup, $class );
        my $step = $signup->first_step($tdb);
        is ref $step, $class, "the row's first step is a $class";
        my $data;
        throws_ok { $data = $step->prepare_template_data( $tdb, $run, {} ) } 'Registry::Refusal',
            "$class prepare_template_data refuses in a tenant schema";
        ok !defined $data, '...and returns nothing';
        throws_ok { $step->process( $tdb, {}, $run ) } 'Registry::Refusal', "$class process refuses";
    }

    for my $class ( map {"Registry::DAO::WorkflowSteps::AttendanceCheck::$_"}
                    qw( TenantProcessor MissingAttendanceProcessor UpcomingEventProcessor ) ) {
        set_first_class( $signup, $class );
        throws_ok { $signup->first_step($tdb)->process( $tdb, {}, $run ) } 'Registry::Refusal',
            "$class sweeps nothing from a tenant schema";
    }
    ok !exists $run->data->{tenant_schemas}, 'no tenant list reached the run';
    my $fresh = Registry::DAO::WorkflowRun->find( $tdb, { id => $run->id } );
    ok !exists $fresh->data->{tenant_schemas}, 'nor the stored run';

    my $found = Registry::DAO::WorkflowSteps::FindTenantPayment->locate( $tdb,
        { __tenant_slug => $slug, user_id => $admin->id }, 'registry', '00000000-0000-0000-0000-000000000000' );
    is_deeply [ keys %$found ], ['error'], 'FindTenantPayment answers a tenant admin with its refusal alone';
};

subtest 'post past the landing page is refused' => sub {
    set_first_class( $signup, $SIGNUP );
    my $tenants = $db->query('SELECT count(*) FROM registry.tenants')->array->[0];
    my $users   = $db->query('SELECT count(*) FROM registry.users')->array->[0];
    my $runs    = runs_of($signup);

    $as_admin->post_ok( '/tenant-signup' => $host => form => { name => 'Stolen', admin_email => 'x@shadow.test' } )
        ->status_is(403);
    $as_admin->post_ok( '/tenant-signup/00000000-0000-4000-8000-000000000000/landing' => $host => form => { name => 'Stolen' } );
    ok $as_admin->tx->res->code =~ /\A40[34]\z/, 'a post to its first step is refused';

    is runs_of($signup), $runs, 'no run';
    is $db->query('SELECT count(*) FROM registry.tenants')->array->[0], $tenants, 'no tenant';
    is $db->query('SELECT count(*) FROM registry.users')->array->[0], $users, 'no user';
};

subtest 'htmx and json refusals carry no content' => sub {
    my $tx = $as_admin->ua->get( '/tenant-signup' => { %$host, 'HX-Request' => 'true' } );
    refused_ok( $tx, 'HX-Request' );
    $tx = $as_admin->ua->get( '/tenant-signup' => { %$host, Accept => 'application/json' } );
    refused_ok( $tx, 'Accept: application/json' );
    is_deeply $tx->res->json, { error => 'Forbidden' }, 'the JSON refusal';
};

subtest 'platform signup still renders' => sub {
    $as_anon->get_ok('/tenant-signup')->status_is(200)->element_exists('form', 'the signup form');
};

subtest "a tenant's own workflow under a slug registry lacks still runs" => sub {
    ok !Registry::DAO::Workflow->find( $db, { slug => 'shadow-own-page' } ), 'registry has no such slug';
    my $own = author( 'shadow-own-page', [ landing => 'Registry::DAO::WorkflowStep' ], [ done => 'Registry::DAO::WorkflowStep' ] );
    $as_admin->post_ok( '/shadow-own-page' => $host )->status_is(302);
    is runs_of($own), 1, 'the run started';
};

unlike $log, qr/already been rendered/, 'no render within a render anywhere';

done_testing;
