#!/usr/bin/env perl
# ABOUTME: Controller tests for the program-setup orchestrator.
# ABOUTME: Exercises the overview page and verifies callcc-into-sub-workflow works.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Registry;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw(authenticate_as);
use Test::Registry::Helpers qw(join_tenant);
use Test::Registry::Sessions qw( make_session );
use Registry::DAO qw(Workflow);
use Mojo::Home;
use YAML::XS qw(Load);

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

# Import all workflows so the sub-workflow slugs the orchestrator calls
# into actually resolve.
my @files = Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
for my $file (@files) {
    next if Load($file->slurp)->{draft};
    Workflow->from_yaml($dao, $file->slurp);
}

my $t = Test::Registry::Mojo->new('Registry');
$t->ua->max_redirects(5);

my $admin = $dao->create(User => {
    username  => 'setup_admin',
    name      => 'Admin',
    email     => 'setup@test.local',
    user_type => 'admin',
    password  => 'x',
});
join_tenant( $dao, $admin );
authenticate_as($t, $admin);

subtest 'overview page renders the checklist' => sub {
    $t->get_ok('/program-setup')
      ->status_is(200)
      ->content_like(qr/Program Setup/,       'heading')
      ->content_like(qr/Program Types/,       'program types item')
      ->content_like(qr/Locations/,           'locations item')
      ->content_like(qr/Programs/,            'programs item')
      ->content_like(qr/Sessions/,            'sessions item')
      ->content_unlike(qr/Pricing Plans?\b/, 'no pricing-plan item: a price is an offer, set with the sessions');
};

subtest 'the checklist links session-setup' => sub {
    my $body = $t->get_ok('/program-setup')->tx->res->body;
    for my $target (qw(
        program-type-management
        location-management
        program-creation
        session-setup
    )) {
        like($body, qr{callcc/\Q$target\E},
             "$target appears as a callcc target");
    }
    unlike($body, qr{callcc/\Q$_\E}, "$_ is no longer linked")
        for qw( session-creation pricing-plan-creation program-location-assignment );
};

subtest 'callcc into program-type-management suspends orchestrator' => sub {
    # Fresh overview page to get a run id.
    my $body = $t->get_ok('/program-setup')->tx->res->body;
    my ($action) = $body =~ m{action="([^"]*callcc/program-type-management[^"]*)"};
    ok($action, 'found callcc form action');

    # POSTing the callcc form starts a new child run and redirects to its
    # first step. Test::Mojo follows redirects so we should land on the
    # sub-workflow's first step.
    $t->post_ok($action => form => {})
      ->status_is(200)
      ->content_like(qr/Program Types/i, 'landed inside sub-workflow');
};

subtest 'counts update when admin returns to overview after setup' => sub {
    # Capture the starting count of program types (test DB comes with
    # seed data, so the count isn't guaranteed to be zero).
    my $start_count = $dao->db->query('SELECT COUNT(*) FROM program_types')->array->[0];

    # Walk the sub-workflow to completion: callcc -> list -> new -> details.
    my $body = $t->get_ok('/program-setup')->tx->res->body;
    my ($callcc) = $body =~ m{action="([^"]*callcc/program-type-management[^"]*)"};
    $t->post_ok($callcc => form => {});
    my ($list_action) = $t->tx->res->body =~ m{action="([^"]*list-or-create[^"]*)"};
    $t->post_ok($list_action => form => { action => 'new' });
    my ($details_action) = $t->tx->res->body =~ m{action="([^"]*type-details[^"]*)"};
    $t->post_ok($details_action => form => {
        name             => 'Return-Path Type',
        description      => 'Created via orchestrator',
        session_pattern  => 'weekly',
        default_capacity => 10,
    })->status_is(200);

    # Confirm the new type landed in the DB.
    my $end_count = $dao->db->query('SELECT COUNT(*) FROM program_types')->array->[0];
    is($end_count, $start_count + 1, 'one new program type created');

    # Manually come back to the orchestrator (simulating Victoria using
    # the nav link or a bookmark). The overview should reflect the new
    # count for program types.
    $t->get_ok('/program-setup')
      ->status_is(200)
      ->content_like(qr/Program Types.*\(\Q$end_count\E\)/s,
                     'overview shows updated program type count');
};

# Staff run a tenant's programs but do not publish its prices, so the overview
# shows them where pricing stands without offering a button that would 403.
my $staff = $dao->create(User => {
    username  => 'setup_staff',
    name      => 'Staff',
    email     => 'setup-staff@test.local',
    user_type => 'staff',
    password  => 'x',
});
join_tenant( $dao, $staff, 'staff' );
my $staff_t = Test::Registry::Mojo->new('Registry');
$staff_t->ua->max_redirects(5);
authenticate_as($staff_t, $staff);

my $SESSION_CALLCC = 'form[action*="callcc/session-setup"]';

subtest 'staff overview has no session-setup callcc' => sub {
    make_session( $dao->db );
    my $session_count = $dao->db->query('SELECT COUNT(DISTINCT session_resource_id) FROM events')->array->[0];
    ok $session_count > 0, 'there are sessions to count';

    $staff_t->get_ok('/program-setup')
      ->status_is(200)
      ->text_like('li[data-key="sessions"] h3', qr/Sessions/, 'the sessions item is shown')
      ->text_like('li[data-key="sessions"] h3 small', qr/\(\Q$session_count\E\)/, 'with the count of session resources')
      ->element_exists_not($SESSION_CALLCC, 'but no session-setup callcc form')
      ->element_exists('form[action*="callcc/program-type-management"]',
                       'while what staff may run is still offered');

    $t->get_ok('/program-setup')
      ->element_exists($SESSION_CALLCC, 'the admin is still offered session setup');
};

subtest 'forged admin fields give staff no session-setup callcc' => sub {
    my %forged = ( user => 'admin', role => 'admin', user_type => 'admin', 'user[role]' => 'admin' );

    $staff_t->get_ok('/program-setup' => form => \%forged)
      ->status_is(200)
      ->element_exists_not($SESSION_CALLCC, 'query fields claiming admin change nothing');

    my ($action) = $staff_t->tx->res->body =~ m{(/program-setup/[0-9a-f-]{36})/callcc/};
    ok $action, 'found the overview run';
    $staff_t->post_ok("$action/overview" => form => {%forged})
      ->status_is(200)
      ->text_like('li[data-key="sessions"] h3', qr/Sessions/, 'the overview is re-rendered')
      ->element_exists_not($SESSION_CALLCC, 'posted fields claiming admin change nothing');
};

# Program creation is admin-only: staff see where programs stand, are told it
# is not theirs to start, and get no callcc that would be refused.
my $PROGRAM_CALLCC = 'form[action*="callcc/program-creation"]';

subtest 'staff overview offers program creation as unavailable' => sub {
    $staff_t->get_ok('/program-setup')
      ->status_is(200)
      ->text_like('li[data-key="programs"] h3', qr/Programs/, 'the programs item is shown')
      ->element_exists_not($PROGRAM_CALLCC, 'with no program-creation callcc form')
      ->element_exists_not('a[href="/program-creation"]', 'and no program-creation link')
      ->text_like('li[data-key="programs"] [data-unavailable]', qr/Not available to your role/, 'but a note that it is not theirs');

    $t->get_ok('/program-setup')
      ->element_exists($PROGRAM_CALLCC, 'the admin is still offered program creation')
      ->element_exists_not('li[data-key="programs"] [data-unavailable]', 'with no unavailable note');
};

subtest 'staff forcing the program-creation callcc are refused' => sub {
    my ($run) = $staff_t->get_ok('/program-setup')->tx->res->body =~ m{(/program-setup/[0-9a-f-]{36})/callcc/};
    ok $run, 'found the overview run';
    $staff_t->post_ok("$run/callcc/program-creation" => form => {})->status_is(403);
    $staff_t->get_ok('/program-setup')->status_is(200, 'and the overview still renders afterwards');
};

# The overview offers an item exactly when the gate would start it: a copy
# that admits no admin, or one disabled though it names admin, refuses the
# admin, and the note names no role, since the copy may admit none the viewer could ask.
subtest 'the unavailable note follows the run gate' => sub {
    my $db = $dao->db;
    for my $case (
        [ 'a copy admitting parents alone' => q{UPDATE workflows SET roles = '{parent}' WHERE slug = 'program-creation'} ],
        [ 'a disabled copy'                => q{UPDATE workflows SET disabled_at = now() WHERE slug = 'program-creation'} ],
      )
    {
        my ( $what, $sql ) = @$case;
        $db->query($sql);
        $t->get_ok('/program-setup')
          ->status_is(200)
          ->element_exists_not( $PROGRAM_CALLCC, "$what: the admin is offered no program-creation callcc" )
          ->text_like( 'li[data-key="programs"] [data-unavailable]', qr/Not available to your role/, "$what: the note is neutral" )
          ->content_unlike( qr/An admin sets up/, "$what: and names no role" );
        $db->query(q{UPDATE workflows SET roles = '{admin}', disabled_at = NULL WHERE slug = 'program-creation'});
        $t->get_ok('/program-setup')->element_exists( $PROGRAM_CALLCC, "$what restored: the admin is offered it again" );
    }
};

done_testing();
