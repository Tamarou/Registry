# ABOUTME: Gated real-Stripe test: the held_refunds job asks Stripe for a refund held as pending and settles it from the real object.
# ABOUTME: Requires STRIPE_SECRET_KEY (sk_test_); skips entirely without one. The hold is planted on a real, succeeded refund.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::File ();
use Test::Registry::StripeConnect;
use Test::Registry::StripeConfirm;
use Test::Registry::DB;
use Test::Registry::PricingProbe qw( give_tenant_terms );
use Test::Registry::Mojo;
use Test::Registry::Async qw( settle );

use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Payment;
use Registry::DAO::Workflow;
use Registry::Job::HeldRefunds;

plan skip_all => 'STRIPE_SECRET_KEY (sk_test_) not set'
    unless Test::Registry::StripeConnect::available();

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

my $slug  = "held_refunds_live_$$";
my $owner = Registry::DAO::User->create( $db, {
    username => "hr_live_owner_$$", email => "hr_live_owner_$$\@test.example",
    name => 'HR Live Owner', user_type => 'admin' } );
Registry::DAO::Tenant->provision( $db, { name => "Held refunds live $$", slug => $slug, users => [$owner] } );
my $tdb = $dao->connect_schema($slug)->db;

note 'Waiting for charges_enabled on ready Stripe test account (up to 180s)...';
my $acct = Test::Registry::StripeConnect::ready_account();
like $acct, qr/^acct_/, 'ready account id obtained';
$db->query(
    'UPDATE registry.tenants SET stripe_connect_account_id = $1, stripe_charges_enabled = TRUE,
            stripe_details_submitted = TRUE WHERE slug = $2', $acct, $slug );
# Solo's terms: 2.5% of each sale, the fee kept on a refund unless the platform's admin returns it.
give_tenant_terms( $db, $slug, { rate => '0.025' } );

my $parent = Registry::DAO::User->create( $tdb, {
    username => "hr_live_parent_$$", email => "hr_live_parent_$$\@test.example",
    name => 'HR Live Parent', user_type => 'parent' } );

my $t      = Test::Registry::Mojo->new('Registry');
my $minion = $t->app->minion;
$t->app->log->level('fatal');

sub reread ($payment) { Registry::DAO::Payment->find( $tdb, { id => $payment->id } ) }

subtest 'a held refund Stripe has since succeeded is settled by the job' => sub {
    my $payment = Registry::DAO::Payment->create( $tdb, {
        user_id => $parent->id, amount_cents => 5000, metadata => { tenant_slug => $slug } } );
    settle( $payment->create_payment_intent_async( $tdb, { description => 'Held refund live' } ) );
    $payment = reread($payment);
    my $intent = $payment->stripe_payment_intent_id;
    is Test::Registry::StripeConfirm::confirm( $intent, undef, $acct )->{status}, 'succeeded', 'a real charge';
    settle( $payment->process_payment_async( $tdb, $intent ) );
    settle( reread($payment)->refund_async( $tdb, { amount_cents => 2000 } ) );

    my ($refund) = @{ Test::Registry::StripeConfirm::_get( "/refunds?payment_intent=$intent", $acct )->{data} };
    is $refund->{status}, 'succeeded', 'Stripe made the refund';

    # As if Stripe had answered it pending and its refund.updated never came.
    $tdb->query( q{UPDATE payments SET status = 'refund_pending', refunded_cents = 0,
                          metadata = jsonb_set(metadata - 'recorded_refunds', ARRAY['pending_refunds'],
                              jsonb_build_object(?::text, jsonb_build_object('key', 'refund:live', 'cents', 2000,
                                  'reason', 'requested_by_customer', 'held_at', 0)))
                    WHERE id = ?}, $refund->{id}, $payment->id );

    my $id = $minion->enqueue('held_refunds');
    $minion->perform_jobs_in_foreground( { id => $id } );
    is $minion->job($id)->info->{state}, 'finished', 'the job finished';

    my $row = reread($payment);
    is $row->refunded_cents, 2000, 'the refund Stripe reports is counted';
    is $row->status, 'partially_refunded', 'and the payment follows it';
    ok !$row->metadata->{pending_refunds}{ $refund->{id} }, 'the hold is released';
};

done_testing;
