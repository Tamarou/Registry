# ABOUTME: The instalment_reconcile job settles paid instalment invoices whose webhook was dropped, run by Minion's own worker.
# ABOUTME: It marks a child's earliest owed entitlement row (or the row the invoice is bound to) and records its fee once.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use experimental qw(signatures);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::Async qw( promised );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Entitlement;
use Registry::Service::Stripe;

local $ENV{STRIPE_SECRET_KEY} = 'sk_test_instalment_reconcile';

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;

my $slug    = "ir_tenant_$$";
my $account = "acct_ir_$$";
my $admin   = Registry::DAO::User->create( $db, {
    username => "ir_admin_$$", email => "ir_admin_$$\@test.example",
    name => 'IR Admin', user_type => 'admin' } );
Registry::DAO::Tenant->provision( $db, {
    name => "IR Tenant $$", slug => $slug, users => [$admin],
    stripe_connect_account_id => $account,
    stripe_charges_enabled => 1, stripe_details_submitted => 1 } );
my $tdb = Registry::DAO->new( url => $test_db->uri, schema => $slug )->db;

my $t      = Test::Registry::Mojo->new('Registry');
my $minion = $t->app->minion;

my @logs;
$t->app->log->unsubscribe('message');
$t->app->log->level('info');
$t->app->log->on( message => sub ( $log, $level, @lines ) { push @logs, [ $level, "@lines" ] } );

# A child's set of three as schedule_instalments_for leaves it: part one paid
# by the checkout charge, parts two and three owed on the child's entitlement
# and schedule $sched. %bound binds a row (by seq) to an invoice id. Returns
# the entitlement.
sub build_set ( $sched, %bound ) {
    my $c = instalment_checkout( $tdb, missed_payment => delete $bound{policy} );
    for my $i ( 2 .. 3 ) {
        $tdb->insert( 'payments', {
            user_id            => $c->{parent},
            amount_cents       => 3333,
            currency           => 'USD',
            status             => 'pending',
            instalment_seq     => $i,
            instalment_count   => 3,
            stripe_schedule_id => $sched,
            entitlement_id     => $c->{entitlement}->id,
            metadata           => { -json => {
                stripe_account_id => $account,
                instalment_of     => $c->{payment}->id,
                ( $bound{$i} ? ( stripe_invoice_id => $bound{$i} ) : () ),
            } },
        } );
    }
    return $c->{entitlement};
}

sub paid_invoice ( $id, $created ) {
    return { id => $id, object => 'invoice', status => 'paid', created => $created,
        billing_reason => 'subscription_cycle', payment_intent => "pi_$id",
        application_fee_amount => 83 };
}

# Stripe's side: each schedule names its subscription, and each subscription
# lists its paid invoices. Runs the job to its end and returns what was asked.
# What Stripe says of a subscription, where it is not an active one.
our %SUBSCRIPTIONS;

sub run_job ( $schedules, $invoices ) {
    my @asked;
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_subscription_schedule_async = promised sub ( $s, $id ) {
        push @asked, [ schedule => $s->stripe_account, $id ];
        return { id => $id, subscription => $schedules->{$id} };
    };
    local *Registry::Service::Stripe::retrieve_subscription_async = promised sub ( $s, $id ) {
        push @asked, [ subscription => $s->stripe_account, $id ];
        return { id => $id, object => 'subscription', status => 'active', cancellation_details => { reason => undef },
            %{ $SUBSCRIPTIONS{$id} // {} } };
    };
    local *Registry::Service::Stripe::list_invoices_async = promised sub ( $s, $p ) {
        push @asked, [ invoices => $s->stripe_account, $p ];
        return { data => [ grep { !$p->{status} || $_->{status} eq $p->{status} } @{ $invoices->{ $p->{subscription} } // [] } ] };
    };
    my $id = $minion->enqueue('instalment_reconcile');
    $minion->perform_jobs_in_foreground( { id => $id } );
    is $minion->job($id)->info->{state}, 'finished', 'the job finished';
    return \@asked;
}

# Instalments two and three, in that order.
sub rows ($sched) {
    $tdb->query( q{
        SELECT instalment_seq, status, stripe_payment_intent_id, platform_fee_cents,
               metadata->>'stripe_invoice_id' AS invoice, entitlement_id
          FROM payments WHERE stripe_schedule_id = ? ORDER BY instalment_seq
    }, $sched )->hashes->to_array;
}

subtest 'the reconcile job settles a paid invoice on an entitlement row' => sub {
    my $e = build_set('sub_sched_ir_dropped');
    my $asked = run_job( { sub_sched_ir_dropped => 'sub_ir_dropped' },
        { sub_ir_dropped => [ paid_invoice( 'in_ir_dropped', 1_700_000_000 ) ] } );

    is_deeply [ grep { $_->[0] eq 'invoices' && $_->[2]{subscription} eq 'sub_ir_dropped' && $_->[2]{status} eq 'paid' } @$asked ],
        [ [ invoices => $account, { subscription => 'sub_ir_dropped', status => 'paid', limit => 100 } ] ],
        "the subscription's paid invoices were listed on the tenant's account";
    my $rows = rows('sub_sched_ir_dropped');
    is $rows->[0]{entitlement_id}, $e->id, "the row is the child's entitlement's";
    is $rows->[0]{status},  'completed',     'instalment two is paid';
    is $rows->[0]{invoice}, 'in_ir_dropped', 'bound to the invoice';
    is $rows->[0]{stripe_payment_intent_id}, 'pi_in_ir_dropped', 'with its payment intent';
    is $rows->[0]{platform_fee_cents}, 83, 'and its fee recorded';
    is $rows->[1]{status}, 'pending', 'instalment three is still owed';
    is $e->paid_cents($tdb), $e->payment_share_cents + 3333, 'and the entitlement has paid its share and part two';

    my $before = rows('sub_sched_ir_dropped');
    run_job( { sub_sched_ir_dropped => 'sub_ir_dropped' },
        { sub_ir_dropped => [ paid_invoice( 'in_ir_dropped', 1_700_000_000 ) ] } );
    is_deeply rows('sub_sched_ir_dropped'), $before, 'a second run changes nothing';
};

# A row is bound before payment by invoice.payment_failed: pending with no
# intent, failed with one. If the retry's invoice.paid is then lost, the job
# settles that row.
for my $status (qw(pending failed)) {
    subtest "a bound $status row whose paid event was dropped ends completed with its fee" => sub {
        my $sched = "sub_sched_ir_bound_$status";
        build_set( $sched, 2 => "in_ir_bound_$status" );
        $tdb->query( q{UPDATE payments SET status = ? WHERE stripe_schedule_id = ? AND instalment_seq = 2},
            $status, $sched );
        run_job( { $sched => "sub_ir_bound_$status" },
            { "sub_ir_bound_$status" => [ paid_invoice( "in_ir_bound_$status", 1_700_000_000 ) ] } );
        my $rows = rows($sched);
        is $rows->[0]{status}, 'completed', 'instalment two is paid';
        is $rows->[0]{stripe_payment_intent_id}, "pi_in_ir_bound_$status", 'with its payment intent';
        is $rows->[0]{platform_fee_cents}, 83, 'and its fee recorded';
        is $rows->[1]{status}, 'pending', 'instalment three is still owed';
    };
}

subtest 'a bound completed row is left as it is, with no second fee' => sub {
    build_set( 'sub_sched_ir_bound_done', 2 => 'in_ir_bound_done' );
    $tdb->query( q{UPDATE payments SET status = 'completed', platform_fee_cents = 50
                   WHERE stripe_schedule_id = ? AND instalment_seq = 2}, 'sub_sched_ir_bound_done' );
    my $before = rows('sub_sched_ir_bound_done');
    run_job( { sub_sched_ir_bound_done => 'sub_ir_bound_done' },
        { sub_ir_bound_done => [ paid_invoice( 'in_ir_bound_done', 1_700_000_000 ) ] } );
    is_deeply rows('sub_sched_ir_bound_done'), $before, 'no row changed';
};

subtest 'an instalment paid from credit is settled' => sub {
    build_set('sub_sched_ir_credit');
    run_job( { sub_sched_ir_credit => 'sub_ir_credit' },
        { sub_ir_credit => [ { %{ paid_invoice( 'in_ir_credit', 1_600_000_000 ) },
            subtotal => 3333, amount_due => 0, amount_paid => 0 } ] } );
    is rows('sub_sched_ir_credit')->[0]{status}, 'completed', 'instalment two is paid';
};

subtest 'a paid invoice that matches no owed row is flagged for ops' => sub {
    build_set( 'sub_sched_ir_full', 2 => 'in_ir_two', 3 => 'in_ir_three' );
    # Two paid, three's card declined: still owed, but its own month, so no
    # other invoice may take it.
    $tdb->query( q{UPDATE payments SET status = CASE instalment_seq WHEN 3 THEN 'failed'
                   ELSE 'completed' END WHERE stripe_schedule_id = ?}, 'sub_sched_ir_full' );
    @logs = ();
    run_job( { sub_sched_ir_full => 'sub_ir_full' },
        { sub_ir_full => [ paid_invoice( "in_ir_extra\n", 1_700_000_000 ) ] } );
    my @flags = grep { $_->[0] eq 'error' && $_->[1] =~ /sub_sched_ir_full/ } @logs;
    is scalar @flags, 1, 'once, at error';
    like $flags[0][1] // '', qr/\Q$slug\E.*in_ir_extra\\x\{a\}/, 'naming the tenant and the escaped invoice';
};

subtest 'a surplus paid invoice on a fully paid set is flagged for ops' => sub {
    build_set( 'sub_sched_ir_surplus', 2 => 'in_ir_s_two', 3 => 'in_ir_s_three' );
    $tdb->query( q{UPDATE payments SET status = 'completed' WHERE stripe_schedule_id = ?}, 'sub_sched_ir_surplus' );
    @logs = ();
    run_job( { sub_sched_ir_surplus => 'sub_ir_surplus' },
        { sub_ir_surplus => [ paid_invoice( 'in_ir_s_two', 1_600_000_000 ), paid_invoice( 'in_ir_s_three', 1_650_000_000 ),
            paid_invoice( 'in_ir_s_extra', 1_700_000_000 ) ] } );
    my @flags = grep { $_->[0] eq 'error' && $_->[1] =~ /sub_sched_ir_surplus/ } @logs;
    is scalar @flags, 1, 'once, at error';
    like $flags[0][1] // '', qr/\Q$slug\E.*in_ir_s_extra/, 'naming the tenant and the surplus invoice';
};

# Stripe retries an unpaid invoice for at most 60 days, so nothing new can reach a set that has
# nothing owed and was last touched longer ago than that.
# A trigger stamps updated_at on every update, so it is off while the age is set, and on again
# whether or not the update dies.
# $age is SQL of our own, never user input.
sub age_rows ( $sched, $age ) {
    $tdb->query('ALTER TABLE payments DISABLE TRIGGER update_payments_updated_at');
    try { $tdb->query( qq{UPDATE payments SET updated_at = now() - $age WHERE stripe_schedule_id = ?}, $sched ) }
    catch ($e) { $tdb->query('ALTER TABLE payments ENABLE TRIGGER update_payments_updated_at'); die $e }
    $tdb->query('ALTER TABLE payments ENABLE TRIGGER update_payments_updated_at');
}

subtest 'a settled set untouched for over 60 days is not asked about; a recent one is' => sub {
    for my $age ( [ old => 61 ], [ recent => 59 ] ) {
        my ( $name, $days ) = @$age;
        my $sched = "sub_sched_ir_age_$name";
        build_set($sched);
        $tdb->query( q{UPDATE payments SET status = 'completed' WHERE stripe_schedule_id = ?}, $sched );
        age_rows( $sched, "make_interval(days => $days)" );
        my $asked = run_job( { $sched => "sub_ir_age_$name" }, { "sub_ir_age_$name" => [] } );
        is scalar( grep { $_->[0] eq 'schedule' && $_->[2] eq $sched } @$asked ), $name eq 'old' ? 0 : 1,
            $name eq 'old' ? 'the old set is left alone' : 'the recent set is asked about';
    }
    my $owed = 'sub_sched_ir_age_owed';
    build_set($owed);
    age_rows( $owed, "interval '200 days'" );
    my $asked = run_job( { $owed => 'sub_ir_age_owed' }, { sub_ir_age_owed => [] } );
    is scalar( grep { $_->[0] eq 'schedule' && $_->[2] eq $owed } @$asked ), 1, 'a set with an instalment still owed is always asked about';
};

sub open_invoice ( $id, $created ) {
    return { id => $id, object => 'invoice', status => 'open', created => $created, attempt_count => 4,
        next_payment_attempt => undef, hosted_invoice_url => "https://invoice.stripe.com/i/$account/$id",
        billing_reason => 'subscription_cycle', payment_intent => "pi_$id", amount_due => 3333 };
}

sub payer_mails ($e) {
    return $tdb->select( 'notifications', 'message', { user_id => $e->payer_user_id } )->hashes->to_array;
}

subtest 'a final failure whose webhook was dropped is applied from Stripe\'s open invoice' => sub {
    for my $kind (qw( keep_and_owe end )) {
        my $sched = "sub_sched_ir_final_$kind";
        my $e = build_set( $sched, policy => { kind => $kind } );
        my $invoices = { "sub_ir_final_$kind" => [ open_invoice( "in_ir_final_$kind", 1_700_000_000 ) ] };
        my $asked = run_job( { $sched => "sub_ir_final_$kind" }, $invoices );
        ok scalar( grep { $_->[0] eq 'invoices' && ( $_->[2]{status} // '' ) eq 'open' } @$asked ),
            "$kind: Stripe's open invoices were listed";

        is rows($sched)->[0]{status}, 'failed', "$kind: the row is failed";
        my $now = Registry::DAO::Entitlement->find( $tdb, { id => $e->id } );
        if ( $kind eq 'end' ) {
            is $now->state, 'unpaid', 'ended unpaid';
            is $minion->jobs( { tasks => ['cancel_instalment_schedule'], notes => [ $e->id ] } )->total, 1, 'and its cancel queued';
        }
        else {
            ok $now->is_past_due, 'past due';
        }

        my $mails = scalar @{ payer_mails($e) };
        run_job( { $sched => "sub_ir_final_$kind" }, $invoices );
        is scalar @{ payer_mails($e) }, $mails, "$kind: a second run sends no second email";
    }
};

subtest 'an open invoice Stripe is still retrying is left alone' => sub {
    my $sched = 'sub_sched_ir_retrying';
    my $e = build_set( $sched, policy => { kind => 'end' } );
    run_job( { $sched => 'sub_ir_retrying' },
        { sub_ir_retrying => [ { %{ open_invoice( 'in_ir_retrying', 1_700_000_000 ) }, next_payment_attempt => 1_900_000_000 } ] } );
    is Registry::DAO::Entitlement->find( $tdb, { id => $e->id } )->state, 'active', 'still active';
    is rows($sched)->[0]{status}, 'pending', 'and nothing recorded';
};

subtest 'an open invoice on a cancelled subscription is not a missed payment' => sub {
    for my $case (
        [ 'canceled by the studio' => { status => 'canceled', cancellation_details => { reason => 'cancellation_requested' } }, 'active' ],
        [ 'canceled by Stripe for non-payment' => { status => 'canceled', cancellation_details => { reason => 'payment_failed' } }, 'unpaid' ],
        [ 'unpaid' => { status => 'unpaid' }, 'unpaid' ],
        [ 'past_due' => { status => 'past_due' }, 'unpaid' ],
    ) {
        my ( $name, $subscription, $expect ) = @$case;
        ( my $tag = $name ) =~ s/\W+/_/g;
        my $sched = "sub_sched_ir_cancel_$tag";
        my $e = build_set( $sched, policy => { kind => 'end' } );
        local %SUBSCRIPTIONS = ( "sub_ir_cancel_$tag" => $subscription );
        run_job( { $sched => "sub_ir_cancel_$tag" },
            { "sub_ir_cancel_$tag" => [ open_invoice( "in_ir_cancel_$tag", 1_700_000_000 ) ] } );
        is Registry::DAO::Entitlement->find( $tdb, { id => $e->id } )->state,
            ( $expect eq 'active' ? 'active' : 'unpaid' ), "$name: the place " . ( $expect eq 'active' ? 'is kept' : 'ends' );
    }
};

subtest 'past due dates from the last failed charge Stripe reports' => sub {
    my $sched = 'sub_sched_ir_charge';
    my $e = build_set( $sched, policy => { kind => 'keep_and_owe' } );
    my $charged = time - 5 * 86400;
    run_job( { $sched => 'sub_ir_charge' }, { sub_ir_charge => [ {
        %{ open_invoice( 'in_ir_charge', 1_700_000_000 ) },
        charge => { id => 'ch_ir_charge', object => 'charge', created => $charged, status => 'failed' } } ] } );
    my ($since) = $tdb->query( 'SELECT extract(epoch FROM past_due_since)::bigint FROM entitlements WHERE id = ?', $e->id )->array->@*;
    is $since, $charged, "past_due_since is the charge's created, not the time the job ran";

    my $b = build_set( 'sub_sched_ir_nocharge', policy => { kind => 'keep_and_owe' } );
    run_job( { sub_sched_ir_nocharge => 'sub_ir_nocharge' }, { sub_ir_nocharge => [ open_invoice( 'in_ir_nocharge', 1_700_000_000 ) ] } );
    ok Registry::DAO::Entitlement->find( $tdb, { id => $b->id } )->is_past_due, 'with no charge on the invoice it is past due from now';
};

done_testing;
