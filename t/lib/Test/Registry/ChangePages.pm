# ABOUTME: Test helper: bookings that may be changed, and the entitlement-change walk over HTTP as far as its payment page.
# ABOUTME: Loading it makes the database, the workflows, the seller and a fake Stripe; it exports them.
use 5.42.0;
use warnings;

package Test::Registry::ChangePages;

use Exporter 'import';
our @EXPORT = qw( $test_db $dao $db $stripe $made $teacher member occurrences booking client run_of form_of submit hold_at holds_on runs payments_of to_payment paid_after_its_seats_lapsed );

use Test::More;
use Mojo::Promise;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::FakeStripe;
use Test::Registry::Change qw( paid_for );
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::SessionCheckout qw( drive post_succeeded );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::Offer;
use Registry::DAO::Payment;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::PriceOps::Hold;

# The tests send more in a minute than one visitor may.
$ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;

our $test_db = Test::Registry::DB->new;
our $dao     = $test_db->db;
our $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

# The platform tenant sells the class, so a change fee has an account and terms to be charged under.
Test::Registry::Fixtures::platform_seller($db);
$db->query( q{UPDATE registry.tenants SET stripe_charges_enabled = true, stripe_details_submitted = true
               WHERE slug = 'registry'} );
give_tenant_terms( $db, 'registry', { rate => '0.025' } );

our $stripe = Test::Registry::FakeStripe->new( seconds => 0 );    # no request leaves this machine

our $made = 0;

sub member ( $role, $type = $role ) {
    my $n    = ++$made;
    my $user = Test::Registry::Fixtures::create_user( $dao, {
        username => "ec_${role}_$n", name => "EC $role $n", email => "ec_${role}_$n\@change.test",
        user_type => $type } );
    join_tenant( $dao, $user, $role );
    return $user;
}

our $teacher = member('staff');

# A class whose occurrences start $hours from now, each with $capacity seats,
# and a published offer version covering them with a 48-hour change window
# costing $fee cents. Returns the version and the occurrences' resources.
sub occurrences ( $fee, $capacity, @hours ) {
    my $class = $db->insert( 'projects', { name => 'Class ' . ++$made, slug => "ec-class-$made" },
        { returning => 'id' } )->hash->{id};
    my @resources = map {
        my $room = $db->insert( 'locations', { time_zone => 'America/New_York', name => 'Room ' . ++$made, slug => "ec-room-$made" },
            { returning => 'id' } )->hash->{id};
        my $event = $db->insert( 'events', {
            project_id => $class, location_id => $room, teacher_id => $teacher->id,
            time       => \"now() + interval '$_ hours'", duration => 90, status => 'published', capacity => $capacity,
        }, { returning => 'id' } )->hash->{id};
        Registry::DAO::Resource->for_occurrence( $db, $event );
    } @hours;
    my $version = Registry::DAO::Offer->create( $db, { name => 'Wheel class ' . $made } )
        ->draft( $db, offer_terms( undef, class_project_id => $class, policies => {
            refund => { kind => 'none' },
            change => { kind => 'window', window_hours => 48, fee_cents => $fee, targets => 'same_offer' },
            expiry => { kind => 'end_of_occurrence' } } ) )
        ->publish($db);
    return ( $version, @resources );
}

# $holder's entitlement under $version to $units seats of $resource.
sub booking ( $version, $resource, $holder, $units = 1 ) {
    my ( undef, $ends ) = $resource->occurrence_window($db);
    return Registry::DAO::Entitlement->grant( $db, {
        holder_user_id   => $holder->id,
        paid_for( $db, 'registry', $holder->id, $units * $version->price_cents ),
        offer_version_id => $version->id,
        payment_plan_id  => 'pay',
        starts_at        => '2020-01-01T00:00:00Z',
        ends_at          => $ends,
        resource_id      => $resource->id,
        units            => $units,
    } );
}

# A client with its own session, signed in as $user (none for anonymous).
sub client ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user ) if $user;
    return $t;
}

# The run a step URL names.
sub run_of ($url) {
    my ($id) = ( $url // '' ) =~ m{/entitlement-change/([0-9a-f-]{36})/};
    return $id && Registry::DAO::WorkflowRun->find( $db, { id => $id } );
}

sub form_of ($t) { $t->tx->res->dom->at('#workflow-content form') }

# Submits the page's form with %fields and follows the redirect. Returns the next URL.
sub submit ( $t, %fields ) {
    my $form = form_of($t) or return fail 'the page has a form';
    $t->post_ok( $form->attr('action') => form => \%fields )->status_is(302);
    my $next = $t->tx->res->headers->location;
    $t->get_ok($next)->status_is(200);
    return $next;
}

# Chooses $to as the destination on the page's form, accepts what it costs on the next, then holds it
# on the one after; returns the URL after.
sub hold_at ( $t, $to ) {
    submit( $t, target_occurrence_id => $to->id );
    submit($t);
    return submit($t);
}

sub holds_on ($resource) {
    my $live = Registry::PriceOps::Hold->live_sql('holds');
    $db->query( "SELECT count(*) FROM holds WHERE resource_id = ? AND $live", $resource->id )->array->[0];
}

sub runs () {
    $db->query( q{SELECT count(*) FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id
                   WHERE w.slug = 'entitlement-change'} )->array->[0];
}

sub payments_of ($run) {
    $db->query( q{SELECT count(*) FROM payments WHERE metadata->>'workflow_run_id' = ?}, $run->id )->array->[0];
}

# $holder walks a change of $e to $to as far as the payment page. Returns the client and the run.
sub to_payment ( $holder, $e, $to ) {
    my $t = client($holder);
    $t->get_ok( '/entitlement-change?entitlement_id=' . $e->id )->status_is(200);
    my $url = hold_at( $t, $to );
    like $url, qr{/pay\z}, 'the walk stops at the payment page';
    return ( $t, run_of($url) );
}

# The seats lapse under an open card form and the person presses Pay: when the money comes, and how the hold then is.
our %MOMENT = (
    'the cancel fails and the old form is paid' => sub ( $t, $run, $intent ) {
        $stripe->set( down => 'cancel' );
        $t->post_ok( '/entitlement-change/' . $run->id . '/pay' )->status_is(200);
        $stripe->set( down => '', intent => $intent, status => 'succeeded' );
    },
    'the form is paid while the cancel runs' => sub ( $t, $run, $intent ) {
        $stripe->set( slow => 'cancel', slow_for => 1 );
        my $token = $t->tx->res->dom->at('meta[name="csrf-token"]')->attr('content');
        Mojo::Promise->all( $t->ua->post_p( '/entitlement-change/' . $run->id . '/pay' => form => { csrf_token => $token } ),
            Mojo::Promise->timer(0.5)->then( sub { $stripe->set( intent => $intent, status => 'succeeded' ) } ) )->wait;
        $stripe->set( slow => '' );
    },
    'the hold was released before' => sub ( $t, $run, $intent ) {
        $db->query( q{UPDATE holds SET state = 'released' WHERE workflow_run_id = ?}, $run->id );
        $stripe->set( intent => $intent, status => 'succeeded' );
    },
    'the hold is gone' => sub ( $t, $run, $intent ) {
        $db->query( 'DELETE FROM holds WHERE workflow_run_id = ?', $run->id );
        $stripe->set( intent => $intent, status => 'succeeded' );
    },
);

# What becomes of a change that is paid then, whether the person or the webhook is first.
sub paid_after_its_seats_lapsed ($moment) {
    subtest "a change is paid after its seats lapsed, and $moment" => sub {
        local $ENV{STRIPE_SECRET_KEY}             = 'sk_test_placeholder';
        local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_local_change';
        die "no moment '$moment'\n" unless $MOMENT{$moment};
        my $account = $db->query( q{SELECT stripe_connect_account_id FROM registry.tenants WHERE slug = 'registry'} )->array->[0];
        for my $way ( [ 'free', 'press' ], [ 'free', 'webhook' ], [ 'full', 'press' ], [ 'full', 'webhook' ], [ 'closed', 'press' ], [ 'closed', 'webhook' ] ) {
            my ( $seats, $first ) = @$way;
            my ( $version, $from, $to ) = occurrences( 1000, 1, 72, 96 );
            my $holder = member('parent');
            my $e      = booking( $version, $from, $holder );
            my ( $t, $run ) = to_payment( $holder, $e, $to );
            $t->ua->max_redirects(5);
            my @logged;
            local $SIG{__WARN__} = sub { push @logged, @_ };
            my $page = '/entitlement-change/' . $run->id;
            $t->post_ok("$page/pay")->status_is(200)->element_exists('#payment-form');
            my $payment = sub { Registry::DAO::Payment->find( $db, { id => Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data->{owed_payment_id} } ) };
            my $intent  = $payment->()->stripe_payment_intent_id;
            $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE workflow_run_id = ?}, $run->id );
            booking( $version, $to, member('parent') ) if $seats eq 'full';
            $db->query( q{UPDATE events SET time = now() - interval '1 hour' WHERE id = ?}, $to->event_id ) if $seats eq 'closed';
            $MOMENT{$moment}->( $t, $run, $intent );

            my $webhook = sub { post_succeeded( $t, $payment->(), $account )->status_is(200); drive( $t->app->minion ) };
            my $press   = sub { $t->post_ok("$page/$_")->status_is(200) for qw( pay complete-change ) };
            my $ends    = sub {
                is $payment->()->status, $seats eq 'closed' ? 'refunded' : 'completed', "$seats, $first: the payment is known";
                is_deeply $e->units( $db, $to->id ), $seats eq 'free' ? [1] : [], $seats eq 'free' ? 'the booking has moved' : 'the booking has not moved';
                is scalar( grep { $_->{path} eq 'refunds' && $_->{payment_intent} eq $intent } $stripe->seen->{made}->@* ), $seats eq 'closed' ? 1 : 0, 'and is refunded once if the place is gone';
                is ref Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data->{change_needs_admin}, $seats eq 'full' ? 'HASH' : '', 'and one that is full goes to the admins';
            };
            $first eq 'press' ? $press->() : $webhook->();
            $ends->();
            $first eq 'press' ? $webhook->() : $press->();
            $ends->();
            $t->get_ok("$page/pay")->status_is(200)->content_like( qr/Your payment of \$10\.00 went through/, 'the payment page says so' )
                ->element_exists_not('#payment-form');
            is_deeply [ grep {/Pay/} $t->tx->res->dom->find('main button')->map('text')->each ], [], 'and has no button to pay';
        }
    };
}

1;
