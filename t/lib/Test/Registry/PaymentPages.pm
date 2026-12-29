# ABOUTME: Test helper: a parent's cart or booking held over HTTP and paid at a fake Stripe, with what the pages then say.
# ABOUTME: Loading it makes the database, the app and the seller, for the tests of the payment pages; it exports them.
use 5.42.0;
use warnings;

package Test::Registry::PaymentPages;

use Exporter 'import';
our @EXPORT = qw( $test_db $dao $db $stripe $seller $account $t $minion $parent @logged $NOTHING $NOT_CHECKED $ANEW $kids cart booking payments_of data_of shown says says_not press back_from_stripe form_secret started lapse fill entitlements refunds intents cancels pressing in_a_moment together only_unchecked booked_once refunded_once );

use Test::More;
use Mojo::Promise;
use Mojo::URL;
use Test::Registry::DB;
use Test::Registry::FakeStripe;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as days_from_now import_all_workflows join_tenant );
use Test::Registry::Mojo;
use Test::Registry::Offers qw( instalment_plan offer_terms );
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::SessionCheckout qw( drive post_succeeded );
use Test::Registry::Sessions qw( held_cart make_session session_offer );
use Registry;
use Registry::DAO::FamilyMember;
use Registry::DAO::Offer;
use Registry::DAO::Payment;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::WorkflowRun;
use Registry::PriceOps::Hold;
use Registry::Terms;

$ENV{STRIPE_SECRET_KEY}             = 'sk_test_placeholder_not_real';
$ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_local_payment_pages';

# The tests send more in a minute than one visitor may.
$ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;

our $test_db = Test::Registry::DB->new;
our $dao     = $test_db->db;
our $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
our $stripe = Test::Registry::FakeStripe->new( seconds => 0.01 );

our $seller = Test::Registry::Fixtures::platform_seller($db);
$db->query( q{UPDATE registry.tenants SET stripe_charges_enabled = TRUE, stripe_details_submitted = TRUE WHERE slug = ?}, $seller );
state_platform_terms( $db, $seller, { rate => '0.025' } );
our $account = $db->query( 'SELECT stripe_connect_account_id FROM registry.tenants WHERE slug = ?', $seller )->array->[0];

our $t      = Test::Registry::Mojo->new('Registry');
our $minion = $t->app->minion;
our $parent = Test::Registry::Fixtures::create_user( $dao, { username => 'pages_parent', name => 'Pages Parent',
    email => 'pages_parent@test.example', user_type => 'parent' } );
authenticate_as( $t, $parent );
$t->ua->max_redirects(5);

# What goes to the log is kept from the output, and read where a test is of it.
our @logged;
$SIG{__WARN__} = sub { push @logged, @_ };

our $NOTHING     = qr/Nothing (?:more )?has been charged/;
our $NOT_CHECKED = qr/Your payment could not be checked just now\. Wait a moment, then press Pay again: a payment that went through is not taken twice\./;
our $ANEW        = qr/Start a new (?:checkout|booking)/;
our $kids        = 0;

# A cart of one child held and owing $150: { run, at, session }.
sub cart () {
    my $kid     = Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => 'Kid ' . ++$kids, birth_date => '2016-01-01' } );
    my $session = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ] );
    my ($run) = held_cart( $dao, $parent->id, [ $kid->id, $session->id, session_offer( $db, $session, price_cents => 15000 )->id, 'pay' ] );
    return { run => $run, at => "/session-checkout/@{[ $run->id ]}/payment", seats => $session, kid => $kid };
}

# One seat of a class next week, held through the booking's own pages and owing $30.
sub booking () {
    my $n       = ++$kids;
    my $teacher = Test::Registry::Fixtures::create_user( $dao, { username => "pages_teacher_$n", name => 'T', email => "t$n\@test.example", user_type => 'staff' } );
    my $room    = Test::Registry::Fixtures::create_location( $db, { name => "Room $n", slug => "room-$n", time_zone => 'America/New_York' } );
    my $class   = Registry::DAO::Project->create( $db, { name => "Class $n", seats_per_occurrence => 6, metadata => { location_id => $room->id } } );
    my $event   = $db->query( q{INSERT INTO events (project_id, location_id, teacher_id, time, duration, capacity, status)
        VALUES (?, ?, ?, now() + interval '7 days', 90, 6, 'published') RETURNING id}, $class->id, $room->id, $teacher->id )->array->[0];
    my $seats   = Registry::DAO::Resource->for_occurrence( $db, $event );
    my $version = Registry::DAO::Offer->create( $db, { name => 'One seat' } )->draft( $db, offer_terms( undef, class_project_id => $class->id,
        price_cents => 3000, policies => { refund => { kind => 'none' }, expiry => { kind => 'end_of_occurrence' } } ) )->publish($db);
    $t->post_ok('/in-studio-booking');
    for my $form ( { occurrence_id => $seats->id }, { offer_version_id => $version->id, count => 1, agree_to_terms => 1,
            terms_version_shown => Registry::Terms::VERSION }, { action => 'continue_logged_in' }, {} ) {
        $t->post_ok( $t->tx->res->dom->at('#workflow-content form')->attr('action') => form => $form );
    }
    my $at = $t->tx->req->url->path->to_string;
    my ($id) = $at =~ m{/in-studio-booking/([^/]+)/payment\z} or die "not at payment but at $at";
    return { run => Registry::DAO::WorkflowRun->find( $db, { id => $id } ), at => $at, seats => $seats };
}

sub payments_of ($c) {
    map { Registry::DAO::Payment->find( $db, { id => $_ } ) }
        $db->query( q{SELECT id FROM payments WHERE metadata->>'workflow_run_id' = ? ORDER BY created_at}, $c->{run}->id )->arrays->flatten->each;
}
sub data_of ($c) { Registry::DAO::WorkflowRun->find( $db, { id => $c->{run}->id } )->data }
sub shown () { return $t->tx->res->dom->at('main')->all_text =~ s/\s+/ /gr }
sub says ( $what, $why ) { local $Test::Builder::Level = $Test::Builder::Level + 1; like shown(), $what, $why }
sub says_not ( $what, $why ) { local $Test::Builder::Level = $Test::Builder::Level + 1; unlike shown(), $what, $why }
sub press ($c) { $t->post_ok( $c->{at} )->status_is(200); return $t }
sub back_from_stripe ( $c, $intent ) { $t->get_ok( Mojo::URL->new( $c->{at} )->query( payment_intent => $intent ) )->status_is(200) }
sub form_secret () { my $form = $t->tx->res->dom->at('#payment-form'); return $form && $form->attr('data-client-secret') }

# The payer has the card form: the intent it is for.
sub started ($c) {
    press($c);
    ok form_secret(), 'the payer has the card form';
    return ( payments_of($c) )[-1]->stripe_payment_intent_id;
}
sub lapse ($c) { $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE workflow_run_id = ?}, $c->{run}->id ) }

# Somebody else takes every seat that is left.
sub fill ($c) {
    my $other = $c->{run}->workflow($db)->new_run($db);
    Registry::PriceOps::Hold->place( $db, { resource_id => $c->{seats}->id, units => $c->{seats}->free_units($db), workflow_run_id => $other->id,
        expires_at => \"clock_timestamp() + interval '1 hour'" } );
}
sub entitlements ($c) { $db->query( q{SELECT count(*) FROM entitlements WHERE payment_id = ANY(?)}, [ map { $_->id } payments_of($c) ] )->array->[0] }
sub refunds ($c) { my %of = map { $_->stripe_payment_intent_id // '' => 1 } payments_of($c); grep { $_->{path} eq 'refunds' && $of{ $_->{payment_intent} } } @{ $stripe->seen->{made} } }
sub intents ($c) { grep { $_->{path} eq 'payment_intents' && $_->{'metadata[workflow_run_id]'} eq $c->{run}->id } @{ $stripe->seen->{made} } }
sub cancels ($intent) { scalar grep { $_->{path} eq "payment_intents/$intent/cancel" } @{ $stripe->seen->{made} } }

# Pay is pressed and not waited for: a promise of the page that it leads to.
sub pressing ($c) {
    my $token = $t->tx->res->dom->at('meta[name="csrf-token"]')->attr('content');
    return $t->ua->post_p( $c->{at} => form => { csrf_token => $token } )->then( sub ($tx) { $t->tx($tx) } );
}
sub in_a_moment ($do) { Mojo::Promise->timer(0.5)->then($do) }
sub together (@promises) { my $died; Mojo::Promise->all(@promises)->catch( sub ($e) { $died = $e } )->wait; is $died, undef, 'both are answered' }

# The page knows that the payment could not be checked, and says no more than that.
sub only_unchecked () {
    says( $NOT_CHECKED, 'the page says that the payment could not be checked' ); says_not( $NOTHING, 'and not that nothing was charged' ); says_not( $ANEW, 'nor does it offer to start again' );
}
sub booked_once ($c) {
    is entitlements($c), 1, 'it is booked, once';
    is scalar( refunds($c) ), 0, 'and not refunded';
    is scalar( intents($c) ), 1, 'and was charged once';
}
sub refunded_once ( $c, $cents ) {
    is entitlements($c), 0, 'nothing is booked';
    is_deeply [ map { $_->{amount} } refunds($c) ], [$cents], 'and all of it is refunded, once';
}

1;
