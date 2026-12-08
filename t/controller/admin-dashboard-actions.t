# ABOUTME: Controller tests proving AdminDashboard route actions are callable via Mojolicious dispatch.
# ABOUTME: Guards against the Object::Pad method-signature mismatch that left the dashboard dead (issue #178).
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Registry;
use Test::Registry::DB;
use Test::Registry::Helpers qw(authenticate_as);
use Test::Registry::Helpers qw(join_tenant);

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

my $t = Test::Registry::Mojo->new('Registry');

my $admin = $dao->create(User => {
    username  => 'dashboard_actions_admin_' . $$,
    name      => 'Dashboard Admin',
    email     => "dashboard_actions_admin_$$\@test.local",
    user_type => 'admin',
    password  => 'x',
});
join_tenant( $dao, $admin );
authenticate_as($t, $admin);

# These actions were declared `method foo ($c)`, which dies under Mojolicious
# dispatch ("Too few arguments") because the controller is the implicit
# invocant -- so every admin_dashboard#* route returned 500 before reaching its
# body. These two endpoints execute their body fully on an empty database, so
# they isolate the dispatch fix from data-dependent behaviour: export reaches a
# successful render, and send_bulk_message reaches its input validation. Both
# returned 500 (arity death) before the fix.
#
# Every dashboard section is dispatchable too, and each answers on an empty database: no
# program, booking, request or child waiting. A section that dies on nothing to show is a
# dashboard that is dead for a new tenant.

subtest 'export action dispatches and renders' => sub {
    $t->get_ok('/admin/dashboard/export?type=enrollments&_format=json')
      ->status_is(200, 'export returns 200 (was 500 arity death before #178 fix)');
};

subtest 'send_bulk_message dispatches and validates input' => sub {
    $t->post_ok('/admin/dashboard/send_bulk_message' => form => {})
      ->status_is(400, 'missing fields returns 400 (was 500 arity death before #178 fix)');
};

subtest 'every section answers on an empty database' => sub {
    for my $section (qw( program_overview todays_events waitlist_management recent_notifications
                         pending_requests outstanding_instalments )) {
        $t->get_ok("/admin/dashboard/$section")->status_is(200, "$section answers");
    }
    $t->get_ok('/admin/dashboard/enrollment_trends')->status_is(200)->content_type_like(qr{json});
};

done_testing();
