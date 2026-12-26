#!/usr/bin/env perl
# ABOUTME: Pins the read-only report of how each tenant's workflow copies differ from registry's:
# ABOUTME: slug, step order and step class, but no stored template, as committable Markdown.
use 5.42.0;
use warnings;
use experimental 'defer';
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::SoloVersion qw(accept_solo);
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::WorkflowDivergence;
use Mojo::Home;
use YAML::XS qw(Load);
use Registry;
use Registry::Command::template;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

# Workflows and templates in registry the way production has them, each step
# linked to its template, so a provisioned tenant holds real copies.
for my $file ( Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each ) {
    next if Load( $file->slurp )->{draft};
    Registry::DAO::Workflow->from_yaml( $dao, $file->slurp );
}
{
    local $ENV{DB_URL} = $test_db->uri;
    my $out = '';
    local *STDOUT;
    open STDOUT, '>', \$out;
    Registry::Command::template->new( app => Registry->new )->load('registry');
}

my $owner = Test::Registry::Fixtures::create_user( $db,
    { username => 'div_owner', name => 'Div Owner', email => 'owner@div.test', user_type => 'admin' } );

my $n = 0;
sub provision () {
    my $slug = 'div_' . ++$n;
    accept_solo( $db, Registry::DAO::Tenant->provision( $db, { name => "Div $n", slug => $slug, users => [$owner] } ) );
    return $slug;
}

# The report's section for $slug: the lines after its heading, up to the next.
sub section ( $report, $slug ) {
    my ($body) = $report =~ /^## \Q$slug\E\n(.*?)(?=^## |\z)/ms;
    return $body;
}

subtest 'an untouched tenant copy reports no differences' => sub {
    my $slug   = provision();
    my $report = Registry::WorkflowDivergence::report($db);
    is section( $report, $slug ), "\nNo differences.\n\n", 'the section says so'
      or diag $report;
};

# Run $sql against tenant $slug's schema (search_path set, then reset).
sub in_tenant ( $slug, $sql, @bind ) {
    $db->query( 'SET search_path = ' . $db->dbh->quote_identifier($slug) . ', public' );
    $db->query( $sql, @bind );
    $db->query('SET search_path = registry, public');
}

# Make $step follow $parent in workflow $wf of tenant $slug.
sub set_parent ( $slug, $wf, $step, $parent ) {
    in_tenant( $slug, q{
        UPDATE workflow_steps s SET depends_on = p.id
          FROM workflow_steps p, workflows w
         WHERE w.slug = ? AND s.workflow_id = w.id AND p.workflow_id = w.id
           AND s.slug = ? AND p.slug = ?
    }, $wf, $step, $parent );
}

subtest 'a step class change is reported with both values' => sub {
    my $slug = provision();
    in_tenant( $slug, q{
        UPDATE workflow_steps s SET class = 'Registry::DAO::WorkflowStep'
          FROM workflows w
         WHERE w.slug = 'offer-publishing' AND s.workflow_id = w.id AND s.slug = 'publish'
    } );
    like section( Registry::WorkflowDivergence::report($db), $slug ),
      qr/^- `offer-publishing` step `publish`: class: registry `Registry::DAO::WorkflowSteps::PublishOfferVersion`; tenant `Registry::DAO::WorkflowStep`$/m;
};

subtest 'a removed step is reported in the step order' => sub {
    my $slug = provision();
    set_parent( $slug, 'offer-publishing', 'expiry-policy', 'change-policy' );
    in_tenant( $slug, q{
        DELETE FROM workflow_steps s USING workflows w
         WHERE w.slug = 'offer-publishing' AND s.workflow_id = w.id AND s.slug = 'use-policy'
    } );
    like section( Registry::WorkflowDivergence::report($db), $slug ),
      qr/^- `offer-publishing`: steps: registry `.*change-policy, use-policy, expiry-policy.*`; tenant `.*change-policy, expiry-policy.*`$/m;
};

subtest 'an added step is reported in the step order' => sub {
    my $slug = provision();
    in_tenant( $slug, q{
        INSERT INTO workflow_steps (slug, workflow_id, depends_on)
        SELECT 'extra', w.id, s.id FROM workflows w JOIN workflow_steps s ON s.workflow_id = w.id
         WHERE w.slug = 'offer-publishing' AND s.slug = 'complete'
    } );
    like section( Registry::WorkflowDivergence::report($db), $slug ),
      qr/^- `offer-publishing`: steps: registry `.*publish, complete`; tenant `.*publish, complete, extra`$/m;
};

subtest 'a reordered step is reported in the step order' => sub {
    my $slug = provision();
    set_parent( $slug, 'offer-publishing', 'offer-price',  'resource' );
    set_parent( $slug, 'offer-publishing', 'offer-basics', 'offer-price' );
    set_parent( $slug, 'offer-publishing', 'one-time-payment', 'offer-basics' );
    like section( Registry::WorkflowDivergence::report($db), $slug ),
      qr/^- `offer-publishing`: steps: registry `resource, offer-basics, offer-price, one-time-payment, .*`; tenant `resource, offer-price, offer-basics, one-time-payment, .*`$/m;
};

# A tenant from before copies stopped bringing templates holds rows, which it may have edited.
subtest 'stored templates are not compared' => sub {
    my $slug = provision();
    is $db->query( q{SELECT t.name FROM registry.templates t JOIN registry.workflow_steps s ON s.template_id = t.id
                       JOIN registry.workflows w ON w.id = s.workflow_id
                      WHERE w.slug = 'offer-publishing' AND s.slug = 'publish'} )->array->[0], 'offer-publishing/publish',
        "registry's step is linked to a template";
    for my $theirs ( [ 'offer-publishing/publish', '<p>ours</p>' ], [ 'ours/publish', "caf\x{e9}" ] ) {
        my ( $name, $content ) = @$theirs;
        in_tenant( $slug, q{UPDATE workflow_steps SET template_id = NULL} );
        in_tenant( $slug, q{DELETE FROM templates} );
        in_tenant( $slug, q{INSERT INTO templates (name, slug, content) VALUES (?, 'publish', ?)}, $name, $content );
        in_tenant( $slug, q{UPDATE workflow_steps s SET template_id = t.id FROM templates t, workflows w
                             WHERE w.slug = 'offer-publishing' AND s.workflow_id = w.id AND s.slug = 'publish'} );
        is section( Registry::WorkflowDivergence::report($db), $slug ), "\nNo differences.\n\n", "the tenant's is $name";
        is_deeply [ Registry::WorkflowDivergence::differences_for( $db, $slug, 'offer-publishing' ) ], [], 'nor when an offer is accepted';
    }
};

subtest 'a tenant-only slug is reported' => sub {
    my $slug = provision();
    in_tenant( $slug, q{INSERT INTO workflows (slug, name) VALUES ('studio-own', 'Ours')} );
    like section( Registry::WorkflowDivergence::report($db), $slug ),
      qr/^- `studio-own`: only in the tenant$/m;
};

subtest 'a registry slug missing from the tenant is reported, the two provisioning skips are not' => sub {
    my $slug = provision();
    in_tenant( $slug, q{
        DELETE FROM workflow_steps s USING workflows w
         WHERE w.slug = 'offer-publishing' AND s.workflow_id = w.id
    } );
    in_tenant( $slug, q{DELETE FROM workflows WHERE slug = 'offer-publishing'} );
    my $section = section( Registry::WorkflowDivergence::report($db), $slug );
    like $section, qr/^- `offer-publishing`: missing from the tenant$/m;
    unlike $section, qr/tenant-signup|registry-storefront/, 'expected absences are not reported';
};

subtest 'the workflow divergence command prints the report and writes nothing' => sub {
    require Registry::Command::workflow;
    my @schemas = ( 'registry', map { $_->[0] } $db->query(
        q{SELECT slug FROM registry.tenants WHERE slug <> 'registry' ORDER BY slug})->arrays->each );
    my $counts = sub {
        [ map { my $s = $db->dbh->quote_identifier($_);
                $db->query("SELECT (SELECT count(*) FROM $s.workflows), (SELECT count(*) FROM $s.workflow_steps),
                                   (SELECT count(*) FROM $s.templates), (SELECT max(updated_at) FROM $s.templates)")->array }
          @schemas ];
    };
    my $before = $counts->();

    local $ENV{DB_URL} = $test_db->uri;
    my $out = '';
    {
        local *STDOUT;
        open STDOUT, '>', \$out;
        Registry::Command::workflow->new( app => Registry->new )->run( 'divergence', 'registry' );
    }
    is $out, Registry::WorkflowDivergence::report($db), 'it prints the Markdown report';
    like $out, qr/^# Tenant workflow divergence$/m, 'with its heading';
    is_deeply $counts->(), $before, 'no workflow, step or template row changed in any schema';
};

subtest 'the workflow show command lists the steps in order' => sub {
    local $ENV{DB_URL} = $test_db->uri;
    my $out = '';
    {
        local *STDOUT;
        open STDOUT, '>', \$out;
        Registry::Command::workflow->new( app => Registry->new )->run( 'show', 'registry', 'user-creation' );
    }
    is_deeply [ $out =~ m{^\s*\* /user-creation/:run/(\S+) \(}mg ], [qw( landing info complete )], 'each step once';
    unlike $out, qr/template/i, 'and no stored template';
};

# The report reads a tenant's workflows; a view stands in for that tenant's table and writes a row
# when it is read. A connection that may write leaves the row; the command's must not.
subtest 'the command reads on a connection whose every transaction is read-only' => sub {
    my $slug = provision();
    in_tenant( $slug, <<~"SQL" );
        CREATE TABLE div_read_log ( at timestamptz DEFAULT now() );
        CREATE FUNCTION div_read_write() RETURNS boolean LANGUAGE plpgsql AS \$fn\$
        BEGIN INSERT INTO $slug.div_read_log DEFAULT VALUES; RETURN true; END \$fn\$;
        ALTER TABLE workflows RENAME TO workflows_held;
        CREATE VIEW workflows AS SELECT * FROM workflows_held WHERE div_read_write();
        SQL
    defer { in_tenant( $slug, 'DROP VIEW IF EXISTS workflows; ALTER TABLE IF EXISTS workflows_held RENAME TO workflows' ) }
    my $log = sub { $db->query("SELECT count(*) FROM $slug.div_read_log")->array->[0] };

    Registry::WorkflowDivergence::report($db);
    ok $log->(), 'the probe is live: a connection that may write leaves a row';
    $db->query("DELETE FROM $slug.div_read_log");

    local $ENV{DB_URL} = $test_db->uri;
    my $out = '';
    {
        local *STDOUT;
        open STDOUT, '>', \$out;
        Registry::Command::workflow->new( app => Registry->new )->run( 'divergence', 'registry' );
    }
    is $log->(), 0, 'the command wrote nothing';
    like section( $out, $slug ), qr/^- error: .*read-only transaction/m, 'because its connection refused the write';

};

subtest 'missing tenant schema reported not fatal' => sub {
    my $slug = provision();
    Registry::DAO::Tenant->create( $db, { name => 'Ghost', slug => 'div_0_ghost' } );    # sorts first
    in_tenant( $slug, q{INSERT INTO workflows (slug, name) VALUES ('after-ghost', 'Ours')} );
    my $report = eval { Registry::WorkflowDivergence::report($db) };
    ok defined $report, 'the report does not die' or diag $@;
    like section( $report, 'div_0_ghost' ), qr/^- error: schema `div_0_ghost` does not exist$/m,
      'the missing schema is an error line for that tenant';
    like section( $report, $slug ), qr/^- `after-ghost`: only in the tenant$/m,
      'and the tenants after it are still compared';
    $db->query(q{DELETE FROM registry.tenants WHERE slug = 'div_0_ghost'});
};

subtest 'a missing schema after an unreadable one reports its own error' => sub {
    $db->query('CREATE SCHEMA div_0_a_bad');    # present, but holds no workflows table
    Registry::DAO::Tenant->create( $db, { name => 'Bad',     slug => 'div_0_a_bad' } );
    Registry::DAO::Tenant->create( $db, { name => 'Missing', slug => 'div_0_b_missing' } );
    my $report = Registry::WorkflowDivergence::report($db);
    like section( $report, 'div_0_a_bad' ), qr/^- error: .*workflows/m, 'the unreadable schema names its error';
    is section( $report, 'div_0_b_missing' ), "\n- error: schema `div_0_b_missing` does not exist\n\n",
      'the missing one reports only its own';
    $db->query(q{DELETE FROM registry.tenants WHERE slug IN ('div_0_a_bad', 'div_0_b_missing')});
    $db->query('DROP SCHEMA div_0_a_bad');
};

subtest 'tenant schema names are quoted' => sub {
    my $slug   = provision();
    my $quoted = 'div-q"x';
    $db->query( "ALTER SCHEMA $slug RENAME TO " . $db->dbh->quote_identifier($quoted) );
    $db->query( 'UPDATE registry.tenants SET slug = ? WHERE slug = ?', $quoted, $slug );
    in_tenant( $quoted, q{INSERT INTO workflows (slug, name) VALUES ('quoted-own', 'Ours')} );

    my $report = Registry::WorkflowDivergence::report($db);
    my $body   = section( $report, $quoted );
    like $body, qr/^- `quoted-own`: only in the tenant$/m, 'read from its own schema';
    unlike $body, qr/error/, 'not an error';
    unlike $report =~ s/\Q$body\E//r, qr/quoted-own/, 'and from no other';
};

subtest 'platform schema not reported as a tenant' => sub {
    $db->query(q{
        INSERT INTO registry.tenants (name, slug) VALUES ('Registry', 'registry') ON CONFLICT (slug) DO NOTHING
    });
    unlike Registry::WorkflowDivergence::report($db), qr/^## registry$/m, 'registry has no section';
};

subtest 'unexpected skipped slug copy reported' => sub {
    my $slug = provision();
    for my $wf (qw( tenant-signup registry-storefront )) {
        my ($id) = $db->query( 'SELECT id FROM registry.workflows WHERE slug = ?', $wf )->array->@*;
        $db->query( 'SELECT copy_workflow(dest_schema => ?, workflow_id => ?)', $slug, $id );
    }
    my $body = section( Registry::WorkflowDivergence::report($db), $slug );
    like $body, qr/^- `$_`: the tenant holds a copy; provisioning never copies it$/m, $_
      for qw( tenant-signup registry-storefront );
};

subtest 'report output is deterministic' => sub {
    my $first = Registry::WorkflowDivergence::report($db);
    like $first, qr/^- /m, 'over a report with differences in it';
    # Perl randomises each hash's order, so repeat runs to catch one left unsorted.
    is_deeply [ map { Registry::WorkflowDivergence::report($db) } 1 .. 20 ], [ ($first) x 20 ],
      'repeated runs are byte-identical';
};

done_testing;
