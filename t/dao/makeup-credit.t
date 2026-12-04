#!/usr/bin/env perl
# ABOUTME: An absence the teacher marks earns a $0 make-up credit under the makeup use policy, as the use policy says.
# ABOUTME: Covers the credit's holder and period, correction, max_per_term (also under a race), booked credits and alerts.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Mojo::JSON ();
use POSIX ();
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::Async qw( settle );
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::Sessions qw( make_session );
use Registry::DAO::FamilyMember;
use Registry::DAO::Offer;
use Registry::DAO::Resource;
use Registry::DAO::Entitlement;
use Registry::DAO::Payment;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
my $made    = 0;

sub person (%o) { Test::Registry::Fixtures::create_user( $db, { username => 'mu-' . ++$made, %o } )->id }

my $teacher = person();
my $admin   = person( user_type => 'admin', email => 'admin@makeup.test', name => 'Admin' );

# A published class offer version: where a make-up credit is spent.
sub makeup_offer () {
    my $class = Test::Registry::Fixtures::create_project( $db, { name => 'Make-up ' . ++$made, slug => "makeup-$made" } );
    return Registry::DAO::Offer->create( $db, { name => 'Make-up class ' . $made } )
        ->draft( $db, offer_terms( undef, class_project_id => $class->id ) )->publish($db);
}

# A child's booking of a three-day session under use policy $use: ( the
# entitlement, its day ids, the payer, the child ).
sub booking ($use) {
    my $session = make_session( $db, days => [qw( 2020-06-01 2020-06-02 2020-06-03 )] );    # absences are marked for days that have begun
    my @days    = map { $_->{id} } $session->session_days($db)->@*;
    my $parent  = person();
    my $kid     = Registry::DAO::FamilyMember->create( $db,
        { family_id => $parent, child_name => 'Kid ' . ++$made, birth_date => '2018-05-01' } )->id;
    my $version = Registry::DAO::Offer->create( $db, { name => 'Term ' . ++$made } )
        ->draft( $db, offer_terms( $session->id, policies => { refund => { kind => 'none' }, use => $use } ) )
        ->publish($db);
    my $e = Registry::DAO::Entitlement->grant( $db, {
        holder_family_member_id => $kid, payer_user_id => $parent,
        offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($db) )[1],
        resource_id => $session->id, units => 1,
    } );
    return ( $e, \@days, $parent, $kid );
}

sub makeup ( $offer, %o ) { { kind => 'makeup', offer_id => $offer->offer_id, credit_days => 30, %o } }

sub reload ($e) { Registry::DAO::Entitlement->find( $db, { id => $e->id } ) }
sub links ($e)  { $db->select( 'entitlement_uses', [qw( event_id credit_entitlement_id )], { entitlement_id => $e->id } )->hashes->to_array }

subtest 'one absence makes one credit for the child' => sub {
    my $offer = makeup_offer();
    my ( $e, $days, $parent, $kid ) = booking( makeup($offer) );
    $e->mark_day( $db, $days->[0], 'absent', $teacher );

    my @credits = $e->makeup_credits($db)->@*;
    is scalar @credits, 1, 'one credit';
    my $credit = $credits[0];
    is $credit->offer_version_id, $offer->id, "to the make-up offer's current version";
    is $credit->payment_plan_id, 'pay', 'under its one-time plan';
    is $credit->holder_family_member_id, $kid,    'held by the child';
    is $credit->payer_user_id,           $parent, 'paid for by the same payer';
    ok !defined $credit->holder_user_id, 'and by no one else';
    ok !defined $credit->payment_id && !defined $credit->payment_share_cents, 'with no payment';
    is $credit->unit_count($db), 0, 'and no units';
    is $credit->state, 'active', 'in force';
    my ( $secs, $starts_before_now ) = $db->query( q{
        SELECT extract(epoch FROM upper(in_effect) - lower(in_effect)), lower(in_effect) <= now()
          FROM entitlements WHERE id = ?
    }, $credit->id )->array->@*;
    is 0 + $secs, 30 * 86400, 'in effect for credit_days';
    ok $starts_before_now && $credit->is_in_effect($db), 'starting now';
    is_deeply links($e), [ { event_id => $days->[0], credit_entitlement_id => $credit->id } ], 'the absence names its credit';
    ok $db->select( 'notifications', 'id', { user_id => $parent, subject => { -like => '%make-up%' } } )->rows,
        'the payer is told';

    $e->mark_day( $db, $days->[0], 'absent', $teacher );
    is scalar $e->makeup_credits($db)->@*, 1, 'marking the same absence again makes no second credit';
};

subtest 'correcting an absence ends its unused credit' => sub {
    my ( $e, $days ) = booking( makeup( makeup_offer() ) );
    $e->mark_day( $db, $days->[0], 'absent', $teacher );
    my ($credit) = $e->makeup_credits($db)->@*;
    lives_ok { $e->mark_day( $db, $days->[0], 'present', $teacher ) } 'the correction is accepted';
    my $ended = reload($credit);
    is $ended->state,        'expired',            'the credit has ended';
    is $ended->ended_reason, 'absence corrected', 'saying why';
    ok !$ended->is_in_effect($db), 'and is no longer in effect';
    is_deeply $e->makeup_credits($db), [], 'it is no longer the booking\'s credit';
    is_deeply links($e), [ { event_id => $days->[0], credit_entitlement_id => undef } ], 'and the day names none';
    is_deeply $e->day_marks($db), { $days->[0] => 'present' }, 'the day is present';
};

subtest 'max_per_term stops the third credit' => sub {
    my ( $e, $days ) = booking( makeup( makeup_offer(), max_per_term => 2 ) );
    $e->mark_day( $db, $_, 'absent', $teacher ) for @$days;
    is scalar $e->makeup_credits($db)->@*, 2, 'two credits for three absences';
    is_deeply $e->day_marks($db), { map { $_ => 'absent' } @$days }, 'all three days are marked';
    is scalar( grep { $_->{credit_entitlement_id} } links($e)->@* ), 2, 'and two name a credit';

    $e->mark_day( $db, $days->[0], 'present', $teacher );
    $e->mark_day( $db, $days->[2], 'absent',  $teacher );
    is scalar $e->makeup_credits($db)->@*, 2, 'a corrected absence frees its credit for a later one';
};

subtest 'two absences marked at once cannot pass max_per_term' => sub {
    my ( $e, $days ) = booking( makeup( makeup_offer(), max_per_term => 1 ) );
    my $uri = $test_db->uri;
    pipe( my $parent_reads, my $child_writes ) or die "pipe: $!";
    my $adb = Registry::DAO->new( url => $uri )->db;
    my $tx  = $adb->begin;
    $e->mark_day( $adb, $days->[0], 'absent', $teacher );
    my $holder = $adb->query('SELECT pg_backend_pid()')->array->[0];
    my $pid    = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        close $parent_reads;
        my $bdb = Registry::DAO->new( url => $uri )->db;
        my $out = eval { $e->mark_day( $bdb, $days->[1], 'absent', $teacher ); 'marked' } // "died: $@";
        print $child_writes $out;
        close $child_writes;
        POSIX::_exit(0);
    }
    close $child_writes;
    my ( $blocked, $deadline ) = ( 0, time + 30 );
    until ( $blocked || waitpid( $pid, POSIX::WNOHANG() ) || time > $deadline ) {
        select undef, undef, undef, 0.05;
        $blocked = $db->query( 'SELECT count(*) FROM pg_stat_activity WHERE ? = ANY (pg_blocking_pids(pid))', $holder )->array->[0];
    }
    $tx->commit;
    reap($pid);
    my $said = do { local $/; readline $parent_reads };
    ok $blocked, 'the second mark waits for the first';
    is $said, 'marked', 'then is accepted';
    is scalar $e->makeup_credits($db)->@*, 1, 'and only one credit exists';
};

subtest 'correcting a booked credit is refused' => sub {
    my ( $e, $days ) = booking( makeup( makeup_offer() ) );
    $e->mark_day( $db, $days->[0], 'absent', $teacher );
    my ($credit) = $e->makeup_credits($db)->@*;
    my $session = make_session($db);
    $credit->take_units( $db, $session->id, 1 );
    throws_ok { $e->mark_day( $db, $days->[0], 'present', $teacher ) } 'Registry::DAO::Entitlement::Refused',
        'the correction is refused';
    like $@, qr/booked/, 'saying the credit is booked';
    is_deeply $e->day_marks($db), { $days->[0] => 'absent' }, 'the day stays absent';
    is reload($credit)->state, 'active', 'and the credit stays';
    is scalar $e->makeup_credits($db)->@*, 1, 'still the booking\'s credit';
};

subtest 'no current version alerts admins and creates nothing' => sub {
    my $unpublished = Registry::DAO::Offer->create( $db, { name => 'Not yet ' . ++$made } );
    my ( $e, $days, $parent ) = booking( { kind => 'makeup', offer_id => $unpublished->id, credit_days => 30 } );
    my $before = $db->select( 'entitlements', 'count(*)' )->array->[0];
    lives_ok { $e->mark_day( $db, $days->[0], 'absent', $teacher ) } 'the absence is still marked';
    is_deeply $e->day_marks($db), { $days->[0] => 'absent' }, 'as absent';
    is $db->select( 'entitlements', 'count(*)' )->array->[0], $before, 'but no entitlement is created';
    is_deeply $e->makeup_credits($db), [], 'no credit';
    ok $db->select( 'notifications', 'id', { user_id => $admin, message => { -like => '%' . $e->id . '%' } } )->rows,
        'the admins are told';
    ok !$db->select( 'notifications', 'id', { user_id => $parent, subject => { -like => '%make-up%' } } )->rows,
        'the payer is not told of a credit that does not exist';
};

subtest 'optional_attendance makes no credit' => sub {
    my ( $e, $days ) = booking( { kind => 'optional_attendance' } );
    $e->mark_day( $db, $days->[0], 'absent', $teacher );
    is_deeply $e->makeup_credits($db), [], 'no credit';
    is_deeply $e->day_marks($db), { $days->[0] => 'absent' }, 'the absence is recorded';
};

subtest 'the database keeps a credit link on absences only' => sub {
    my ( $e, $days ) = booking( makeup( makeup_offer() ) );
    $e->mark_day( $db, $days->[0], 'absent', $teacher );
    my ($credit) = $e->makeup_credits($db)->@*;
    throws_ok {
        $db->update( 'entitlement_uses', { mark => 'present' }, { entitlement_id => $e->id } )
    } qr/entitlement_uses_credit_only_absent/, 'a present mark cannot carry a credit';
};

subtest 'a correction racing a booking is refused or the booking fails' => sub {
    my ( $e, $days, $parent ) = booking( makeup( makeup_offer() ) );
    $e->mark_day( $db, $days->[0], 'absent', $teacher );
    my ($credit) = $e->makeup_credits($db)->@*;
    my $class = make_session($db);
    my $uri   = $test_db->uri;
    pipe( my $r, my $w ) or die "pipe: $!";
    # The booker locks the credit as book_makeup must, and takes a seat, uncommitted.
    my $adb = Registry::DAO->new( url => $uri )->db;
    my $tx  = $adb->begin;
    Registry::DAO::Entitlement->lock_current( $adb, $credit->id );
    $credit->take_units( $adb, $class->id, 1 );
    my $holder = $adb->query('SELECT pg_backend_pid()')->array->[0];
    my $pid    = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        close $r;
        my $bdb = Registry::DAO->new( url => $uri )->db;
        my $out = eval { $e->mark_day( $bdb, $days->[0], 'present', $teacher ); 'corrected' } // "refused: $@";
        print $w $out;
        close $w;
        POSIX::_exit(0);
    }
    close $w;
    my ( $blocked, $deadline ) = ( 0, time + 30 );
    until ( $blocked || waitpid( $pid, POSIX::WNOHANG() ) || time > $deadline ) {
        select undef, undef, undef, 0.05;
        $blocked = $db->query( 'SELECT count(*) FROM pg_stat_activity WHERE ? = ANY (pg_blocking_pids(pid))', $holder )->array->[0];
    }
    $tx->commit;
    reap($pid);
    my $said = do { local $/; readline $r };
    ok $blocked, 'the correction waits for the booking of the credit';
    like $said, qr/^refused: .*booked/, 'then is refused';
    my $after = reload($credit);
    is $after->state, 'active', 'the credit is not ended';
    is $after->unit_count($db), 1, 'and keeps its seat';
    is_deeply $e->day_marks($db), { $days->[0] => 'absent' }, 'and the day stays absent';
};

subtest 'a booking not yet in effect cannot be marked' => sub {
    my $session = make_session( $db, days => [qw( 2020-06-01 2020-06-02 2020-06-03 )] );    # absences are marked for days that have begun
    my @days    = map { $_->{id} } $session->session_days($db)->@*;
    my $parent  = person();
    my $kid     = Registry::DAO::FamilyMember->create( $db,
        { family_id => $parent, child_name => 'Kid ' . ++$made, birth_date => '2018-05-01' } )->id;
    my $version = Registry::DAO::Offer->create( $db, { name => 'Term ' . ++$made } )
        ->draft( $db, offer_terms( $session->id, policies => { refund => { kind => 'none' }, use => makeup( makeup_offer() ) } ) )
        ->publish($db);
    my $e = Registry::DAO::Entitlement->grant( $db, {
        holder_family_member_id => $kid, payer_user_id => $parent,
        offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at   => $db->query(q{SELECT (now() + interval '7 days')::text})->array->[0],
        ends_at     => $db->query(q{SELECT (now() + interval '30 days')::text})->array->[0],
        resource_id => $session->id, units => 1,
    } );
    ok !$e->is_in_effect($db), 'it is not in effect now';
    throws_ok { $e->mark_day( $db, $days[0], 'absent', $teacher ) } 'Registry::DAO::Entitlement::Refused',
        'a mark is refused';
    is scalar $e->makeup_credits($db)->@*, 0, 'and no credit is made';
    is_deeply $e->day_marks($db), {}, 'and nothing is marked';
};

subtest 'the unavailable make-up alert is sent once per booking' => sub {
    my $unpublished = Registry::DAO::Offer->create( $db, { name => 'Not yet ' . ++$made } );
    my ( $e, $days ) = booking( { kind => 'makeup', offer_id => $unpublished->id, credit_days => 30 } );
    my $alerts = sub ($x) {
        $db->select( 'notifications', 'id', { user_id => $admin, message => { -like => '%' . $x->id . '%' } } )->rows;
    };
    $e->mark_day( $db, $_, 'absent', $teacher ) for @$days;
    is $alerts->($e), 1, 'three absences alert the admins once';
    my ( $e2, $days2 ) = booking( { kind => 'makeup', offer_id => $unpublished->id, credit_days => 30 } );
    $e2->mark_day( $db, $days2->[0], 'absent', $teacher );
    is $alerts->($e2), 1, 'another booking is alerted on its own';
};

subtest 'correcting an absence tells the payer the credit ended' => sub {
    my ( $e, $days, $parent ) = booking( makeup( makeup_offer() ) );
    $e->mark_day( $db, $days->[0], 'absent', $teacher );
    my $told = sub { $db->select( 'notifications', 'id', { user_id => $parent, subject => { -like => '%make-up%ended%' } } )->rows };
    is $told->(), 0, 'not told before the correction';
    $e->mark_day( $db, $days->[0], 'present', $teacher );
    is $told->(), 1, 'told once the credit has ended';
};

# A booking under makeup policy $use with $n absent days, and its credits.
sub absent_booking ( $n, %use ) {
    my ( $e, $days, $parent ) = booking( makeup( makeup_offer(), %use ) );
    $e->mark_day( $db, $days->[$_], 'absent', $teacher ) for 0 .. $n - 1;
    return ( $e, $parent );
}

subtest 'a refund ends unused make-up credits' => sub {
    my ( $e, $parent ) = absent_booking(2);
    my @credits = $e->makeup_credits($db)->@*;
    is scalar @credits, 2, 'setup: two credits';
    $e->end( $db, 'refunded', 're_proof_1' );
    for my $c (@credits) {
        my $after = reload($c);
        is $after->state,        'expired',          'a credit has ended';
        is $after->ended_reason, 'booking refunded', 'saying why';
    }
    is $db->select( 'notifications', 'id', { user_id => $parent, subject => { -like => '%make-up%ended%' } } )->rows, 2,
        'the payer is told of each';
};

subtest 'a refund keeps credits when the policy says keep' => sub {
    my ($e) = absent_booking( 2, on_refund => 'keep' );
    $e->end( $db, 'refunded', 're_proof_2' );
    is_deeply [ map { reload($_)->state } $e->makeup_credits($db)->@* ], [qw( active active )], 'both credits stay';
};

subtest 'a refund leaves a booked credit alone' => sub {
    my ($e) = absent_booking(2);
    my ( $booked, $unused ) = $e->makeup_credits($db)->@*;
    $booked->take_units( $db, make_session($db)->id, 1 );
    $e->end( $db, 'refunded', 're_proof_3' );
    is reload($booked)->state, 'active',  'the booked credit stays';
    is reload($unused)->state, 'expired', 'the unused one ends';
};

subtest 'a refund of a transferred booking ends the credits earned before the transfer' => sub {
    my $seller  = Test::Registry::Fixtures::platform_seller($db);
    my $account = 'acct_platform_test';
    my $tenant  = $db->query(q{SELECT id FROM registry.tenants WHERE slug = 'registry'})->array->[0];
    my $workflow = Registry::DAO::Workflow->create( $db,
        { name => 'Refund proof', slug => 'refund-proof', description => 'x', first_step => 'apply' } );
    Registry::DAO::WorkflowStep->create( $db, { workflow_id => $workflow->id, slug => 'apply', description => 'x',
        class => 'Registry::DAO::WorkflowSteps::ApplyStripeRefund' } );
    my $step = Registry::DAO::WorkflowStep->find( $db, { workflow_id => $workflow->id, slug => 'apply' } );

    my $session = make_session( $db, days => [qw( 2020-06-01 2020-06-02 2020-06-03 )] );    # absences are marked for days that have begun
    my @days    = map { $_->{id} } $session->session_days($db)->@*;
    my $parent  = person();
    my $kid     = Registry::DAO::FamilyMember->create( $db,
        { family_id => $parent, child_name => 'Kid ' . ++$made, birth_date => '2018-05-01' } )->id;
    my $version = Registry::DAO::Offer->create( $db, { name => 'Term ' . ++$made } )
        ->draft( $db, offer_terms( $session->id, policies => { refund => { kind => 'none' }, use => makeup( makeup_offer() ) } ) )
        ->publish($db);
    my $pay = Registry::DAO::Payment->create( $db, { user_id => $parent, amount_cents => 30000, status => 'completed',
        stripe_payment_intent_id => 'pi_mu_' . ++$made, metadata => { tenant_slug => $seller } } );
    my %seat = ( holder_family_member_id => $kid, payer_user_id => $parent, offer_version_id => $version->id,
        payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($db) )[1],
        resource_id => $session->id, units => 1 );
    my $old = Registry::DAO::Entitlement->grant( $db, { %seat, payment_id => $pay->id, payment_share_cents => 30000 } );
    $old->mark_day( $db, $days[0], 'absent', $teacher );
    my ($before) = $old->makeup_credits($db)->@*;
    $old->end( $db, 'transferred', 'moved' );
    my $new = Registry::DAO::Entitlement->grant( $db, { %seat, transferred_from_entitlement_id => $old->id } );
    $new->mark_day( $db, $days[1], 'absent', $teacher );
    my ($after) = $new->makeup_credits($db)->@*;

    my $event = 'evt_mu_' . $made;
    $db->insert( 'registry.webhook_events', {
        stripe_event_id => $event, event_type => 'refund.created', account => $account, tenant_id => $tenant,
        payload => { -json => { type => 'refund.created', account => $account, data => { object => {
            id => "re_mu_$made", object => 'refund', amount => 30000, status => 'succeeded',
            payment_intent => $pay->stripe_payment_intent_id } } } } } );
    my $run = $workflow->new_run($db);
    $run->update_data( $db, { stripe_event_id => $event } );
    settle( $run->process( $db, $step, {} ) );

    is reload($new)->state,   'refunded', 'the head of the chain is refunded by the real step';
    is reload($after)->state, 'expired',  "the head's own credit ends";
    is reload($before)->state, 'expired', 'and so does the credit its earlier booking earned';
    is reload($before)->ended_reason, 'booking refunded', 'saying why';
};

subtest 'a lost dispute ends unused make-up credits' => sub {
    my ( $e, $parent ) = absent_booking(2);
    my @credits = $e->makeup_credits($db)->@*;
    $e->end( $db, 'dispute_lost', 'dp_proof_1' );
    is_deeply [ map { reload($_)->state } @credits ], [qw( expired expired )], 'the credits end';
    is reload( $credits[0] )->ended_reason, 'dispute lost', 'saying why';

    my ($kept) = absent_booking( 1, on_refund => 'keep' );
    my ($credit) = $kept->makeup_credits($db)->@*;
    $kept->end( $db, 'dispute_lost', 'dp_proof_2' );
    is reload($credit)->state, 'active', 'unless the policy says keep';
};

# A booking of a past session paid for by a payment of $cents, its first day marked absent (so
# one unused credit), expired by the end of its term: ( the booking, the day ids, its credit ).
sub paid_expired_booking ( $name ) {
    my $session = make_session( $db, days => [qw( 2020-06-01 2020-06-02 2020-06-03 )] );
    my @days    = map { $_->{id} } $session->session_days($db)->@*;
    my $parent  = person();
    my $kid     = Registry::DAO::FamilyMember->create( $db, { family_id => $parent, child_name => $name, birth_date => '2018-05-01' } )->id;
    my $version = Registry::DAO::Offer->create( $db, { name => "Paid term $name" } )->draft( $db, offer_terms( $session->id,
        policies => { refund => { kind => 'none' }, use => makeup( makeup_offer() ), expiry => { kind => 'end_of_occurrence' } } ) )->publish($db);
    my $pay = Registry::DAO::Payment->create( $db, { user_id => $parent, amount_cents => 30000, status => 'completed',
        stripe_payment_intent_id => "pi_$name", metadata => { tenant_slug => Test::Registry::Fixtures::platform_seller($db) } } );
    my $e = Registry::DAO::Entitlement->grant( $db, { holder_family_member_id => $kid, payer_user_id => $parent,
        offer_version_id => $version->id, payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z',
        resource_id => $session->id, units => 1, payment_id => $pay->id, payment_share_cents => 30000 } );
    $e->mark_day( $db, $days[0], 'absent', $teacher );
    Registry::DAO::Entitlement->expire_ended_occurrences($db);
    is reload($e)->state, 'expired', 'setup: the term ended and the booking expired';
    return ( $e, \@days, ( $e->makeup_credits($db)->@* )[0] );
}

# Runs stored Connect event $payload through the workflow step class $class.
sub apply_stripe ( $class, $event_id, $type, $object ) {
    my $account = 'acct_platform_test';
    my $tenant  = $db->query(q{SELECT id FROM registry.tenants WHERE slug = 'registry'})->array->[0];
    $db->insert( 'registry.webhook_events', { stripe_event_id => $event_id, event_type => $type, account => $account,
        tenant_id => $tenant, payload => { -json => { type => $type, account => $account, data => { object => $object } } } } );
    my $wf = Registry::DAO::Workflow->create( $db, { name => $event_id, slug => "w-$event_id", description => 'x', first_step => 'apply' } );
    Registry::DAO::WorkflowStep->create( $db, { workflow_id => $wf->id, slug => 'apply', description => 'x', class => $class } );
    my $step = Registry::DAO::WorkflowStep->find( $db, { workflow_id => $wf->id, slug => 'apply' } );
    my $run = $wf->new_run($db);
    $run->update_data( $db, { stripe_event_id => $event_id } );
    settle( $run->process( $db, $step, {} ) );
}

# After the money went back the term's days keep their marks but are no longer markable, and the credits it earned end.
sub money_went_back ( $name, $state, $class, $type, $object ) {
    my ( $e, $days, $credit ) = paid_expired_booking($name);
    my $period = $db->select( 'entitlements', [qw( ended_at in_effect )], { id => $e->id } )->hash;
    apply_stripe( $class, "evt_$name", $type, $object );
    my $after = reload($e);
    is $after->state, $state, "the expired booking becomes $state";
    is $after->ended_reason, $object->{id}, 'naming the Stripe record';
    is_deeply $db->select( 'entitlements', [qw( ended_at in_effect )], { id => $e->id } )->hash, $period, 'its period is kept as it ended';
    is reload($credit)->state, 'expired', 'the credit it earned has ended';
    ok !eval { $after->mark_day( $db, $days->[2], 'absent', $teacher ); 1 } && $@ isa Registry::DAO::Entitlement::Refused,
        'a late absence is refused';
    is scalar $after->makeup_credits($db)->@*, 1, 'and no further credit is made';
}

subtest 'a refund after the term ends refuses a late absence and ends unused credits' => sub {
    money_went_back( 'refunded', 'refunded', 'Registry::DAO::WorkflowSteps::ApplyStripeRefund', 'refund.created',
        { id => 're_late', object => 'refund', amount => 30000, status => 'succeeded', payment_intent => 'pi_refunded' } );
};

subtest 'a lost dispute after the term ends ends unused credits' => sub {
    money_went_back( 'disputed', 'dispute_lost', 'Registry::DAO::WorkflowSteps::ApplyStripeDispute', 'charge.dispute.closed',
        { id => 'dp_late', object => 'dispute', amount => 30000, status => 'lost', payment_intent => 'pi_disputed' } );
};

done_testing;
