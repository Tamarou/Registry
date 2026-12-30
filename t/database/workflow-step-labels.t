#!/usr/bin/env perl
# ABOUTME: workflow-step-labels: a tenant's copy of a workflow has the short step labels of the platform's, however the tenant came by it.
# ABOUTME: Copies from before the deploy get them, but for steps that a tenant changed, and the progress bar over HTTP is the platform's.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED LOG_LEVEL )} = ( 'Test', 1, 'fatal' ) }

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Capture::Tiny qw(capture_merged);
use Mojo::File qw(path);
use Mojo::JSON qw(to_json);
use Mojo::Pg;
use Test::Registry::Helpers qw( authenticate_as platform_solo_offer_version_id start_run );
use Test::Registry::Mojo;
use Test::Registry::Postgres;
use YAML::XS ();
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $CHANGE = 'workflow-step-labels';
my $pg     = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;
my $uri    = $pg->uri;
$ENV{DB_URL} = $uri;
delete @ENV{qw( STRIPE_PUBLISHABLE_KEY STRIPE_SECRET_KEY )};

# Runs a sqitch command. Returns whether it worked, and what it said.
sub sqitch ( $command, @args ) {
    my $ok;
    my $said = capture_merged { $ok = eval { App::Sqitch->new->run( 'sqitch', $command, '-t', $uri, @args ); 1 } or print $@ };
    return ( $ok, $said );
}
sub sqitch_ok ( $what, @args ) { my ( $ok, $said ) = sqitch(@args); ok $ok, $what or diag $said; return }

sqitch_ok( 'the release before is there', 'deploy', '--to', "$CHANGE^" );
my $db = Mojo::Pg->new($uri)->db;

# What the change gives a label, from the change itself.
my %given;
my $deploy = path("sql/deploy/$CHANGE.sql")->slurp;
$given{$1}{$2} = $3 while $deploy =~ /^    \('([\w-]+)', '([\w-]+)', '([^']+)'\)[,;]$/mg;

# Registry's workflows as the release before had them: the files, without the labels that are new.
my %shipped = map { $_->{slug} => $_ } map { YAML::XS::Load( $_->slurp ) } path('workflows')->list_tree->grep(qr/\.ya?ml\z/)->each;
for my $flow ( values %shipped ) {
    my $id = $db->query( q{INSERT INTO registry.workflows (slug, name, description, first_step, roles, public, authored_by) VALUES (?, ?, ?, ?, ?, ?, 'registry') RETURNING id},
        @$flow{qw( slug name description )}, $flow->{steps}[0]{slug}, $flow->{roles}, $flow->{public} ? 1 : 0 )->array->[0];
    my $last;
    for my $step ( $flow->{steps}->@* ) {
        $last = $db->query( q{INSERT INTO registry.workflow_steps (workflow_id, slug, description, label, class, metadata, depends_on) VALUES (?, ?, ?, ?, ?, ?::jsonb, ?) RETURNING id},
            $id, @$step{qw( slug description )}, $given{ $flow->{slug} }{ $step->{slug} } ? undef : $step->{label},
            $step->{class} // 'Registry::DAO::WorkflowStep', $step->{metadata} && to_json( $step->{metadata} ), $last )->array->[0];
    }
}

# Each step of $schema's $workflow, by its slug, with its label.
sub labels ( $schema, $workflow ) {
    return { map { @$_ } $db->query( qq{SELECT s.slug, s.label FROM "$schema".workflow_steps s JOIN "$schema".workflows w ON w.id = s.workflow_id WHERE w.slug = ?}, $workflow )->arrays->each };
}
sub shipped ($workflow) { return { map { $_->{slug} => $_->{label} } $shipped{$workflow}{steps}->@* } }

# A tenant on Solo, with its copies made by the release that serves then. "order" is a word of SQL.
my @SEEN = qw( offer-publishing location-management program-creation );    # what the pages below are of
sub tenant ( $on, $slug ) {
    my $id = $on->query( 'INSERT INTO registry.tenants (name, slug) VALUES ($1, $1) RETURNING id', $slug )->array->[0];
    $on->query( 'SELECT registry.clone_schema(?)', $slug );
    $on->query( q{INSERT INTO registry.entitlements (holder_tenant_id, offer_version_id, payment_plan_id, in_effect, terms_version)
                  SELECT ?, id, 'revenue_share', tstzrange(now() - interval '1 day', NULL, '[)'), '2026-11-01' FROM registry.offer_versions
                   WHERE offer_id = '00000000-0000-0000-0002-000000000001' AND published_at IS NOT NULL AND superseded_at IS NULL}, $id );
    $on->query( 'SELECT registry.copy_workflow(dest_schema => ?, workflow_id => id) FROM registry.workflows WHERE slug = ANY(?)', $slug, \@SEEN );
    return;
}
tenant( $db, $_ ) for qw( order changed );
is_deeply [ grep { defined } map { values labels( order => $_ )->%* } @SEEN ], [], 'before, a copy has no label at all';
$db->query(q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'bare')});    # it has no table of steps
$db->query('CREATE SCHEMA bare');

# One tenant changed a step in each way there is, wrote a label itself, and built a workflow with a slug of Registry's.
my $outcome = $db->query(q{INSERT INTO changed.outcome_definitions (name, schema) VALUES ('Theirs', '{}') RETURNING id})->array->[0];
my %change  = (
    'resource'       => [ description           => 'What we sell' ],
    'offer-basics'   => [ class                 => 'Registry::DAO::WorkflowStep' ],
    'offer-price'    => [ metadata              => '{"ours": 1}' ],
    'refund-policy'  => [ outcome_definition_id => $outcome ],
    'change-policy'  => [ label                 => 'Moving' ],
);
for my $step ( keys %change ) {
    my ( $column, $value ) = $change{$step}->@*;
    $db->query( qq{UPDATE changed.workflow_steps SET $column = ? WHERE slug = ?}, $value, $step )->rows == 1 or die "$step is not one step";
}
$db->query(q{UPDATE changed.workflows SET authored_by = 'changed' WHERE slug = 'location-management'});

subtest 'a deploy, with a signup still open' => sub {
    my $signup = Mojo::Pg->new($uri)->db;
    my $tx     = $signup->begin;
    tenant( $signup, 'signing_up' );

    # A process of its own, which gives up when it waits too long for a lock.
    open my $deploy, '-|', qq{PGOPTIONS='-c lock_timeout=60s' exec "$^X" -MApp::Sqitch -e 'App::Sqitch->new->run(\@ARGV)' sqitch deploy --verify -t '$uri' --to $CHANGE 2>&1}
        or die "Cannot start sqitch: $!";
    my $end = time + 60;
    my $waits;
    until ( $waits = $db->query(q{SELECT count(*) FROM pg_locks WHERE NOT granted AND relation = 'registry.tenants'::regclass})->array->[0] or time > $end ) { sleep 0.05 }
    ok $waits, 'the deploy waits for the signup';
    $tx->commit;
    my $said = join '', <$deploy>;
    ok( close($deploy), 'then it ends, and is verified' ) or diag $said;
    is_deeply labels( signing_up => $_ ), shipped($_), "the new tenant has the labels of $_" for @SEEN;
};

subtest 'every stored step has the label of its file' => sub {
    is_deeply labels( registry => $_ ), shipped($_), "registry: $_" for sort keys %shipped;
    is_deeply labels( order    => $_ ), shipped($_), "a tenant's copy: $_" for @SEEN;
};

subtest 'what a tenant changed is kept' => sub {
    my %labels = ( shipped('offer-publishing')->%*, ( map { $_ => undef } keys %change ), 'change-policy' => 'Moving' );
    is_deeply labels( changed => 'offer-publishing' ), \%labels, 'a changed step gets no label, its own label stays, and the others get theirs';
    is_deeply [ grep { defined } values labels( changed => 'location-management' )->%* ], [], 'nor does a workflow of its own with a slug that Registry has';
};

# The columns of a step that a copy does not take over: these are the new row's own, or point at rows of its schema. Pages
# come from files, so it takes no stored template.
my @OWN = qw( id created_at updated_at workflow_id depends_on template_id );

subtest 'a copy has every column of a step' => sub {
    my ( $from, $of ) = $db->query(q{SELECT s.id, w.id FROM registry.workflow_steps s JOIN registry.workflows w ON w.id = s.workflow_id WHERE w.slug = 'user-creation' AND s.slug = 'info'})->array->@*;
    my $defined = $db->query(q{INSERT INTO registry.outcome_definitions (name, schema) VALUES ('A form', '{}') RETURNING id})->array->[0];
    $db->query( q{UPDATE registry.workflow_steps SET outcome_definition_id = ?, metadata = '{"a": 1}' WHERE id = ?}, $defined, $from );
    # Each schema has its own copy of the function.
    for my $schema (qw( registry order signing_up )) {
        $db->query('INSERT INTO "order".outcome_definitions SELECT * FROM registry.outcome_definitions ON CONFLICT DO NOTHING');
        $db->query( qq{SELECT "$schema".copy_workflow(dest_schema => 'order', workflow_id => ?)}, $of );
        my ( $step, $copy ) = map { $db->query( qq{SELECT to_jsonb(s) AS s FROM $_.workflow_steps s JOIN $_.workflows w ON w.id = s.workflow_id WHERE w.slug = 'user-creation' AND s.slug = 'info'} )->expand->hash->{s} } qw( registry "order" );
        delete @$_{@OWN} for $step, $copy;
        is_deeply [ grep { !defined $step->{$_} } sort keys %$step ], [], 'every other column has a value to copy';
        is_deeply $copy, $step, "and ${schema}'s function copies them all";
        $db->query( qq{DELETE FROM "order".$_} ) for q{workflow_steps WHERE workflow_id = (SELECT id FROM "order".workflows WHERE slug = 'user-creation')}, q{workflows WHERE slug = 'user-creation'};
    }
};

subtest 'the verify looks at the labels and the functions' => sub {
    my ( $deploy, $verify ) = map { path("sql/$_/$CHANGE.sql")->slurp } qw( deploy verify );
    my ($checks) = $verify =~ /^(DO \$\$.*?^END \$\$;)$/ms;
    ok index( $deploy, "$checks\n\nCOMMIT;" ) > 0, 'the deploy ends with the same checks';
    is_deeply [ $verify =~ /^    \('.*$/mg ], [ $deploy =~ /^    \('.*$/mg ], '... of the same steps';

    my @check = ( 'verify', '--from', $CHANGE, '--to', $CHANGE );
    sqitch_ok( 'it passes, also with steps that a tenant changed', @check );
    my $body = $db->query(q{SELECT pg_get_functiondef('"order".copy_workflow(text, uuid, text)'::regprocedure)})->array->[0];
    for my $of (
        [ q{UPDATE registry.workflow_steps SET label = NULL WHERE slug = 'select-contact'}, q{UPDATE registry.workflow_steps SET label = 'Contact' WHERE slug = 'select-contact'}, qr{registry has no label for location-management/select-contact} ],
        [ q{UPDATE "order".workflow_steps SET label = NULL WHERE slug = 'publish'}, q{UPDATE "order".workflow_steps SET label = 'Publish' WHERE slug = 'publish'}, qr{order has no label for its unchanged copy of offer-publishing/publish} ],
        [ $body =~ s/label, //gr, $body, qr{order\.copy_workflow drops the labels} ],
    ) {
        my ( $break, $mend, $says ) = @$of;
        $db->query($break);
        my ( $ok, $said ) = sqitch(@check);
        ok !$ok, 'it fails';
        like $said, $says, '... and says where';
        $db->query($mend);
    }
    sqitch_ok( 'and passes again', @check );
};

subtest 'back to the release before, and here again' => sub {
    sqitch_ok( 'it reverts', 'revert', '-y', '--to', "$CHANGE^" );
    is_deeply $db->query(q{SELECT DISTINCT prosrc LIKE '%label%' FROM pg_proc WHERE proname = 'copy_workflow'})->arrays->flatten->to_array, [0], 'every schema has the function of before';
    is_deeply labels( order => 'offer-publishing' ), shipped('offer-publishing'), 'the labels stay';
    sqitch_ok( 'it deploys again', 'deploy', '--verify', '--to', $CHANGE );
};

# ---- The progress bar, over HTTP ----

$db->query('DROP SCHEMA bare');    # a schema without tables is warned about at each start
$db->query(q{DELETE FROM registry.tenants WHERE slug = 'bare'});

my $dao = Registry::DAO->new( url => $uri );

# The names in the progress bar of the first step of $workflow, as an admin of $slug sees it.
sub bar ( $slug, $workflow ) {
    my $there  = $dao->connect_schema($slug);
    my $tenant = Registry::DAO::Tenant->find( $dao->db, { slug => $slug } );
    state %admin;
    my $admin = $admin{$slug} //= do {
        my $user = Registry::DAO::User->create( $dao->db, { username => "${slug}_admin", name => 'An Admin', user_type => 'admin', email => "admin\@$slug.test" } );
        $tenant->add_user( $dao->db, $user, 0, 'admin' );
        $dao->db->query( 'SELECT registry.copy_user(dest_schema => ?, user_id => ?)', $slug, $user->id ) unless $slug eq 'registry';
        $user;
    };
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $admin );
    my $host = { Host => $slug eq 'registry' ? 'localhost' : "$slug.localhost" };
    my $run  = start_run( $t, $there->db, $there->find( Workflow => { slug => $workflow } ), $host );
    $t->get_ok( "/$workflow/@{[ $run->id ]}/$shipped{$workflow}{steps}[0]{slug}" => $host )->status_is( 200, "$slug opens $workflow" );
    my $bar = $t->tx->res->dom->at('workflow-progress');
    return $bar && $bar->attr('data-step-names');
}

subtest 'the bar of a tenant is the one of the platform' => sub {
    my $run = $dao->find( Workflow => { slug => 'tenant-signup' } )->new_run( $dao->db );
    for my $answer ( {}, { slug => 'signed_up', name => 'Signed Up' }, { admin_username => 'signed_up_owner', admin_name => 'An Owner', admin_email => 'owner@signed-up.test' },
        { terms_accepted => 1, offer_version => platform_solo_offer_version_id($dao) } ) {
        $run->process( $dao->db, $run->next_step( $dao->db ), $answer );
    }
    # And a copy that a later import brings to a tenant which holds the right to it.
    $db->query( qq{DELETE FROM "order".$_} ) for q{workflow_steps WHERE workflow_id = (SELECT id FROM "order".workflows WHERE slug = 'program-creation')}, q{workflows WHERE slug = 'program-creation'};
    cmp_ok +Registry::DAO::Tenant->reconcile_granted_workflows( $dao->db )->{copied}, '>', 0, 'the sweep after an import brings copies';

    for my $workflow (@SEEN) {
        my $names = join ',', map { $_->{label} } $shipped{$workflow}{steps}->@*;
        is bar( $_, $workflow ), $names, "$_: $names" for qw( registry signed_up order );
    }
};

done_testing;
