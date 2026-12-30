#!/usr/bin/env perl
# ABOUTME: A change an admin approved but whose place has since filled ends refused at done, with a link to start a new change.
# ABOUTME: Over HTTP, with the real workflows: the pay link in the approval email must never lead to a 500, and a late free change goes back to the choice.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Change qw( paid_for );
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Test::Registry::Offers qw( offer_terms );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::EntitlementRequest;
use Registry::DAO::Offer;
use Registry::DAO::Resource;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::PriceOps::Hold;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
Test::Registry::Fixtures::platform_seller($db);
my $minion = Test::Registry::Mojo->new('Registry')->app->minion;

my $made = 0;
sub member ( $role ) {
    my $n    = ++$made;
    my $user = Test::Registry::Fixtures::create_user( $dao, {
        username => "cap_${role}_$n", name => "CAP $role $n", email => "cap_${role}_$n\@pages.test", user_type => $role } );
    join_tenant( $dao, $user, $role );
    return $user;
}
sub client ($user) { my $t = Test::Registry::Mojo->new('Registry'); authenticate_as( $t, $user ); return $t }
sub form_of ($t) { $t->tx->res->dom->at('#workflow-content form') }

my $teacher = member('staff');
my $class = $db->insert( 'projects', { name => 'Class 1', slug => 'cap-class' }, { returning => 'id' } )->hash->{id};
my @places = map {
    my $room = $db->insert( 'locations', { time_zone => 'America/New_York', name => "Room $_", slug => "cap-room-$_" },
        { returning => 'id' } )->hash->{id};
    my $event = $db->insert( 'events', { project_id => $class, location_id => $room, teacher_id => $teacher->id,
        time => \"now() + interval '$_ hours'", duration => 90, status => 'published', capacity => 1 }, { returning => 'id' } )->hash->{id};
    Registry::DAO::Resource->for_occurrence( $db, $event );
} 72, 96;
my $version = Registry::DAO::Offer->create( $db, { name => 'Wheel class' } )->draft( $db, offer_terms( undef, class_project_id => $class,
    policies => { refund => { kind => 'none' }, expiry => { kind => 'end_of_occurrence' },
        change => { kind => 'window', window_hours => 48, fee_cents => 0, targets => 'same_offer', approval => 'required' } } ) )->publish($db);
my ( $from, $to ) = @places;

my $holder = member('parent');
my ( undef, $ends ) = $from->occurrence_window($db);
my $e = Registry::DAO::Entitlement->grant( $db, {
    holder_user_id => $holder->id, paid_for( $db, 'registry', $holder->id, $version->price_cents ),
    offer_version_id => $version->id, payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z',
    ends_at => $ends, resource_id => $from->id, units => 1 } );

# The holder asks for the move; it parks at await-approval with a pending request.
my $t = client($holder);
$t->get_ok( '/entitlement-change?entitlement_id=' . $e->id )->status_is(200);
for my $fields ( { target_occurrence_id => $to->id }, {} ) {
    $t->post_ok( form_of($t)->attr('action') => form => $fields )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->status_is(200);
}
my ($run_id) = $t->tx->req->url->path =~ m{/entitlement-change/([0-9a-f-]{36})/};
my $run = Registry::DAO::WorkflowRun->find( $db, { id => $run_id } );
is $run->next_step($db)->slug, 'await-approval', 'the run waits for the studio';

# An admin approves; the place fills before the driver gets to the run.
Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->decide( $db, 'approved', member('admin')->id );
my $other = Registry::DAO::Workflow->find( $db, { slug => 'entitlement-change' } )->new_run($db);
Registry::PriceOps::Hold->place( $db, { resource_id => $to->id, units => 1, workflow_run_id => $other->id,
    expires_at => \"clock_timestamp() + interval '1 hour'" } );
$minion->enqueue( continue_workflow_run => [ { tenant => 'registry', run_id => $run->id } ], { attempts => 1 } );
$minion->perform_jobs;
$run = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } );

subtest 'a place that filled while pending ends the run refused at done' => sub {
    ok $run->completed($db), 'the run ends';
    is $run->data->{change_refused}, 'That session has no room now; choose another', 'refused, with the reason';
    $t->get_ok("/entitlement-change/$run_id/done")->status_is(200)
        ->content_like( qr/no room now/, 'the done page says why' )
        ->content_like( qr{href="/entitlement-change\?entitlement_id=\Q@{[ $e->id ]}\E"}, 'and links to start a new change' );
};

subtest 'the pay link in the email does not break on a run that ended' => sub {
    $t->get_ok("/entitlement-change/$run_id/pay");
    isnt $t->tx->res->code, 500, 'viewing pay is not a 500';
    $t->post_ok( "/entitlement-change/$run_id/pay" => form => {} );
    isnt $t->tx->res->code, 500, 'posting pay is not a 500';
    is $db->query( q{SELECT count(*) FROM payments WHERE metadata->>'workflow_run_id' = ?}, $run_id )->array->[0], 0, 'and nothing was charged';
};

# A place in five days, of a class of its own, and the offer of it.
my sub place ( $name, $terms = {}, %policies ) {
    my $id   = $db->insert( 'projects', { name => $name, slug => 'cap-' . ++$made }, { returning => 'id' } )->hash->{id};
    my $room = $db->insert( 'locations', { time_zone => 'America/New_York', name => "Room of $name", slug => "cap-room-$made" }, { returning => 'id' } )->hash->{id};
    my $event = $db->insert( 'events', { project_id => $id, location_id => $room, teacher_id => $teacher->id, time => \"now() + interval '5 days'",
        duration => 90, status => 'published', capacity => 1 }, { returning => 'id' } )->hash->{id};
    my $sold = Registry::DAO::Offer->create( $db, { name => $name } )->draft( $db, offer_terms( undef, class_project_id => $id, %$terms,
        policies => { refund => { kind => 'none' }, expiry => { kind => 'end_of_occurrence' }, %policies } ) )->publish($db);
    return ( Registry::DAO::Resource->for_occurrence( $db, $event ), $sold );
}
# A booking of one place, and its holder's browser on the page that lists where it may move for free: to the @offers of others.
my sub begun ( $what, @offers ) {
    my ( $mine, $sold ) = place( "Mine $made", {}, change => { kind => 'window', window_hours => 48, fee_cents => 0, targets => { offer_ids => [ map { $_->offer_id } @offers ] } } );
    my $who  = member('parent');
    my $held = Registry::DAO::Entitlement->grant( $db, { holder_user_id => $who->id, paid_for( $db, 'registry', $who->id, $sold->price_cents ), offer_version_id => $sold->id,
        payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z', ends_at => ( $mine->occurrence_window($db) )[1], resource_id => $mine->id, units => 1 } );
    my $c = client($who);
    $c->get_ok( '/entitlement-change?entitlement_id=' . $held->id )->status_is( 200, "$what: a change is begun" );
    return ( $c, $held, $mine );
}
# Sends the page's form, or the one that $form finds, with $fields, and follows it to step $to.
my sub sent_ok ( $c, $fields, $to, $form = '#workflow-content form' ) {
    my $sent = $c->tx->res->dom->at($form) or return fail "there is $form";
    $c->post_ok( $sent->attr('action') => form => $fields )->status_is(302)->header_like( Location => qr{/$to\z}, "... on to $to" );
    $c->get_ok( $c->tx->res->headers->location )->status_is(200);
    return;
}

# A free change to another offer, of which the page "Move my booking" is open when its hold ends and it can no longer be made.
subtest 'a late free change goes back to the choice, in the same run' => sub {
    my %gone = (
        'its price is off sale' => [ sub ( $place, $sold ) { Registry::DAO::Offer->find( $db, { id => $sold->offer_id } )->take_off_sale($db) }, qr/The price of that place has changed: choose where to move this booking again/ ],
        'the place is full'     => [ sub ( $place, $sold ) { Registry::PriceOps::Hold->place( $db, { resource_id => $place->id, units => 1, workflow_run_id => $other->id, expires_at => \"clock_timestamp() + interval '1 hour'" } ) }, qr/That occurrence no longer has room/ ],
        'the place is off sale' => [ sub ( $place, $sold ) { $db->query( q{UPDATE events SET status = 'draft' WHERE id = ?}, $place->event_id ) }, qr/the place you chose is no longer on sale/ ],
    );
    for my $what ( sort keys %gone ) {
        my ( $spoil, $says ) = $gone{$what}->@*;
        my ( $first,  $first_sold )  = place("First $made");
        my ( $second, $second_sold ) = place("Second $made");
        my ( $c, $held, $mine ) = begun( $what, $first_sold, $second_sold );
        my sub send_ok ( $fields, $to ) { return sent_ok( $c, $fields, $to ) }
        send_ok( { target_occurrence_id => $first->id }, 'decide' );
        my ($id) = $c->tx->req->url->path =~ m{/entitlement-change/([0-9a-f-]{36})/};
        send_ok( {}, 'hold-target' );
        send_ok( {}, 'complete-change' );

        $db->query( q{UPDATE holds SET expires_at = clock_timestamp() - interval '1 second' WHERE workflow_run_id = ?}, $id );
        $spoil->( $first, $first_sold );
        my sub now_held ($e) { my $now = Registry::DAO::Entitlement->find( $db, { id => $e } ); return $now && $now->is_in_effect($db) ? [ $now->unit_resource_ids($db) ] : [] }

        send_ok( {}, 'choose-destination' );
        like $c->tx->req->url->path, qr/$id/, '... in the same run';
        $c->content_like( $says, '... it says why' )->element_exists( qq{input[value="@{[ $second->id ]}"]}, '... and lists the other place' )
            ->element_exists_not( qq{input[value="@{[ $first->id ]}"]}, '... and not that one' );
        is_deeply now_held( $held->id ), [ $mine->id ], '... and the booking is where it was';

        send_ok( { target_occurrence_id => $second->id }, 'decide' );
        my $decide = $c->tx->req->url->path->to_string;
        $c->get_ok("/entitlement-change/$id/choose-destination")->status_is(200)->content_unlike( $says, 'another is chosen, and the note is gone' );
        $c->get_ok($decide)->status_is(200);
        send_ok( {}, 'hold-target' );
        send_ok( {}, 'complete-change' );
        $c->post_ok( form_of($c)->attr('action') => form => {} )->status_is(302);
        my $new = Registry::DAO::Entitlement->find( $db, { transferred_from_entitlement_id => $held->id } );
        is_deeply $new && now_held( $new->id ), [ $second->id ], '... and the booking has moved there';
    }
};

subtest 'the pages before it lead back to the choice too' => sub {
    my $FORM = 'form:has([name=choose_again])';
    my sub leads_back_ok ( $c, $id, $first, $second ) {
        $c->text_like( "$FORM .form-actions [name=choose_again]", qr/\A\s*Choose another place\s*\z/, '... it has the way to another place' );
        sent_ok( $c, { choose_again => 1 }, 'choose-destination', $FORM );
        like $c->tx->req->url->path, qr/$id/, '... in the same run';
        $c->element_exists_not( '[role=alert]', '... and there is nothing to explain' )->element_exists( qq{input[value="@{[ $second->id ]}"]}, '... with the other place in the list' );
        is_deeply [ Registry::DAO::WorkflowRun->find( $db, { id => $id } )->data->@{qw( change_destination_id change_outcome change_hold )} ], [ (undef) x 3 ], '... and nothing left of the choice before';
        sent_ok( $c, { target_occurrence_id => $second->id }, 'decide' );
        sent_ok( $c, {}, 'hold-target' );
        sent_ok( $c, {}, 'complete-change' );
        return;
    }
    my sub id_of ($c) { return $c->tx->req->url->path =~ m{/entitlement-change/([0-9a-f-]{36})/} ? $1 : undef }

    # A dearer place is listed, and refused on the page of what it costs.
    my ( $dear,  $dear_sold )  = place( "Dear $made", { price_cents => 9900 } );
    my ( $other_place, $other_sold ) = place("Other $made");
    my ( $c, $held ) = begun( 'a price that the change may not have', $dear_sold, $other_sold );
    sent_ok( $c, { target_occurrence_id => $dear->id }, 'decide' );
    $c->content_like( qr/can move only to the same price/, 'the page of the cost refuses it' );
    leads_back_ok( $c, id_of($c), $dear, $other_place );

    # A place that fills while the page of the hold is open.
    my ( $first,  $first_sold )  = place("First $made");
    my ( $second, $second_sold ) = place("Second $made");
    ( $c, $held ) = begun( 'a place that fills before the hold', $first_sold, $second_sold );
    sent_ok( $c, { target_occurrence_id => $first->id }, 'decide' );
    sent_ok( $c, {}, 'hold-target' );
    Registry::PriceOps::Hold->place( $db, { resource_id => $first->id, units => 1, workflow_run_id => $other->id, expires_at => \"clock_timestamp() + interval '1 hour'" } );
    sent_ok( $c, {}, 'hold-target' );
    $c->content_like( qr/That session has no room now; choose another/, 'the page of the hold refuses it' );
    my $id = id_of($c);
    leads_back_ok( $c, $id, $first, $second );

    # Sent from an old page once the run has gone on: its hold stays.
    $c->post_ok( "/entitlement-change/$id/hold-target" => form => { choose_again => 1 } )->status_is(302)->header_like( Location => qr{/complete-change\z}, 'an old page sends one to where the run is' );
    is Registry::DAO::WorkflowRun->find( $db, { id => $id } )->data->{change_hold}{target_occurrence_id}, $second->id, '... with the place held';

    # Somebody else, who has the address of the run.
    ( $c, $held ) = begun( 'a run that a stranger knows', $first_sold, ( place("Fifth $made") )[1] );
    sent_ok( $c, { target_occurrence_id => $c->tx->res->dom->at('input[name=target_occurrence_id]')->attr('value') }, 'decide' );
    $id = id_of($c);
    my sub of_run () { return [ $db->query( 'SELECT latest_step_id::text, data::text FROM workflow_runs WHERE id = ?', $id )->array->@* ] }    # a copy, for the next query fills the same row
    for my $slug (qw( decide hold-target )) {
        sent_ok( $c, {}, 'hold-target' ) if $slug eq 'hold-target';
        my $before = of_run();
        for my $who ( [ 'another parent' => member('parent') ], [ 'a visitor' => undef ] ) {
            my ( $what, $user ) = @$who;
            my $s = $user ? client($user) : Test::Registry::Mojo->new('Registry');
            $s->get_ok('/');
            $s->post_ok( "/entitlement-change/$id/$slug" => form => { choose_again => 1 } );
            isnt $s->tx->res->code, 200, "$what gets no page from $slug";
            unlike $s->tx->res->headers->location // '', qr/choose-destination/, '... nor the choice';
            is_deeply of_run(), $before, '... and the run is as it was';
        }
        # A step asks for itself as well, as the ones around it do, whoever let the request in.
        my $theirs = Registry::DAO::WorkflowRun->find( $db, { id => $id } );
        $theirs->data->{user} = { id => member('parent')->id, role => 'parent' };
        is_deeply $theirs->process( $db, $theirs->next_step($db), { choose_again => 1 } )->{errors}, ['That booking is not yours to change'], "$slug itself refuses a stranger";
        is_deeply of_run(), $before, '... and changes nothing';
    }

    # The same when the run goes on while that is being answered: this one was read before.
    ( $c, $held ) = begun( 'two answers at once', ( place("Third $made") )[1], ( my ( $fourth, $fourth_sold ) = place("Fourth $made") )[1] );
    sent_ok( $c, { target_occurrence_id => $fourth->id }, 'decide' );
    sent_ok( $c, {}, 'hold-target' );
    $id = id_of($c);
    my $before = Registry::DAO::WorkflowRun->find( $db, { id => $id } );
    sent_ok( $c, {}, 'complete-change' );
    $before->process( $db, $before->next_step($db), { choose_again => 1 } );
    my $now = Registry::DAO::WorkflowRun->find( $db, { id => $id } );
    is_deeply [ $now->next_step($db)->slug, $now->data->{change_hold}{target_occurrence_id} ], [ 'complete-change', $fourth->id ], 'the run is where it went, with its hold';
};

my sub fill ($place) { Registry::PriceOps::Hold->place( $db, { resource_id => $place->id, units => 1, workflow_run_id => $other->id, expires_at => \"clock_timestamp() + interval '1 hour'" } ) }

subtest 'every place fills while the list is open' => sub {
    my ( $first,  $first_sold )  = place('Raku morning');
    my ( $second, $second_sold ) = place('Raku evening');
    my ( $c, $held ) = begun( 'two places', $first_sold, $second_sold );
    fill($first);
    sent_ok( $c, { target_occurrence_id => $first->id }, 'choose-destination' );
    $c->text_like( '[role=alert] li', qr/\A\Q@{[ $first->name ]}\E has no room now\. Choose another place\.\z/, 'it says which has no room' )
        ->element_exists_not( qq{input[value="@{[ $first->id ]}"]}, '... lists it no more' )->element_exists( qq{input[value="@{[ $second->id ]}"]}, '... and lists what there is' );
    fill($second);
    sent_ok( $c, { target_occurrence_id => $second->id }, 'choose-destination' );
    $c->text_like( '[role=alert] li', qr/\A\Q@{[ $second->name ]}\E has no room now\.\z/ )->element_exists_not( 'input[type=radio]', 'then there is none' )
        ->content_like( qr/There is no other place with room/, '... it says so' )->element_exists( '#workflow-content a.btn-primary[href]', '... and has a way out' );
    $c->get_ok( '/entitlement-change?entitlement_id=' . $held->id )->status_is(200)->element_exists_not( 'input[type=radio]', 'nor is any on the page when it is opened again' );
};

subtest 'a place that is chosen no more, and one that never was' => sub {
    my ( $first, $first_sold ) = place('Slab morning');
    my ( $c ) = begun( 'one place', $first_sold, ( place('Slab evening') )[1] );
    $db->query( q{UPDATE events SET status = 'draft' WHERE id = ?}, $first->event_id );
    sent_ok( $c, { target_occurrence_id => $first->id }, 'choose-destination' );
    $c->text_like( '[role=alert] li', qr/\Q@{[ $first->name ]}\E can no longer be chosen\. Choose another place\./, 'one that was unpublished is told so' );
    my ($strange) = place('Secret class');
    sent_ok( $c, { target_occurrence_id => $strange->id }, 'choose-destination' );
    $c->text_is( '[role=alert] li', 'Choose one of the listed occurrences' )->content_unlike( qr/\Q@{[ $strange->name ]}\E/, 'one it may not move to is not named' );
};

subtest 'the page of the hold says what is held' => sub {
    my $HELD = qr/The seats are held for you while you finish/;
    my $MAIN = '#workflow-content button.btn-primary';
    my ( $first, $first_sold ) = place("Coil $made");
    my ( $c ) = begun( 'a place to hold', $first_sold );
    sent_ok( $c, { target_occurrence_id => $first->id }, 'decide' );
    sent_ok( $c, {}, 'hold-target' );
    my $page = $c->tx->req->url->path->to_string;
    $c->content_like(qr/Nothing is held yet/)->content_unlike( $HELD, 'nothing is held before' )->text_is( $MAIN, 'Hold these seats' );
    my $hold = fill($first);
    sent_ok( $c, {}, 'hold-target' );
    $c->content_unlike( $HELD, 'nor when there is no room' )->content_like(qr/nothing is held for you/)->text_is( $MAIN, 'Choose another place', '... where another place is the main button' )
        ->element_count_is( $MAIN, 1 );
    $db->query( q{UPDATE holds SET state = 'released' WHERE id = ?}, $hold->id );
    $c->get_ok($page);
    sent_ok( $c, {}, 'complete-change' );
    $c->get_ok($page)->status_is(200)->content_like( $HELD, 'and it says so once they are' );
};

done_testing;
