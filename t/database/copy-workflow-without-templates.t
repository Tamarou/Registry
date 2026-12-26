#!/usr/bin/env perl
# ABOUTME: copy-workflow-without-templates: copy_workflow copies what it did before but no stored template, in registry and every tenant schema.
# ABOUTME: No row changes, a tenant's rows from before stay, and its copy of a workflow can still be replaced.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::Postgres;
use Mojo::File qw( tempfile );
use Mojo::Pg;
use Registry::DAO;
use Registry::DAO::Offer;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::WorkflowDivergence;

my $CHANGE = 'copy-workflow-without-templates';
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

# Registry's workflow as production holds it: each step is linked to a stored
# template, two of them to the same one, and one has an outcome definition.
my $outcome = $db->query( q{INSERT INTO registry.outcome_definitions (name, schema) VALUES ('Intake', '{"fields": []}') RETURNING id} )
    ->array->[0];
my $workflow = $db->query( q{INSERT INTO registry.workflows (name, slug, description, first_step, roles, requires_holding, authored_by)
                             VALUES ('Two doors', 'two-doors', 'In and out', 'in', '{admin,staff}', 'operator', 'registry') RETURNING id} )
    ->array->[0];
my %template = map { $_ => $db->query( q{INSERT INTO registry.templates (name, slug, content) VALUES (?, ?, 'platform') RETURNING id},
    "two-doors/$_", "two-doors-$_" )->array->[0] } qw( in out );
my $previous;
for my $step ( [qw( in in )], [qw( hall out )], [qw( out out )] ) {
    my ( $slug, $template ) = @$step;
    $previous = $db->query( q{INSERT INTO registry.workflow_steps
            (workflow_id, slug, description, class, metadata, depends_on, template_id, outcome_definition_id)
            VALUES (?, ?, ?, ?, ?::jsonb, ?, ?, ?) RETURNING id},
        $workflow, $slug, "The $slug", "Registry::DAO::WorkflowSteps::\u$slug", qq({"step": "$slug"}), $previous, $template{$template},
        $slug eq 'hall' ? $outcome : undef )->array->[0];
}

sub tenant ($slug) {
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES (?, ?)}, "Tenant $slug", $slug );
    $db->query( q{SELECT registry.clone_schema(?)}, $slug );
}

# Copies registry's workflow into $schema with the copy_workflow that schema $from holds.
sub copy_into ( $schema, $from = 'registry' ) {
    $db->query( qq{INSERT INTO "$schema".outcome_definitions SELECT * FROM registry.outcome_definitions ON CONFLICT DO NOTHING} );
    $db->query( qq{SELECT "$from".copy_workflow(?, ?)}, $schema, $workflow );
}

# All that $schema's copy holds, with step slugs in place of ids; templates apart.
sub definition ($schema) {
    return $db->query( qq{
        SELECT to_jsonb(w) - '{id,created_at,updated_at}'::text[] AS workflow,
               ( SELECT jsonb_agg( to_jsonb(s) - '{id,workflow_id,template_id,created_at,updated_at}'::text[]
                                   || jsonb_build_object( 'depends_on', d.slug ) ORDER BY s.slug )
                   FROM "$schema".workflow_steps s LEFT JOIN "$schema".workflow_steps d ON d.id = s.depends_on
                  WHERE s.workflow_id = w.id ) AS steps
          FROM "$schema".workflows w WHERE w.slug = 'two-doors'} )->expand->hashes->to_array;
}

sub linked ($schema) {
    return $db->query( qq{SELECT count(*) FROM "$schema".workflow_steps WHERE template_id IS NOT NULL} )->array->[0];
}

# Every row of the named tables of $schema, as text.
sub rows ( $schema, @tables ) {
    return { map { $_ => $db->query( qq{SELECT to_jsonb(x)::text FROM "$schema"."$_" x ORDER BY 1} )->arrays->flatten->to_array } @tables };
}
sub all_rows () { return { map { $_ => rows( $_, qw( workflows workflow_steps templates ) ) } qw( registry cw_held order ) } }

# The body of copy_workflow in each schema that has one.
sub bodies () {
    return { map { @$_ } $db->query( q{SELECT n.nspname, p.prosrc FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                                        WHERE p.proname = 'copy_workflow'} )->arrays->each };
}

# Runs a sqitch command with its output captured: stderr is where psql prints
# notices and errors, and stdout carries sqitch's own "not ok" on a failed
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
sub verify () { sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ) }

# cw_held copied the workflow before the change, and has edited a template since;
# order, whose name needs quotes, holds no copy; cw_bare's schema is empty.
tenant($_) for qw( cw_held order );
copy_into('cw_held');
$db->query( q{UPDATE cw_held.templates SET content = 'ours' WHERE name = 'two-doors/in'} );
$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'cw_bare')} );
$db->query( q{CREATE SCHEMA cw_bare} );
is linked('cw_held'), 3, 'before the change a copy brings its templates';

my ( $bodies_before, $rows_before ) = ( bodies(), all_rows() );
my ( $ok, $out ) = deploy();

subtest 'copy_workflow is replaced in registry and in every tenant, and no row changes' => sub {
    ok $ok, 'deploys, its verify included' or diag $out;
    my $bodies = bodies();
    is_deeply [ sort keys %$bodies ], [qw( cw_held order registry )], 'the schemas that had one have one';
    is $bodies->{$_}, $bodies->{registry}, "$_ has registry's" for qw( cw_held order );
    unlike $bodies->{registry}, qr/template/i, 'which names no template';
    is_deeply all_rows(), $rows_before, 'every workflow, step and template is as it was';
};

subtest 'a copy brings what it did before, but no template' => sub {
    tenant('cw_late');
    copy_into($_) for qw( order cw_late );
    for my $schema (qw( order cw_late )) {
        is_deeply definition($schema), definition('registry'), "$schema has registry's workflow and steps";
        is linked($schema), 0, 'no step is linked to a template';
        is_deeply rows( $schema, 'templates' )->{templates}, [], 'and it holds none';
    }
    is_deeply definition('order'), definition('cw_held'), 'the same copy as the function before made';

    tenant('cw_own_function');
    copy_into( 'cw_own_function', 'cw_late' );
    is_deeply rows( 'cw_own_function', 'templates' )->{templates}, [], "the function of a tenant made after the change copies none either";
    is_deeply definition('cw_own_function'), definition('registry'), 'and copies the rest';
};

subtest 'verify names a schema that still copies templates' => sub {
    my ( $vok, $vout ) = verify();
    ok $vok, 'verifies' or diag $vout;
    for my $schema (qw( registry order )) {
        my $now = $db->query( q{SELECT pg_get_functiondef(to_regprocedure(format('%I.copy_workflow(text, uuid, text)', ?::text)))}, $schema )
            ->array->[0];
        my $old = $now =~ s/(?<=\nBEGIN\n)/    -- templates\n/r;
        $db->query($old);
        ( $vok, $vout ) = verify();
        ok !$vok, "fails with such a function in $schema";
        like $vout, qr/$CHANGE: \Q$schema\E\.copy_workflow still copies templates/, 'naming the schema';
        $db->query($now);
    }
    ( $vok, $vout ) = verify();
    ok $vok, 'and verifies once it is replaced' or diag $vout;
};

subtest 'revert brings back the function before, and the change deploys again' => sub {
    my $rows = all_rows();
    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    my $bodies = bodies();
    is $bodies->{$_}, $bodies_before->{registry}, "$_ has the function before" for qw( registry cw_held order cw_late );
    ( $rok, $rout ) = deploy();
    ok $rok, 'deploys again' or diag $rout;
    unlike bodies()->{$_}, qr/template/i, "$_ copies no template" for qw( registry cw_held order cw_late );
    is_deeply all_rows(), $rows, 'and no row changed on the way';
};

# From here the application does the work, on the whole of the schema.
( $ok, $out ) = sqitch_captured( 'deploy', '-t', $pg->uri );
$ok or BAIL_OUT($out);

subtest 'a copy of a workflow is replaced' => sub {
    my $dao = Registry::DAO->new( url => $pg->uri )->db;
    my $run = Registry::DAO::Resource->find( $dao, { name => 'run:two-doors' } )
        // Registry::DAO::Resource->create( $dao, { name => 'run:two-doors', kind => 'unbounded' } );
    my $offer = Registry::DAO::Offer->create( $dao, { name => 'Two doors' } )->draft( $dao,
        offer_terms( $run->id, price_cents => 0, payment_plans => [ { id => 'share', kind => 'percentage_of_sales', fraction => 0.01 } ] ) )
        ->publish($dao);
    $dao->query( q{UPDATE cw_held.workflow_steps SET class = 'Ours' WHERE slug = 'hall'} );
    is linked('registry'), 3, "registry's steps are linked to templates, as production's are";
    my %templates = map { $_ => rows( $_, 'templates' ) } qw( registry cw_held );
    is scalar $templates{cw_held}{templates}->@*, 2, 'and the tenant holds rows from before';

    my $tenant = Registry::DAO::Tenant->find( $dao, { slug => 'cw_held' } );
    my $result = Registry::DAO::Tenant->accept_platform_offer( $dao, $tenant, { offer_version_id => $offer->id, payment_plan_id => 'share' },
        Registry::WorkflowDivergence::rulings("Ruling: replace cw_held/two-doors\n") );
    is $result->{workflows}{'two-doors'}, 'replaced', 'the ruling replaced it';
    is_deeply definition('cw_held'), definition('registry'), "the tenant has registry's workflow and steps, once";
    is linked('cw_held'), 0, 'no step is linked to a template';
    is_deeply rows( $_, 'templates' ), $templates{$_}, "$_: every stored template is as it was" for qw( registry cw_held );
    $dao->disconnect;
};

$db->disconnect;
done_testing;
