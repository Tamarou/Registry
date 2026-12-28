#!/usr/bin/env perl
# ABOUTME: What the address of a workflow shows to somebody who has been there before: an unfinished run goes on, a
# ABOUTME: finished one does not come back, and a workflow that begins with a list shows the list, where each choice counts.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Test::Registry::Fixtures;
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::PricingProbe qw( state_platform_terms );
use Test::Registry::SessionCheckout qw( started_charge post_succeeded drive );
use Test::Registry::Sessions qw( make_session session_offer held_cart );
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::Location;
use Registry::DAO::Offer;
use Registry::DAO::ProgramType;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::Terms;
use Registry::Utility::WorkflowProcessor;

my $tdb = Test::Registry::DB->new;
my $dao = $tdb->db;
my $db  = $dao->db;
$ENV{DB_URL} = $tdb->uri;
import_all_workflows($dao);

my $t = Test::Registry::Mojo->new('Registry');
$t->ua->max_redirects(5);
my $admin = $dao->create( User => { username => 'start_admin', name => 'Admin', email => 'start@test.local', user_type => 'admin' } );
join_tenant( $dao, $admin );
authenticate_as( $t, $admin );

# The runs of a workflow, and which step the page shown now is.
my sub runs ($workflow) { $db->query( 'SELECT id FROM workflow_runs WHERE workflow_id = ? ORDER BY created_at, id', $workflow->id )->arrays->map( sub { $_->[0] } )->to_array }
my sub step_shown () { my $bar = $t->tx->res->dom->at('workflow-progress'); return $bar && $bar->attr('data-current-step') }
my sub workflow ($slug) { my ($workflow) = Registry::DAO::Workflow->find( $db, { slug => $slug } ); return $workflow }

# Opens the workflow, and puts the run this made at the step with this index, as if the ones before were answered.
my sub stand_at ( $workflow, $index ) {
    $t->reset_session;
    $t->get_ok( '/' . $workflow->slug )->status_is(200);
    my ( $first, $id ) = ( step_shown(), runs($workflow)->[-1] );
    my $steps = $workflow->get_ordered_steps($db);
    $db->update( 'workflow_runs', { latest_step_id => $steps->[ $index - 1 ]{id} }, { id => $id } );
    return ( $first, $id );
}

subtest 'a finished run does not come back' => sub {
    for my $slug (qw( entitlement-change entitlement-decision entitlement-refund in-studio-booking in-studio-class-setup in-studio-schedule
        location-management makeup-booking platform-fee-refund-exception program-creation program-location-assignment
        program-type-management session-checkout session-setup )) {
        my $workflow = workflow($slug);
        my ( $first, $id ) = stand_at( $workflow, -1 );
        $t->get_ok("/$slug")->status_is(200);
        is step_shown(), $first, "$slug begins again";
        isnt runs($workflow)->[-1], $id, 'with another run';
    }
};

subtest 'an unfinished run goes on' => sub {
    for my $slug (qw( program-creation session-setup workflow-creation )) {
        my $workflow = workflow($slug);
        my $last     = $slug eq 'workflow-creation' ? -1 : -2;
        my ( undef, $id ) = stand_at( $workflow, $last );
        $t->get_ok("/$slug")->status_is(200);
        is step_shown(), $workflow->get_ordered_steps($db)->@* + $last + 1, "$slug stands where it was";
        is runs($workflow)->[-1], $id, 'and no run is begun';
    }
};

subtest 'what is paid and not finished goes on' => sub {
    for my $slug (qw( in-studio-booking session-checkout )) {
        my $workflow = workflow($slug);
        my @steps    = map { $_->{slug} } $workflow->get_ordered_steps($db)->@*;
        is_deeply [ @steps[ -3 .. -1 ] ], [qw( payment complete done )], "$slug: the steps from the payment on";
        my ( undef, $id ) = stand_at( $workflow, -2 );
        $t->get_ok("/$slug")->status_is(200);
        is step_shown(), @steps - 1, 'the step that finishes it is shown';
        is runs($workflow)->[-1], $id, 'of the run that was paid';
    }
};

subtest 'a last page that has answers defined is answered' => sub {
    my $workflow = workflow('program-creation');
    my $last     = $workflow->last_step($db);
    my $defined  = $db->insert( 'outcome_definitions', { name => 'Last words', schema => '{"fields":[]}' }, { returning => 'id' } )->hash->{id};
    $db->update( 'workflow_steps', { outcome_definition_id => $defined }, { id => $last->id } );
    my ( undef, $id ) = stand_at( $workflow, -1 );
    $t->get_ok('/program-creation')->status_is(200);
    is step_shown(), 5, 'so the run goes on with it';
    is runs($workflow)->[-1], $id;
    $db->update( 'workflow_steps', { outcome_definition_id => undef }, { id => $last->id } );
};

subtest 'a form that is sent again when all is answered leads to the last page' => sub {
    for my $slug (qw( program-creation session-setup in-studio-schedule makeup-booking )) {
        my $workflow = workflow($slug);
        my ( undef, $id ) = stand_at( $workflow, -1 );
        my $steps  = $workflow->get_ordered_steps($db);
        my $before = $db->select( 'workflow_runs', '*', { id => $id } )->hash;
        $t->post_ok( "/$slug/$id/$steps->[-2]{slug}" => form => { name => 'Again' } )->status_is(200)->content_unlike(qr/Sending it again/);
        is $t->tx->req->url->path, "/$slug/$id/$steps->[-1]{slug}", $slug;
        is_deeply $db->select( 'workflow_runs', '*', { id => $id } )->hash, $before, 'and changes nothing';
    }
};

subtest 'somebody who paid gets to what they booked' => sub {
    local $ENV{STRIPE_SECRET_KEY}             = 'sk_test_placeholder_start_page';
    local $ENV{STRIPE_CONNECT_WEBHOOK_SECRET} = 'whsec_start_page_connect';
    my $seller = Test::Registry::Fixtures::platform_seller($db);
    $db->query( 'UPDATE registry.tenants SET stripe_charges_enabled = TRUE, stripe_details_submitted = TRUE WHERE slug = ?', $seller );
    state_platform_terms( $db, $seller, { rate => '0.025' } );
    my $parent = Test::Registry::Fixtures::create_user( $db, { username => 'start_parent', name => 'Pat', email => 'pat@start.test' } );
    my $web    = Test::Registry::Mojo->new('Registry');
    $web->ua->max_redirects(5);
    authenticate_as( $web, $parent );

    my $child   = Registry::DAO::FamilyMember->create( $db, { family_id => $parent->id, child_name => 'Kiddo', birth_date => '2016-01-01' } );
    my $session = make_session($db);
    my ($cart, $pay) = held_cart( $dao, $parent->id, [ $child->id, $session->id, session_offer( $db, $session, price_cents => 30000 )->id, 'pay' ] );

    my $room = Registry::DAO::Location->create( $db, { name => 'Wheel Hut', time_zone => 'America/New_York', address_info => {} } );

    # A class next week, a seat of which is chosen, agreed to and held.
    my $class = Registry::DAO::Project->create( $db, { name => 'Throwing', seats_per_occurrence => 6, metadata => { location_id => $room->id } } );
    my $event = $db->query( q{INSERT INTO events (project_id, location_id, teacher_id, time, duration, capacity, status)
        VALUES (?, ?, ?, now() + interval '7 days', 90, 6, 'published') RETURNING id}, $class->id, $room->id, $admin->id )->array->[0];
    my $seat  = Registry::DAO::Resource->for_occurrence( $db, $event );
    my $offer = Registry::DAO::Offer->create( $db, { name => 'Wheel' } )->draft( $db, offer_terms( undef, class_project_id => $class->id, price_cents => 4500,
        policies => { refund => { kind => 'none' }, change => { kind => 'none' }, use => { kind => 'none' }, expiry => { kind => 'end_of_occurrence' } } ) )->publish($db);
    my $booking = Registry::WorkflowProcessor->new( dao => $dao )->new_run( workflow('in-studio-booking'),
        { user => { id => $parent->id, name => 'Pat' }, user_id => $parent->id, __tenant_slug => $seller } );
    my $step = sub ($slug) { workflow('in-studio-booking')->get_step( $db, { slug => $slug } ) };
    for ( [ occurrence => { occurrence_id => $seat->id } ],
        [ offer => { offer_version_id => $offer->id, count => 1, agree_to_terms => 1, terms_version_shown => Registry::Terms::VERSION } ],
        [ account => { action => 'continue_logged_in' } ], [ hold => {} ] ) {
        my $result = $booking->process( $db, $step->( $_->[0] ), $_->[1] );
        ok !$result->{errors}, "booking: $_->[0]" or diag explain $result;
    }
    $booking = Registry::DAO::WorkflowRun->find( $db, { id => $booking->id } );

    for ( [ 'session-checkout', $cart, $pay ], [ 'in-studio-booking', $booking, $step->('payment') ] ) {
        my ( $slug, $run, $payment_step ) = @$_;
        my $address = "/$slug/" . $run->id;
        my $payment = started_charge( $db, $run, $payment_step );
        post_succeeded( $web, $payment, 'acct_platform_test' )->status_is(200);
        drive( $web->app->minion );
        ok scalar( Registry::DAO::Entitlement->created_by_payment( $db, $payment->id ) ), "$slug: the webhook made the booking";
        my @steps = map { $_->{id} } workflow($slug)->get_ordered_steps($db)->@*;
        my @press = ( [ 'Check again' => 'complete' ], [ 'paying' => 'payment' ], [ 'paying a second time' => 'payment' ] );
        for my $press ( @press, undef, @press ) {

            # Then as the person's own return leaves it, which stops before the last page.
            if ( !$press ) { $db->update( 'workflow_runs', { latest_step_id => $steps[-2] }, { id => $run->id } ); next }
            $web->post_ok( "$address/$press->[1]" => form => {} )->status_is(200)->text_is( h1 => 'You are booked', "$slug: after $press->[0]" );
            is $web->tx->req->url->path, "$address/done", 'on the last page';
        }
        is scalar( my @made = Registry::DAO::Entitlement->created_by_payment( $db, $payment->id ) ), 1, 'which was booked once';
    }
};

# The workflows that begin with a list, and how each names, makes and finds what is in it.
my %LIST = (
    'location-management' => {
        step => 'location-details', heading => 'Edit Location',
        make => sub ($name) { Registry::DAO::Location->create( $db, { name => $name, time_zone => 'America/Chicago', address_info => {} } ) },
        ask  => sub ($record) { ( id => $record->id ) },
        all  => sub { [ sort map { $_->name } Registry::DAO::Location->list($db)->@* ] },
        more => { time_zone => 'America/Chicago' },
        last => sub { $t->post_ok( $t->tx->res->dom->at('form[action*="/select-contact"]')->attr('action') => form => { contact_mode => 'existing', contact_id => $admin->id } ) },
    },
    'program-type-management' => {
        step => 'type-details', heading => 'Edit Program Type',
        make => sub ($name) { Registry::DAO::ProgramType->create( $db, { name => $name, config => {} } ) },
        ask  => sub ($record) { ( slug => $record->slug ) },
        all  => sub { [ sort map { $_->name } Registry::DAO::ProgramType->list($db)->@* ] },
        more => {},
        last => sub { },
    },
);

for my $slug ( sort keys %LIST ) {
    my %is = $LIST{$slug}->%*;
    my $one = $is{make}->('Kiln Room');
    my $two = $is{make}->('Glaze Room');

    # The address a form of the page shown now is sent to, and the name it holds.
    my sub form_of ($step) { my $form = $t->tx->res->dom->at(qq{form[action*="/$step"]}); return $form ? $form->attr('action') : fail "no form of $step" }
    my sub name_shown () { my $field = $t->tx->res->dom->at('input[name="name"]'); return $field && $field->attr('value') // '' }
    my sub is_list ($what) { $t->status_is(200)->element_exists( 'form[action*="/list-or-create"]', $what )->content_like(qr/Kiln Room/) }
    my sub choose ( $list, $record ) { $t->post_ok( $list => form => { action => 'edit', $is{ask}->($record) } )->status_is(200) }
    my sub save ( $form, $name ) {
        $t->post_ok( $form => form => { name => $name, $is{more}->%* } )->status_is(200);
        $is{last}->();
        $t->status_is(200)->content_like( qr/has been saved/, 'saved' );
    }

    subtest "$slug: its address is the list" => sub {
        $t->reset_session;
        $t->get_ok("/$slug");
        is_list('at first');
        my $list = form_of('list-or-create');
        $t->post_ok( $list => form => { action => 'new' } )->status_is(200);
        my $form = form_of( $is{step} );
        $t->get_ok("/$slug");
        is_list('with a new one begun');
        my $runs = runs( workflow($slug) )->@*;
        $t->get_ok("/$slug");
        is scalar runs( workflow($slug) )->@*, $runs, 'looking at it again begins no run';

        save( $form, 'Wheel Room' );
        my $back = $t->tx->res->dom->at('#workflow-content a')->attr('href');
        my $now  = $is{all}->();
        $t->post_ok( $form => form => { name => 'Wheel Hall', $is{more}->%* } )->status_is(200)
          ->content_like( qr/This is already saved\. Sending it again changed nothing\./, 'its form sent again' )
          ->content_unlike( qr/has been saved/, 'is not said to be saved now' );
        is_deeply [ $t->tx->res->dom->find('#workflow-content a')->map( sub { ( $_->text, $_->attr('href') ) } )->each ],
            [ 'Open the list', "/$slug", 'See what was saved', $form =~ s/$is{step}/complete/r ], 'with the ways on';
        is_deeply $is{all}->(), $now, 'and changes nothing';
        $t->get_ok($back);
        is_list('by the link on the last page');
        $t->content_like( qr/Wheel Room/, 'with what was saved' );
    };

    subtest "$slug: the one that is chosen is shown and changed" => sub {
        my $all  = $is{all}->();
        my $begin = sub { $t->reset_session; $t->get_ok("/$slug"); return form_of('list-or-create') };

        # The page of the list is still there, by the bar of steps or the Back button.
        my $list = $begin->();
        $t->post_ok( $list => form => { action => 'new' } )->status_is(200);
        my $new = form_of( $is{step} );
        choose( $list, $one );
        $t->content_like( qr/$is{heading}/, 'after a new one was begun' );
        is name_shown(), 'Kiln Room', 'the form shows it';
        my $edit = form_of( $is{step} );

        # Another one is chosen while the first form is open in another window.
        choose( $list, $two );
        is name_shown(), 'Glaze Room', 'and so with the next choice';
        my $other = form_of( $is{step} );
        save( $edit, 'Kiln Hall' );
        is_deeply $is{all}->(), [ sort map { $_ eq 'Kiln Room' ? 'Kiln Hall' : $_ } @$all ], 'each form changes its own';

        choose( $list, $two );
        is name_shown(), 'Glaze Room', 'also from the list of a run that is finished';
        save( form_of( $is{step} ), 'Glaze Hall' );
        save( $other, 'Glaze Room' );
        save( $new, 'Slab Room' );
        is_deeply $is{all}->(), [ sort 'Slab Room', map { $_ eq 'Kiln Room' ? 'Kiln Hall' : $_ } @$all ], 'and only the new one is new';

        $list = $begin->();
        $t->post_ok( $list => form => { action => 'edit' , $is{ask}->($two) } )->status_is(200);
        $t->post_ok( $list => form => { action => 'new' } )->status_is(200);
        is name_shown(), '', 'a new one after an edit is empty';
    };

    subtest "$slug: a choice keeps what the run was called from" => sub {
        $t->reset_session;
        my $setup = $t->get_ok('/program-setup')->status_is(200) && runs( workflow('program-setup') )->[-1];
        $t->post_ok("/program-setup/$setup/callcc/$slug")->status_is(200);
        my $list = form_of('list-or-create');
        choose( $list, $two ) for 1, 2;
        is_deeply $db->query( 'SELECT DISTINCT continuation_id FROM workflow_runs WHERE id = ANY(?)', [ runs( workflow($slug) )->@[ -2, -1 ] ] )->arrays->to_array, [ [$setup] ];
    };
}

done_testing;
