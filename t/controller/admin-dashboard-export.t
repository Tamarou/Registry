# ABOUTME: Controller tests for AdminDashboard CSV export functionality
# ABOUTME: Tests HTTP endpoints, content negotiation, and proper CSV format rendering

use 5.42.0;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw( done_testing is ok subtest like unlike diag plan )];
defer { done_testing };

use Test::Registry::Mojo;
use Registry;
use Test::Registry::DB;
use Test::Registry::Helpers qw(authenticate_as);
use Test::Registry::Helpers qw(join_tenant);

# Set up test database
my $test_db = Test::Registry::DB->new();
my $dao = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

my $t = Test::Registry::Mojo->new('Registry');

# Signed in as an admin, because the export is behind the admin guard. Without
# this every request here answered 302 to the login page -- and `get_ok` is
# satisfied by a redirect, so a file named for CSV export functionality had
# never once reached the export.
my $admin = $dao->create(User => {
    username  => 'export_admin',
    name      => 'Export Admin',
    email     => 'export_admin@test.local',
    user_type => 'admin',
    password  => 'x',
});
join_tenant( $dao, $admin );
authenticate_as($t, $admin);

subtest "Admin dashboard export endpoint exists" => sub {
    plan tests => 2;

    # "status doesn't matter for route existence" was the old comment, and it is
    # how this file spent its life asserting a redirect to the login page.
    $t->get_ok('/admin/dashboard/export')->status_is(200);
};

# This subtest was three bare get_ok calls and no mention of a format, under a
# name that promised content negotiation. get_ok asks only that a response came
# back, so it passed while the route answered text/html to every one of them --
# `?format=` stopped taking part in negotiation, respond_to fell through to its
# `any` branch, and a link promising a spreadsheet returned a web page.
subtest "CSV export content negotiation" => sub {
    $t->get_ok('/admin/dashboard/export?type=enrollments&format=csv')
      ->status_is(200)
      ->content_type_like(qr/csv/, 'format=csv answers as CSV, not as a web page');

    $t->get_ok('/admin/dashboard/export?type=enrollments&format=json')
      ->status_is(200)
      ->content_type_like(qr/json/, 'format=json answers as JSON');

    # `_format` is the spelling Mojolicious wants now, and one test already used
    # it. Both have to work, because the links in the template use the other.
    $t->get_ok('/admin/dashboard/export?type=enrollments&_format=json')
      ->status_is(200)
      ->content_type_like(qr/json/, '_format=json answers as JSON too');

    # No format named at all: CSV is the documented default.
    $t->get_ok('/admin/dashboard/export?type=enrollments')
      ->status_is(200)
      ->content_type_like(qr/csv/, 'the default is CSV');

    # A download, not a page to look at.
    $t->get_ok('/admin/dashboard/export?type=enrollments&format=csv')
      ->header_like('Content-Disposition', qr/attachment/, 'served as an attachment')
      ->header_like('Content-Disposition', qr/enrollments\.csv/, 'named for what it holds');

    done_testing;
};

subtest "CSV renderer functionality" => sub {
    plan tests => 4;

    # Test that the CSV renderer was registered properly
    my $app = $t->app;
    ok $app->renderer->handlers->{csv}, 'CSV renderer is registered';

    # Test CSV rendering with sample data
    my $sample_data = [
        { id => 1, name => 'Test Item', status => 'active' },
        { id => 2, name => 'Test "Quoted" Item', status => 'pending' }
    ];

    # Create a mock controller to test renderer
    my $mock_c = Mojolicious::Controller->new;
    $mock_c->app($app);

    my $output = '';
    my $options = { csv => $sample_data };

    # Call the CSV renderer directly
    $app->renderer->handlers->{csv}->($app->renderer, $mock_c, \$output, $options);

    ok $output, 'CSV renderer produces output';
    # Check that all expected headers are present (order may vary)
    like $output, qr/"name"/, 'CSV contains name header';
    like $output, qr/"Test ""Quoted"" Item"/, 'CSV properly escapes quotes';
};

# Same shape as above: three get_ok calls that asked only for a response. Each
# type now has to come back as CSV, because an export of the wrong content type
# is not an export.
subtest "Export data types" => sub {
    for my $type (qw( enrollments attendance waitlist )) {
        $t->get_ok("/admin/dashboard/export?type=$type&format=csv")
          ->status_is(200)
          ->content_type_like(qr/csv/, "$type exports as CSV")
          ->header_like('Content-Disposition', qr/\Q$type\E\.csv/,
              "and is named $type.csv");
    }

    done_testing;
};

# Every subtest above runs on an empty database, so all of them pass on "No data
# available for export". This one puts a row in each export and requires it to
# come out the other end -- the difference between an endpoint that answers and
# an export that exports.
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking refund_of );
use Registry::DAO::WaitlistEntry;

my $db = $dao->db;
# Days that have begun, so the day can be marked.
my $session = make_session( $db, days => [qw( 2020-06-01 )], capacity => 1,
    waitlist => { kind => 'queue', offer_hold_hours => 24 } );
my $version = session_offer( $db, $session, policies => { refund => { kind => 'none' }, use => { kind => 'optional_attendance' } } );
my ( $parent, $child ) = family_with_child( $db, child_name => 'Exportable Child' );
my ( $booking, $payment ) = paid_booking( $db, $session, $version, $parent, $child, 30000, ends_at => '2099-01-01T00:00:00Z' );
refund_of( $db, $booking, $payment, 5000 );
my ($day) = map { $_->{id} } $session->session_days($db)->@*;
$booking->mark_day( $db, $day, 'present', $admin->id );
my ( $wparent, $wchild ) = family_with_child( $db, child_name => 'Exportable Child Two' );
Registry::DAO::WaitlistEntry->join( $db, {
    resource_id => $session->id, family_member_id => $wchild->id, payer_user_id => $wparent->id,
} );

subtest "an export carries the rows it is an export of" => sub {
    my %expect = (
        enrollments => 'Exportable Child',
        attendance  => 'Exportable Child',
        waitlist    => 'Exportable Child Two',
    );
    for my $type (qw( enrollments attendance waitlist )) {
        $t->get_ok("/admin/dashboard/export?type=$type&format=csv")
          ->status_is(200)
          ->content_like(qr/\Q$expect{$type}\E/,
              "the $type export carries the child it is about")
          ->content_unlike(qr/No data available/,
              "and is not the empty-export placeholder");
    }

    $t->get_ok('/admin/dashboard/export?type=attendance&format=csv')
      ->content_like(qr/event_time/, 'attendance names the day time column')
      ->content_like(qr/present/, 'and carries the mark');

    done_testing;
};

subtest "the export has the entitlement columns" => sub {
    $t->get_ok('/admin/dashboard/export?type=enrollments&format=csv')->status_is(200);
    my ( $header, @lines ) = split /\n/, $t->tx->res->text;
    is $header, '"child","offer","paid_cents","session","state"', 'the columns are the booking\'s, not the old enrollment\'s';
    my ($row) = grep { /Exportable Child"/ } @lines;
    like $row, qr/,"25000",/, 'paid cents are what it paid less the refund';
    like $row, qr/"active"/, 'with the state of the booking';
    like $row, qr/\Q@{[ $session->name ]}\E/, 'and its session';

    $t->get_ok('/admin/dashboard/export?type=enrollments&format=json')->status_is(200);
    ok !exists $t->tx->res->json->[0]{enrollment_id}, 'no column is left from the retired enrollments table';
};

subtest "export cells cannot start a formula" => sub {
    my $session = make_session( $db, capacity => 10 );
    my $version = session_offer( $db, $session );
    my ( $fp, $fc ) = family_with_child( $db, child_name => '=HYPERLINK("http://evil.example","x")' );
    paid_booking( $db, $session, $version, $fp, $fc, 1000, ends_at => '2099-01-01T00:00:00Z' );
    $t->get_ok('/admin/dashboard/export?type=enrollments&format=csv')->status_is(200);
    my $csv = $t->tx->res->text;
    like $csv, qr/"'=HYPERLINK/, 'a name that starts with = is quoted as text';
    unlike $csv, qr/(?:\A|,|\n)"=HYPERLINK/, 'and no cell starts with it';
    for my $lead (qw( + - @ )) {
        my ( $p, $c ) = family_with_child( $db, child_name => "${lead}cmd|calc" );
        paid_booking( $db, $session, $version, $p, $c, 1000, ends_at => '2099-01-01T00:00:00Z' );
    }
    $t->get_ok('/admin/dashboard/export?type=enrollments&format=csv');
    like $t->tx->res->text, qr/"'\+cmd\|calc".*"'-cmd\|calc"|"'-cmd\|calc".*"'\+cmd\|calc"/s, 'as do + and -';
    like $t->tx->res->text, qr/"'\@cmd\|calc"/, 'and @';
    $t->get_ok('/admin/dashboard/export?type=enrollments&format=json')->status_is(200);
    ok scalar( grep { $_->{child} =~ /\A=HYPERLINK/ } $t->tx->res->json->@* ), 'the JSON export is unchanged: only a spreadsheet reads a formula';
};

subtest "AdminDashboard controller methods exist" => sub {
    plan tests => 1;

    # Verify the export_data method exists on the controller
    ok(Registry::Controller::AdminDashboard->can('export_data'), 'AdminDashboard has export_data method');
};