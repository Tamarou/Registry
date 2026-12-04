# ABOUTME: Controller tests that every link the parent dashboard offers reaches a real page.
# ABOUTME: Follows the hrefs the templates actually render: browse programs, and Drop and Transfer into the entitlement workflows.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::Helpers qw(authenticate_as import_all_workflows join_tenant);
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Registry::DAO::EntitlementRequest;
use Registry::DAO::Family;
use Registry::Controller::ParentDashboard;
use Registry::Service::Stripe;
use Mojo::Promise;
use Time::HiRes qw( time );
use Mojolicious::Routes::Match;
use Mojo::URL;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $t = Test::Registry::Mojo->new('Registry');
# Pin the controller's dao() to the seeded test schema regardless of tenant.
$t->app->helper(dao => sub { $dao });

my $parent = $dao->create(User => {
    username => 'dest_parent', name => 'Destination Parent',
    user_type => 'parent', email => 'dest@example.com',
});
my $child = Registry::DAO::Family->add_child($db, $parent->id, {
    child_name => 'Destination Kid', birth_date => '2017-01-01', grade => '4',
    medical_info => {}, emergency_contact => { name => 'P', phone => '555' },
});

join_tenant( $dao, $parent );
authenticate_as($t, $parent);

# The links under test are rendered by the templates, so the test follows what
# the page actually offers rather than a URL copied out of the source.
sub link_named ($label) {
    my $dom = $t->tx->res->dom;
    my ($a) = grep { $_->all_text =~ /\Q$label\E/ } $dom->find('a')->each;
    return $a ? $a->attr('href') : undef;
}

# Where the router sends a GET for this href: the controller, action and
# captures Mojolicious resolves, so a link is checked against the app's own
# routing table rather than against a URL copied out of the source.
sub dispatch_of ($href) {
    my $c     = $t->app->build_controller;
    my $match = Mojolicious::Routes::Match->new( root => $t->app->routes );
    $match->find( $c, { method => 'GET', path => Mojo::URL->new($href)->path->to_string } );
    return $match->stack->[-1] // {};
}

subtest 'empty dashboard sends a parent to the storefront, not the removed /school' => sub {
    $t->get_ok('/parent/dashboard')->status_is(200)
      ->content_like(qr/No Active Bookings/, 'parent has nothing booked yet');

    my $href = link_named('Browse Programs');
    ok $href, 'empty state offers a Browse Programs link';

    # A missing link must not pass by default, so an absent href is routed as a
    # path that cannot match the storefront.
    my $to = dispatch_of( $href // '/no-link-was-rendered' );
    is $to->{controller}, 'workflows', 'link routes to the workflow controller';
    is $to->{action},     'index',     'link routes to a storefront index';
    is $to->{workflow},   undef,
      'link is the storefront root, not a named page such as the removed /school';

    $t->get_ok($href)->status_is(200)
      ->element_exists('div.landing-page', 'destination renders the storefront landing page');
};

subtest 'waitlist status page renders and its storefront link works' => sub {
    $t->get_ok('/waitlist/status')->status_is(200)
      ->content_like(qr/No Active Waitlists/, 'waitlist status page rendered its empty state');

    my $href = link_named('Browse Programs');
    ok $href, 'waitlist empty state offers a Browse Programs link';

    my $to = dispatch_of( $href // '/no-link-was-rendered' );
    is $to->{controller}, 'workflows', 'link routes to the workflow controller';
    is $to->{action},     'index',     'link routes to a storefront index';
    is $to->{workflow},   undef,
      'link is the storefront root, not a named page such as the removed /school';

    $t->get_ok($href)->status_is(200)
      ->element_exists('div.landing-page', 'destination renders the storefront landing page');
};

# --- Now give the parent a booking to drop or transfer ----------------------
my $session = make_session( $db, name => 'Wheel Week 1' );
my $version = session_offer( $db, $session, policies => {
    refund => { kind => 'none' }, change => { kind => 'window', window_hours => 48, fee_cents => 0, targets => 'same_offer' } } );
my $booking = book_child( $db, $session, $version, $parent->id, $child->id );

# The newest run of a workflow is the one the request under test just started.
sub latest_run_for ($slug) {
    my ($workflow) = $dao->find( Workflow => { slug => $slug } );
    return $workflow->latest_run( $dao->db );
}

# Both links are followed to the page they open, not just checked against the
# routing table: the first step of either workflow reads the acting user off the
# run, which nothing but the controller can put there.
subtest 'drop and transfer lead to the entitlement workflows' => sub {
    $t->get_ok('/parent/dashboard')->status_is(200)
      ->content_like(qr/Wheel Week 1/, 'dashboard lists the booking')
      ->content_like(qr/Destination Kid/, 'under the child');

    my $drop = link_named('Drop');
    ok $drop, 'dashboard offers a Drop link';
    my $to = dispatch_of($drop);
    is $to->{controller}, 'workflows',          'Drop link routes to the workflow controller';
    is $to->{action},     'index',              'Drop link starts a workflow rather than resuming a step';
    is $to->{workflow},   'entitlement-refund', 'Drop link names the refund workflow';
    is Mojo::URL->new($drop)->query->param('entitlement_id'), $booking->id, 'Drop link carries this booking';

    my $transfer = link_named('Transfer');
    ok $transfer, 'dashboard offers a Transfer link';
    $to = dispatch_of($transfer);
    is $to->{controller}, 'workflows',          'Transfer link routes to the workflow controller';
    is $to->{action},     'index',              'Transfer link starts a workflow rather than resuming a step';
    is $to->{workflow},   'entitlement-change', 'Transfer link names the change workflow';
    is Mojo::URL->new($transfer)->query->param('entitlement_id'), $booking->id, 'Transfer link carries this booking';

    # The booking travels with the link, so the choosing step completes on arrival.
    $t->get_ok($drop)->status_is(200);
    is latest_run_for('entitlement-refund')->data->{refund_entitlement_id}, $booking->id,
        'the refund run is positioned on the booking the link named';
    $t->reset_session;
    authenticate_as( $t, $parent );
    $t->get_ok($transfer)->status_is(200);
    is latest_run_for('entitlement-change')->data->{change_entitlement_id}, $booking->id,
        'the change run is positioned on the booking the link named';
};

subtest 'a booking with a request waiting offers neither link' => sub {
    Registry::DAO::EntitlementRequest->open( $db, {
        entitlement_id => $booking->id, kind => 'refund', workflow_run_id => latest_run_for('entitlement-refund')->id,
        outcome => {}, requested_by => $parent->id,
    } );
    $t->get_ok('/parent/dashboard')->status_is(200)
      ->content_like(qr/drop request is waiting/, 'the parent is told it waits');
    is link_named('Drop'),     undef, 'no Drop link';
    is link_named('Transfer'), undef, 'no Transfer link';
};

subtest 'a past due booking renders without a pay link when Stripe gives none' => sub {
    my $ic = instalment_checkout( $db, parent => $parent->id );
    $ic->{entitlement}->mark_past_due( $db, 'in_dest_1' );
    $t->get_ok('/parent/dashboard')->status_is(200)
      ->content_like(qr/payment has been missed/, 'the missed payment is shown')
      ->content_like(qr/pay link in the email/, 'with no link, the parent is pointed at the email');
};

# The tenant has a Stripe account, so the dashboard asks Stripe for the pay link.
$db->query( q{UPDATE registry.tenants SET stripe_connect_account_id = 'acct_dashboard' WHERE slug = 'registry'} );

subtest 'a past due booking shows the pay link Stripe gives' => sub {
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_invoice_async = sub ( $s, $id ) {
        Mojo::Promise->resolve( { id => $id, status => 'open', hosted_invoice_url => 'https://invoice.stripe.com/i/dash' } ) };
    $t->get_ok('/parent/dashboard')->status_is(200);
    is $t->tx->res->dom->at('a[href="https://invoice.stripe.com/i/dash"]')->all_text, 'Pay now', 'the link is Pay now';
};

subtest 'a slow pay link lookup does not hold the dashboard' => sub {
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_invoice_async = sub ( $s, $id ) { Mojo::Promise->new };    # never answers
    local $Registry::Controller::ParentDashboard::PAY_LINK_WAIT = 0.3;
    my $start = time;
    $t->get_ok('/parent/dashboard')->status_is(200)
      ->content_like(qr/pay link in the email/, 'the page falls back to the emailed link')
      ->content_like(qr/Wheel Week 1/, 'and still shows the booking');
    cmp_ok time - $start, '<', 2.5, 'without waiting for Stripe';
};

subtest 'the old drop, transfer and available-sessions routes are gone' => sub {
    $t->post_ok('/parent/dashboard/drop_enrollment')->status_is(404);
    $t->post_ok('/parent/dashboard/request_transfer')->status_is(404);
    $t->get_ok('/api/sessions/available')->status_is(404);
};

done_testing;
