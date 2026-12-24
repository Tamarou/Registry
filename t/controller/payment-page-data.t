#!/usr/bin/env perl
# ABOUTME: The three payment pages hand Stripe's values to public/js/pages/stripe-payment.js as data on the form, with no inline script.
# ABOUTME: Only the Stripe form's button starts disabled; the plain Pay button posts to the server and needs no script.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::Promise;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Change qw( paid_for );
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant days_from_now );
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Sessions qw( make_session session_offer held_cart );
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::Offer;
use Registry::DAO::Resource;
use Registry::Service::Stripe;
use Registry::Terms;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
local $ENV{STRIPE_PUBLISHABLE_KEY} = 'pk_test_page';
local $ENV{STRIPE_SECRET_KEY}      = 'sk_test_never_on_the_page';
import_all_workflows($dao);

# The platform tenant sells everything here, on its own Stripe account.
Test::Registry::Fixtures::platform_seller($db);
$db->query( q{UPDATE registry.tenants SET stripe_connect_account_id = 'acct_page', stripe_charges_enabled = TRUE,
              stripe_details_submitted = TRUE WHERE slug = 'registry'} );
give_tenant_terms( $db, 'registry', { rate => '0.025' } );

no warnings 'redefine';
my $intents = 0;
local *Registry::Service::Stripe::create_payment_intent_async = sub ( $self, $params ) {
    $intents++;
    Mojo::Promise->resolve( { id => "pi_page$intents", client_secret => "pi_page${intents}_secret_page" } );
};

my $teacher = Test::Registry::Fixtures::create_user( $dao,
    { username => 'page_teacher', name => 'Page Teacher', email => 'teacher@page.test', user_type => 'staff' } );
my $room = Test::Registry::Fixtures::create_location( $db,
    { name => 'Page room', slug => 'page-room', time_zone => 'America/New_York' } );

# A new parent of the platform tenant, and a client signed in as them.
sub parent ($name) {
    my $user = Test::Registry::Fixtures::create_user( $dao,
        { username => "page_$name", name => "Page $name", email => "$name\@page.test", user_type => 'parent' } );
    join_tenant( $dao, $user, 'parent' );
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user );
    return ( $user, $t );
}

# A published offer of a new class, and the seats of its occurrences, each $_ hours from now.
sub class_offer ( $name, $hours, %terms ) {
    my $class = $db->insert( 'projects', { name => $name, slug => lc $name }, { returning => 'id' } )->hash->{id};
    my @seats = map {
        my $event = $db->insert( 'events', {
            project_id => $class, location_id => $room->id, teacher_id => $teacher->id,
            time       => \"now() + interval '$_ hours'", duration => 90, status => 'published', capacity => 4,
        }, { returning => 'id' } )->hash->{id};
        Registry::DAO::Resource->for_occurrence( $db, $event );
    } @$hours;
    my $version = Registry::DAO::Offer->create( $db, { name => "$name seat" } )
        ->draft( $db, offer_terms( undef, class_project_id => $class, %terms ) )->publish($db);
    return ( $version, @seats );
}

# Submits the page's form with %fields and opens the page it leads to; returns that page's URL.
sub submit ( $t, %fields ) {
    $t->post_ok( $t->tx->res->dom->at('#workflow-content form')->attr('action') => form => \%fields )->status_is(302);
    my $next = $t->tx->res->headers->location;
    $t->get_ok($next)->status_is(200);
    return $next;
}

# At the payment page $url: the plain form first, then the Stripe form its button leads to.
sub check_page ( $t, $url ) {
    $t->get_ok($url)->status_is(200)
        ->element_exists( 'form[method="POST"] button.btn-primary[type="submit"]', 'the plain Pay button is there' )
        ->element_exists_not( '#workflow-content button[disabled]', 'and works without a script' )
        ->element_exists_not( '#workflow-content script', 'which the page does not load' );

    $t->post_ok($url)->status_is(200);
    my $form = $t->tx->res->dom->at('form#payment-form') or return fail 'the Stripe form is shown';
    is $form->attr('data-publishable-key'), 'pk_test_page', 'the form carries the publishable key';
    is $form->attr('data-stripe-account'), 'acct_page', "the seller's account";
    is $form->attr('data-client-secret'), "pi_page${intents}_secret_page", "the payment's client secret";
    is $form->attr('data-return-url'), $t->ua->server->url->path($url)->to_string, 'and the full address to come back to';
    ok $form->at('#payment-element'), "with a place for Stripe's fields";
    ok $form->at('button[type="submit"][disabled]'), 'and its button is disabled until the script is ready';

    is_deeply [ map { $_->attr('src') // 'inline' } $t->tx->res->dom->find('#workflow-content script')->each ],
        [ 'https://js.stripe.com/v3/', '/js/pages/stripe-payment.js' ], "Stripe's script, then ours, and none inline";
    $t->element_exists_not( '#workflow-content script[defer], #workflow-content script[async]', 'loaded in order' );
}

subtest 'session-checkout' => sub {
    my ( $parent, $t ) = parent('cart');
    my $kid = Registry::DAO::FamilyMember->create( $db,
        { family_id => $parent->id, child_name => 'Kid', birth_date => '2016-01-01' } );
    my $s = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ] );
    my ($run) = held_cart( $dao, $parent->id, [ $kid->id, $s->id, session_offer( $db, $s, price_cents => 5000 )->id, 'pay' ] );
    check_page( $t, "/session-checkout/@{[ $run->id ]}/payment" );
};

subtest 'in-studio-booking' => sub {
    my ( undef, $t ) = parent('booking');
    my ( $version, $seats ) = class_offer( 'Booking', [168], price_cents => 3000 );
    $t->get_ok('/in-studio-booking')->status_is(200);
    submit( $t, occurrence_id => $seats->id );
    submit( $t, offer_version_id => $version->id, count => 1, agree_to_terms => 1,
        terms_version_shown => Registry::Terms::VERSION );
    submit( $t, action => 'continue_logged_in' );
    like my $url = submit($t), qr{/payment\z}, 'the walk reaches payment';
    check_page( $t, $url );
};

subtest 'entitlement-change' => sub {
    my ( $holder, $t ) = parent('change');
    my ( $version, $from, $to ) = class_offer( 'Change', [ 72, 96 ], policies => {
        refund => { kind => 'none' },
        change => { kind => 'window', window_hours => 48, fee_cents => 1000, targets => 'same_offer' },
        expiry => { kind => 'end_of_occurrence' } } );
    my $booking = Registry::DAO::Entitlement->grant( $db, {
        holder_user_id   => $holder->id,
        paid_for( $db, 'registry', $holder->id, $version->price_cents ),
        offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at        => '2020-01-01T00:00:00Z', ends_at => ( $from->occurrence_window($db) )[1],
        resource_id      => $from->id, units => 1 } );
    $t->get_ok( '/entitlement-change?entitlement_id=' . $booking->id )->status_is(200);
    submit( $t, target_occurrence_id => $to->id );
    submit($t);
    like my $url = submit($t), qr{/pay\z}, 'the walk reaches payment';
    check_page( $t, $url );
};

done_testing;
