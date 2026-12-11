#!/usr/bin/env perl
# ABOUTME: A change may move to its own offer's places, to listed offers or to the same program; another offer is a transfer.
# ABOUTME: Drives change_targets and the change steps through real workflow runs, with real sessions and offers, in a tenant schema.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( own_run_right );
use Test::Registry::Change qw( paid_for );
use Test::Registry::Fixtures;
use Test::Registry::Offers qw( offer_terms instalment_plan );
use Test::Registry::Sessions qw( make_session session_offer );
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::Offer;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowSteps::ChooseChangeTarget;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $SLUG = 'change_targets_house';
Registry::DAO::Tenant->create( $db, { name => 'Change Targets House', slug => $SLUG } );
$db->query( 'SELECT clone_schema(dest_schema => ?)', $SLUG );
my $studio = Registry::DAO->new( url => $dao->url, schema => $SLUG )->db;

my $made = 0;

sub person () {
    return $studio->insert( 'users', { username => 'ct-' . ++$made }, { returning => 'id' } )->hash->{id};
}

sub change ( $targets, %more ) {
    return { kind => 'window', window_hours => 48, fee_cents => 0, targets => $targets, %more };
}

# A session (made as make_session does from %o) and a published offer selling it whose change policy is
# $targets. price_cents, payment_plans and expiry are the offer's terms.
sub offered ( $targets, %o ) {
    my %terms = ( price_cents => delete $o{price_cents} // 30000,
        payment_plans => delete $o{payment_plans} // [ { id => 'pay', kind => 'one_time' } ] );
    my $expiry  = delete $o{expiry};
    my $session = make_session( $studio, %o );
    return ( $session, session_offer( $studio, $session, %terms, policies => {
        refund => { kind => 'none' }, missed_payment => { kind => 'end' }, change => change($targets), $expiry ? ( expiry => $expiry ) : () } ) );
}

sub program_of ($session) {
    return $studio->select( 'events', 'project_id', { session_resource_id => $session->id } )->hash->{project_id};
}

sub booking ( $version, $resource, %more ) {
    my $holder = person();
    return Registry::DAO::Entitlement->grant( $studio, {
        holder_user_id   => $holder,
        $more{payer_user_id} || $more{holder_family_member_id} ? () : paid_for( $studio, $SLUG, $holder, $version->price_cents ),
        offer_version_id => $version->id,
        payment_plan_id  => 'pay',
        starts_at        => '2020-01-01T00:00:00Z',
        resource_id      => $resource->id,
        units            => 1,
        %more,
    } );
}

sub ids (@things) { return [ sort map { ref $_ eq 'HASH' ? $_->{resource}->id : $_->id } @things ] }

my $workflow = Registry::DAO::Workflow->create( $studio,
    { slug => 'change-targets-test', name => 'Change targets test', description => 'change steps under test' } );
own_run_right( $studio, $workflow );
$workflow->add_step( $studio, { slug => $_->[0], class => $_->[1] } ) for
    [ 'choose-target'      => 'Registry::DAO::WorkflowSteps::ChooseChangeTarget' ],
    [ 'choose-destination' => 'Registry::DAO::WorkflowSteps::ChooseChangeDestination' ],
    [ 'decide'             => 'Registry::DAO::WorkflowSteps::DecideChange' ],
    [ 'hold-target'        => 'Registry::DAO::WorkflowSteps::HoldChangeTarget' ],
    [ 'complete-change'    => 'Registry::DAO::WorkflowSteps::CompleteChange' ];

sub step ($slug) { $workflow->get_step( $studio, { slug => $slug } ) }

# Walks $entitlement's holder through a change to $target (a resource) as far as completion; returns
# the completion's result. A fee of 0 needs no payment.
sub change_to ( $entitlement, $target ) {
    my $run = $workflow->new_run($studio);
    $run->update_data( $studio, { user => { id => $entitlement->holder_user_id // $entitlement->payer_user_id } } );
    for my $pair ( [ 'choose-target', { entitlement_id => $entitlement->id } ],
        [ 'choose-destination', { target_occurrence_id => $target->id } ], [ 'decide', {} ], [ 'hold-target', {} ], [ 'complete-change', {} ] ) {
        my $result = $run->process( $studio, step( $pair->[0] ), $pair->[1] );
        return $result if $result->{errors};
    }
    return {};
}

subtest 'same_offer targets are the expected resources' => sub {
    my $class = $studio->insert( 'projects', { name => 'Wheel', slug => 'wheel-st' }, { returning => 'id' } )->hash->{id};
    my @occ = map {
        my $room = $studio->insert( 'locations', { time_zone => 'America/New_York', name => "R$_", slug => "r-st-$_" },
            { returning => 'id' } )->hash->{id};
        my $event = $studio->insert( 'events', { project_id => $class, location_id => $room, teacher_id => person(),
            time => \"now() + interval '$_ hours'", duration => 90, capacity => 4, status => 'published' },
            { returning => 'id' } )->hash->{id};
        Registry::DAO::Resource->for_occurrence( $studio, $event );
    } 72, 96, 120;
    my $version = Registry::DAO::Offer->create( $studio, { name => 'Wheel class st' } )->draft( $studio,
        offer_terms( undef, class_project_id => $class,
            policies => { refund => { kind => 'none' }, change => change('same_offer') } ) )->publish($studio);
    my ($elsewhere) = offered( 'same_offer' );

    my $e       = booking( $version, $occ[0] );
    my $targets = $e->change_targets($studio);
    is_deeply ids(@$targets), ids( @occ[ 1, 2 ] ), 'its offer\'s other occurrences, not its own nor another offer\'s';
    is_deeply [ map { $_->{version}->id } @$targets ], [ ($version->id) x 2 ], 'at its own version, which it keeps';
};

subtest 'offer_ids targets are the expected resources' => sub {
    my ( $s2, $b )  = offered('same_offer');
    my ( $s3, $c )  = offered('same_offer');
    my ( $s4, $d )  = offered('same_offer');
    my ( $past, $e ) = offered( 'same_offer', days => ['2026-01-05'] );
    my $b2 = Registry::DAO::Offer->find( $studio, { id => $b->offer_id } )
        ->draft( $studio, offer_terms( $s2->id, price_cents => 31000 ) )->publish($studio);
    my ( $held, $from ) = offered( { offer_ids => [ map { $_->offer_id } $b, $c, $e ] } );

    my $targets = booking( $from, $held )->change_targets($studio);
    is_deeply ids(@$targets), ids( $s2, $s3 ), 'the on-sale sessions the listed offers sell, not an unlisted offer\'s nor a past one';
    my %version = map { $_->{resource}->id => $_->{version}->id } @$targets;
    is $version{ $s2->id }, $b2->id, 'each at its offer\'s current version, not one it replaced';
    is $version{ $s3->id }, $c->id, 'and a one-version offer at that one';
};

subtest 'same_program targets are the expected resources' => sub {
    my ( $held, $from ) = offered('same_program');
    my $program = program_of($held);
    my ( $s2, $b ) = offered( 'same_offer', project_id => $program, days => ['2027-07-05'] );
    my ( $s3, $c ) = offered( 'same_offer', project_id => $program, days => ['2027-08-02'] );
    my ( $past )   = offered( 'same_offer', project_id => $program, days => ['2026-01-05'] );
    my ( $other )  = offered('same_offer');

    my $targets = booking( $from, $held )->change_targets($studio);
    is_deeply ids(@$targets), ids( $s2, $s3 ), 'the on-sale sessions of its program, not another program\'s, a past one nor its own';
    is_deeply [ sort map { $_->{version}->id } @$targets ], [ sort $b->id, $c->id ], 'each at the offer that sells it';
};

subtest 'a target uses the sibling version the holder qualifies for' => sub {
    my ( $held, $from ) = offered('same_program');
    my $program = program_of($held);
    my ( $target, $regular ) = offered( 'same_offer', project_id => $program, days => ['2027-07-05'], price_cents => 30000 );
    my $sibling = session_offer( $studio, $target, price_cents => 27000,
        conditions => [ { kind => 'family_holds_entitlement' } ] );

    my $parent = Test::Registry::Fixtures::create_user( $studio, { username => 'ct-parent-' . ++$made } )->id;
    my ( $kid, $brother ) = map { Registry::DAO::FamilyMember->create( $studio,
        { family_id => $parent, child_name => "Kid $_ $made", birth_date => '2018-05-01' } )->id } 1, 2;
    my $e = booking( $from, $held, holder_user_id => undef, holder_family_member_id => $kid, payer_user_id => $parent );

    my ($alone) = $e->change_targets($studio)->@*;
    is $alone->{version}->id, $regular->id, 'a child with no brother or sister in the program pays the regular price';

    Registry::DAO::Entitlement->create( $studio, { holder_family_member_id => $brother, payer_user_id => $parent,
        offer_version_id => $from->id, payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z' } );
    my ($together) = $e->change_targets($studio)->@*;
    is $together->{version}->id, $sibling->id, 'once a sibling holds a place, the sibling version is the target\'s';
};

subtest 'a cross-offer change transfers and moves pending rows' => sub {
    my $plans = [ instalment_plan( id => 'parts' ) ];
    # The same price as the booking's three parts of $100: a dearer one would be settled against the rows (change-instalment-difference.t).
    my ( $target, $to ) = offered( 'same_offer', payment_plans => $plans, price_cents => 30000 );
    my ( $session, $v ) = offered( { offer_ids => [ $to->offer_id ] }, payment_plans => $plans );
    my $e = booking( $v, $session, payment_plan_id => 'parts', payer_user_id => person(), terms_version => '2026-11-01' );
    my $paid = $studio->insert( 'payments', { user_id => $e->payer_user_id, amount_cents => 10000, currency => 'USD',
        status => 'completed', instalment_seq => 1, instalment_count => 3, entitlement_id => $e->id }, { returning => 'id' } )->hash->{id};
    my @pending = map { $studio->insert( 'payments', { user_id => $e->payer_user_id, amount_cents => 10000, currency => 'USD',
        status => 'pending', instalment_seq => $_, instalment_count => 3, entitlement_id => $e->id }, { returning => 'id' } )->hash->{id} } 2, 3;

    my $result = change_to( $e, $target );
    ok !$result->{errors}, 'the change completes' or diag explain $result->{errors};

    my $old = Registry::DAO::Entitlement->find( $studio, { id => $e->id } );
    my $new = Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $e->id } );
    ok $new, 'a new entitlement links back to the old one' or return;
    is $old->state, 'transferred', 'the old one ended transferred';
    is $old->ended_reason, $new->id, 'for the new one\'s id';
    ok !$old->is_in_effect($studio), 'it holds no seat';
    is $new->state, 'active', 'the new one is active';
    is_deeply $new->units( $studio, $target->id ), [1], 'and holds the seat in the target';
    is $new->offer_version_id, $to->id, 'under the target\'s version';
    is $new->payment_plan_id, 'parts', 'on the plan that pays as the old one did';
    is_deeply [ $new->holder_user_id, $new->payer_user_id, $new->terms_version ],
        [ $e->holder_user_id, $e->payer_user_id, '2026-11-01' ], 'for the same holder and payer, under the terms they agreed to';
    ok !defined $new->payment_id, 'with no payment of its own';
    my %owner = map { @$_ } $studio->query( 'SELECT id, entitlement_id FROM payments WHERE entitlement_id IS NOT NULL' )->arrays->each;
    is_deeply [ map { $owner{$_} } @pending ], [ ($new->id) x 2 ], 'its pending instalment rows follow the new one';
    is $owner{$paid}, $e->id, 'and the paid one stays on the old';
};

subtest 'a transfer within one offer on a schedule-kind plan ends the old first' => sub {
    # A plan the database keeps to one in effect per holder and offer would refuse a new entitlement granted beside the old.
    my $share = [ { id => 'share', kind => 'percentage_of_sales', fraction => 0.01 } ];
    my $s1 = make_session($studio);
    my $s2 = make_session( $studio, days => ['2027-07-05'] );
    my $offer = Registry::DAO::Offer->create( $studio, { name => 'One offer, two versions' } );
    my $v1 = $offer->draft( $studio, offer_terms( $s1->id, payment_plans => $share, policies => {
        refund => { kind => 'none' }, change => change( { offer_ids => [ $offer->id ] } ) } ) )->publish($studio);
    $offer->draft( $studio, offer_terms( $s2->id, payment_plans => $share ) )->publish($studio);
    my $e = booking( $v1, $s1, payment_plan_id => 'share' );

    my $result = change_to( $e, $s2 );
    ok !$result->{errors}, 'the change completes' or diag explain $result->{errors};
    my $new = Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $e->id } );
    ok $new, 'a new entitlement follows' or return;
    is Registry::DAO::Entitlement->find( $studio, { id => $e->id } )->state, 'transferred', 'the old one ended transferred';
    is $new->offer_version_id, $offer->current_version($studio)->id, 'the new one is under the offer\'s current version';
};

subtest 'a same-offer move keeps the id' => sub {
    my $from  = make_session($studio);
    my $other = make_session( $studio, days => ['2027-07-05'] );
    my $set   = Registry::DAO::Offer->create( $studio, { name => 'Pair of sessions' } )->draft( $studio, offer_terms( undef,
        resource_ids => [ $from->id, $other->id ],
        policies => { refund => { kind => 'none' }, change => change('same_offer'), expiry => { kind => 'end_of_occurrence' } } ) )
        ->publish($studio);
    my ( undef, $ends ) = $from->occurrence_window($studio);
    my $e = booking( $set, $from, ends_at => $ends );

    my $result = change_to( $e, $other );
    ok !$result->{errors}, 'the change completes' or diag explain $result->{errors};
    my $moved = Registry::DAO::Entitlement->find( $studio, { id => $e->id } );
    is $moved->state, 'active', 'the same entitlement is still active';
    is_deeply $moved->units( $studio, $other->id ), [1], 'now holding the other session';
    is_deeply $moved->units( $studio, $from->id ), [], 'and not the first';
    ok !Registry::DAO::Entitlement->find( $studio, { transferred_from_entitlement_id => $e->id } ), 'nothing was transferred';
    my ( undef, $new_end ) = $other->occurrence_window($studio);
    ok $studio->query( 'SELECT upper(in_effect) = ?::timestamptz FROM entitlements WHERE id = ?', $new_end, $e->id )->array->[0],
        'and it now ends with the session it moved to';
};

subtest 'a change on a session entitlement counts its window from the first day' => sub {
    my ( $session, $version ) = offered('same_offer');    # first day 2027-06-07 09:00 New York, 13:00Z
    my $e      = booking( $version, $session );
    my $choose = 'Registry::DAO::WorkflowSteps::ChooseChangeTarget';
    is $choose->refusal( $studio, $e, '2027-06-05T13:00:00Z' ), undef, 'at the cutoff, 48 hours before the first day, it may change';
    like $choose->refusal( $studio, $e, '2027-06-05T13:00:01Z' ), qr/Changes close 48 hours before/,
        'a second later it is refused, not a 500';
    like $choose->refusal( $studio, $e, '2027-06-08T00:00:00Z' ), qr/Changes close/, 'and its later days do not extend it';
};

subtest 'an instalment entitlement is not offered a one-time-only target' => sub {
    my $plans = [ instalment_plan( id => 'parts' ) ];
    my ( $one,  $b ) = offered('same_offer');
    my ( $same, $c ) = offered( 'same_offer', payment_plans => $plans );
    my ( $six,  $d ) = offered( 'same_offer', payment_plans => [ instalment_plan( id => 'parts', count => 6 ) ] );
    my ( $held, $from ) = offered( { offer_ids => [ map { $_->offer_id } $b, $c, $d ] }, payment_plans => $plans );
    my $e = booking( $from, $held, payment_plan_id => 'parts', payer_user_id => person() );
    is_deeply ids( $e->change_targets($studio)->@* ), ids($same),
        'only the target paid in the same instalments is offered, not a one-time or a six-part one';
};

subtest 'the resource held now is not a target' => sub {
    my ( $held, $version ) = offered('same_program');
    my ( $other, $o ) = offered( 'same_offer', project_id => program_of($held), days => ['2027-07-05'] );
    my $e = booking( $version, $held );
    ok !grep( { $_->{resource}->id eq $held->id } $e->change_targets($studio)->@* ), 'same_program does not list it';
    is_deeply ids( $e->change_targets($studio)->@* ), ids($other), 'only its program\'s other session';

    my $offer = Registry::DAO::Offer->create( $studio, { name => 'Lists itself' } );
    my $mine  = $offer->draft( $studio, offer_terms( $held->id, policies => { refund => { kind => 'none' },
        change => change( { offer_ids => [ $offer->id, $o->offer_id ] } ) } ) )->publish($studio);
    my $l = booking( $mine, $held );
    is_deeply ids( $l->change_targets($studio)->@* ), ids($other), 'nor does a list that names its own offer';

    my $parent = Test::Registry::Fixtures::create_user( $studio, { username => 'ct-hp-' . ++$made } )->id;
    my $kid = Registry::DAO::FamilyMember->create( $studio,
        { family_id => $parent, child_name => "Kid $made", birth_date => '2018-05-01' } )->id;
    my %child = ( holder_user_id => undef, holder_family_member_id => $kid, payer_user_id => $parent );
    my $x = booking( $version, $held, %child );
    booking( $o, $other, %child );
    ok !grep( { $_->{resource}->id eq $other->id } $x->change_targets($studio)->@* ),
        'nor a session the child already holds a place in';
};

done_testing;
