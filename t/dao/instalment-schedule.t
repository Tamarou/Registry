#!/usr/bin/env perl
# ABOUTME: Each child on instalments gets its own Stripe schedule for parts two to n, recorded as rows of its entitlement.
# ABOUTME: Cancelling that schedule is recorded on the checkout charge before Stripe is asked, so Registry knows its own cancels.

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is isnt ok is_deeply like subtest )];
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::StripeSchedule qw( phases_of );
use Test::Registry::Fixtures;
use Test::Registry::PricingProbe ();
use Test::Registry::InstalmentCheckout qw( instalment_checkout );
use Test::Registry::Async qw( promised );
use Registry::PriceOps::Instalments ();
use Registry::DAO::Payment;
use Registry::Service::Stripe;

my $t_db = Test::Registry::DB->new;
my $db   = $t_db->db->db;

my $seller = Test::Registry::Fixtures::platform_seller($db);
Test::Registry::PricingProbe::give_tenant_terms( $db, $seller, { rate => '0.025', name => 'Solo' } );

# Stripe's side of a schedule, recorded with what the database held when each
# call was made: $seen->() is read at every call. $on{schedule_made} runs
# once, inside the schedule create.
sub with_stripe ( $code, $seen = sub { undef }, %on ) {
    my @calls;
    my %status;
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = promised sub ( $s, $pi ) {
        push @calls, [ retrieve_payment_intent => $seen->() ];
        return { id => $pi, customer => 'cus_rows', payment_method => 'pm_rows' };
    };
    local *Registry::Service::Stripe::list_subscription_schedules_async = promised sub ( $s, $p ) {
        push @calls, [ list_subscription_schedules => $seen->() ];
        return { data => [] };
    };
    local *Registry::Service::Stripe::create_product_async = promised sub ( $s, $p ) {
        push @calls, [ create_product => $seen->() ];
        return { id => 'prod_rows' };
    };
    local *Registry::Service::Stripe::create_subscription_schedule_async = promised sub ( $s, $p ) {
        push @calls, [ create_subscription_schedule => $seen->() ];
        my $id = 'sub_sched_rows_' . scalar @calls;
        $status{$id} = 'not_started';
        if ( my $hook = delete $on{schedule_made} ) { $hook->() }
        return { id => $id, phases => $on{phases} // phases_of($p) };
    };
    local *Registry::Service::Stripe::retrieve_subscription_schedule_async = promised sub ( $s, $id ) {
        push @calls, [ retrieve_subscription_schedule => $seen->(), $id ];
        # Released by the studio: the subscription it made bills on alone.
        return { id => $id, status => 'released', released_subscription => "sub_of_$id" }
            if $on{released};
        return { id => $id, status => $status{$id} // 'active' };
    };
    local *Registry::Service::Stripe::retrieve_subscription_async = promised sub ( $s, $id ) {
        push @calls, [ retrieve_subscription => $seen->(), $id ];
        return { id => $id, status => $status{$id} // 'active' };
    };
    local *Registry::Service::Stripe::cancel_subscription_async = promised sub ( $s, $id, $p = {} ) {
        die "Stripe api_error: An unknown error occurred\n" if $on{cancel_fails} && $on{cancel_fails}--;
        push @calls, [ cancel_subscription => $seen->(), $id, $p ];
        $status{$id} = 'canceled';
        return { id => $id, status => 'canceled' };
    };
    local *Registry::Service::Stripe::cancel_subscription_schedule_async = promised sub ( $s, $id, $p = {} ) {
        push @calls, [ cancel_subscription_schedule => $seen->(), $id, $p ];
        $status{$id} = 'canceled';
        return { id => $id, status => 'canceled' };
    };
    $code->();
    return \@calls;
}

sub rows ($c) {
    return $db->query( q{
        SELECT instalment_seq, instalment_count, amount_cents, due_date::text AS due_date,
               status, entitlement_id, stripe_schedule_id, user_id
          FROM payments WHERE entitlement_id = ? ORDER BY instalment_seq
    }, $c->{entitlement}->id )->hashes->to_array;
}

subtest 'rows two to n carry the entitlement and due dates' => sub {
    my $c = instalment_checkout( $db, slug => $seller, count => 4, cadence => 'weekly',
        price_cents => 10000, first_date => '2027-01-31' );
    my $schedule;
    with_stripe( sub { $schedule = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} ) } );

    my $dates = Registry::PriceOps::Instalments::due_dates( $c->{plan}, '2027-01-31' );
    is_deeply rows($c), [ map { {
        instalment_seq     => $_ + 1,
        instalment_count   => 4,
        amount_cents       => 2500,
        due_date           => $dates->[$_],
        status             => 'pending',
        entitlement_id     => $c->{entitlement}->id,
        stripe_schedule_id => $schedule,
        user_id            => $c->{parent},
    } } 1 .. 3 ], "parts two to four, owed by the payer on the child's entitlement and schedule";

    my $charge = Registry::DAO::Payment->find( $db, { id => $c->{payment}->id } );
    ok !defined $charge->instalment_seq && !defined $charge->stripe_schedule_id,
        'and the checkout charge carries no instalment columns';

    my $monthly = instalment_checkout( $db, slug => $seller, count => 3, cadence => 'monthly',
        first_date => '2027-01-15' );
    with_stripe( sub { $monthly->{payment}->schedule_instalments_for( $db, $monthly->{entitlement} ) } );
    is_deeply [ map { $_->{due_date} } rows($monthly)->@* ], [qw( 2027-02-15 2027-03-15 )],
        'monthly due dates count from the first date';
};

sub cancelled ($c) {
    return Registry::DAO::Payment->find( $db, { id => $c->{payment}->id } )->metadata->{cancelled_schedules};
}

subtest 'cancelling records the entitlement before asking stripe' => sub {
    my $c = instalment_checkout( $db, slug => $seller, first_date => '2027-03-15' );
    my $schedule;
    with_stripe( sub { $schedule = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} ) } );

    my $calls = with_stripe(
        sub { Registry::DAO::Payment->find( $db, { id => $c->{payment}->id } )
                ->cancel_instalment_schedule( $db, $c->{entitlement} ) },
        sub { cancelled($c) } );

    my ($cancel) = grep { $_->[0] eq 'cancel_subscription_schedule' } @$calls;
    ok $cancel, 'Stripe is asked to cancel';
    is $cancel->[2], $schedule, "the child's own schedule";
    is_deeply $cancel->[1], [ $c->{entitlement}->id ],
        'with the entitlement already recorded in cancelled_schedules when it is asked';
    is $cancel->[3]{_idempotency_key}, 'cancel_schedule:' . $c->{entitlement}->id . ":$schedule",
        'under a key named for the entitlement';
    is_deeply cancelled($c), [ $c->{entitlement}->id ], 'and the record stays';
};

subtest 'a second job run inserts nothing' => sub {
    my $c = instalment_checkout( $db, slug => $seller, first_date => '2027-03-15' );
    my ( $first, $second );
    with_stripe( sub { $first = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} ) } );
    my $before = rows($c);

    # A retried job loads the charge afresh.
    my $calls = with_stripe( sub {
        $second = Registry::DAO::Payment->find( $db, { id => $c->{payment}->id } )
            ->schedule_instalments_for( $db, $c->{entitlement} );
    } );
    is $second, $first, 'it returns the recorded schedule';
    is_deeply rows($c), $before, 'and inserts no row';
    is_deeply $calls, [], 'without asking Stripe';
};

subtest 'a second cancel does nothing' => sub {
    my $c = instalment_checkout( $db, slug => $seller, first_date => '2027-03-15' );
    my $calls = with_stripe( sub {
        $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} );
        Registry::DAO::Payment->find( $db, { id => $c->{payment}->id } )
            ->cancel_instalment_schedule( $db, $c->{entitlement} ) for 1 .. 2;
    } );
    is scalar( grep { $_->[0] eq 'cancel_subscription_schedule' } @$calls ), 1,
        'Stripe is asked to cancel once';
    is_deeply cancelled($c), [ $c->{entitlement}->id ], 'and the entitlement is recorded once';
};

subtest 'a cancel before the schedule job runs leaves nothing to schedule' => sub {
    my $c = instalment_checkout( $db, slug => $seller, first_date => '2027-03-15' );
    my ( $cancelled, $scheduled );
    my $calls = with_stripe( sub {
        $cancelled = $c->{payment}->cancel_instalment_schedule( $db, $c->{entitlement} );
        $scheduled = Registry::DAO::Payment->find( $db, { id => $c->{payment}->id } )
            ->schedule_instalments_for( $db, $c->{entitlement} );
    } );
    is $cancelled, undef, 'the cancel found no schedule';
    is_deeply cancelled($c), [ $c->{entitlement}->id ], 'but recorded the entitlement';
    is $scheduled, undef, 'so the schedule job, run after it, schedules nothing';
    is_deeply [ grep { $_->[0] =~ /\A(?:create|cancel)_/ } @$calls ], [],
        'making and cancelling nothing at Stripe, where nothing was made';
    is_deeply rows($c), [], 'and records no instalment';
};

subtest 'an ended entitlement is not scheduled' => sub {
    my $c = instalment_checkout( $db, slug => $seller, first_date => '2027-03-15' );
    $c->{entitlement}->end( $db, 'unpaid', 'dropped' );
    my $scheduled;
    my $calls = with_stripe( sub {
        $scheduled = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} );
    } );
    is $scheduled, undef, 'nothing is scheduled';
    is_deeply [ grep { $_->[0] =~ /\A(?:create|cancel)_/ } @$calls ], [],
        'nothing is made or cancelled at Stripe, where nothing was made';
    is_deeply rows($c), [], 'and no instalment is recorded';
};

subtest 'a cancel waits for a schedule being made, then cancels it' => sub {
    my $c   = instalment_checkout( $db, slug => $seller, first_date => '2027-03-15' );
    my $db2 = $t_db->db->db;
    my $waited;
    my $calls = with_stripe(
        sub { $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} ) },
        sub { undef },
        schedule_made => sub {
            $db2->query(q{SET lock_timeout = '200ms'});
            eval { $c->{payment}->cancel_instalment_schedule( $db2, $c->{entitlement} ); 1 } or $waited = $@;
            $db2->query('RESET lock_timeout');
        } );
    like $waited, qr/lock timeout/, 'the cancel waited on the schedule being made';

    my $after = with_stripe( sub {
        $c->{payment}->cancel_instalment_schedule( $db2, $c->{entitlement} ) } );
    my ($cancel) = grep { $_->[0] eq 'cancel_subscription_schedule' } @$after;
    is $cancel->[2], rows($c)->[0]{stripe_schedule_id}, 'and once it was recorded, cancels it';
};

subtest 'a released schedule has its subscription cancelled and admins told' => sub {
    my $admin = Test::Registry::Fixtures::create_user( $db, { username => 'released-admin', user_type => 'admin' } );
    my $c = instalment_checkout( $db, slug => $seller, first_date => '2027-03-15' );
    my $schedule;
    with_stripe( sub { $schedule = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} ) } );

    my $calls = with_stripe( sub {
        $c->{payment}->cancel_instalment_schedule( $db, $c->{entitlement} ) for 1 .. 2;
    }, sub { undef }, released => 1 );
    my @cancels = grep { $_->[0] =~ /\Acancel_/ } @$calls;
    is_deeply [ map { [ @$_[ 0, 2, 3 ] ] } @cancels ],
        [ [ cancel_subscription => "sub_of_$schedule",
            { _idempotency_key => 'cancel_subscription:' . $c->{entitlement}->id } ] ],
        'the subscription it released is cancelled, once, under a key named for the entitlement';

    my $told = $db->query( q{SELECT count(*) FROM notifications WHERE user_id = ? AND message LIKE ?},
        $admin->id, '%' . $c->{entitlement}->id . '%' )->array->[0];
    is $told, 1, 'and the admins are told once';
};

# Started on part two's due date, a schedule made on or after part two's due
# date could bill a missed period at once: nothing is made, and the studio
# arranges the rest by hand.
subtest 'a job run after due date two creates no schedule and alerts admins' => sub {
    my $admin = Test::Registry::Fixtures::create_user( $db, { username => 'late-admin', user_type => 'admin' } );
    my $c = instalment_checkout( $db, slug => $seller, first_date => '2026-01-01' );
    my $scheduled;
    my $calls = with_stripe( sub {
        $scheduled = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} );
    } );
    is $scheduled, undef, 'nothing is scheduled';
    is_deeply [ grep { $_->[0] =~ /\A(?:create|cancel)_/ } @$calls ], [],
        'nothing is made or cancelled at Stripe, where nothing was made';
    is_deeply rows($c), [], 'and no instalment is recorded';

    my $child   = $db->select( 'family_members', 'child_name', { id => $c->{line}{family_member_id} } )->array->[0];
    my $session = $c->{session}->name;
    my $told = $db->select( 'notifications', [qw( subject message )], { user_id => $admin->id } )->hashes;
    is $told->size, 1, 'the admins are told';
    like $told->[0]{message}, qr/\Q$child\E.*\Q$session\E.*by hand/s, 'to arrange the child\'s instalments by hand';
};

# Stripe is the source of truth for what a family is charged and when: the
# dates it reports for the schedule's phases are stored, ours being only the
# estimate the family was shown.
sub phase_at ( $start, $end ) {
    return { start_date => Registry::DAO::Payment::_epoch_for_date($start),
             end_date   => Registry::DAO::Payment::_epoch_for_date($end), items => [] };
}
sub line_dates ($c) {
    my $m = Registry::DAO::Payment->find( $db, { id => $c->{payment}->id } )->metadata;
    return [ map { $_->{due_date} } $m->{lines}[0]{parts}->@* ];
}

subtest 'dates Stripe reports for the schedule are stored, and the admins told when they differ' => sub {
    my $admin = Test::Registry::Fixtures::create_user( $db, { username => 'dates-admin', user_type => 'admin' } );
    my $c = instalment_checkout( $db, slug => $seller, count => 3, cadence => 'monthly', first_date => '2027-01-31' );
    is_deeply line_dates($c), [qw( 2027-01-31 2027-02-28 2027-03-28 )], 'the family was shown our estimate';
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    with_stripe( sub { $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} ) }, sub { undef },
        phases => [ phase_at( '2027-03-01', '2027-04-01' ), phase_at( '2027-04-01', '2027-05-01' ) ] );

    is_deeply [ map { $_->{due_date} } rows($c)->@* ], [qw( 2027-03-01 2027-04-01 )], 'the rows hold the dates Stripe will charge';
    is_deeply line_dates($c), [qw( 2027-01-31 2027-03-01 2027-04-01 )], 'and so do the checkout charge\'s lines';
    like "@warned", qr/2027-04-01.*not.*2027-03-28/s, 'the difference is logged';
    my $told = $db->select( 'notifications', ['message'], { user_id => $admin->id } )->hashes;
    is $told->size, 1, 'the admins are told once';
    like $told->[0]{message}, qr/on 2027-03-01, 2027-04-01.*\(2027-02-28, 2027-03-28\)/s, 'with both the estimate and what Stripe charges';
};

subtest 'dates Stripe reports across a phase of several iterations are stored, and agreeing is quiet' => sub {
    my $admin = Test::Registry::Fixtures::create_user( $db, { username => 'agree-admin', user_type => 'admin' } );
    my $c = instalment_checkout( $db, slug => $seller, count => 4, cadence => 'monthly', first_date => '2027-01-15' );
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    with_stripe( sub { $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} ) }, sub { undef },
        phases => [ phase_at( '2027-02-15', '2027-05-15' ) ] );
    is_deeply [ map { $_->{due_date} } rows($c)->@* ], [qw( 2027-02-15 2027-03-15 2027-04-15 )], 'one phase, three iterations';
    is_deeply \@warned, [], 'nothing logged';
    is $db->select( 'notifications', ['id'], { user_id => $admin->id } )->rows, 0, 'and no one told';
};

# The rows and the alert commit together: a failure telling the admins leaves
# nothing recorded, so the retry records the rows and tells them, once.
subtest 'a failed alert leaves no rows, and the retry records them and alerts once' => sub {
    my $admin = Test::Registry::Fixtures::create_user( $db, { username => 'atomic-admin', user_type => 'admin' } );
    my $c = instalment_checkout( $db, slug => $seller, count => 3, cadence => 'monthly', first_date => '2027-01-31' );
    my @phases = ( phase_at( '2027-03-01', '2027-04-01' ), phase_at( '2027-04-01', '2027-05-01' ) );
    $db->query( q{CREATE FUNCTION refuse_dates_alert() RETURNS trigger LANGUAGE plpgsql AS
        $$ BEGIN RAISE EXCEPTION 'notifications are down'; END $$} );
    $db->query( q{CREATE TRIGGER refuse_dates_alert BEFORE INSERT ON notifications
        FOR EACH ROW WHEN (NEW.subject = 'Instalment dates changed') EXECUTE FUNCTION refuse_dates_alert()} );
    local $SIG{__WARN__} = sub { };
    my $died = !eval { with_stripe( sub { $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} ) },
        sub { undef }, phases => \@phases ); 1 };
    ok $died, 'the run fails';
    is_deeply rows($c), [], 'and records no instalment';
    $db->query('DROP TRIGGER refuse_dates_alert ON notifications');

    with_stripe( sub { Registry::DAO::Payment->find( $db, { id => $c->{payment}->id } )
            ->schedule_instalments_for( $db, $c->{entitlement} ) }, sub { undef }, phases => \@phases );
    is_deeply [ map { $_->{due_date} } rows($c)->@* ], [qw( 2027-03-01 2027-04-01 )], 'the retry records Stripe\'s dates';
    is $db->select( 'notifications', ['id'], { user_id => $admin->id, subject => 'Instalment dates changed' } )->rows, 1,
        'and the admins are told once';
};

subtest 'a schedule with no dates Registry can read keeps the estimate, and says so' => sub {
    my $c = instalment_checkout( $db, slug => $seller, count => 3, cadence => 'monthly', first_date => '2027-01-31' );
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    with_stripe( sub { $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} ) }, sub { undef },
        phases => [ { items => [] } ] );
    is_deeply [ map { $_->{due_date} } rows($c)->@* ], [qw( 2027-02-28 2027-03-28 )], 'the estimate stands';
    like "@warned", qr/no dates Registry can read/, 'and the fallback is logged';
};

# Told before Stripe is asked, and recorded, so neither a failed cancel nor
# a failure after it leaves the admins untold, or told twice.
subtest 'admins hear of a released schedule before its subscription is cancelled, once' => sub {
    my $admin = Test::Registry::Fixtures::create_user( $db, { username => 'retried-release-admin', user_type => 'admin' } );
    my $c = instalment_checkout( $db, slug => $seller, first_date => '2027-03-15' );
    with_stripe( sub { $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} ) } );
    my $told = sub {
        $db->query( q{SELECT count(*) FROM notifications WHERE user_id = ? AND message LIKE ?},
            $admin->id, '%' . $c->{entitlement}->id . '%' )->array->[0];
    };
    my $died;
    my $calls = with_stripe( sub {
        eval { $c->{payment}->cancel_instalment_schedule( $db, $c->{entitlement} ); 1 } or $died = $@;
        $c->{payment}->cancel_instalment_schedule( $db, $c->{entitlement} );
    }, $told, released => 1, cancel_fails => 1 );
    like $died, qr/api_error/, 'the first cancel failed at Stripe';
    my ($cancel) = grep { $_->[0] eq 'cancel_subscription' } @$calls;
    is $cancel->[1], 1, 'the admins had been told when the retry cancelled the subscription';
    is $told->(), 1, 'once';
};

subtest 'a deleted entitlement is not scheduled' => sub {
    my $c = instalment_checkout( $db, slug => $seller, first_date => '2027-03-15' );
    $db->delete( 'entitlement_units', { entitlement_id => $c->{entitlement}->id } );
    $db->delete( 'entitlements', { id => $c->{entitlement}->id } );
    my ( $scheduled, $died );
    my $calls = with_stripe( sub {
        eval { $scheduled = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} ); 1 } or $died = $@;
    } );
    is $died, undef, 'it does not die';
    is $scheduled, undef, 'and schedules nothing';
    is_deeply [ grep { $_->[0] =~ /\Acreate_/ } @$calls ], [], 'at Stripe';
};

# A schedule on the seller's own account naming this entitlement is adopted only if it is ours: our
# fee, and the phases we would send. Their amounts, dates and counts are what Stripe will bill.
sub listed_schedule ( $c, $id, %o ) {
    my @parts = $c->{line}{parts}->@[ 1 .. $#{ $c->{line}{parts} } ];
    my $amounts = $o{amounts} // [ map { $_->{amount_cents} } @parts ];
    my $p = Registry::DAO::Payment::instalment_schedule_params( {
        customer => 'cus_rows', payment_method => 'pm_rows', revenue_share_pct => 2.5, currency => 'usd',
        description => 'Camp', cadence => 'monthly', product => 'prod_x', entitlement_id => $c->{entitlement}->id,
        instalments => [ map { { amount_cents => $amounts->[$_], due_date => $parts[$_]{due_date} } } 0 .. $#parts ],
    } );
    my @phases = phases_of($p)->@*;
    # As Stripe returns a phase when asked to expand its price: the price object, not its id.
    for my $i ( 0 .. $#phases ) {
        $phases[$i]{items}[0]{price} = { id => "price_$i", unit_amount => $p->{"phases[$i][items][0][price_data][unit_amount]"} };
    }
    return { id => $id, status => 'not_started', metadata => { entitlement_id => $c->{entitlement}->id },
        default_settings => { application_fee_percent => 2.5 }, phases => \@phases };
}

subtest 'right fee and phase count but a different amount: not adopted, the schedule is created' => sub {
    my $c = instalment_checkout( $db, slug => $seller, count => 3, cadence => 'monthly', first_date => '2027-04-15' );
    my ( @asked, $got, @warned );
    my $calls = with_stripe( sub {
        no warnings 'redefine';
        local *Registry::Service::Stripe::list_subscription_schedules_async = promised sub ( $s, $p ) {
            push @asked, $p;
            return { data => [ listed_schedule( $c, 'sub_sched_gamed', amounts => [ 1000, 8000 ] ) ] };
        };
        local $SIG{__WARN__} = sub { push @warned, @_ };
        $got = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} );
    } );
    like "@warned", qr/not adopting Stripe schedule sub_sched_gamed/, 'the refusal is said';
    ok scalar( grep { $_->[0] eq 'create_subscription_schedule' } @$calls ), 'Stripe is asked to create ours';
    isnt $got, 'sub_sched_gamed', 'and the seller-made schedule is not the one recorded';
    is $asked[0]{'expand[]'}, 'data.phases.items.price', 'the listing expands the phases\' prices';
};

subtest 'a schedule of ours is adopted: its fee, amounts, count and dates are the ones we would send' => sub {
    my $c = instalment_checkout( $db, slug => $seller, count => 3, cadence => 'monthly', first_date => '2027-05-15' );
    my $got;
    my $calls = with_stripe( sub {
        no warnings 'redefine';
        local *Registry::Service::Stripe::list_subscription_schedules_async = promised sub ( $s, $p ) {
            return { data => [ listed_schedule( $c, 'sub_sched_ours' ) ] };
        };
        $got = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} );
    } );
    is $got, 'sub_sched_ours', 'it is the one recorded';
    is_deeply [ grep { $_->[0] eq 'create_subscription_schedule' } @$calls ], [], 'and none is created';
};

subtest 'a schedule of ours on the second page of the customer\'s schedules is found' => sub {
    my $c = instalment_checkout( $db, slug => $seller, count => 3, cadence => 'monthly', first_date => '2027-06-15' );
    my ( @asked, $got );
    my $calls = with_stripe( sub {
        no warnings 'redefine';
        local *Registry::Service::Stripe::list_subscription_schedules_async = promised sub ( $s, $p ) {
            push @asked, { %$p };
            return $p->{starting_after}
                ? { data => [ listed_schedule( $c, 'sub_sched_page_two' ) ], has_more => 0 }
                : { data => [ { id => 'sub_sched_page_one', status => 'active', metadata => {} } ], has_more => 1 };
        };
        $got = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} );
    } );
    is $got, 'sub_sched_page_two', 'it is the one recorded';
    is $asked[1]{starting_after}, 'sub_sched_page_one', 'after the last schedule of the first page';
    is scalar @asked, 2, 'in two listings';
    is_deeply [ grep { $_->[0] eq 'create_subscription_schedule' } @$calls ], [], 'and none is created';
};

# Stripe's dates are the source of truth and may differ from cadence_dates after the first phase (a
# month-end anchor, how a phase's end is reckoned): our own schedule is never refused for that, as a
# refusal after the idempotency key's 24 hours would bill the family twice.
subtest 'our fee and amounts with later phases on other dates is still our schedule: adopted, none created' => sub {
    my $c = instalment_checkout( $db, slug => $seller, count => 3, cadence => 'monthly', first_date => '2027-07-15' );
    my $shifted = listed_schedule( $c, 'sub_sched_shifted' );
    # The last phase ends a period later than cadence_dates would have it: readable dates, and different.
    $shifted->{phases}[1]{end_date} += 40 * 86400;
    my ( $got, @warned );
    my $calls = with_stripe( sub {
        no warnings 'redefine';
        local *Registry::Service::Stripe::list_subscription_schedules_async = promised sub ( $s, $p ) { { data => [$shifted] } };
        local $SIG{__WARN__} = sub { push @warned, @_ };
        $got = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} );
    } );
    like "@warned", qr/no dates Registry can read/, 'Stripe\'s dates being off ours is said, and the estimate stands';
    is $got, 'sub_sched_shifted', 'it is the one recorded';
    is_deeply [ grep { $_->[0] eq 'create_subscription_schedule' } @$calls ], [], 'and none is created';
};

subtest 'a schedule starting on another day than our first part is not ours' => sub {
    my $c = instalment_checkout( $db, slug => $seller, count => 3, cadence => 'monthly', first_date => '2027-08-15' );
    my $moved = listed_schedule( $c, 'sub_sched_moved' );
    $_ += 5 * 86400 for $moved->{phases}[0]{start_date};
    my ( $got, @warned );
    my $calls = with_stripe( sub {
        no warnings 'redefine';
        local *Registry::Service::Stripe::list_subscription_schedules_async = promised sub ( $s, $p ) { { data => [$moved] } };
        local $SIG{__WARN__} = sub { push @warned, @_ };
        $got = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} );
    } );
    like "@warned", qr/not adopting Stripe schedule sub_sched_moved/, 'the refusal is said';
    isnt $got, 'sub_sched_moved', 'it is not the one recorded';
    ok scalar( grep { $_->[0] eq 'create_subscription_schedule' } @$calls ), 'ours is created';
};

subtest 'cancelling schedules nothing records finds ours on the second page of the customer\'s schedules' => sub {
    my $c = instalment_checkout( $db, slug => $seller, count => 3, cadence => 'monthly', first_date => '2027-09-15' );
    my ( $cancelled, @asked );
    with_stripe( sub {
        no warnings 'redefine';
        local *Registry::Service::Stripe::list_subscription_schedules_async = promised sub ( $s, $p ) {
            push @asked, {%$p};
            return $p->{starting_after}
                ? { data => [ listed_schedule( $c, 'sub_sched_page_two' ) ], has_more => 0 }
                : { data => [ { id => 'sub_sched_page_one', status => 'active', metadata => {} } ], has_more => 1 };
        };
        local *Registry::Service::Stripe::cancel_subscription_schedule_async = promised sub ( $s, $id, $p = {} ) { push @$cancelled, $id; { id => $id } };
        Registry::DAO::Payment->find( $db, { id => $c->{payment}->id } )->cancel_unrecorded_schedules( $db, $c->{entitlement} );
    } );
    is_deeply $cancelled, ['sub_sched_page_two'], 'it is the one cancelled';
    is_deeply [ map { $_->{starting_after} } @asked ], [ undef, 'sub_sched_page_one' ], 'after following the first page to the second';
};

# Each check of adoption alone: a schedule of ours in every other respect, not adopted, and ours created.
for my $case (
    [ fee   => 'sub_sched_other_fee',    sub ($s) { $s->{default_settings}{application_fee_percent} = 0 } ],
    [ phase => 'sub_sched_extra_phase',  sub ($s) { push @{ $s->{phases} }, { %{ $s->{phases}[-1] } } } ],
) {
    my ( $what, $id, $change ) = @$case;
    subtest "a schedule that differs only in its $what is not adopted, and ours is created" => sub {
        my $c = instalment_checkout( $db, slug => $seller, count => 3, cadence => 'monthly',
            first_date => $what eq 'fee' ? '2027-10-15' : '2027-11-15' );
        my $other = listed_schedule( $c, $id );
        $change->($other);
        my ( $got, @warned );
        my $calls = with_stripe( sub {
            no warnings 'redefine';
            local *Registry::Service::Stripe::list_subscription_schedules_async = promised sub ( $s, $p ) { { data => [$other] } };
            local $SIG{__WARN__} = sub { push @warned, @_ };
            $got = $c->{payment}->schedule_instalments_for( $db, $c->{entitlement} );
        } );
        like "@warned", qr/not adopting Stripe schedule \Q$id\E/, 'the refusal is said';
        isnt $got, $id, 'it is not the one recorded';
        ok scalar( grep { $_->[0] eq 'create_subscription_schedule' } @$calls ), 'ours is created';
    };
}
