#!/usr/bin/env perl
# ABOUTME: remove-leftover-template-rows deletes registry's 31 template rows whose pages were deleted or renamed.
# ABOUTME: A row a registry workflow still uses is kept and named; tenant rows stay; verify fails while an unused one remains.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::File qw( tempfile );
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE   = 'remove-leftover-template-rows';
my @LEFTOVER = qw(
    admin-dashboard/pending_drop_requests
    admin-dashboard/pending_transfer_requests
    admin/billing/index
    admin/people/index
    admin_dashboard/index
    admin_dashboard/pending_drop_requests
    admin_dashboard/pending_transfer_requests
    admin_dashboard/program_overview
    admin_dashboard/recent_notifications
    admin_dashboard/todays_events
    admin_dashboard/waitlist_management
    brand/_footer
    child-reg-test/done
    child-reg-test/info
    home/_menu
    outcome-form
    parent-storefront-test/listing
    parent_dashboard/index
    platform/_nav
    platform/revenue
    platform/runbook
    platform/settings
    platform/tenants
    platform/usage
    registry/tenant-storefront-program-listing
    teacher/dashboard
    tenant-signup/payment
    tenant-signup/pricing
    test-classless-css
    test-workflow/step1
    test-workflow/step2
);

# Pages that have files, with names close to the leftovers'.
my @LIVE = qw(
    admin-dashboard/pending_requests admin-dashboard/program_overview brand/_head layouts/_menu
    parent_dashboard/messages platform-tenants/index teacher/attendance tenant-signup/profile
);
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

sub add_template ( $schema, $name ) {
    return $db->query( qq{INSERT INTO "$schema".templates (name, slug, content) VALUES (?, ?, ?) RETURNING id},
        $name, $name =~ s{/}{-}gr, "<p>$name</p>" )->hash->{id};
}

sub add_step ( $workflow, $slug, $template_id = undef ) {
    $db->query( q{INSERT INTO registry.workflow_steps (workflow_id, slug, template_id) VALUES (?, ?, ?)},
        $workflow, $slug, $template_id );
}

sub add_workflow ($slug) {
    return $db->query( q{INSERT INTO registry.workflows (slug, name) VALUES (?, ?) RETURNING id}, $slug, $slug )->hash->{id};
}

sub names ($schema) {
    return [ sort map { $_->{name} } $db->query(qq{SELECT name FROM "$schema".templates})->hashes->each ];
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

$db->query( q{INSERT INTO registry.tenants (name, slug) VALUES ('Leftovers', 'ltr_tenant')} );
$db->query( q{SELECT registry.clone_schema('ltr_tenant')} );
add_template( 'ltr_tenant', $_ ) for 'tenant-signup/payment', 'outcome-form';
my $tenant_rows = names('ltr_tenant');

add_template( 'registry', $_ ) for @LIVE;
my $others = names('registry');
add_template( 'registry', $_ ) for @LEFTOVER;

my ( $ok, $out ) = deploy();

subtest 'the leftover rows are deleted and the others stay' => sub {
    is scalar @LEFTOVER, 31, 'there are 31';
    ok $ok, 'deploys' or diag $out;
    is_deeply names('registry'), $others, 'they are gone, and every other row stays';
    unlike $out, qr{kept}, 'and the deploy names none as kept';
};

subtest 'tenant rows are not touched' => sub {
    is_deeply names('ltr_tenant'), $tenant_rows, 'a tenant keeps its own rows with these names';
};

subtest 'verify fails while an unused leftover row remains' => sub {
    my ( $vok, $vout ) = verify();
    ok $vok, 'verifies with none left' or diag $vout;

    for my $name (@LEFTOVER) {
        add_template( 'registry', $name );
        ( $vok, $vout ) = verify();
        ok !$vok, "fails with $name back";
        like $vout, qr{still holds \Q$name\E$}m, 'naming it';
        $db->query( q{DELETE FROM registry.templates WHERE name = ?}, $name );
    }
};

subtest 'revert writes nothing back' => sub {
    my ( $rok, $rout ) = revert();
    ok $rok, 'reverts' or diag $rout;
    is_deeply names('registry'), $others, 'the deleted rows stay deleted';
};

subtest 'a row still in use is kept and named' => sub {
    my %id = map { $_ => add_template( 'registry', $_ ) } @LEFTOVER;

    # outcome-form by template_id, test-workflow/step1 by slugs alone. A step2
    # belonging to another workflow does not make test-workflow/step2.
    my $other = add_workflow('ltr-other');
    add_step( $other, 'form', $id{'outcome-form'} );
    add_step( $other, 'step2' );
    add_step( add_workflow('test-workflow'), 'step1' );

    my ( $dok, $dout ) = deploy();
    ok $dok, 'deploys, its verify included' or diag $dout;
    my @kept = ( 'outcome-form', 'test-workflow/step1' );
    is_deeply names('registry'), [ sort @$others, @kept ], 'the two in use stay and the other 29 go';
    is_deeply [ sort $dout =~ /NOTICE:.*kept (\S+),/g ], \@kept, 'the deploy names those two';

    my ( $vok, $vout ) = verify();
    ok $vok, 'verifies with both kept' or diag $vout;
};

done_testing;
