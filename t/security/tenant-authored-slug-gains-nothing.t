#!/usr/bin/env perl
# ABOUTME: A tenant admin who authors a workflow under a platform page's slug gains nothing (#566): 403, no data, no run.
# ABOUTME: The page's authority is declared by the shipped template and the code list, whatever first-step class the row names.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use File::Find ();
use Test::More;
use Test::Exception;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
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

# Authors a workflow in the tenant's own schema through the shipped workflow-creation workflow,
# as #566's probe does: the new row takes workflow-creation's roles and the tenant's own run right.
sub author ( $wf_slug, @steps ) {
    my ($wc) = Registry::DAO::Workflow->find( $tdb, { slug => 'workflow-creation' } );
    my $p    = Registry::WorkflowProcessor->new( dao => $dao->connect_schema($slug) );
    my $run  = $p->new_run( $wc, { name => "Mine $wf_slug", slug => $wf_slug, description => 'authored by the tenant',
        steps => [ map { { slug => $_->[0], class => $_->[1] } } @steps ] } );
    $p->process_workflow_run_step( $run, $wc->get_step( $tdb, { slug => $_ } ), {} ) for qw( landing info complete );
    my ($authored) = Registry::DAO::Workflow->find( $tdb, { slug => $wf_slug } );
    return $authored;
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

# Stores $content as the template $name in $schema, as an operator's edit or an old copy would.
sub store_row ( $schema, $name, $content ) {
    my $q = $db->dbh->quote_identifier($schema);
    my $updated = $db->query( "UPDATE $q.templates SET content = ? WHERE name = ?", $content, $name )->rows;
    $db->query( "INSERT INTO $q.templates (name, slug, content) VALUES (?, ?, ?)", $name, lc( $name =~ s/\W+/-/gr ), $content )
        unless $updated;
    # The renderer's index of stored names is registry's.
    $db->query( 'INSERT INTO registry.templates (name, slug, content) VALUES (?, ?, ?)', $name, lc( $name =~ s/\W+/-/gr ), $content )
        unless $db->query( 'SELECT 1 FROM registry.templates WHERE name = ?', $name )->rows;
    $_->app->build_controller->db_templates->invalidate for $as_admin, $as_anon, $as_alex;
}

subtest 'refusal from a stored row is a clean 403' => sub {
    store_row( 'registry', 'probe/declares', "% page_requires('operator');\nSTORED-ROW-BODY\n" );
    my $before = length $log;

    $as_alex->get_ok('/page-probe/probe/declares')->status_is(200)->content_like( qr/STORED-ROW-BODY/,
        'the operator is served the stored row' );

    my $tx = $as_anon->ua->get('/page-probe/probe/declares');
    is $tx->res->code, 403, 'page_requires from a stored row refuses with 403';
    like $tx->res->body, qr/data-refusal/, 'the refusal page, not an empty body';
    unlike $tx->res->body, qr/STORED-ROW-BODY/, 'none of the stored row';
    unlike substr( $log, $before ), qr/already been rendered/, 'no render within a render';
};

subtest 'shadowing row without the declaration is refused' => sub {
    # A tenant schema's copy of a platform page, its declaration removed.
    my $file = Mojo::File->new('templates/tenant-signup/index.html.ep')->slurp('UTF-8');
    ( my $bare = $file ) =~ s/^% page_requires.*\n//m;
    unlike $bare, qr/page_requires/, 'the row carries no declaration';
    store_row( $slug, 'tenant-signup/index', "SHADOW-TENANT-ROW\n$bare" );
    my $tx = $as_admin->ua->get( '/page-probe/tenant-signup/index' => $host );
    is $tx->res->code, 403, 'a tenant schema row is refused through the code list';
    unlike $tx->res->body, qr/SHADOW-TENANT-ROW/, 'none of the row';

    # Registry's own row of an operator page, its declaration removed.
    my $pfre = Mojo::File->new('templates/platform-fee-refund-exception/find-payment.html.ep')->slurp('UTF-8');
    ( my $bare_pfre = $pfre ) =~ s/^% page_requires.*\n//m;
    store_row( 'registry', 'platform-fee-refund-exception/find-payment', "SHADOW-REGISTRY-ROW\n$bare_pfre" );
    $tx = $as_anon->ua->get('/page-probe/platform-fee-refund-exception/find-payment');
    is $tx->res->code, 403, 'a registry row is refused through the code list';
    unlike $tx->res->body, qr/SHADOW-REGISTRY-ROW/, 'none of the row';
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
