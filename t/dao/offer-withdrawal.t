#!/usr/bin/env perl
# ABOUTME: An offer is taken off sale, put back by a new version, and removed when nobody ever held it or can still come to.
# ABOUTME: Whoever holds or has begun to buy it keeps it; an old run never puts it back; two people at once end in one order or the other.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Mojo::Promise;
use POSIX ();
use Test::More;
use Test::Registry::Async qw( settle );
use Test::Registry::Change qw( paid_for );
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::Helpers qw( days_from_now import_all_workflows own_run_right publish_offer );
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Sessions qw( make_session session_offer cart_at_hold held_cart makeup_use );

use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::EntitlementRequest;
use Registry::DAO::FamilyMember;
use Registry::DAO::Offer;
use Registry::DAO::OfferVersion;
use Registry::DAO::Payment;
use Registry::DAO::ProgramCatalog;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::WaitlistEntry;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowSteps::DecideChange;
use Registry::PriceOps::Hold;
use Registry::PriceOps::PlatformTerms qw( platform_offers_to_tenants $SOLO_OFFER_ID );
use Registry::Service::Stripe;
use Registry::Terms;
use Registry::Utility::WorkflowProcessor;

local $ENV{STRIPE_SECRET_KEY} = 'sk_test_placeholder_offer_withdrawal';    # a priced payment is refused without one

# What Stripe answers about a refund. Nothing else is asked of it here.
my $db;
{
    no warnings 'redefine';
    *Registry::Service::Stripe::create_refund_async = sub ( $s, $p ) {
        state $n = 0;
        return Mojo::Promise->resolve( { id => 're_ow_' . ++$n, object => 'refund', amount => $p->{amount}, status => 'succeeded' } );
    };
    *Registry::Service::Stripe::retrieve_payment_intent_async = sub ( $s, $id, $p = {} ) {
        my ($cents) = $db->query( 'SELECT amount_cents FROM payments WHERE stripe_payment_intent_id = ?', $id )->array->@*;
        return Mojo::Promise->resolve( { id => $id, object => 'payment_intent', latest_charge => { id => "ch_$id", object => 'charge', amount => $cents, amount_refunded => 0 } } );
    };
}

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $rdb     = $dao->db;
import_all_workflows($dao);

# A tenant that can charge, with an admin.
my $SLUG  = 'selling';
my $admin = Registry::DAO::User->create( $rdb, { username => 'ow_admin', name => 'Admin', email => 'admin@selling.test', user_type => 'admin' } );
Registry::DAO::Tenant->provision( $rdb, { name => 'Selling', slug => $SLUG, users => [$admin],
    stripe_connect_account_id => 'acct_ow', stripe_charges_enabled => 1, stripe_details_submitted => 1 } );
give_tenant_terms( $rdb, $SLUG, { rate => '0.025' } );
my $tdao = Registry::DAO->new( url => $test_db->uri, schema => $SLUG );
$db      = $tdao->db;
import_all_workflows($tdao);

my $made = 0;
sub person () { return Registry::DAO::User->create( $db, { username => 'ow_' . ++$made, name => "Person $made", email => "p$made\@selling.test", user_type => 'parent' } ) }
sub child ($parent) { return Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => 'Child ' . ++$made, birth_date => '2017-01-01' } ) }

sub offer_of ( $version, $in = $db ) { return Registry::DAO::Offer->find( $in, { id => $version->offer_id } ) }
sub reread ($thing) { return ( ref $thing )->find( $db, { id => $thing->id } ) }

# What $do refuses with, or '' when it did what it was asked.
sub refusal ($do) {
    return '' if eval { $do->(); 1 };
    my $why = $@;
    die $why unless ref $why && $why isa Registry::DAO::Offer::Refused;
    return $why->message;
}
sub off_sale ( $offer, $in = $db ) { return refusal( sub { $offer->take_off_sale($in) } ) }
sub removed  ( $offer, $in = $db ) { return refusal( sub { $offer->remove($in) } ) }

my %SAYS = (
    solo    => 'Every new tenant accepts this offer, so it stays on sale.',
    own     => q{This offer is Registry's own bookkeeping and is not for sale.},
    last    => 'Signup needs an offer to tenants. Publish another one first.',
    on_sale => 'Take it off sale first.',
    held    => 'Somebody has this offer or had it before. It stays in your lists, off sale, so that you can still see what they got.',
);
# What is said while $payment may still be paid, or is and nothing was made of it. The places are in New York.
sub paying ($payment) {
    my ( $day, $is_paid ) = $db->query( q{SELECT to_char(created_at AT TIME ZONE 'America/New_York', 'FMMonth FMDD, YYYY'), status = 'completed' FROM payments WHERE id = ?}, $payment->id )->array->@*;
    return "Somebody began to pay for it on $day" . ( $is_paid ? '. The money is there, and their booking is not made yet.' : ' and could still finish.' );
}
sub until_paid ($payment) { return paying($payment) . ' Removing it has to wait until that payment is finished or cancelled.' }
sub promised_by ($version) {
    return sprintf q{It is promised as a make-up class by "%s". It stays in your lists, off sale, until nobody is promised one any more.}, offer_of($version)->name;
}
sub placed_until ($when) { return "Somebody has a place held at this price$when. You can remove the offer after that, if they have not bought it." }

# A session next month and the price of a place in it. $terms{session} are the session's own.
sub sold (%terms) {
    my $session = make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], ( delete $terms{session} // {} )->%* );
    return ( $session, session_offer( $db, $session, price_cents => 5000, %terms ) );
}

# $payer's cart, each line [ session, version ] for a child of its own: the run and its payment step, with the seats held.
sub cart ( $payer, @lines ) { return held_cart( $tdao, $payer->id, map { [ child($payer)->id, $_->[0]->id, $_->[1]->id, 'pay' ] } @lines ) }

sub step ( $run, $slug ) { return $run->workflow($db)->get_step( $db, { slug => $slug } ) }

# The payment of $run, with its intent, as when the card form is open.
sub card_form ( $run, $pay ) {
    my $owed = $pay->owed_payment( $db, $run );
    die "payment refused: $owed->{errors}[0]\n" if $owed->{errors};
    $owed->{payment}->_record_intent( $db, { id => 'pi_ow_' . $owed->{payment}->id, client_secret => 'x_secret' } );
    return reread( $owed->{payment} );
}
sub holds_end ( $run, $when = q{clock_timestamp() - interval '1 second'} ) {
    $db->query( "UPDATE holds SET expires_at = $when WHERE workflow_run_id = ?", $run->id );
    return;
}
# Stripe says that $payment is paid, and $slug makes of it what it can.
sub paid ( $run, $payment, $slug ) {
    reread($payment)->mark_completed( $db, $payment->stripe_payment_intent_id );
    return finished( $run, $slug );
}
sub finished ( $run, $slug ) { return settle( reread($run)->process( $db, step( $run, $slug ), {} ) ) }

# A class with an occurrence next week, and the price of a seat in it.
sub class_sold (%terms) {
    my $session = make_session( $db, days => [ days_from_now(40) ] );    # for its location and teacher
    my ( $location, $teacher ) = $db->query( 'SELECT location_id, teacher_id FROM events WHERE session_resource_id = ?', $session->id )->array->@*;
    my $class = Registry::DAO::Project->create( $db, { name => 'Class ' . ++$made, seats_per_occurrence => 1, metadata => { location_id => $location } } );
    my $event = $db->query( q{INSERT INTO events (project_id, location_id, teacher_id, time, duration, capacity, status)
        VALUES (?, ?, ?, now() + interval '7 days', 90, 1, 'published') RETURNING id}, $class->id, $location, $teacher )->array->[0];
    my $version = Registry::DAO::Offer->create( $db, { name => "Class price $made" } )
        ->draft( $db, offer_terms( undef, class_project_id => $class->id, %terms ) )->publish($db);
    return ( Registry::DAO::Resource->for_occurrence( $db, $event ), $version );
}

# A run that holds a seat of $occurrence at $version, and its payment step.
sub booking ( $occurrence, $version ) {
    my $who = person();
    my $run = Registry::WorkflowProcessor->new( dao => $tdao )->new_run( $tdao->find( Workflow => { slug => 'in-studio-booking' } ),
        { user => { id => $who->id, name => $who->name }, user_id => $who->id, __tenant_slug => $SLUG } );
    for ( [ occurrence => { occurrence_id => $occurrence->id } ],
        [ offer => { offer_version_id => $version->id, count => 1, agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } ],
        [ account => { action => 'continue_logged_in' } ], [ hold => {} ] ) {
        my $said = $run->process( $db, step( $run, $_->[0] ), $_->[1] );
        die "$_->[0] refused: $said->{errors}[0]\n" if ref $said eq 'HASH' && $said->{errors};
    }
    return ( reread($run), step( $run, 'payment' ) );
}

my $change = Registry::DAO::Workflow->create( $db, { slug => 'change-for-test', name => 'Change for test', description => 'x' } );
own_run_right( $db, $change );
$change->add_step( $db, { slug => $_->[0], class => "Registry::DAO::WorkflowSteps::$_->[1]" } ) for
    [ 'choose-target' => 'ChooseChangeTarget' ], [ 'choose-destination' => 'ChooseChangeDestination' ], [ decide => 'DecideChange' ],
    [ 'hold-target' => 'HoldChangeTarget' ], [ pay => 'PayChangeDifference' ], [ complete => 'CompleteChange' ];

# A run that holds a place in $to at $price for a booking of another offer: the run, its payment step, and the booking.
# The change costs a fee, and what $price is dearer.
sub changing ( $to, $price, $fee_cents = 1000, %policy ) {
    my ( $from, $old ) = sold( price_cents => 3000, policies => { refund => { kind => 'none' },
        change => { kind => 'window', window_hours => 48, fee_cents => $fee_cents, targets => { offer_ids => [ $price->offer_id ] }, price_difference => 'charge_and_refund', %policy } } );
    my $who  = person();
    my $held = Registry::DAO::Entitlement->grant( $db, { holder_user_id => $who->id, offer_version_id => $old->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $from->id, units => 1, paid_for( $db, $SLUG, $who->id, 3000 ) } );
    return ( moving( $held, $to ), $held );
}

# A run that holds a place in $to for the booking $held, and its payment step.
sub moving ( $held, $to ) {
    my $run = $change->new_run($db);
    $run->update_data( $db, { user_id => $held->holder_user_id, user => { id => $held->holder_user_id }, __tenant_slug => $SLUG } );
    for ( [ 'choose-target' => { entitlement_id => $held->id } ], [ 'choose-destination' => { target_occurrence_id => $to->id } ], [ decide => {} ], [ 'hold-target' => {} ] ) {
        my $said = $run->process( $db, step( $run, $_->[0] ), $_->[1] );
        die "$_->[0] refused: $said->{errors}[0]\n" if $said->{errors};
    }
    return ( reread($run), step( $run, 'pay' ) );
}

# Where the live holds of $run end, as the page says it where the time zone is $zone.
sub end_in ( $run, $zone ) {
    return $db->query( q{SELECT to_char(max(expires_at) AT TIME ZONE $1, '" until "FMDay, FMMonth FMDD "at" FMHH12:MI AM') FROM holds WHERE workflow_run_id = $2}, $zone, $run->id )->array->[0];
}

subtest 'an offer that may not be taken off sale or removed says why' => sub {
    my ($name) = $rdb->query( 'SELECT name FROM registry.offers WHERE id = ?', $SOLO_OFFER_ID )->array->@*;
    $rdb->query( q{UPDATE registry.offers SET name = 'By another name' WHERE id = ?}, $SOLO_OFFER_ID );
    my $solo = Registry::DAO::Offer->find( $rdb, { id => $SOLO_OFFER_ID } );
    is off_sale( $solo, $rdb ), $SAYS{solo}, 'Solo, by whatever name, stays on sale';
    is removed( $solo, $rdb ),  $SAYS{solo}, '... and is not removed';
    is $solo->state($rdb), 'on_sale', '... and is on sale';
    $rdb->query( 'UPDATE registry.offers SET name = ? WHERE id = ?', $name, $SOLO_OFFER_ID );

    # One of the platform's to itself, and one of a tenant.
    for ( [ $rdb, Registry::DAO::Offer->find( $rdb, { id => '00000000-0000-0000-0002-000000000002' } ), q{the platform's own} ],
        [ $db, Registry::DAO::Offer->find( $db, { name => $change->name . ', internal use' } ), q{a tenant's own} ] ) {
        my ( $in, $own, $what ) = @$_;
        is off_sale( $own, $in ), $SAYS{own}, "$what offer to itself: not taken off sale";
        is removed( $own, $in ),  $SAYS{own}, '... nor removed';
        ok !( grep { $_->id eq $own->id } Registry::DAO::Offer->for_admin($in)->@* ), '... nor in the list';
    }

    # The guard for the last offer to tenants, in a database of its own: Solo is out of the way there.
    subtest 'the last offer to tenants' => sub {
        my $other = Test::Registry::DB->new;
        my $odb   = $other->db->db;
        my $terms = offer_terms( '00000000-0000-0000-0001-000000000001', price_cents => 0, payment_plans => [ { id => 'share', kind => 'percentage_of_sales', fraction => '0.03' } ] );
        my ( $first, $second ) = map { offer_of( Registry::DAO::Offer->create( $odb, { name => $_ } )->draft( $odb, $terms )->publish($odb), $odb ) } qw( First Second );
        $odb->query( 'UPDATE registry.offer_versions SET superseded_at = now() WHERE offer_id = ? AND superseded_at IS NULL AND published_at IS NOT NULL', $SOLO_OFFER_ID );
        is off_sale( $first, $odb ),  '', 'one of two is taken off sale';
        is off_sale( $second, $odb ), $SAYS{last}, 'the last one is not';
        is $second->state($odb), 'on_sale', '... and is on sale';

        my $tx = $odb->begin;
        my $third = Registry::DAO::Offer->create( $odb, { name => 'Third' } );
        is off_sale( $second, $odb ), $SAYS{last}, 'the same in a transaction of the caller';
        $tx->commit;
        ok( Registry::DAO::Offer->find( $odb, { id => $third->id } ), '... which goes on' );
        is scalar platform_offers_to_tenants($odb)->@*, 1, 'signup has its offer';
        $odb->disconnect;
    };

    my ( $session, $version ) = sold();
    my $offer = offer_of($version);
    is removed($offer), $SAYS{on_sale}, 'an offer on sale is not removed';
    is_deeply [ $offer->state($db), $offer->holders($db) ], [ 'on_sale', { now => 0, ever => 0 } ], '... and stays as it was';
    is off_sale($offer), '', 'it is taken off sale';
    is $offer->state($db), 'off_sale', '... and is';
    is $offer->newest_published($db)->id, $version->id, '... with the version published last';
    is removed($offer), '', 'then it is removed';
    ok defined reread($offer)->removed_at, '... and is';
    my $when = reread($offer)->removed_at;
    is_deeply [ off_sale($offer), removed($offer), reread($offer)->removed_at ], [ '', '', $when ], 'both take a removed offer as done';

    ( $session, $version ) = sold();
    $offer = offer_of($version);
    my $held = Registry::DAO::Entitlement->grant( $db, { holder_user_id => person()->id, offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $session->id, units => 1 } );
    publish_again($version);
    is off_sale($offer), '', 'one that is held is taken off sale';
    is removed($offer), $SAYS{held}, '... and not removed, though the holder has an earlier version';
    is_deeply $offer->holders($db), { now => 1, ever => 1 }, '... with one holder';
    $held->end( $db, 'refunded', 're_x' );
    is_deeply $offer->holders($db), { now => 0, ever => 1 }, 'whose booking has ended';
    is removed($offer), $SAYS{held}, '... and still it is not removed';

    my $draft = Registry::DAO::Offer->create( $db, { name => 'Aardvark' } );
    is $draft->state($db), 'draft', 'one never published is a draft';
    is $draft->newest_published($db), undef, '... with no version';
    my @names = map { $_->name } Registry::DAO::Offer->for_admin($db)->@*;
    is $names[0], 'Aardvark', 'the list has it';
    is_deeply \@names, [ sort @names ], '... by name';
    ok +( grep { $_->id eq $offer->id } Registry::DAO::Offer->for_admin($db)->@* ), '... and one off sale';
    ok !( grep { defined $_->removed_at } Registry::DAO::Offer->for_admin($db)->@* ), '... and none that was removed';
    is_deeply [ off_sale($draft), removed($draft) ], [ '', '' ], 'a draft is off sale as it is, and can be removed';
};

# A further version of $version's offer, on the same terms.
sub publish_again ($version) {
    return Registry::DAO::OfferVersion->draft( $db, $version->offer_id, {
        ( map { $_ => $version->$_ } qw( resource_id class_project_id price_cents currency units_per_acceptance per_booking_cap policies conditions ) ),
        payment_plans => $version->payment_plans($db),
    } )->publish($db);
}

subtest 'whoever holds the offer keeps everything' => sub {
    # The credit's own offer is taken off sale too.
    my $use = makeup_use($db);
    my ( $session, $version ) = sold( policies => { refund => { kind => 'full_until_cutoff', cutoff_hours => 48 }, use => $use } );
    # An absence is marked for a day that has begun.
    my $past    = make_session( $db, days => [qw( 2020-06-01 2020-06-02 )] );
    my $old     = session_offer( $db, $past, policies => { refund => { kind => 'none' }, use => $use } );
    my $parent  = person();
    my ( $booked, $before ) = map { Registry::DAO::Entitlement->grant( $db, { holder_family_member_id => child($parent)->id, payer_user_id => $parent->id,
        offer_version_id => $_->[1]->id, payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z', resource_id => $_->[0]->id, units => 1 } ) } [ $session, $version ], [ $past, $old ];
    my @days    = map { $_->{id} } $past->session_days($db)->@*;
    my $teacher = $db->query( 'SELECT teacher_id FROM events WHERE id = ?', $days[0] )->array->[0];
    $before->mark_day( $db, $days[0], 'absent', $teacher );

    my $all = sub { return [ $db->query( 'SELECT to_jsonb(e)::text FROM entitlements e WHERE id = ANY(?) ORDER BY 1', [ $booked->id, $before->id ] )->arrays->flatten->to_array,
        map( { my $e = reread($_); ( $e->is_in_effect($db), $e->offer_version($db)->policies, $e->day_marks($db), $e->units( $db, $e->id eq $booked->id ? $session->id : $past->id ) ) } $booked, $before ) ] };
    my $was    = $all->();
    my $credit = Registry::DAO::Offer->find( $db, { id => $use->{offer_id} } );
    my $sold   = $credit->newest_published($db);
    is_deeply [ map { off_sale($_) } offer_of($version), offer_of($old), $credit ], [ '', '', '' ], 'the offers are taken off sale';
    is_deeply $all->(), $was, 'each booking, its use and its policies are the same';

    $before->mark_day( $db, $days[1], 'absent', $teacher );
    my @credits = $before->makeup_credits($db)->@*;
    is_deeply [ map { $_->offer_version_id } @credits ], [ ( $sold->id ) x 2 ], 'an absence after that earns the credit that was promised';

    my $rows = sub { return $db->query( 'SELECT to_jsonb(v)::text FROM offer_versions v WHERE offer_id = ANY(?) ORDER BY 1', [ $version->offer_id, $old->offer_id, $credit->id ] )->arrays->flatten->to_array };
    my $once = $rows->();
    is_deeply [ map { off_sale($_) } offer_of($version), offer_of($old), $credit ], [ '', '', '' ], 'a second time';
    is_deeply $rows->(), $once, '... changes nothing more';
};

subtest 'nobody new gets the price' => sub {
    my ( $session, $version ) = sold();
    my $payer = person();
    my ( $pays, $pay ) = cart( $payer, [ $session, $version ] );
    my ( $late, $hold ) = cart_at_hold( $tdao, $payer->id, [ child($payer)->id, $session->id, $version->id, 'pay' ] );
    ok shown( $session->id ), 'the storefront has the session';

    is off_sale( offer_of($version) ), '', 'the offer is taken off sale';
    ok !shown( $session->id ), 'the storefront no longer has it';
    is_deeply( ( $late->process( $db, $hold, {} ) )->{errors}, ['A price in your cart is no longer offered. Go back to your cart and choose again.'], 'a cart that is about to be held is refused' );
    my $payment = card_form( $pays, $pay );
    ok !paid( $pays, $payment, 'complete' )->{errors}, 'one that is being paid goes on';
    is_deeply [ map { $_->offer_version_id } Registry::DAO::Entitlement->created_by_payment( $db, $payment->id ) ], [ $version->id ], '... and is booked at the price agreed to';

    my $refused = eval { Registry::DAO::Entitlement->accept( $db, { offer_version_id => $version->id, payment_plan_id => 'pay', holder_user_id => person()->id } ); 0 } // $@;
    isa_ok $refused, 'Registry::DAO::Entitlement::Refused', 'what an accept of it gives';
    like "$refused", qr/is not on offer/, '... says so';
};

# Whether the storefront sells a place in session $id.
sub shown ($id) {
    return scalar grep { $_->{resource_id} eq $id } map { $_->{sessions}->@* } Registry::DAO::ProgramCatalog->on_sale($db)->for_public->{programs}->@*;
}

# A waitlist place: the price it was offered at, and the run through which. Its one place was held at another price and given back.
sub queued () {
    my ( $full, $other ) = sold( session => { capacity => 1, waitlist => { kind => 'queue', offer_hold_hours => 48 } } );
    my $price  = session_offer( $db, $full, price_cents => 4500 );
    my $taken  = Registry::DAO::Entitlement->grant( $db, { holder_user_id => person()->id, offer_version_id => $other->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $full->id, units => 1 } );
    my $parent = person();
    Registry::DAO::WaitlistEntry->join_and_tell( $db, { resource_id => $full->id, family_member_id => child($parent)->id, payer_user_id => $parent->id } );
    is off_sale( offer_of($other) ), '', 'the other price is off sale';
    $taken->end( $db, 'refunded', 're_queue' );
    my $entry = Registry::DAO::WaitlistEntry->offer_next( $db, $full->id );
    return ( $price, Registry::DAO::WorkflowRun->find( $db, { id => $entry->workflow_run_id } ) );
}

my $NY = 'America/New_York';    # where make_session's places are

subtest 'a place that is held stops the removal and says until when' => sub {
    my ( $occurrence, $seat ) = class_sold();
    my ($books) = booking( $occurrence, $seat );

    my ( $session, $place ) = sold();
    my ($cart) = cart( person(), [ $session, $place ] );

    my ( $to, $price ) = sold( price_cents => 4000 );
    my ($changes) = changing( $to, $price );

    my ( $queued, $offered ) = queued();

    for ( [ 'a booking', $seat, $books ], [ 'a cart', $place, $cart ], [ 'a change of booking', $price, $changes ], [ 'a waitlist place', $queued, $offered ] ) {
        my ( $what, $version, $run ) = @$_;
        my $offer = offer_of($version);
        is off_sale($offer), '', "$what: the offer is taken off sale";
        is removed($offer), placed_until( end_in( $run, $NY ) ), '... and not removed while the place is held';
        is reread($offer)->removed_at, undef, '... so it is there';
        holds_end($run);
        is removed($offer), '', '... but it is once that has ended';
    }

    # Whoever goes back and chooses another price has the place at the first one until it is held again.
    ( $occurrence, $seat ) = class_sold();
    my ($chooses) = booking( $occurrence, $seat );
    my $dearer    = Registry::DAO::Offer->create( $db, { name => 'Dearer seat' } )->draft( $db, offer_terms( undef, class_project_id => $seat->class_project_id ) )->publish($db);
    ok !$chooses->process( $db, step( $chooses, 'offer' ), { offer_version_id => $dearer->id, count => 1, agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } )->{errors}, 'another price is chosen';
    is reread($chooses)->data->{booking_offer_version_id}, $dearer->id, '... on the run';
    off_sale( offer_of($seat) );
    is removed( offer_of($seat) ), placed_until( end_in( $chooses, $NY ) ), '... and the price of the held place is not removed';

    ( $session, my $version ) = sold();
    my @runs = map { ( cart( person(), [ $session, $version ] ) )[0] } 1 .. 3;
    holds_end( $runs[$_], ( q{clock_timestamp() + interval '1 hour'}, q{clock_timestamp() + interval '3 days'}, q{clock_timestamp() + interval '2 hours'} )[$_] ) for 0 .. 2;
    is off_sale( offer_of($version) ), '', 'an offer that three hold';
    is removed( offer_of($version) ), placed_until( end_in( $runs[1], $NY ) ), 'the last end counts';
    holds_end( $runs[1] );
    is removed( offer_of($version) ), placed_until( end_in( $runs[2], $NY ) ), '... of those that still hold it';
};

# Whoever holds an offer keeps the right to move, at the version they hold.
subtest 'a booking of an offer off sale still moves among the places of its version' => sub {
    # A booking of $from, under an offer that sells $to too and may move to $targets->($its_id), its offer off sale.
    my sub booked ( $targets, $fee_cents = 1000 ) {
        my ( $from, $x ) = sold();
        my ($program) = $db->query( 'SELECT project_id FROM events WHERE session_resource_id = ?', $from->id )->array->@*;
        my $to      = make_session( $db, project_id => $program, days => [ days_from_now(50) ] );
        my $offer   = Registry::DAO::Offer->create( $db, { name => 'Two sessions ' . ++$made } );
        my $version = $offer->draft( $db, offer_terms( undef, resource_ids => [ $from->id, $to->id ], price_cents => 3000, policies => { refund => { kind => 'none' },
            change => { kind => 'window', window_hours => 48, fee_cents => $fee_cents, targets => $targets->( $offer->id ) } } ) )->publish($db);
        my $who  = person();
        my $held = Registry::DAO::Entitlement->grant( $db, { holder_user_id => $who->id, offer_version_id => $version->id, payment_plan_id => 'pay',
            starts_at => '2020-01-01T00:00:00Z', resource_id => $from->id, units => 1, paid_for( $db, $SLUG, $who->id, 3000 ) } );
        return ( $held, $to, $offer, $program );
    }
    my sub targets_of ($held) { return { map { $_->{resource}->id => $_->{version}->id } $held->change_targets($db)->@* } }
    my sub is_moved ( $held, $to, $what ) {
        my $now = reread($held);
        is_deeply [ $now->state, $now->offer_version_id, $now->unit_resource_ids($db) ], [ 'active', $held->offer_version_id, $to->id ], $what;
    }

    my %targets = ( 'the program' => sub ($own) { 'same_program' }, 'a list with its own offer' => sub ($own) { { offer_ids => [$own] } } );
    for my $what ( sort keys %targets ) {
        my ( $held, $to, $offer, $program ) = booked( $targets{$what} );
        my %own = ( $to->id => $held->offer_version_id );
        is_deeply targets_of($held), \%own, "$what: the other session, while the offer is on sale";

        # In the same program: a session of another offer, and one whose offer is off sale.
        my @others = map { my $s = make_session( $db, project_id => $program, days => [ days_from_now( 60 + $_ ) ] ); [ $s, session_offer( $db, $s, price_cents => 3000 ) ] } 1, 2;
        off_sale( offer_of( $others[1][1] ) );
        is off_sale($offer), '', '... then it is taken off sale';
        is_deeply targets_of($held), { %own, $what eq 'the program' ? ( $others[0][0]->id => $others[0][1]->id ) : () }, '... and it is there still, at the version held; of other offers those on sale';

        my ( $run, $pay ) = moving( $held, $to );
        is reread($run)->data->{change_hold}{charge_cents}, 1000, '... for the fee alone';
        ok !paid( $run, card_form( $run, $pay ), 'complete' )->{errors}, '... which is paid';
        is_moved( $held, $to, '... and the booking has moved, under its version' );

        # Paid after the hold ended, and after somebody published a dearer version.
        ( $held, $to, $offer ) = booked( $targets{$what} );
        off_sale($offer);
        ( $run, $pay ) = moving( $held, $to );
        my $payment = card_form( $run, $pay );
        holds_end($run);
        $offer->draft( $db, offer_terms( $to->id, price_cents => 9000 ) )->publish($db);
        is_deeply targets_of($held), { $to->id => $held->offer_version_id }, 'a dearer version is on sale: the place is at the version held';
        ok !paid( $run, $payment, 'complete' )->{errors}, '... and a change that is paid late';
        is_moved( $held, $to, '... is made as agreed' );

        ( $held, $to, $offer ) = booked( $targets{$what}, 0 );
        off_sale($offer);
        ($run) = moving( $held, $to );
        holds_end($run);
        ok !finished( $run, 'complete' )->{errors}, 'a free one that comes late';
        is_moved( $held, $to, '... is made too' );
    }

    my ( $held, $to, $offer ) = booked( sub ($own) { { offer_ids => [ ( sold() )[1]->offer_id ] } } );
    ok !exists targets_of($held)->{ $to->id }, 'a list without its own offer does not get it';
};

# A place that the held version covers and another offer sells too, at the other's price or at the version held.
subtest 'the version held wins, unless a cheaper offer gives money back' => sub {
    # A booking that cost $paid_cents, and a place of its version which another offer sells at $other_cents.
    my sub scene ( $mode, $other_cents, $paid_cents ) {
        my ( $from, $x ) = sold();
        my ($program) = $db->query( 'SELECT project_id FROM events WHERE session_resource_id = ?', $from->id )->array->@*;
        my $to    = make_session( $db, project_id => $program, days => [ days_from_now(50) ] );
        my $offer = Registry::DAO::Offer->create( $db, { name => 'Paid ' . ++$made } );
        my sub terms ($cents) {
            return offer_terms( undef, resource_ids => [ $from->id, $to->id ], price_cents => $cents, policies => { refund => { kind => 'none' },
                change => { kind => 'window', window_hours => 48, fee_cents => 0, targets => 'same_program', price_difference => $mode } } );
        }
        my $version = $offer->draft( $db, terms(5000) )->publish($db);
        my $who     = person();
        my $held    = Registry::DAO::Entitlement->grant( $db, { holder_user_id => $who->id, offer_version_id => $version->id, payment_plan_id => 'pay',
            starts_at => '2020-01-01T00:00:00Z', resource_id => $from->id, units => 1, $paid_cents ? paid_for( $db, $SLUG, $who->id, $paid_cents ) : () } );
        my $other = session_offer( $db, $to, price_cents => $other_cents );
        return ( $held, $to, $other, sub ($cents) { $offer->draft( $db, terms($cents) )->publish($db) } );
    }
    my sub outcome_ok ( $held, $to, $version, $refund, $what ) {
        my ($target) = grep { $_->{resource}->id eq $to->id } $held->change_targets($db)->@*;
        is $target->{version}->id, $version, $what;
        my $costs = Registry::DAO::WorkflowSteps::DecideChange->outcome( $db, $held, $target->{version}, $to->id );
        is_deeply [ $costs->@{qw( charge_cents refund_cents errors )} ], [ 0, $refund, undef ], '... with $' . $refund / 100 . ' back, and nothing to pay';
    }
    for my $mode (qw( charge_and_refund charge_only same_price_only )) {
        my $gives_back = $mode eq 'charge_and_refund';
        my ( $held, $to, $other ) = scene( $mode, 3000, 5000 );
        outcome_ok( $held, $to, $gives_back ? ( $other->id, 2000 ) : ( $held->offer_version_id, 0 ), "$mode, a cheaper offer: " . ( $gives_back ? 'that one' : 'the version held' ) );
        ( $held, $to ) = scene( $mode, 7000, 5000 );
        outcome_ok( $held, $to, $held->offer_version_id, 0, "$mode, a dearer offer: the version held" );
        for my $cents ( 3000, 7000 ) {
            ( $held, $to ) = scene( $mode, $cents, 0 );
            outcome_ok( $held, $to, $held->offer_version_id, 0, "$mode, a booking that cost nothing and an offer of $cents cents: the version held" );
        }
        # Paid less than the list price: with a discount, or as part of it came back.
        ( $held, $to ) = scene( $mode, 3000, 2500 );
        outcome_ok( $held, $to, $held->offer_version_id, 0, "$mode, cheaper than the list and dearer than what was paid: the version held" );
        ( $held, $to ) = scene( $mode, 3000, 5000 );
        $held->record_refund( $db, { amount_cents => 2500, stripe_refund_id => 're_part_' . ++$made, payment_id => $held->payment_id } );
        outcome_ok( reread($held), $to, $held->offer_version_id, 0, "$mode, the same after a refund of a part" );
    }

    # A new version of the own offer is cheaper still, and does not hide the other one.
    my ( $held, $to, $other, $publish ) = scene( 'charge_and_refund', 3000, 5000 );
    $publish->(2000);
    outcome_ok( $held, $to, $other->id, 2000, 'a newer version of its own offer is no reason to miss the other' );

    # The whole way.
    my ($run) = moving( $held, $to );
    ok !finished( $run, 'complete' )->{errors}, 'the change is made';
    my $new = Registry::DAO::Entitlement->find( $db, { transferred_from_entitlement_id => $held->id } );
    is $new && $new->offer_version_id, $other->id, '... to the cheaper offer';
    is reread($run)->data->{change_refund}{refunds}[0]{amount_cents}, 2000, '... and the difference is given back';
};

# The page is still open when the hold has ended, and no payment ever told of it.
subtest 'a free change that comes late takes only a price that is on sale' => sub {
    my %then = (
        'is off sale'    => sub ($version) { off_sale( offer_of($version) ) },
        'was removed'    => sub ($version) { off_sale( offer_of($version) ); removed( offer_of($version) ) },
        'has a new version' => sub ($version) { publish_again($version); '' },
    );
    my sub free_change (%policy) {
        my ( $to, $price ) = sold( price_cents => 3000 );
        my ( $run, undef, $held ) = changing( $to, $price, 0, %policy );
        is reread($run)->data->{change_hold}{charge_cents}, 0, 'a change that costs nothing';
        return ( $price, $run, $held );
    }
    for my $what ( sort keys %then ) {
        my ( $price, $run, $held ) = free_change();
        holds_end($run);
        is $then{$what}->($price), '', "... whose hold has ended and whose price $what";
        is_deeply finished( $run, 'complete' ), { stay => 1, redirect => '/change-for-test/' . $run->id . '/choose-destination' }, '... is not made, and leads back to the choice';
        $run = reread($run);
        is $run->next_step($db)->slug, 'choose-destination', '... where the run waits';
        is $run->data->{change_again}, 'The price of that place has changed: choose where to move this booking again', '... and says why';
        is_deeply [ $run->data->@{qw( change_hold change_outcome change_destination_id )} ], [ (undef) x 3 ], '... with nothing left of the choice before';
        like finished( $run, 'complete' )->{errors}[0], qr/Choose an occurrence to change to/, '... so sent once more, it moves nothing';
        is offer_of($price)->holders($db)->{ever}, 0, '... so nobody holds the new price';
        is_deeply [ reread($held)->state, reread($held)->is_in_effect($db) ], [ 'active', 1 ], '... and the booking is where it was';
    }

    # What an admin approved was this place, so another one is a new change.
    my ( $price, $run, $held ) = free_change( approval => 'required' );
    Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->decide( $db, 'approved', $admin->id );
    holds_end($run);
    off_sale( offer_of($price) );
    ok !finished( $run, 'complete' )->{errors}, 'one that an admin approved, whose price is off sale, ends';
    is reread($run)->data->{change_refused}, 'The price of that place has changed: choose where to move this booking again', '... and its last page says why';
    ok reread($run)->completed($db), '... as it is over';
    is reread($held)->is_in_effect($db), 1, '... and the booking is where it was';

    ( $price, $run ) = free_change();
    holds_end($run);
    ok !finished( $run, 'complete' )->{errors}, 'one whose price is still on sale is made late';
    is offer_of($price)->holders($db)->{now}, 1, '... at that price';

    ( $price, $run ) = free_change();
    is off_sale( offer_of($price) ), '', 'and one whose price goes off sale';
    ok !finished( $run, 'complete' )->{errors}, '... is made while its place is held';
    is offer_of($price)->holders($db)->{now}, 1, '... as agreed';
};

subtest 'a waitlist place that has lapsed does not bring back a removed offer' => sub {
    for my $is_removed ( 0, 1 ) {
        my ( $version, $run ) = queued();
        my $offer = offer_of($version);
        off_sale($offer);
        holds_end($run);    # and the sweep has not come yet
        is removed($offer), '', 'the offer is removed' if $is_removed;
        my $agree = { action => 'checkout', agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION };
        my $cart  = reread($run)->process( $db, step( $run, 'cart' ), $agree );
        my $hold  = reread($run)->process( $db, step( $run, 'hold' ), {} );
        if ($is_removed) {
            ok $cart->{errors}, 'the cart does not take it';
            # As when it was removed after the cart was checked out.
            $run->update_data( $db, { agreed_terms_version => Registry::Terms::VERSION } );
            is_deeply reread($run)->process( $db, step( $run, 'hold' ), {} )->{errors}, ['A price in your cart is no longer offered. Go back to your cart and choose again.'], '... and no place is held at it';
            is $db->query( q{SELECT count(*) FROM holds WHERE workflow_run_id = ? AND state = 'held' AND expires_at > clock_timestamp()}, $run->id )->array->[0], 0, '... so there is none';
        }
        else { ok !$cart->{errors} && !$hold->{errors}, 'one that is only off sale keeps the price that the family was offered' or diag explain [ $cart, $hold ] }
    }
};

subtest 'an offer that is promised as a make-up is not removed' => sub {
    my $parent = person();
    # Gives ( the offer of the make-up, off sale, the session and the version that promise it ).
    my sub promise () {
        my $use = makeup_use($db);
        my ( $session, $version ) = sold( policies => { refund => { kind => 'none' }, use => $use } );
        my $credit = Registry::DAO::Offer->find( $db, { id => $use->{offer_id} } );
        is off_sale($credit), '', 'the offer of a make-up is taken off sale';
        return ( $credit, $session, $version );
    }
    my sub booked ( $session, $version, $range = undef ) {
        return Registry::DAO::Entitlement->grant( $db, { holder_family_member_id => child($parent)->id, payer_user_id => $parent->id, offer_version_id => $version->id,
            payment_plan_id => 'pay', starts_at => $range // '2020-01-01T00:00:00Z', resource_id => $session->id, units => 1 } );
    }

    my ( $credit, $session, $version ) = promise();
    is removed($credit), promised_by($version), 'while an offer on sale promises it, it is not removed';
    off_sale( offer_of($version) );
    is removed($credit), '', '... but it is once nobody can buy that and nobody holds it';

    for ( [ 'now' => undef ], [ 'from next month' => days_from_now(30) . 'T00:00:00Z' ] ) {
        my ( $when, $starts ) = @$_;
        ( $credit, $session, $version ) = promise();
        my $booking = booked( $session, $version, $starts );
        # The promise is of the version that is held, whatever a later one says.
        Registry::DAO::OfferVersion->draft( $db, $version->offer_id, { ( map { $_ => $version->$_ } qw( resource_id price_cents units_per_acceptance per_booking_cap ) ),
            policies => { refund => { kind => 'none' } }, payment_plans => $version->payment_plans($db) } )->publish($db);
        is removed($credit), promised_by($version), "while somebody holds the promise $when, it is not removed";
        $booking->end( $db, 'refunded', 're_promise' );
        is removed($credit), '', '... but it is once that booking has ended';
    }
};

subtest 'a payment that may still come stops the removal' => sub {
    # Each gives ( the version bought, the run, its payment step, the step that completes it, the place ), a place of one seat.
    my %buys = (
        'a booking' => sub {
            my ( $occurrence, $version ) = class_sold();
            return ( $version, booking( $occurrence, $version ), 'complete', $occurrence );
        },
        'a line of a cart' => sub {
            my ( $session, $version ) = sold( session => { capacity => 1 } );
            return ( $version, cart( person(), [ sold() ], [ $session, $version ] ), 'complete', $session );
        },
        'a cart of one' => sub {
            my ( $session, $version ) = sold( session => { capacity => 1 } );
            return ( $version, cart( person(), [ $session, $version ] ), 'complete', $session );
        },
        'a change of booking' => sub {
            my ( $to, $version ) = sold( price_cents => 4000, session => { capacity => 1 } );
            my ( $run, $pay )    = changing( $to, $version );
            return ( $version, $run, $pay, 'complete', $to );
        },
    );
    for my $what ( sort keys %buys ) {
        my ( $version, $run, $pay ) = $buys{$what}->();
        my $offer = offer_of($version);
        is off_sale($offer), '', "$what: the offer is taken off sale";
        my $payment = card_form( $run, $pay );
        is removed($offer), until_paid($payment), '... and while its place is held the payment is what is told';
        is $offer->being_bought($db)->{now}, 1, '... and somebody is buying it now';
        holds_end($run);
        is removed($offer), until_paid($payment), '... it is not removed after that, while the card form is open';
        reread($payment)->record_decline( $db, 'Card declined' );
        $db->query( q{UPDATE payments SET created_at = now() - interval '3 days' WHERE id = ?}, $payment->id );
        is_deeply $offer->being_bought($db), { now => 0, says => paying($payment) }, '... which was three days ago, and nobody is buying it now';
        is removed($offer), until_paid($payment), '... nor after a card was declined on it';
        reread($payment)->record_cancelled($db);
        is removed($offer), '', '... but once the intent is cancelled';

        # Stripe is being asked for the intent.
        ( $version, $run, $pay ) = $buys{$what}->();
        $offer = offer_of($version);
        off_sale($offer);
        $payment = $pay->owed_payment( $db, $run )->{payment};
        holds_end($run);
        my $mark = $payment->mark_starting($db);
        is removed($offer), until_paid($payment), "$what: not removed while the card form is being made";
        $payment->unmark_starting( $db, $mark );
        is removed($offer), '', '... but when that came to nothing';

        # Paid late, with the place still free.
        ( $version, $run, $pay, my $complete ) = $buys{$what}->();
        $offer = offer_of($version);
        off_sale($offer);
        $payment = card_form( $run, $pay );
        holds_end($run);
        reread($payment)->mark_completed( $db, $payment->stripe_payment_intent_id );
        is removed($offer), until_paid($payment), "$what: paid late, and nothing made of it yet";
        ok !finished( $run, $complete )->{errors}, '... then it is made';
        is $offer->holders($db)->{now}, 1, '... so the offer has a holder';
        is removed($offer), $SAYS{held}, '... and is not removed';

        # Paid late, when the place cannot be had.
        ( $version, $run, $pay, $complete, my $place ) = $buys{$what}->();
        $offer = offer_of($version);
        off_sale($offer);
        $payment = card_form( $run, $pay );
        holds_end($run);
        $db->query( q{UPDATE events SET time = time - interval '90 days' WHERE $1 IN (session_resource_id, id) OR id = (SELECT event_id FROM resources WHERE id = $1)}, $place->id );
        paid( $run, $payment, $complete );
        is $offer->holders($db)->{ever}, 0, "$what: paid late, for a place that has begun, and nobody holds the offer";
        like reread($payment)->status, qr/\A(?:partially_)?refunded\z/, '... because it is refunded';
        # As it is when that is decided, and Stripe has yet to do it.
        $db->query( q{UPDATE payments SET status = 'completed', entitlement_id = NULL WHERE id = ?}, $payment->id );
        is removed($offer), '', '... so the offer can be removed';
    }

    # Its place is full: the admins are told, and nobody makes the change after that.
    my ( $version, $run, $pay, $complete, $place ) = $buys{'a change of booking'}->();
    my $offer = offer_of($version);
    off_sale($offer);
    my $payment = card_form( $run, $pay );
    holds_end($run);
    Registry::PriceOps::Hold->place( $db, { resource_id => $place->id, units => 1, workflow_run_id => $change->new_run($db)->id, expires_at => \q{clock_timestamp() + interval '1 hour'} } );
    paid( $run, $payment, $complete );
    is reread($run)->data->{change_needs_admin}{reason}, 'the target occurrence is now full', 'a change that is paid when its place is full is not made';
    is $offer->holders($db)->{ever}, 0, '... so nobody holds the offer';
    is removed($offer), '', '... and it can be removed';
};

subtest 'the end of a hold is in the time of its place' => sub {
    my $END = q{'2031-03-02 22:30:00+00'};
    for my $case ( [ $NY, 'Sunday, March 2 at 5:30 PM' ], [ 'Pacific/Auckland', 'Monday, March 3 at 11:30 AM' ] ) {
        my ( $zone, $when ) = @$case;
        my ( $session, $version ) = sold( session => { time_zone => $zone } );
        my ($run) = cart( person(), [ $session, $version ] );
        holds_end( $run, $END );
        off_sale( offer_of($version) );
        is removed( offer_of($version) ), placed_until(" until $when"), "a session in $zone";
    }
    my ( $occurrence, $seat ) = class_sold();
    my ($run) = booking( $occurrence, $seat );
    holds_end( $run, $END );
    off_sale( offer_of($seat) );
    is removed( offer_of($seat) ), placed_until(' until Sunday, March 2 at 5:30 PM'), 'the occurrence of a class';

    my $room    = Test::Registry::Fixtures::create_resource( $db, { name => 'Kiln', kind => 'finite', capacity => 2 } );
    my $version = Registry::DAO::Offer->create( $db, { name => 'Kiln share' } )->draft( $db, offer_terms( $room->id ) )->publish($db);
    my $holding = $tdao->find( Workflow => { slug => 'in-studio-booking' } )->new_run($db);
    $holding->update_data( $db, { booking_offer_version_id => $version->id } );
    Registry::PriceOps::Hold->place( $db, { resource_id => $room->id, units => 1, workflow_run_id => $holding->id, expires_at => \$END } );
    off_sale( offer_of($version) );
    is removed( offer_of($version) ), placed_until(' for now'), 'a resource without an event is nowhere, so no time is said';
};

# What the admin answers at each step of offer-publishing for the resource $resource; %basics are the answers at offer-basics.
sub answers ( $resource, $cents, %basics ) {
    return ( 'offer-basics' => { resource_id => $resource->id, %basics }, 'offer-price' => { price_cents => $cents, currency => 'usd', units_per_acceptance => 1, per_booking_cap => 1 } );
}

# A run of offer-publishing with these %answers up to its last step, and that step.
sub publishing (%answers) {
    my %default  = ( resource_mode => 'existing', one_time => 'offered', percentage_of_sales => 'declined', refund => 'none', change => 'none', use => 'none', expiry => 'never' );
    my $workflow = $tdao->find( Workflow => { slug => 'offer-publishing' } );
    my $run      = Registry::WorkflowProcessor->new( dao => $tdao )->new_run( $workflow, { user => { id => $admin->id, name => $admin->name } } );
    my $step     = $workflow->first_step($db);
    for ( ; $step->slug ne 'publish' ; $step = $step->next_step($db) ) {
        my $said = $run->process( $db, $step, { %default, ( $answers{ $step->slug } // {} )->%* } );
        die sprintf "%s refused: %s\n", $step->slug, $said->{errors}[0] if $said->{errors};
    }
    return ( $run, $step );
}

# A resource, and the version of an offer for it that the admin published.
sub published () {
    my $resource = Test::Registry::Fixtures::create_resource( $db, { name => 'Seats ' . ++$made, kind => 'finite', capacity => 10 } );
    return ( $resource, publish_offer( $dao, $SLUG, $admin, { answers( $resource, 2500, offer_name => "Offer $made" ) } ) );
}

# Publishing with $run is refused because the offer changed, and leaves everything as it was.
sub refused_ok ( $run, $publish, $offer, $what, $became = 'was taken off sale' ) {
    my $all    = sub { return $db->query( 'SELECT to_jsonb(v)::text FROM offer_versions v WHERE offer_id = ? ORDER BY 1', $offer->id )->arrays->flatten->to_array };
    my $before = $all->();
    my $state  = $offer->state($db);
    is_deeply $run->process( $db, $publish, { action => 'publish' } )->{errors}, [ '"' . $offer->name . "\" $became while you were working on this page. Nothing was published." ], "$what is refused, and says what became of the offer";
    is_deeply $all->(), $before, '... with no version made or changed';
    is $offer->state($db), $state, "... and the offer is $state as it was";
    ok !defined reread($run)->data->{published_offer_version_id}, '... and the run has published nothing';
    return;
}

# The offers that the page lists for $resource.
sub listed ($resource) {
    my $run = $tdao->find( Workflow => { slug => 'offer-publishing' } )->new_run($db);
    $run->update_data( $db, { resource_choice => { resource_id => $resource->id } } );
    return [ map { $_->id } step( $run, 'offer-basics' )->prepare_template_data( $db, $run )->{offers}->@* ];
}

subtest 'an offer comes back by a new version' => sub {
    my ( $resource, $v1 ) = published();
    my $offer = offer_of($v1);
    my $only  = [ { kind => 'before', at => days_from_now(60) . 'T00:00:00Z' } ];
    my $v2    = Registry::DAO::OfferVersion->draft( $db, $offer->id, { ( map { $_ => $v1->$_ } qw( resource_id price_cents units_per_acceptance per_booking_cap policies ) ),
        conditions => $only, payment_plans => $v1->payment_plans($db) } )->publish($db);
    is off_sale($offer), '', 'an offer with a condition is taken off sale';
    is_deeply listed($resource), [ $offer->id ], 'the page lists it';

    my ($run) = publishing( answers( $resource, 2500, offer_id => $offer->id ) );
    is $run->data->{offer_basics}{based_on_state}, 'off_sale', 'the run notes that it was off sale';
    is $run->data->{offer_basics}{based_on_version_id}, $v2->id, '... and begins from the version published last';
    my $v3 = publish_offer( $dao, $SLUG, $admin, { answers( $resource, 3000, offer_id => $offer->id ) } );
    is_deeply [ $v3->offer_id, $v3->version, $v3->price_cents ], [ $offer->id, 3, 3000 ], 'the new version is of the same offer, at the new price';
    is_deeply $v3->conditions, $only, '... with its condition';
    is_deeply [ reread($offer)->name, $offer->state($db) ], [ $offer->name, 'on_sale' ], 'the offer has its name and is on sale';

    for ( [ allowances => { policies => { $v1->policies->%*, allowances => [ { resource => $resource->name, units => 5 } ] } } ],
        [ meters => { policies => $v1->policies, meters => [ { meter_key => 'email_sends', unit_price_cents => 0 } ] } ] ) {
        my ( $what, $more ) = @$_;
        ( $resource, my $plain ) = published();
        my $rich = Registry::DAO::OfferVersion->draft( $db, $plain->offer_id, { ( map { $_ => $plain->$_ } qw( price_cents units_per_acceptance per_booking_cap ) ),
            resource_id => $resource->id, payment_plans => $plain->payment_plans($db), %$more, $what eq 'allowances' ? ( policies => { $plain->policies->%*, allowances => [ { resource => $resource->name, units => 5 } ] } ) : () } )->publish($db);
        is off_sale( offer_of($rich) ), '', "one with $what is taken off sale";
        my ( $again, $publish ) = publishing( answers( $resource, 2500, offer_id => $rich->offer_id ) );
        like $again->process( $db, $publish, { action => 'publish' } )->{errors}[0], qr/has terms that these pages do not have/, '... and does not come back without them';
        is offer_of($rich)->state($db), 'off_sale', '... so it is off sale';
    }

    ( $resource, my $gone ) = published();
    off_sale( offer_of($gone) );
    is removed( offer_of($gone) ), '', 'one is removed';
    is_deeply listed($resource), [], '... and not in the list';
    ok !eval { publishing( answers( $resource, 2500, offer_id => $gone->offer_id ) ); 1 }, '... and its id';
    like $@, qr/\Aoffer-basics refused: Choose one of your published offers/, '... is refused';
};

subtest 'a run from before the offer was taken off sale does not put it back' => sub {
    for my $is_older ( 0, 1 ) {
        my ( $resource, $version ) = published();
        my $offer = offer_of($version);
        my ( $run, $publish ) = publishing( answers( $resource, 2500, offer_id => $offer->id ) );
        is $run->data->{offer_basics}{based_on_state}, 'on_sale', 'a run chose the offer while it was on sale';
        if ($is_older) {
            my %basics = $run->data->{offer_basics}->%*;
            delete $basics{based_on_state};
            $run->update_data( $db, { offer_basics => \%basics } );
        }
        is off_sale($offer), '', 'then it was taken off sale';
        refused_ok( $run, $publish, $offer, $is_older ? 'a run of an earlier release, which did not note that,' : 'the run' );
        is $offer->state($db), 'off_sale', 'it is still off sale';
    }

    # While nothing has changed, a run of an earlier release publishes.
    my ( $resource, $version ) = published();
    my ( $run, $publish ) = publishing( answers( $resource, 2700, offer_id => $version->offer_id ) );
    my %basics = $run->data->{offer_basics}->%*;
    delete $basics{based_on_state};
    $run->update_data( $db, { offer_basics => \%basics } );
    ok !$run->process( $db, $publish, { action => 'publish' } )->{errors}, 'a run of an earlier release publishes when the offer is as it was';
    is offer_of($version)->current_version($db)->price_cents, 2700, '... at its price';
};

subtest 'a run from before somebody else put it back is refused' => sub {
    my ( $resource, $version ) = published();
    my $offer = offer_of($version);
    off_sale($offer);
    my ( $run, $publish ) = publishing( answers( $resource, 2500, offer_id => $offer->id ) );
    publish_offer( $dao, $SLUG, $admin, { answers( $resource, 2900, offer_id => $offer->id ) } );
    refused_ok( $run, $publish, $offer, 'a run that chose it off sale, after another published it,', 'got a new version' );

    # And when that was taken off sale again, so that the state alone does not tell.
    off_sale($offer);
    refused_ok( $run, $publish, $offer, 'the same after it was taken off sale again', 'got a new version' );
};

subtest 'a run whose offer was removed meanwhile is refused' => sub {
    my ( $resource, $version ) = published();
    my $offer = offer_of($version);
    off_sale($offer);
    my ( $run, $publish ) = publishing( answers( $resource, 2500, offer_id => $offer->id ) );
    is removed($offer), '', 'a run chose the offer off sale, and it was removed';
    refused_ok( $run, $publish, $offer, 'the run', 'was removed' );
};

# A promise that the version before made stays while the offer it names is off sale, and no new one is made of it.
subtest 'a new version keeps a promise of an offer off sale' => sub {
    my ( undef, $target ) = sold();
    my $use    = makeup_use($db);
    my %named  = ( credit => Registry::DAO::Offer->find( $db, { id => $use->{offer_id} } ), target => offer_of($target) );
    my %policy = (
        'use-policy'    => { use => 'makeup', makeup_offer_id => $named{credit}->id, credit_days => 30, on_refund => 'end' },
        'change-policy' => { change => 'window', window_hours => 48, fee_cents => 0, targets => 'offer_ids', offer_ids => [ $named{target}->id ] },
    );
    # A resource with days, which a change window needs: the class of a seat.
    my ( $seat, $first ) = class_sold();
    my $class = $first->class_project_id;
    my sub publishes ( $offer, %more ) {
        return publish_offer( $dao, $SLUG, $admin, { answers( $seat, 2500, $offer ? ( offer_id => $offer->id ) : ( offer_name => 'Promising ' . ++$made ) ),
            resource => { resource_mode => 'class', class_project_id => $class }, 'expiry-policy' => { expiry => 'end_of_occurrence' }, %more } );
    }
    my sub refused ($do) { return eval { $do->(); 1 } ? '' : $@ }
    my sub choices ( $offer, $slug, $list ) {
        my $run = $tdao->find( Workflow => { slug => 'offer-publishing' } )->new_run($db);
        $run->update_data( $db, { offer_basics => { class_project_id => $class, offer_id => $offer->id } } );
        return { map { $_->{id} => $_->{name} } step( $run, $slug )->prepare_template_data( $db, $run )->{$list}->@* };
    }
    my %page = ( credit => [qw( use-policy makeup_offers )], target => [qw( change-policy target_offers )] );
    my %says = ( credit => qr/use-policy refused: Choose one of your current class offers for make-ups/, target => qr/change-policy refused: Choose the offers a change may move to from your offers/ );

    for my $what (qw( credit target )) {
        my ( $slug, $list ) = $page{$what}->@*;
        my $promising = offer_of( publishes( undef, $slug => $policy{$slug} ) );
        my $before    = $promising->current_version($db)->policies;
        my $plain     = offer_of( publishes(undef) );
        is off_sale( $named{$what} ), '', "$what: the offer that is named is taken off sale";

        is choices( $promising, $slug, $list )->{ $named{$what}->id }, $named{$what}->name . ' (off sale)', '... the page of a new version lists it still';
        my $again = eval { publishes( $promising, $slug => $policy{$slug} ) };
        ok $again, '... and the same terms are published' or diag $@;
        is_deeply $again && $again->policies, $before, '... unchanged';

        ok !exists choices( $plain, $slug, $list )->{ $named{$what}->id }, '... another offer has it not in its list';
        like refused( sub { publishes( $plain, $slug => $policy{$slug} ) } ), $says{$what}, '... and cannot choose it';
        like refused( sub { publishes( undef,  $slug => $policy{$slug} ) } ), $says{$what}, '... nor can a new one';

        # Off sale with nobody holding it, the promise binds nobody, and what it names can be removed.
        off_sale($promising);
        if ( $what eq 'credit' ) {
            # It is removed while the last page of a new version is sent, which waits and is refused.
            my ( $run, $publish ) = publishing( answers( $seat, 2500, offer_id => $promising->id ), resource => { resource_mode => 'class', class_project_id => $class },
                'expiry-policy' => { expiry => 'end_of_occurrence' }, $slug => $policy{$slug} );
            my $tx  = $db->begin;
            is removed( $named{$what} ), '', '... another removes it';
            my $pid = fork // die "fork: $!";
            unless ($pid) {
                forget_inherited_handles();
                my $on   = Registry::DAO->new( url => $test_db->uri, schema => $SLUG )->db;
                my $said = $run->process( $on, $publish, { action => 'publish' } );
                POSIX::_exit( ( $said->{errors}[0] // '' ) =~ /current class offers for make-ups/ ? 7 : 1 );
            }
            my $end = time + 30;
            my $waits;
            until ( $waits = $rdb->query('SELECT count(*) FROM pg_locks WHERE NOT granted')->array->[0] or time > $end ) { select undef, undef, undef, 0.02 }
            ok $waits, '... and whoever publishes the promise waits';
            $tx->commit;
            reap($pid);
            is $? >> 8, 7, '... and is refused';
            is $promising->state($db), 'off_sale', '... so nothing was published';
        }
        is removed( $named{$what} ), '', '... once it is removed';
        ok !exists choices( $promising, $slug, $list )->{ $named{$what}->id }, '... it is in no list';
        like refused( sub { publishes( $promising, $slug => $policy{$slug} ) } ), $says{$what}, '... and is not promised again';
    }
};

subtest 'one accepts while another takes it off sale' => sub {
    # Who goes first with an open transaction, or nobody: then both begin at once.
    my %ended;
    for my $first ( qw( accept take ), ('nobody') x 8 ) {
        my $resource = Test::Registry::Fixtures::create_resource( $db, { name => 'Right ' . ++$made, kind => 'unbounded' } );
        my $version  = Registry::DAO::Offer->create( $db, { name => "Share $made" } )->draft( $db, offer_terms( $resource->id, price_cents => 0,
            payment_plans => [ { id => 'share', kind => 'percentage_of_sales', fraction => '0.1' } ] ) )->publish($db);
        my $who = person();
        my %do  = (
            accept => sub ($on) {
                return 0 if eval { Registry::DAO::Entitlement->accept( $on, { offer_version_id => $version->id, payment_plan_id => 'share', holder_user_id => $who->id } ); 1 };
                return ref $@ && $@ isa Registry::DAO::Entitlement::Refused ? 1 : do { print STDERR "accept: $@"; 2 };
            },
            take => sub ($on) {
                return 0 if eval { offer_of( $version, $on )->take_off_sale($on); 1 };
                print STDERR "take off sale: $@";
                return 2;
            },
        );
        my $offer = offer_of($version);
        pipe( my $told,  my $tell )  or die "pipe: $!";
        my $second = $first eq 'accept' ? 'take' : 'accept';
        my $mine   = $first eq 'nobody' ? 'take' : $first;
        my $pid    = fork // die "fork: $!";
        unless ($pid) {
            forget_inherited_handles();
            close $tell;
            my $on = Registry::DAO->new( url => $test_db->uri, schema => $SLUG )->db;
            readline $told;
            POSIX::_exit( $do{$second}->($on) );
        }
        close $told;
        my $on = Registry::DAO->new( url => $test_db->uri, schema => $SLUG )->db;
        $on->query('SELECT 1');
        my $tx  = $first eq 'nobody' ? undef : $on->begin;
        my $did = $first eq 'nobody' ? undef : $do{$mine}->($on);
        print {$tell} "go\n";
        close $tell;
        if ($tx) {
            # The other one waits for this transaction.
            my $end = time + 30;
            my $waits;
            until ( $waits = $db->query('SELECT count(*) FROM pg_locks WHERE NOT granted')->array->[0] or time > $end ) { select undef, undef, undef, 0.02 }
            ok $waits, "$first first: the other waits";
            $tx->commit;
        }
        else { $did = $do{$mine}->($on) }
        reap($pid);
        my %result = ( $mine => $did, $second => $? >> 8 );
        is $result{take}, 0, 'the offer was taken off sale';
        ok $result{accept} < 2, '... and the accept was made or refused' or diag "signal @{[ $? & 127 ]}";
        is $offer->state($db), 'off_sale', '... and it is off sale';
        is $offer->holders($db)->{now}, $result{accept} ? 0 : 1, '... with the holder whose accept was made, or none';
        $ended{$first}{ $result{accept} }++;
        $on->disconnect;
    }
    is_deeply [ @ended{qw( accept take )} ], [ { 0 => 1 }, { 1 => 1 } ], 'whoever is first wins';
};

# Two at once. Each of @$do gets a process with a connection of its own, and begins when the one before it waits. The rows
# that $gate names, [ table, @ids ], are locked until both wait or have ended. Gives what each said: "done", its refusal, or
# "died: ..." of a deadlock.
sub at_once ( $gate, @do ) {
    my ( $table, @ids ) = @$gate;
    my $on = Registry::DAO->new( url => $test_db->uri, schema => $SLUG )->db;
    my $tx = $on->begin;
    $on->query( "SELECT 1 FROM $table WHERE id = ANY(?) ORDER BY id FOR UPDATE", \@ids );
    my ( @told, $waiting );
    for my $do (@do) {
        pipe( my $hear, my $tell ) or die "pipe: $!";
        my $pid = fork // die "fork: $!";
        unless ($pid) {
            forget_inherited_handles();
            close $hear;
            $db = Registry::DAO->new( url => $test_db->uri, schema => $SLUG )->db;    # the child's copy
            my $said = eval { $do->() };
            print {$tell} $@ ? "died: $@" : ref $said eq 'HASH' && $said->{errors} ? $said->{errors}[0] : ref $said ? 'done' : $said || 'done';
            close $tell;
            POSIX::_exit(0);
        }
        close $tell;
        push @told, [ $pid, $hear ];
        my $end = time + 10;
        until ( $rdb->query('SELECT count(DISTINCT pid) FROM pg_locks WHERE NOT granted')->array->[0] > ( $waiting // 0 ) or time > $end ) {
            last if waitpid $pid, POSIX::WNOHANG();
            select undef, undef, undef, 0.02;
        }
        $waiting = $rdb->query('SELECT count(DISTINCT pid) FROM pg_locks WHERE NOT granted')->array->[0];
    }
    $tx->commit;
    my @said = map { my ( $pid, $hear ) = @$_; my $said = join '', <$hear>; reap($pid); $said } @told;
    $on->disconnect;
    return @said;
}
sub in_order_ok ( $what, $gate, $do, @expected ) {
    my @said = at_once( $gate, @$do );
    is_deeply [ map {s/\n.*//sr} @said ], \@expected, $what;
    return;
}

subtest 'two offers that promise each other are published at once' => sub {
    my @seats = map { [ class_sold() ] } 1, 2;
    my @runs  = map {
        my ( $mine, $named ) = ( $seats[$_][1], $seats[ 1 - $_ ][1] );
        [ publishing( answers( $seats[$_][0], 2500, offer_id => $mine->offer_id ), resource => { resource_mode => 'class', class_project_id => $mine->class_project_id },
            'expiry-policy' => { expiry => 'end_of_occurrence' }, 'use-policy' => { use => 'makeup', makeup_offer_id => $named->offer_id, credit_days => 30, on_refund => 'end' } ) ]
    } 0, 1;
    in_order_ok( 'both are published', [ offers => map { $_->[1]->offer_id } @seats ], [ map { my ( $run, $publish ) = @$_; sub { $run->process( $db, $publish, { action => 'publish' } ) } } @runs ], 'done', 'done' );
    for (@seats) {
        my $now = offer_of( $_->[1] )->current_version($db);
        is_deeply [ $now->version, $now->policies->{use}{kind} ], [ 2, 'makeup' ], '... with its promise';
    }
};

# The order that Registry::DAO::Resource->locked has. Only publishing and a late free change hold a place and wait for an
# offer or its version, so a ring needs one of these two: each is paired with whatever locks one or the other.
subtest 'places are locked before offers, whoever meets' => sub {
    # A place, the version that sells it, and what may be done with them. Each makes what it needs, and gives what is then
    # done in a process of its own.
    my %plans = ( payment_plans => [ { id => 'pay', kind => 'one_time' }, { id => 'share', kind => 'percentage_of_sales', fraction => '0.1' } ] );
    my %does  = (
        'a new version' => sub ( $place, $version ) {
            my $class = $version->class_project_id;
            my ( $run, $publish ) = publishing( answers( $place, 2500, offer_id => $version->offer_id ), 'expiry-policy' => { expiry => 'end_of_occurrence' },
                $class ? ( resource => { resource_mode => 'class', class_project_id => $class } ) : () );
            return sub { $run->process( $db, $publish, { action => 'publish' } ) };
        },
        'a late free change' => sub ( $place, $version ) {
            my ($run) = changing( $place, $version, 0 );
            die "it is not free\n" if $run->data->{change_hold}{charge_cents};
            holds_end($run);
            return sub { finished( $run, 'complete' ) };
        },
        'a hold' => sub ( $place, $version ) {
            my $who = person();
            my ( $run, $hold ) = cart_at_hold( $tdao, $who->id, [ child($who)->id, $place->id, $version->id, 'pay' ] );
            return sub { $run->process( $db, $hold, {} ) };
        },
        'a late checkout' => sub ( $place, $version ) {
            my ( $run, $pay ) = cart( person(), [ $place, $version ] );
            my $payment = card_form( $run, $pay );
            holds_end($run);
            reread($payment)->mark_completed( $db, $payment->stripe_payment_intent_id );
            return sub { finished( $run, 'complete' ) };
        },
        'a late booking' => sub ( $place, $version ) {
            my ( $run, $pay ) = booking( $place, $version );
            my $payment = card_form( $run, $pay );
            holds_end($run);
            reread($payment)->mark_completed( $db, $payment->stripe_payment_intent_id );
            return sub { finished( $run, 'complete' ) };
        },
        'an accept' => sub ( $place, $version ) {
            my $who = person();
            return sub { Registry::DAO::Entitlement->accept( $db, { offer_version_id => $version->id, payment_plan_id => 'share', holder_user_id => $who->id } ) };
        },
        'off sale'  => sub ( $place, $version ) { return sub { off_sale( offer_of($version) ) } },
        'a removal' => sub ( $place, $version ) { return sub { removed( offer_of($version) ) } },
    );
    my %pairs = ( 'a new version' => [ sort keys %does ], 'a late free change' => [ grep { $_ ne 'a new version' } sort keys %does ] );
    for my $one ( sort keys %pairs ) {
        for my $other ( $pairs{$one}->@* ) {
            my @died;
            for my $gate (qw( offers offer_versions resources )) {
                for my $order ( [ $one, $other ], [ $other, $one ] ) {
                    my ( $place, $version ) = $other eq 'a late booking' ? class_sold( price_cents => 3000 ) : sold( session => { capacity => 9 }, price_cents => 3000, %plans );
                    my @do   = map { $does{$_}->( $place, $version ) } @$order;
                    my %id   = ( offers => $version->offer_id, offer_versions => $version->id, resources => $place->id );
                    my @said = at_once( [ $gate => $id{$gate} ], @do );
                    push @died, map { "$gate, @$order: $_" } grep { /\Adied|could not be published/ && !/is not on offer: it is unpublished or has been replaced/ } @said;
                    last if $one eq $other;
                }
            }
            is_deeply \@died, [], "$one and $other";
        }
    }

    # Two bookings that change places with each other hold two places each.
    my ( $from, $x ) = sold();
    my @places  = sort { $a->id cmp $b->id } $from, scalar make_session( $db, days => [ days_from_now(50) ] );
    my $version = Registry::DAO::Offer->create( $db, { name => 'Both ' . ++$made } )->draft( $db, offer_terms( undef, resource_ids => [ map { $_->id } @places ],
        policies => { refund => { kind => 'none' }, change => { kind => 'window', window_hours => 48, fee_cents => 0, targets => 'same_offer' } } ) )->publish($db);
    my @booked = map { Registry::DAO::Entitlement->grant( $db, { holder_user_id => person()->id, offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $places[$_]->id, units => 1 } ) } 1, 0;
    my @moves = map { ( moving( $booked[$_], $places[$_] ) )[0] } 0, 1;
    is_deeply [ map {s/\n.*//sr} at_once( [ resources => $places[0]->id ], map { my $run = $_; sub { finished( $run, 'complete' ) } } @moves ) ], [ 'done', 'done' ], 'two bookings that change places';
    is_deeply [ map { reread($_)->unit_resource_ids($db) } @booked ], [ map { $_->id } @places ], '... each has the place of the other';

    # The sweep passes a place on that somebody let lapse.
    for my $gate (qw( offers resources )) {
        my ( $version, $run ) = queued();
        holds_end($run);
        my $place = Registry::DAO::Resource->find( $db, { id => $version->resource_id } );
        my @said = at_once( [ $gate => $gate eq 'offers' ? $version->offer_id : $place->id ], $does{'a new version'}->( $place, $version ), sub { Registry::DAO::WaitlistEntry->lapse_expired($db); 'done' } );
        is_deeply \@said, [ 'done', 'done' ], "a new version and the sweep, waiting for $gate";
    }
};

$_->disconnect for $db, $rdb;
done_testing;
