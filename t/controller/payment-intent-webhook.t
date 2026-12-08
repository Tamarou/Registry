# ABOUTME: Tests the payment_intent.succeeded webhook completes a one-time payment.
# ABOUTME: Covers the off-site (3DS/redirect) safety net plus dedup (#158) and idempotency (#205).
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::StripeWebhook;
use Registry::DAO::Tenant;
use Digest::SHA qw(hmac_sha256_hex);
use Mojo::JSON qw(encode_json);
use Registry::DAO::Payment;

local $ENV{STRIPE_SECRET_KEY}     = 'sk_test_fake_for_webhook_tests';
local $ENV{STRIPE_WEBHOOK_SECRET} = 'whsec_test_fake_for_webhook_tests';
local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_test_fake_for_connect_webhook_tests';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper(dao => sub { $dao });

# Every log line the app writes, kept here instead of on stderr.
my @logs;
$t->app->log->unsubscribe('message');
$t->app->log->level('info');
$t->app->log->on(message => sub ($log, $level, @lines) { push @logs, [ $level, "@lines" ] });

my $parent = $dao->create(User => { username => 'pi_parent', name => 'PI Parent', user_type => 'parent', email => 'pi@test.local' });

# A pending payment with the intent Registry created for it, stored as
# create_payment_intent stores it.
sub a_payment (%extra) {
    my $payment = Registry::DAO::Payment->create($db, {
        user_id      => $parent->id,
        amount_cents => 10000,
        status       => 'pending',
        metadata     => { tenant_slug => undef, keep => 'me' },
        %extra,
    });
    $db->update('payments', { stripe_payment_intent_id => 'pi_' . $payment->id }, { id => $payment->id });
    return Registry::DAO::Payment->find($db, { id => $payment->id });
}

sub pi_event ($payment, $event_id, %object) {
    return {
        id   => $event_id,
        type => 'payment_intent.succeeded',
        data => { object => {
            id       => 'pi_' . $payment->id,
            metadata => { payment_id => $payment->id },
            %object,
        } },
    };
}

sub post_webhook ($event) {
    my $payload   = encode_json($event);
    my $timestamp = time();
    my $sig       = hmac_sha256_hex("$timestamp.$payload", $ENV{STRIPE_WEBHOOK_SECRET});
    my $tx = $t->ua->post('/webhooks/stripe' => {
        'stripe-signature' => "t=$timestamp,v1=$sig",
        'Content-Type'     => 'application/json',
    } => $payload);
    return $t->tx($tx);
}

sub row_of ($payment) { $db->select('payments', ['status', 'completed_at', 'metadata'], { id => $payment->id })->expand->hash }

sub claim_rows ($event_id) {
    scalar @{ $db->query('SELECT 1 FROM registry.webhook_events WHERE stripe_event_id = ?', $event_id)->arrays };
}

my $payment = a_payment();

subtest 'payment_intent.succeeded completes the payment' => sub {
    is row_of($payment)->{completed_at}, undef, 'completed_at starts NULL';

    post_webhook(pi_event($payment, 'evt_pi_1'))->status_is(200);

    my $row = row_of($payment);
    is $row->{status}, 'completed', 'payment marked completed';
    ok defined $row->{completed_at},
        'a webhook-settled payment carries completed_at, like a callback-settled one';
    is $row->{metadata}{keep}, 'me', 'and its metadata survives the write';
};

my $completed_at = row_of($payment)->{completed_at};

subtest 'duplicate delivery of the same event is deduped (#158)' => sub {
    post_webhook(pi_event($payment, 'evt_pi_1'))->status_is(200)->content_is('OK (duplicate)');
    is row_of($payment)->{completed_at}, $completed_at, 'completion is not stamped again';
};

subtest 'distinct event for the same payment stays idempotent (#205)' => sub {
    # Simulates the webhook firing after the parent-return path already ran:
    # a different event id (so the dedup ledger lets it through) but the same
    # payment.
    post_webhook(pi_event($payment, 'evt_pi_2'))->status_is(200);
    my $row = row_of($payment);
    is $row->{status}, 'completed', 'still completed';
    is $row->{completed_at}, $completed_at, 'and the completion stamp did not move';
};

subtest 'amount mismatch fails loudly and does not complete (Leg W1)' => sub {
    my $payment2 = a_payment();

    # Mismatched amount: row is $100 (10000 cents), event claims 12345.
    post_webhook(pi_event($payment2, 'evt_pi_amt_bad', amount => 12345))->status_is(500);
    isnt row_of($payment2)->{status}, 'completed', 'payment not completed on mismatch';
    is claim_rows('evt_pi_amt_bad'), 0, 'and the failed event is left unclaimed';

    # A matching delivery (Stripe retry after the row healed, or the true
    # intent's event) completes it.
    post_webhook(pi_event($payment2, 'evt_pi_amt_good', amount => 10000))->status_is(200);
    is row_of($payment2)->{status}, 'completed', 'payment completed on matching amount';
};

subtest 'a failed claim write rolls the completion back (Leg W1)' => sub {
    my $p = a_payment();
    ok !defined $db->select('payments', 'platform_fee_cents', { id => $p->id })->array->[0], 'no fee is stamped yet';

    # Marking the event processed is the last write: make it fail for real.
    $db->query(q{
        CREATE FUNCTION registry.refuse_processed() RETURNS trigger LANGUAGE plpgsql AS
        $$ BEGIN RAISE EXCEPTION 'processed_at refused'; END $$ });
    $db->query(q{
        CREATE TRIGGER refuse_processed BEFORE UPDATE ON registry.webhook_events
        FOR EACH ROW EXECUTE FUNCTION registry.refuse_processed() });
    my $dropped;
    my $drop = sub {
        return if $dropped++;
        $db->query('DROP TRIGGER refuse_processed ON registry.webhook_events');
        $db->query('DROP FUNCTION registry.refuse_processed()');
    };
    eval { post_webhook(pi_event($p, 'evt_pi_claim_fail'))->status_is(500); 1 } or do { $drop->(); die $@ };
    $drop->();

    is row_of($p)->{status}, 'pending', 'the payment is still pending';
    ok !defined $db->select('payments', 'platform_fee_cents', { id => $p->id })->array->[0], 'with no fee stamped';
    is claim_rows('evt_pi_claim_fail'), 0, 'and no claim row is left';

    post_webhook(pi_event($p, 'evt_pi_claim_fail'))->status_is(200);
    is row_of($p)->{status}, 'completed', 'Stripe\'s retry then completes it';
};

subtest 'a delivery onto a settled row does not re-complete it (Leg 0 Task 3)' => sub {
    # The webhook's guard was widened from `status eq 'completed'` to
    # _money_has_moved, which also covers refunded, partially_refunded and
    # refund_pending. That widening is the difference between a redelivery being
    # a no-op and it re-completing a refunded row. Every other fixture in this
    # file builds a 'pending' payment, so the widened arm was never exercised.
    for my $settled (qw( refunded partially_refunded refund_pending )) {
        my $p = a_payment();
        $db->update('payments', { status => $settled, completed_at => \'NOW()' }, { id => $p->id });

        post_webhook(pi_event($p, "evt_settled_$settled", amount => 10000))->status_is(200);

        my $row = row_of($p);
        is $row->{status}, $settled, "a $settled payment is not re-completed by a later delivery";
        ok defined $row->{completed_at}, "and keeps its completion stamp ($settled)";
    }
};

# --- Connect: sellers with their own accounts and schemas ---

my $admin = $dao->create(User => { username => 'pi_conn_admin', name => 'A',
    user_type => 'admin', email => 'pi_conn_admin@test.local' });

# A seller with a schema of its own and a family to sell to.
sub a_seller ($tag) {
    my $slug    = "pi_${tag}_$$";
    my $account = "acct_pi_${tag}_$$";
    Registry::DAO::Tenant->provision($db, {
        name => "PI $tag $$", slug => $slug, users => [$admin],
        stripe_connect_account_id => $account,
        stripe_charges_enabled => 1, stripe_details_submitted => 1 });
    my $tdb = Registry::DAO->new(url => $test_db->uri, schema => $slug)->db;

    my $parent = Registry::DAO::User->create($tdb, { username => "pi_${tag}_parent",
        name => 'P', user_type => 'parent', email => "pi_${tag}_p\@test.local" });

    return { slug => $slug, account => $account, tdb => $tdb, parent => $parent };
}

sub a_sale ($seller, %extra) {
    my $tdb  = $seller->{tdb};
    my $sale = Registry::DAO::Payment->create($tdb, {
        user_id => $seller->{parent}->id, amount_cents => 10000, status => 'pending',
        %extra,
        metadata => { tenant_slug => $seller->{slug} } });
    # The intent Registry created for it, as settle_on names it.
    $tdb->update('payments', { stripe_payment_intent_id => 'pi_conn_' . $sale->id },
        { id => $sale->id });
    return $sale;
}

# Everything a settlement could write in a seller's schema, as one comparable value.
sub ledger ($seller) {
    my $tdb = $seller->{tdb};
    return {
        payments => $tdb->query(q{SELECT id, status, completed_at, platform_fee_cents
                                  FROM payments ORDER BY id})->hashes->to_array,
    };
}

my $seller_a = a_seller('a');
state_platform_terms( $db, $seller_a->{slug}, { rate => 0 } );

subtest 'connect event for charge registry did not make is ignored' => sub {
    a_sale($seller_a);    # something there to leave alone
    my $before = ledger($seller_a);

    for my $case ( [ 'no payment id' => {} ],
                   [ 'unknown payment id' =>
                       { payment_id => '00000000-0000-0000-0000-000000000000' } ] ) {
        my ( $name, $metadata ) = @$case;
        @logs = ();
        Test::Registry::StripeWebhook::post_connect($t, {
            type    => 'payment_intent.succeeded',
            account => $seller_a->{account},
            data    => { object => { id => "pi_counter_$name", amount => 10000,
                                     metadata => $metadata } },
        })->status_is(200, "$name: answered 200");
        ok scalar( grep { $_->[1] =~ /pi_counter_\Q$name\E/ } @logs ), "$name: logged";
    }

    is_deeply ledger($seller_a), $before, 'and no row in the seller schema was created or changed';
};

subtest 'platform endpoint ignores metadata tenant slug' => sub {
    my $sale   = a_sale($seller_a);
    my $before = ledger($seller_a);

    post_webhook({
        id   => "evt_platform_slug_$$",
        type => 'payment_intent.succeeded',
        data => { object => {
            id       => 'pi_platform_slug_' . $sale->id,
            amount   => 10000,
            metadata => { payment_id => $sale->id, tenant_slug => $seller_a->{slug} },
        } },
    })->status_is(200);

    is_deeply ledger($seller_a), $before,
        "the tenant's schema is untouched -- metadata does not choose where to settle";
};

my $seller_b = a_seller('b');
state_platform_terms( $db, $seller_b->{slug}, { rate => 0 } );

sub sale_status ($seller, $sale) {
    Registry::DAO::Payment->find($seller->{tdb}, { id => $sale->id })->status;
}

sub settle_on ($seller, $sale, %object) {
    return Test::Registry::StripeWebhook::post_connect($t, {
        type    => 'payment_intent.succeeded',
        account => $seller->{account},
        data    => { object => {
            id       => 'pi_conn_' . $sale->id,
            amount   => 10000,
            metadata => { payment_id => $sale->id },
            %object,
        } },
    });
}

subtest 'metadata tenant mismatch settles only in account tenant' => sub {
    my $sale     = a_sale($seller_a);
    my $b_before = ledger($seller_b);

    @logs = ();
    settle_on($seller_a, $sale,
        metadata => { payment_id => $sale->id, tenant_slug => $seller_b->{slug} })
        ->status_is(200);

    is sale_status($seller_a, $sale), 'completed', 'the account names the tenant it settles in';
    is_deeply ledger($seller_b), $b_before, 'the tenant metadata names is untouched';
    ok scalar( grep { $_->[0] eq 'warn'
                      && $_->[1] =~ /\Q$seller_b->{slug}\E/ && $_->[1] =~ /\Q$seller_a->{slug}\E/ } @logs ),
        'and the mismatch is logged';
};

subtest 'payment id from another tenant is not completed' => sub {
    my $sale     = a_sale($seller_b);
    my $b_before = ledger($seller_b);

    settle_on($seller_a, $sale)->status_is(200);

    is sale_status($seller_b, $sale), 'pending', "B's payment is not completed by A's event";
    is_deeply ledger($seller_b), $b_before, "and nothing in B's schema moved";
};

subtest 'explicit zero percent sale records fee zero not null' => sub {
    my $sale = a_sale($seller_a);

    # Stripe omits a zero application fee, so a 0% sale's intent carries none.
    settle_on($seller_a, $sale, application_fee_amount => undef)->status_is(200);

    my $row = $seller_a->{tdb}->select('payments', ['status', 'platform_fee_cents'],
        { id => $sale->id })->hash;
    is $row->{status}, 'completed', 'the sale finalizes';
    is $row->{platform_fee_cents}, 0, 'and records a fee of 0, not NULL';
};

done_testing;
