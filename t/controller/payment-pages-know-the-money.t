#!/usr/bin/env perl
# ABOUTME: The pages of a payment say that nothing was charged, and offer to start again, only when Stripe says so or was never asked.
# ABOUTME: Real pages, runs and webhooks over HTTP; only Stripe is a fake one, on a port of this machine.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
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
use Registry::Middleware::RateLimit;
use Registry::DAO::Offer;
use Registry::DAO::Payment;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::WorkflowRun;
use Registry::PriceOps::Hold;
use Registry::Terms;

local $ENV{STRIPE_SECRET_KEY}             = 'sk_test_placeholder_not_real';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_local_payment_pages';

# This file sends more in a minute than one visitor may.
local ( $Registry::Middleware::RateLimit::GENERAL_LIMIT, $Registry::Middleware::RateLimit::AUTHENTICATED_LIMIT ) = ( 100_000, 100_000 );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
my $stripe = Test::Registry::FakeStripe->new( seconds => 0.01 );

my $seller = Test::Registry::Fixtures::platform_seller($db);
$db->query( q{UPDATE registry.tenants SET stripe_charges_enabled = TRUE, stripe_details_submitted = TRUE WHERE slug = ?}, $seller );
state_platform_terms( $db, $seller, { rate => '0.025' } );
my $account = $db->query( 'SELECT stripe_connect_account_id FROM registry.tenants WHERE slug = ?', $seller )->array->[0];

my $t      = Test::Registry::Mojo->new('Registry');
my $minion = $t->app->minion;
my $parent = Test::Registry::Fixtures::create_user( $dao, { username => 'pages_parent', name => 'Pages Parent',
    email => 'pages_parent@test.example', user_type => 'parent' } );
authenticate_as( $t, $parent );
$t->ua->max_redirects(5);

# What goes to the log is kept from the output, and read where a test is of it.
my @logged;
local $SIG{__WARN__} = sub { push @logged, @_ };

my $NOTHING     = qr/Nothing (?:more )?has been charged/;
my $NOT_CHECKED = qr/Your payment could not be checked just now\. Wait a moment, then press Pay again: a payment that went through is not taken twice\./;
my $ANEW        = qr/Start a new (?:checkout|booking)/;
my $kids        = 0;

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

for my $kind ( [ 'a cart', \&cart, 15000 ], [ 'a booking', \&booking, 3000 ] ) {
    my ( $what, $make, $cents ) = @$kind;

    subtest "$what: paid, the return could not ask Stripe, the seats lapsed, and Pay is pressed when Stripe is up again" => sub {
        for my $is_full ( 0, 1 ) {
            my $c      = $make->();
            my $intent = started($c);
            $stripe->set( intent => $intent, status => 'succeeded' )->set( down => '.' );
            back_from_stripe( $c, $intent );
            only_unchecked();
            lapse($c);
            fill($c) if $is_full;
            press($c);
            only_unchecked();
            $stripe->set( down => '' );
            press($c);
            says_not( $NOTHING, 'the page does not say that nothing was charged' );
            is_deeply [ map { $_->status } payments_of($c) ], [ $is_full ? 'refunded' : 'completed' ], 'the payment is known to have gone through';
            if ($is_full) {
                refunded_once( $c, $cents );
                says( qr/refunded/, 'and the page says so' );
            }
            else { booked_once($c); says( qr/You are booked/, 'and the page says so' ) }

            # Its webhook comes last and changes nothing.
            post_succeeded( $t, ( payments_of($c) )[0], $account )->status_is(200);
            drive($minion);
            $is_full ? refunded_once( $c, $cents ) : booked_once($c);
        }
    };

    subtest "$what: paid in another tab, its webhook late, Stripe down" => sub {
        for my $is_full ( 0, 1 ) {
            my $c      = $make->();
            my $intent = started($c);
            $stripe->set( intent => $intent, status => 'succeeded' )->set( down => '.' );
            press($c);
            only_unchecked();
            lapse($c);
            fill($c) if $is_full;
            press($c);
            only_unchecked();
            post_succeeded( $t, ( payments_of($c) )[0], $account )->status_is(200);
            $stripe->set( down => '' );
            drive($minion);
            $is_full ? refunded_once( $c, $cents ) : booked_once($c);
        }
    };

    subtest "$what: the seats lapsed under an open card form" => sub {
        my $c      = $make->();
        my $intent = started($c);
        lapse($c);
        $stripe->set( down => 'POST .*cancel' );
        press($c);
        says( qr/Your earlier payment could not be stopped just now/, 'while it cannot be cancelled the page says so' ); says_not( $NOTHING, 'and nothing of a charge' ); says_not( $ANEW, 'nor does it offer to start again' );
        $stripe->set( down => '' );
        press($c);
        is cancels($intent), 1, 'the intent is cancelled, so the open form cannot pay it';
        says( qr/The seats held for this payment (?:lapsed|were let go)\. Nothing has been charged\./, 'and then the page says so' ); says( $ANEW, 'and offers to start again' );
    };
}

# The seats lapse under an open card form and the payer presses Pay. This is when the money comes, and how the hold then is.
my %MOMENT = (
    'the cancel fails and the old form is paid' => sub ( $c, $intent ) {
        $stripe->set( down => 'cancel' );
        press($c);
        $stripe->set( down => '', intent => $intent, status => 'succeeded' );
    },
    'the form is paid while the cancel runs' => sub ( $c, $intent ) {
        $stripe->set( slow => 'cancel', slow_for => 1 );
        together( pressing($c), in_a_moment( sub { $stripe->set( intent => $intent, status => 'succeeded' ) } ) );
        $stripe->set( slow => '' );
    },
    'the hold was released before' => sub ( $c, $intent ) {
        $db->query( q{UPDATE holds SET state = 'released' WHERE workflow_run_id = ?}, $c->{run}->id );
        $stripe->set( intent => $intent, status => 'succeeded' );
    },
    'the hold is gone' => sub ( $c, $intent ) {
        $db->query( 'DELETE FROM holds WHERE workflow_run_id = ?', $c->{run}->id );
        $stripe->set( intent => $intent, status => 'succeeded' );
    },
);
for my $kind ( [ 'a cart', \&cart, 15000 ], [ 'a booking', \&booking, 3000 ] ) {
    my ( $what, $make, $cents ) = @$kind;
    for my $moment ( sort keys %MOMENT ) {
        subtest "$what: the seats lapsed, and $moment" => sub {
            for my $way ( [ 0, 'press' ], [ 0, 'webhook' ], [ 1, 'press' ], [ 1, 'webhook' ] ) {
                my ( $is_full, $first ) = @$way;
                my $c      = $make->();
                my $intent = started($c);
                lapse($c);
                fill($c) if $is_full;
                $MOMENT{$moment}->( $c, $intent );
                my $webhook = sub { post_succeeded( $t, ( payments_of($c) )[0], $account )->status_is(200); drive($minion) };
                $first eq 'press' ? press($c) : $webhook->();
                $is_full ? refunded_once( $c, $cents ) : booked_once($c);
                $webhook->();
                $is_full ? refunded_once( $c, $cents ) : booked_once($c);
                is $db->query( q{SELECT count(*) FROM holds WHERE workflow_run_id = ? AND state = 'held'}, $c->{run}->id )->array->[0], 0, 'and no seat stays held';
            }
        };
    }
}

subtest 'a cancel that Stripe answered with an error of its own' => sub {
    my $c      = cart();
    my $intent = started($c);
    lapse($c);
    $stripe->set( broken => 'cancel' );
    press($c);
    says( qr/could not be stopped just now/, 'the payer is told so' );
    $stripe->set( broken => '' );
    press($c);
    says( qr/Nothing has been charged/, 'and the next press cancels it' );
    is cancels($intent), 1, 'at Stripe';
};

subtest 'a card form that is still being made' => sub {
    for my $case ( 'the wait ends', 'the seats lapse', 'the email address changes' ) {
        my $c = booking();
        $t->get_ok( $c->{at} )->status_is(200);
        $stripe->set( slow => 'POST payment_intents$', slow_for => $case eq 'the wait ends' ? 10 : 2 );
        my $form;
        my $first = pressing($c)->then( sub (@) { $form = form_secret() } );
        my $second = in_a_moment( sub {
            lapse($c) if $case eq 'the seats lapse';
            $db->query( q{UPDATE user_profiles SET email = 'fourth@test.example' WHERE user_id = ?}, $parent->id ) if $case eq 'the email address changes';
            pressing($c)->then( sub (@) {
                says( qr/still being set up/, "$case: a second press is told that it is being set up" );
                says_not( $ANEW, 'and is not offered to start again' );
            } );
        } );
        together( $first, $second );
        ok $form, 'the first press gets its form';
        $stripe->set( slow => '' );
        $db->query( q{UPDATE user_profiles SET email = 'pages_parent@test.example' WHERE user_id = ?}, $parent->id );
    }
    my $c = cart();
    $stripe->set( down => 'POST payment_intents$' );
    press($c);
    $stripe->set( down => '' );
    says( qr/could not be started just now/, 'once Stripe has answered that it cannot' );
    says( $ANEW, 'one may start again' );
};

subtest 'Back to the page of a payment that was made' => sub {
    for my $case ( [ \&cart, 0 ], [ \&booking, 0 ], [ \&cart, 1 ], [ \&booking, 1 ] ) {
        my ( $make, $is_full ) = @$case;
        my $c      = $make->();
        my $intent = started($c);
        $stripe->set( intent => $intent, status => 'succeeded' );
        lapse($c);
        fill($c) if $is_full;
        press($c);
        $t->get_ok( $c->{at} )->status_is(200);
        says( $is_full ? qr/Your payment of \$\d+\.00 went through and has been refunded in full\./
            : qr/Your payment of \$\d+\.00 went through\. There is nothing more to pay\./, 'the page says what became of it' );
        is_deeply [ grep {/Pay/} $t->tx->res->dom->find('main button')->map('text')->each ], [], 'and has no button to pay';
        $t->post_ok( $t->tx->res->dom->at('main form')->attr('action') )->status_is(200);
    }
};

# The first of three instalments of $100, $300 in all.
sub cart_in_parts () {
    my $kid     = Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => 'Kid ' . ++$kids, birth_date => '2016-01-01' } );
    my $session = make_session( $db, days => [ map { days_from_now($_) } 300 .. 302 ] );
    my $version = session_offer( $db, $session, price_cents => 30000, payment_plans => [ instalment_plan( count => 3 ) ],
        policies => { refund => { kind => 'none' }, missed_payment => { kind => 'keep_and_owe' } } );
    my ($run) = held_cart( $dao, $parent->id, [ $kid->id, $session->id, $version->id, 'parts' ] );
    return { run => $run, at => "/session-checkout/@{[ $run->id ]}/payment", seats => $session, kid => $kid };
}

subtest 'Back to the page of the first of three instalments' => sub {
    my $c      = cart_in_parts();
    my $intent = started($c);
    $stripe->set( intent => $intent, status => 'succeeded' );
    { my $run = Registry::DAO::WorkflowRun->find( $db, { id => $c->{run}->id } );
      ( payments_of($c) )[0]->mark_completed( $db, $intent );
      $t->get_ok( $c->{at} )->status_is(200);
      says( qr/went through\. The other payments of your plan are taken on their dates\./, 'before the booking is made it says that others follow' ); }
    press($c);
    my $second = ( payments_of($c) )[0]->metadata->{lines}[0]{parts}[1]{due_date};
    my $follow = qr/Your payment of \$100\.00 went through\. 2 more payments of your plan follow, \$200\.00 in all\. The next one, \$100\.00, is taken on $second\./;
    $t->get_ok( $c->{at} )->status_is(200);
    says( $follow, 'the page names those that follow, before Stripe has their schedule' );
    my $jobs = $minion->jobs( { tasks => ['instalment_schedule'], states => ['inactive'] } );
    while ( my $job = $jobs->next ) { $minion->perform_jobs_in_foreground( { id => $job->{id} } ) }
    is $db->query( q{SELECT count(*) FROM payments WHERE instalment_seq IS NOT NULL AND status = 'pending'} )->array->[0], 2, 'the schedule is made';
    $t->get_ok( $c->{at} )->status_is(200);
    says( $follow, 'and after it' );
    $db->query( q{UPDATE payments SET status = 'failed' WHERE instalment_seq = 2} );
    $t->get_ok( $c->{at} )->status_is(200);
    says( qr/went through\. The other payments of your plan are taken on their dates\./, 'when one has failed no date is promised' );
    $db->query( q{UPDATE payments SET status = 'completed' WHERE instalment_seq = 2} );
    $t->get_ok( $c->{at} )->status_is(200);
    says( qr/went through\. One more payment of your plan follows: \$100\.00 is taken on \d{4}-\d\d-\d\d\./, 'then the last one' );
    $db->query( q{UPDATE payments SET status = 'completed' WHERE instalment_seq = 3} );
    $t->get_ok( $c->{at} )->status_is(200);
    says( qr/went through\. There is nothing more to pay\./, 'and then nothing' );
};

subtest 'three presses at once, paid while the cancel runs, and the seats are gone' => sub {
    for my $case ( [ \&cart, 15000 ], [ \&booking, 3000 ] ) {
        my ( $make, $cents ) = @$case;
        my $c      = $make->();
        my $intent = started($c);
        $t->get_ok( $c->{at} )->status_is(200);
        lapse($c);
        fill($c);
        $stripe->set( slow => 'cancel', slow_for => 1 );
        my @pages;
        together( ( map { pressing($c)->then( sub (@) { push @pages, shown() } ) } 1 .. 3 ),
            in_a_moment( sub { $stripe->set( intent => $intent, status => 'succeeded' ) } ) );
        $stripe->set( slow => '' );
        is scalar( grep {/refunded/} @pages ), 3, 'all three say that it is refunded' or diag explain \@pages;
        is scalar( grep {/get in touch/} @pages ), 0, 'and none to get in touch';
        refunded_once( $c, $cents );
    }
};

subtest 'the payer paid in another tab and has another email address now' => sub {
    my $c      = cart();
    my $intent = started($c);
    $db->query( q{UPDATE user_profiles SET email = 'other@test.example' WHERE user_id = ?}, $parent->id );
    press($c);
    is form_secret(), "${intent}_secret", 'while it is not paid the same form is shown';
    is scalar( intents($c) ), 1, 'for the one intent';
    $stripe->set( intent => $intent, status => 'succeeded' );
    press($c);
    says_not( $NOTHING, 'once it is paid nothing says otherwise' ); says( qr/You are booked/, 'and it is booked' );
    booked_once($c);
};

subtest 'Registry has lost its key, or its tenant is not ready, after the payer paid' => sub {
    my $c      = cart();
    my $intent = started($c);
    $stripe->set( intent => $intent, status => 'succeeded' );
    { delete local $ENV{STRIPE_SECRET_KEY}; press($c); only_unchecked(); }
    $db->query( 'UPDATE registry.tenants SET stripe_charges_enabled = FALSE WHERE slug = ?', $seller );
    press($c);
    booked_once($c);

    my $open = do { $db->query( 'UPDATE registry.tenants SET stripe_charges_enabled = TRUE WHERE slug = ?', $seller ); cart() };
    my $unpaid = started($open);
    $db->query( 'UPDATE registry.tenants SET stripe_charges_enabled = FALSE WHERE slug = ?', $seller );
    press($open);
    is cancels($unpaid), 1, 'one that is not paid is cancelled';
    says( qr/This payment cannot be taken right now\. Nothing has been charged\./, 'before the page says that nothing was charged' );
    $db->query( 'UPDATE registry.tenants SET stripe_charges_enabled = TRUE WHERE slug = ?', $seller );
};

subtest 'a declined card' => sub {
    my $c      = cart();
    my $intent = started($c);
    $stripe->set( intent => $intent, decline => 'Your card was declined.' );
    back_from_stripe( $c, $intent );
    says( qr/Your card was declined\./, 'the page says so' ); says_not( $ANEW, 'and offers no new checkout while the form in the other tab can still pay' );
    $stripe->set( down => 'POST .*cancel' );
    press($c);
    ok !form_secret(), 'no new form is given while the old one could still pay';
    is scalar( payments_of($c) ), 1, 'nor a second payment made';
    $stripe->set( down => '' );
    press($c);
    isnt form_secret(), "${intent}_secret", 'a new form comes once the old intent is cancelled';
    is cancels($intent), 1, 'which it is, once';
};

subtest 'a payment that is settling, and one that Stripe gave up' => sub {
    my $c      = cart();
    my $intent = started($c);
    $stripe->set( intent => $intent, status => 'processing' );
    lapse($c);
    for my $look ( sub { press($c) }, sub { back_from_stripe( $c, $intent ) } ) {
        $look->();
        says( qr/being processed/, 'the page says that it is being processed' ); says_not( $ANEW, 'and does not offer to start again' );
    }
    is cancels($intent), 0, 'and nothing is cancelled';
    $stripe->set( intent => $intent, status => 'canceled' );
    press($c);
    says( qr/Nothing has been charged\./, 'a cancelled one took nothing' ); says( $ANEW, 'and one may start again' );
};

subtest 'a payment that went through for another amount' => sub {
    my $c      = cart();
    my $intent = started($c);
    $stripe->set( intent => $intent, status => 'succeeded', amount => 999 );
    for my $look ( sub { press($c) }, sub { back_from_stripe( $c, $intent ) } ) {
        $look->();
        says( qr/Your earlier payment went through, but it does not pay for what is owed now\. Nothing more has been charged\. Please get in touch\./, 'the page says so' ); says_not( $ANEW, 'and does not offer to start again' );
    }
};

subtest "the payer's page learned that it was paid and then stopped, so the run did not go on" => sub {
    my $c       = cart();
    my $intent  = started($c);
    my $payment = ( payments_of($c) )[0];
    $payment->mark_completed( $db, $intent );
    post_succeeded( $t, $payment, $account )->status_is(200);
    drive($minion);
    booked_once($c);
};

subtest 'the page while a paid booking is made, or cannot be made' => sub {
    my $c = booking();
    my $intent = started($c);
    $c->{run} = Registry::DAO::WorkflowRun->find( $db, { id => $c->{run}->id } );
    my $complete = $c->{run}->workflow($db)->get_step( $db, { slug => 'complete' } );
    $t->get_ok( $c->{at} =~ s/payment\z/${\ $complete->slug}/r )->status_is(200); says( qr/We are confirming your payment/, 'it says that the payment is being confirmed' ); says_not( $ANEW, 'and does not offer to start again' );
};

subtest 'a refund that Stripe keeps failing' => sub {
    my $admin = Test::Registry::Fixtures::create_user( $dao, { username => 'pages_admin', name => 'Admin', email => 'pages_admin@test.example', user_type => 'admin' } );
    join_tenant( $dao, $admin, 'admin' );
    my $log = $t->app->log;
    my ( $handle, $level ) = ( $log->handle, $log->level );
    open my $kept, '>', \my $said or die $!;
    $log->handle($kept)->level('error');
    my $c      = booking();
    my $intent = started($c);
    $stripe->set( intent => $intent, status => 'succeeded' )->set( down => 'POST refunds' );
    lapse($c);
    fill($c);
    press($c);
    my $backoff = $minion->backoff;
    $minion->backoff( sub (@) { 0 } );
    drive($minion) for 1 .. 10;
    $minion->backoff($backoff);
    $stripe->set( down => '' );
    $log->handle($handle)->level($level);
    my @told = $db->query( q{SELECT message FROM notifications WHERE user_id = ? AND metadata->>'workflow_run_id' = ?
        AND subject LIKE 'A background task stopped%'}, $admin->id, $c->{run}->id )->arrays->flatten->each;
    is scalar @told, 1, 'the admins are told, once';
    my $id = ( payments_of($c) )[0]->id;
    like $told[0], qr/Stripe could not be reached, or could not answer\. It is about payment $id\./, 'in plain words, and which payment';
    unlike $told[0], qr/api_error|payer\@|\.pm/, 'and not in those of Stripe';
    like $said, qr/refund of payment $id .*Stripe api_error/, 'the log has the kind of error';
    unlike $said, qr/payer\@test/, 'and no address';
};

subtest 'the log says which error of Stripe it was, and not in its words' => sub {
    my $c = cart();
    started($c);
    @logged = ();
    $stripe->set( down => '.' );
    press($c);
    $stripe->set( down => '' );
    like "@logged", qr/api_error.*503.*req_fake/, 'its type, the status and the id of the request';
    unlike "@logged", qr/payer\@test/, 'and no address';
};

done_testing;
