# ABOUTME: Gated real-Stripe proof of the refund a cheaper change asks for: the entitlement's own share, naming it in the refund's metadata.
# ABOUTME: On the tenant's account, the application fee kept, and one refund however many times the same key is asked.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::StripeConnect;
use Test::Registry::StripeConfirm;
use Test::Registry::DB;
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Async qw( settle );

use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::Offer;
use Registry::DAO::Payment;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::User;

plan skip_all => 'STRIPE_SECRET_KEY (sk_test_) not set'
    unless Test::Registry::StripeConnect::available();

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $slug  = "change_diff_live_$$";
my $owner = Registry::DAO::User->create( $db, {
    username => "cd_live_owner_$$", email => "cd_live_owner_$$\@test.example",
    name => 'Change Difference Live Owner', user_type => 'admin' } );
Registry::DAO::Tenant->provision( $db, { name => "Change Difference Live $$", slug => $slug, users => [$owner] } );
my $tdb = $dao->connect_schema($slug)->db;

note 'Waiting for charges_enabled on ready Stripe test account (up to 180s)...';
my $acct = Test::Registry::StripeConnect::ready_account();
like $acct, qr/^acct_/, 'ready account id obtained';
$db->query(
    'UPDATE registry.tenants SET stripe_connect_account_id = $1, stripe_charges_enabled = TRUE,
            stripe_details_submitted = TRUE WHERE slug = $2', $acct, $slug );
give_tenant_terms( $db, $slug, { rate => '0.025' } );

my $made = 0;
sub person () {
    return $tdb->insert( 'users', { username => "cd-live-p-$$-" . ++$made }, { returning => 'id' } )->hash->{id};
}

sub reread ($payment) { Registry::DAO::Payment->find( $tdb, { id => $payment->id } ) }

# A real $50 direct charge under 2.5% terms, settled, and an entitlement of $share cents of it.
sub paid_entitlement ( $share = 3000 ) {
    my $payment = Registry::DAO::Payment->create( $tdb, {
        user_id => person(), amount_cents => 5000, metadata => { tenant_slug => $slug } } );
    settle( $payment->create_payment_intent_async( $tdb, { description => 'Change difference live' } ) );
    my $intent = reread($payment)->stripe_payment_intent_id;
    is Test::Registry::StripeConfirm::confirm( $intent, undef, $acct )->{status}, 'succeeded',
        'a real direct charge on the tenant account';
    settle( reread($payment)->process_payment_async( $tdb, $intent ) );
    is reread($payment)->status, 'completed', 'the payment is completed';

    my $class = $tdb->insert( 'projects', { name => 'Class ' . ++$made, slug => "cd-live-class-$made" },
        { returning => 'id' } )->hash->{id};
    my $room = $tdb->insert( 'locations', { time_zone => 'America/New_York', name => 'Room ' . ++$made, slug => "cd-live-room-$made" },
        { returning => 'id' } )->hash->{id};
    my $event = $tdb->insert( 'events', {
        project_id => $class, location_id => $room, teacher_id => person(),
        time       => \"now() + interval '96 hours'", duration => 90, capacity => 4,
    }, { returning => 'id' } )->hash->{id};
    my $occurrence = Registry::DAO::Resource->for_occurrence( $tdb, $event );
    my $version = Registry::DAO::Offer->create( $tdb, { name => 'Live change ' . ++$made } )
        ->draft( $tdb, offer_terms( $occurrence->id, price_cents => $share ) )->publish($tdb);
    my $e = Registry::DAO::Entitlement->grant( $tdb, {
        holder_user_id => person(), offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $occurrence->id, units => 1,
        payment_id => $payment->id, payment_share_cents => $share,
    } );
    return ( $e, $payment, $intent );
}

sub refunds_of ($intent) {
    return Test::Registry::StripeConfirm::_get( "/refunds?payment_intent=$intent", $acct )->{data};
}

subtest 'a change refunds the difference from the checkout payment, naming the entitlement' => sub {
    my ( $e, $payment, $intent ) = paid_entitlement(3000);
    my ($source) = $e->refund_sources( $tdb, 1000 )->@*;
    is_deeply { $source->%{qw( payment_id entitlement_id cents )} },
        { payment_id => $payment->id, entitlement_id => $e->id, cents => 1000 },
        'the 1000 comes from the payment the entitlement was bought with';

    my $key = "refund:change:live-$$:" . $payment->id;
    my $ask = sub { settle( reread($payment)->refund_async( $tdb, {
        amount_cents => $source->{cents}, idempotency_key => $key, metadata => { entitlement_id => $e->id } } ) ) };
    my $refund = $ask->();
    like $refund->{id}, qr/^re_/, 'Stripe answered with a refund';

    my $refunds = refunds_of($intent);
    is scalar @$refunds, 1, 'Stripe holds one refund';
    is $refunds->[0]{amount}, 1000, 'for the difference, not the 5000-cent payment';
    is $refunds->[0]{metadata}{entitlement_id}, $e->id, 'and it names the entitlement it is for';

    my $fee_id = Test::Registry::StripeConfirm::charge_for_settled( $intent, $acct )->{application_fee};
    is Test::Registry::StripeConfirm::_get("/application_fees/$fee_id")->{amount_refunded}, 0,
        'the application fee is not refunded';

    my $again = $ask->();
    is $again->{id}, $refund->{id}, 'asking again under the key gives the same refund';
    is scalar @{ refunds_of($intent) }, 1, 'and Stripe still holds one refund';
};

done_testing;
