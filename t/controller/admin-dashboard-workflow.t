#!/usr/bin/env perl
# ABOUTME: Tests for admin dashboard as a single-step stay workflow.
# ABOUTME: Verifies full page load, HTMX section filtering, and fragment rendering.

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as join_tenant );

use Registry::DAO qw(Workflow);
use Registry::DAO::WorkflowRun;
use Registry::DAO::User;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking pending_request );
use Mojo::Home;
use YAML::XS qw(Load);

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

# Import workflows
my @files = Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
for my $file (@files) {
    next if Load($file->slurp)->{draft};
    Workflow->from_yaml($dao, $file->slurp);
}

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper(dao => sub { $dao });

# Create admin user and fake auth for all requests
my $admin = Registry::DAO::User->create($dao->db, {
    name      => 'Admin User',
    username  => 'dashboard_workflow_admin_' . $$,
    email     => "dashboard_workflow_admin_$$\@example.com",
    user_type => 'admin',
});

# Signed in as the admin: deciding a request is the admin's, so the queue offers its links to one.
join_tenant( $dao, $admin );
authenticate_as( $t, $admin );

# Bypass auth by overriding require_auth and require_role helpers
$t->app->helper(require_auth => sub { 1 });
$t->app->helper(require_role => sub { 1 });

# One pending refund request, so the approval queue has something to show.
my $session = make_session( $dao->db );
my ( $payer, $child ) = family_with_child( $dao->db, child_name => 'Queued Kid' );
my ($booking) = paid_booking( $dao->db, $session, session_offer( $dao->db, $session ), $payer, $child, 9000 );
my $request = pending_request( $dao->db, $booking, $payer );

# ============================================================
# Workflow structure
# ============================================================

subtest 'admin-dashboard workflow is single-step' => sub {
    my ($workflow) = $dao->find(Workflow => { slug => 'admin-dashboard' });
    ok $workflow, 'admin-dashboard workflow exists';

    my $first = $workflow->first_step($dao->db);
    ok $first, 'has a first step';
    is $first->slug, 'dashboard-overview', 'first step is dashboard-overview';

    my $next = $first->next_step($dao->db);
    ok !$next, 'no second step (single-step workflow)';
};

# ============================================================
# Full page GET
# ============================================================

subtest 'GET /admin-dashboard renders full dashboard' => sub {
    $t->get_ok('/admin-dashboard')
      ->status_is(200)
      ->content_like(qr/<html/i, 'full page has layout')
      ->content_like(qr/Admin Dashboard/i, 'has dashboard title')
      ->content_like(qr{href="/entitlement-decision"}, 'links to the approval workflow')
      ->content_like(qr/1 pending/i, 'with the count waiting');
};

# ============================================================
# HTMX GET with section param returns fragment
# ============================================================

subtest 'HTMX GET with section param returns fragment' => sub {
    my ($workflow) = $dao->find(Workflow => { slug => 'admin-dashboard' });

    # GET to create a run
    $t->get_ok('/admin-dashboard')->status_is(200);
    my $run = $workflow->latest_run($dao->db);
    ok $run, 'run created';

    my $step = $run->latest_step($dao->db) || $workflow->first_step($dao->db);
    my $url = "/admin-dashboard/${\$run->id}/${\$step->slug}?section=program_overview&range=current";

    $t->get_ok($url => { 'HX-Request' => 'true' })
      ->status_is(200)
      ->content_unlike(qr/<html/i, 'HTMX section response is fragment');
};

subtest 'non-HTMX GET with section returns section content' => sub {
    my ($workflow) = $dao->find(Workflow => { slug => 'admin-dashboard' });
    my $run = $workflow->latest_run($dao->db);
    my $step = $run->latest_step($dao->db) || $workflow->first_step($dao->db);

    # Section requests render the sub-template (partial content).
    # Without HTMX, these are still useful for direct links / bookmarks.
    my $url = "/admin-dashboard/${\$run->id}/${\$step->slug}?section=program_overview";
    $t->get_ok($url)
      ->status_is(200);
};

# ============================================================
# HTMX GET for different sections
# ============================================================

subtest 'HTMX sections: waitlist, notifications, pending requests' => sub {
    my ($workflow) = $dao->find(Workflow => { slug => 'admin-dashboard' });
    my $run = $workflow->latest_run($dao->db);
    my $step = $run->latest_step($dao->db) || $workflow->first_step($dao->db);
    my $base = "/admin-dashboard/${\$run->id}/${\$step->slug}";

    for my $section (qw(waitlist_management recent_notifications pending_requests)) {
        $t->get_ok("$base?section=$section" => { 'HX-Request' => 'true' })
          ->status_is(200);
        $t->content_unlike(qr/<html/i, "$section returns fragment");
    }

    $t->get_ok("$base?section=pending_requests" => { 'HX-Request' => 'true' })
      ->content_like(qr/Queued Kid/, 'the queue names the child')
      ->content_like(qr{/entitlement-decision\?request_id=\Q${\$request->id}\E}, 'and links to the decision');
};

# Clients signed in as an admin and as staff, behind the real guards (no stubbed helpers).
my $staff = Registry::DAO::User->create( $dao->db, {
    name => 'Staff User', username => "dashboard_workflow_staff_$$",
    email => "dashboard_workflow_staff_$$\@example.com", user_type => 'staff',
} );
join_tenant( $dao, $staff, 'staff' );
my %guarded;
for my $who ( [ admin => $admin ], [ staff => $staff ] ) {
    my $client = Test::Registry::Mojo->new('Registry');
    authenticate_as( $client, $who->[1] );
    $guarded{ $who->[0] } = $client;
}

# The step URL the dashboard $client is shown names for its sections; a known section
# on it answers 200, so a refusal later is the section's, not the run's.
sub step_url_for ( $role, $client ) {
    $client->get_ok('/admin-dashboard')->status_is( 200, "$role: the dashboard renders through the real guard" );
    my $section = $client->tx->res->dom->at('[hx-get*="?section="]');
    my ($base) = ( $section ? $section->attr('hx-get') : '' ) =~ m{\A(/admin-dashboard/[^?]+)\?};
    ok $base, "$role: the page names its run's step URL";
    $client->get_ok( "$base?section=pending_requests" => { 'HX-Request' => 'true' } )
      ->status_is( 200, "$role: a known section answers on the run" );
    return $base;
}

# The step once listed every event on a date under ?section=todays_events, to staff as well as
# admins. The home's events panel is /admin/dashboard/todays_events, which shows staff only their
# own; the step's section is gone, so neither role reaches the unfiltered listing through it.
subtest 'the step has no todays_events section, for staff or admin' => sub {
    # Session 1 meets on 2027-06-07, taught by someone else: the listing would name it with its zone.
    for my $role (qw( admin staff )) {
        my $client = $guarded{$role};
        my $base   = step_url_for( $role, $client );
        $client->get_ok( "$base?section=todays_events&date=2027-06-07" => { 'HX-Request' => 'true' } )
          ->status_is( 404, "$role: the step answers no todays_events section" )
          ->content_unlike( qr{\(America/New_York\)}, "$role gets no event listing from the step" )
          ->content_unlike( qr{\d+/\d+ enrolled}, "$role gets no event's enrolment from the step" );
    }
};

subtest 'an unknown section under HTMX answers 404' => sub {
    for my $role (qw( admin staff )) {
        my $client = $guarded{$role};
        my $base   = step_url_for( $role, $client );
        $client->get_ok( "$base?section=no_such_section" => { 'HX-Request' => 'true' } )
          ->status_is( 404, "$role: an unknown section is not found" )
          ->element_exists_not( '[data-home]', 'no dashboard is swapped into the target' )
          ->content_unlike( qr/data-home-panel/, 'nor any of its panels' );
    }
};

# A bookmarked or typed URL arrives without HX-Request. /admin-dashboard starts the run through
# workflows#index; the step URL goes through the step's own action.
subtest 'an unknown section without HTMX answers 404' => sub {
    for my $role (qw( admin staff )) {
        my $client = $guarded{$role};
        my $base   = step_url_for( $role, $client );
        for my $url ( '/admin-dashboard', $base ) {
            $client->get_ok("$url?section=no_such_section")
              ->status_is( 404, "$role: $url with an unknown section is not found" )
              ->element_exists_not( '[data-home]', "$role: $url renders no dashboard" );
        }
        $client->get_ok('/admin-dashboard')->status_is( 200, "$role: /admin-dashboard with no section is the dashboard" );
    }
};

# ============================================================
# Notifications by kind, and errors that a panel hides
# ============================================================

sub section_url ($query) { step_url_for( 'admin', $t ) . "?section=$query" }

subtest 'each filter of the notifications shows its own types, of all that exist' => sub {
    my @types = $dao->db->query('SELECT unnest(enum_range(NULL::registry.notification_type))::text')->arrays->map( sub { $_->[0] } )->each;
    $dao->db->insert( 'notifications', { user_id => $admin->id, type => $_, channel => 'email', subject => "About $_", message => 'x' } ) for @types;
    my %of = (
        attendance => [ grep { /\Aattendance_/ } @types ],
        waitlist   => [ grep { /\A(?:waitlist|signup)_/ } @types ],    # signup's are the platform's own waitlist
        message    => [ grep { /\Amessage_/ } @types ],
        all        => \@types,
    );
    my $url = section_url('recent_notifications&limit=50');
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    for my $filter ( sort keys %of ) {
        cmp_ok scalar $of{$filter}->@*, '>', 1, "there are types for $filter";
        for my $at ( "$url&type=$filter", "/admin/dashboard/recent_notifications?limit=50&type=$filter" ) {
            $t->get_ok( $at => { 'HX-Request' => 'true' } )->status_is(200);
            my @shown = $t->tx->res->dom->find('.item-title')->map( sub { $_->all_text =~ /About (\w+)/ ? $1 : () } )->each;
            is_deeply [ sort @shown ], [ sort $of{$filter}->@* ], "$filter shows those and no others";
        }
    }
    is_deeply \@warned, [], 'and nothing goes wrong on the way';
};

subtest 'an error behind a panel reaches the log, without what was sent, and the page still opens' => sub {
    my $url = section_url('recent_notifications');
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    $t->get_ok( "$url&limit=ada\@home.example" => { 'HX-Request' => 'true' } )->status_is(200)
      ->content_unlike( qr/No recent notifications/, 'the panel opens, and does not say that there are none' );
    is scalar @warned, 1, 'the error is logged once';
    like $warned[0], qr/admin dashboard: recent notifications/, 'naming the panel';
    like $warned[0], qr/SQLSTATE 22P02/, 'and the error';
    unlike $warned[0], qr/home\.example/, 'but not the value';
    $t->content_like( qr/This could not be loaded\. Load the page again in a moment\./, 'the panel says that it failed' );
    @warned = ();
    $t->get_ok( "$url&limit=ada%22home.example%22x" => { 'HX-Request' => 'true' } )->status_is(200);
    unlike $warned[0], qr/ada|home\.example/, 'also when a quote is in it';

    @warned = ();
    my @broken = qw( projects waitlist_entries entitlement_requests notifications );
    $dao->db->query("ALTER TABLE registry.$_ RENAME TO ${_}_gone") for @broken;
    $t->get_ok('/admin-dashboard')->status_is(200)->content_like( qr/Admin Dashboard/, 'the page opens with every panel broken' );
    $t->text_is( '#monthly-revenue .stat-value' => 'Unknown', 'and claims no figure that it does not have' );
    is $t->tx->res->dom->find("[data-home-panel=$_] [data-not-loaded]")->size, 1, "$_ says that it could not be loaded"
        for qw( program_overview waitlist_management pending_requests recent_notifications );
    is $t->tx->res->dom->find('[data-not-loaded]')->size, 5, 'and so do the alerts';
    $t->content_unlike( qr/No Programs|No waitlist entries|Nothing is waiting|No recent notifications/, 'none reads as empty' );
    $dao->db->query("ALTER TABLE registry.${_}_gone RENAME TO $_") for @broken;
    $t->get_ok('/admin-dashboard')->status_is(200)->element_exists_not( '[data-not-loaded]', 'mended, nothing says so' );
    for my $panel ( 'overview', 'programs', 'waitlist', 'pending requests', 'recent notifications', 'enrollment alerts', 'waitlist summary' ) {
        is scalar( grep { /admin dashboard: \Q$panel\E could not be read/ } @warned ), 1, "$panel: said once";
    }
    like join( '', @warned ), qr/relation "notifications" does not exist/, 'with the name of what is missing in the database';
    is_deeply [ grep { tr/\n// != 1 } @warned ], [], 'a line each';
};

done_testing;
