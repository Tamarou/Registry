#!/usr/bin/env perl
# ABOUTME: Every processed step of a run leaves a row: who did it, whether a person or a job, and how it ended.
# ABOUTME: Over HTTP where a person acts. What was typed is in no row, and an error of the record never hides that of a step.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use Mojo::Promise;
use Mojo::URL;
use Object::Pad;
use Scalar::Util qw( refaddr weaken );
use Test::More;
use Test::Registry::Async qw(settle);
use Test::Registry::Audiences;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant own_run_right );
use Test::Registry::LateStep;
use Test::Registry::Metering qw(signups_at);
use Test::Registry::Mojo;
use Test::Registry::Offers qw(offer_terms);
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::Offer;
use Registry::DAO::OutcomeDefinition;
use Registry::DAO::Payment;
use Registry::DAO::Resource;
use Registry::DAO::ThemePage;
use Registry::DAO::ThemeSettings;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowRunStep;
use Registry::Middleware::RateLimit;
use Registry::Refusal;
use Registry::Theme;

# A step that ends as the test says: it dies of what $data->{with} holds, or rejects its promise with that, or gives that.
# Before it dies or refuses it writes, in a transaction of its own.
class Ends :isa(Registry::DAO::WorkflowStep) {
    method process ( $db, $data, $run = undef ) {
        return $data->{with} if $data->{how} eq 'gives';
        return Mojo::Promise->resolve->then( sub (@) { die $data->{with} } ) if $data->{how} eq 'rejects';
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        $run->update_data( $db, { written => 1 } );
        $db->query( $data->{sql} ) if $data->{sql};
        die $data->{with};
    }
}

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $STEPS = 'Registry::DAO::WorkflowRunStep';
my $JOB   = 'continue_workflow_run';
my %user;
for my $role (qw( admin staff parent )) {
    $user{$role} = Test::Registry::Fixtures::create_user( $dao, { username => "rec_$role", name => "Rec \u$role", email => "$role\@rec.test", user_type => $role } );
    join_tenant( $dao, $user{$role}, $role );
}
my $admin = $user{admin};

my sub client ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}

# The rows of a run, each [ step, outcome, who, job ]. The run may be given as an address that has it.
my sub outcomes ( $run, $in = $db ) {
    my $id = ref $run ? $run->id : ( $run =~ m{/([0-9a-f-]{36})/} )[0];
    return [ map { [ $_->step, $_->outcome, $_->person_id, $_->job ] } $STEPS->of_run( $in, $id )->@* ];
}
my sub last_of ( $run, $in = $db ) { return outcomes( $run, $in )->[-1] }
my sub find_run ($at) { return Registry::DAO::WorkflowRun->find( $db, { id => ref $at ? $at->id : ( $at =~ m{/([0-9a-f-]{36})/} )[0] } ) }
my sub all_rows ( $in = $db ) { return $in->query('SELECT count(*) FROM workflow_run_steps')->array->[0] }

# Sends a form to this address and gives the address that the answer leads to, or this one when the page is the answer.
my sub post ( $t, $url, $form = {} ) {
    $t->post_ok( $url => form => $form );
    return $t->tx->res->code == 302 ? $t->tx->res->headers->location : $url;
}

# Starts a workflow as its page does, and gives the address of the run's first page.
my sub start ( $t, $slug, $form = {} ) { return post( $t, "/$slug", $form ) }
my sub step_url ( $url, $step ) { return $url =~ s{[^/]+\z}{$step}r }

# A session-setup run of the admin at its sessions step, and one at its offer.
my $site = Test::Registry::Fixtures::create_location( $db, { name => 'Camp field', slug => 'camp-field' } );
my %WEEK = (
    action => 'add', name => 'Week 1', first_day => '2027-06-07', last_day => '2027-06-11', weekdays => [ 1 .. 5 ],
    start  => '09:00', minutes => 420, capacity => 12, waitlist => 'none', teacher_id => $user{staff}->id,
);
my $programs = 0;
my sub at_sessions ($t) {
    my $url = start( $t, 'session-setup' );
    return post( $t, step_url( $url, 'program' ), { program_mode => 'create', program_name => 'Camp ' . ++$programs, location_id => $site->id } );
}
my sub at_offer ($t) {
    my $url  = at_sessions($t);
    my $name = "Week of $programs";
    post( $t, $url, { %WEEK, name => $name } );
    my $week = Registry::DAO::Resource->find( $db, { name => $name } );
    return ( post( $t, $url, { action => 'continue' } ), { resource_ids => $week->id, offer_name => "$name price" } );
}

# A workflow of steps, each [ slug, id of its outcome definition ], and a run of it whose first step is done.
my $made = 0;
my sub workflow_of (@steps) {
    $made++;
    my $workflow = Registry::DAO::Workflow->create( $db, { name => "Made $made", slug => "made-$made", description => 'made', roles => ['admin'] } );
    own_run_right( $db, $workflow );
    $workflow->add_step( $db, { slug => $_->[0], class => 'Registry::DAO::WorkflowStep', ( $_->[1] ? ( outcome_definition_id => $_->[1] ) : () ) } ) for @steps;
    return $workflow;
}
my sub requiring ($field) {
    return Registry::DAO::OutcomeDefinition->create( $db, { name => "needs $field", schema => { fields => [ { id => $field, type => 'text', required => 1 } ] } } )->id;
}
my $DAO_WORKFLOW = workflow_of( ['one'], ['two'], ['three'] );
my sub run_at_one ( $data = {} ) {
    my $run = $DAO_WORKFLOW->new_run( $db, {} );
    $run->process( $db, $DAO_WORKFLOW->first_step($db), $data );
    return $run;
}

# The step two of that workflow, as an object of this test class.
my sub two_as ($class) {
    my $two = $DAO_WORKFLOW->get_step( $db, { slug => 'two' } );
    return $class->new( map { $_ => $two->$_ } qw( id slug workflow_id description class ) );
}
my $ENDS = two_as('Ends');

# What $code dies of, and what it warns of.
my sub death ($code) {
    my @warned;
    local $SIG{__WARN__} = sub ($said) { push @warned, $said };
    my $lived = eval { $code->(); 1 };
    return ( $lived ? undef : $@, @warned );
}

# Whatever is written to the record is refused from here on, until the block ends.
my sub broken ($code) {
    $db->query(q{CREATE FUNCTION no_record() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'the record is broken'; END $$});
    $db->query('CREATE TRIGGER no_record BEFORE INSERT ON workflow_run_steps FOR EACH ROW EXECUTE FUNCTION no_record()');
    my @result = $code->();
    $db->query('DROP FUNCTION no_record CASCADE');
    return @result;
}

subtest 'a start and each step are recorded with who did it' => sub {
    my $t = client($admin);
    is_deeply outcomes( start( $t, 'user-creation' ) ), [ [ landing => 'moved', $admin->id, undef ] ], 'a start is recorded, with who did it';

    my ( $url, $offer ) = at_offer($t);
    is_deeply outcomes($url), [
        [ program  => 'stayed', $admin->id, undef ],    # a start with nothing sent refuses nobody
        [ program  => 'moved',  $admin->id, undef ],
        [ sessions => 'stayed', $admin->id, undef ],
        [ sessions => 'moved',  $admin->id, undef ],
    ], 'each step, also one that stays';

    $url = post( $t, $url, $offer );
    $url = post( $t, $url, { price_cents => 30000, currency => 'USD', units_per_acceptance => 1, per_booking_cap => 1 } );
    $url = post( $t, $url, { sibling => 'none' } );
    $url = post( $t, $url, { one_time => 'offered' } );
    $url = post( $t, $url, { instalments => 'declined' } );
    like $url, qr{/refund-policy\z}, 'the step about missed instalments has nothing to ask';
    is_deeply [ outcomes($url)->@[ -2, -1 ] ],
        [ [ 'instalment-payment' => 'moved', $admin->id, undef ], [ 'missed-payment-policy' => 'moved', $admin->id, undef ] ], 'a step that is passed over is recorded too';

    is_deeply outcomes( start( client(), 'tenant-signup' ) ), [ [ landing => 'moved', undef, undef ] ], 'a visitor is nobody';

    my $details = post( $t, step_url( start( $t, 'location-management' ), 'list-or-create' ), { action => 'new' } );
    post( $t, $details, { name => 'Annexe', time_zone => 'America/New_York' } );
    my $run  = find_run($details);
    is_deeply last_of($run), [ 'location-details' => 'moved', $admin->id, undef ], 'a step that names the next one moved';
    $run->process( $db, $run->latest_step($db), {} );
    is_deeply last_of($run), [ 'location-details' => 'stayed', undef, undef ], 'one that answers "stay" stayed, also when the run stood on it already';

    $run = run_at_one();
    my $meanwhile = sub {
        my $other = find_run($run);
        $other->process( $db, $DAO_WORKFLOW->get_step( $db, { slug => $_ } ), {} ) for qw( two three );
    };
    settle( $run->process( $db, two_as('Test::Registry::LateStep'), { meanwhile => $meanwhile } ) );
    is_deeply [ map { "$_->[0] $_->[1]" } outcomes($run)->@* ], [ 'one moved', 'two moved', 'three moved', 'two stayed' ], 'one that ends after the run was moved on does not move it';
    settle( ( $run = run_at_one() )->process( $db, two_as('Test::Registry::LateStep'), {}, { person => $admin->id } ) );
    is_deeply last_of($run), [ two => 'moved', $admin->id, undef ], 'one that answers with a promise is recorded when that is kept';
};

# --- refusals ----------------------------------------------------------------

# A parent's request for a refund that waits for an admin.
my sub request_waiting () {
    my $class = $db->insert( 'projects', { name => 'Class ' . ++$made, slug => "rec-class-$made" }, { returning => 'id' } )->hash->{id};
    my $event = $db->insert( 'events', { project_id => $class, location_id => $site->id, teacher_id => $user{staff}->id,
        time => \"now() + interval '48 hours'", duration => 90, capacity => 4 }, { returning => 'id' } )->hash->{id};
    my $seats   = Registry::DAO::Resource->for_occurrence( $db, $event );
    my $policy  = { kind => 'full_until_cutoff', cutoff_hours => 24, approval => 'required' };
    my $version = Registry::DAO::Offer->create( $db, { name => "Wheel $made" } )->draft( $db, offer_terms( $seats->id, policies => { refund => $policy } ) )->publish($db);
    my $paid    = Registry::DAO::Payment->create( $db, { user_id => $user{parent}->id, amount_cents => 5000, status => 'completed', stripe_payment_intent_id => "pi_rec_$made",
        metadata => { tenant_slug => Test::Registry::Fixtures::platform_seller($db) } } );
    my ( undef, $ends ) = $seats->occurrence_window($db);
    my $booking = Registry::DAO::Entitlement->grant( $db, { holder_user_id => $user{parent}->id, offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => $ends, resource_id => $seats->id, units => 1, payment_id => $paid->id, payment_share_cents => 3000 } );
    my $t = client( $user{parent} );
    $t->get_ok( '/entitlement-refund?entitlement_id=' . $booking->id );
    my $url = post( $t, $t->tx->res->dom->at('#workflow-content form')->attr('action') );
    return Registry::DAO::EntitlementRequest->for_run( $db, find_run($url)->id );
}

subtest 'a refusal is recorded' => sub {
    my $t = client($admin);
    my ( $url, $offer ) = at_offer($t);

    is post( $t, $url, { offer_name => '' } ), $url, 'an offer without a session is refused on its page';
    is_deeply last_of($url), [ 'offer-basics' => 'refused', $admin->id, undef ], 'template_data.errors';
    $url = post( $t, $url, $offer );
    is post( $t, $url, { price_cents => 'much' } ), $url, 'a price that is none is refused';
    is_deeply last_of($url), [ 'offer-price' => 'refused', $admin->id, undef ], 'errors';

    my $workflow = workflow_of( ['ask'], [ needs => requiring('answer') ], ['end'] );
    $url = start( $t, $workflow->slug );
    post( $t, $url, {} );
    is_deeply last_of($url), [ needs => 'refused', $admin->id, undef ], '_validation_errors';

    # Every one of these is shown on the page itself.
    my $day = step_url( start( $t, 'in-studio-day-view' ), 'day' );
    $day = find_run($day)->next_step($db)->slug =~ s{\A}{ $day =~ s/[^\/]+\z//r }er;
    is post( $t, $day, { entitlement_id => 'x', occurrence_id => 'y', location_id => $site->id } ), $day, 'a mark on a class of another day';
    $t->content_like(qr/not on the day shown here/);
    is last_of($day)->[1], 'refused', 'is refused';
    is_deeply find_run($day)->data->{entitlement_id}, undef, 'and nothing of it is kept';

    my $decide = start( $t, 'entitlement-decision' );
    post( $t, $decide, { decision => 'approve' } );
    is last_of($decide)->[1], 'refused', 'a decision about no request';
    my $request = request_waiting();
    post( $t, $decide, { request_id => $request->id, decision => 'decline', note => '' } );
    is last_of($decide)->[1], 'refused', 'one that says no without a reason';
    my $second = client($admin);
    my $late   = start( $second, 'entitlement-decision' );
    post( $t, $decide, { request_id => $request->id, decision => 'decline', note => 'It is full' } );
    is last_of($decide)->[1], 'moved', 'one that is taken';
    post( $second, $late, { request_id => $request->id, decision => 'approve' } );
    $second->content_like(qr/already decided by/);
    is_deeply last_of($late), [ decide => 'refused', $admin->id, undef ], 'one that comes too late';
    is find_run($late)->data->{step_outcome}, undef, 'and the run does not keep the word';

    # Today is full.
    my $visitor = client();
    signups_at( $db, 'now', 10 );
    my $signup = start( $visitor, 'tenant-signup' );
    is_deeply last_of($signup), [ landing => 'stayed', undef, undef ], 'a signup that is only opened when today is full is not refused';
    is_deeply last_of( start( $visitor, 'tenant-signup', { waitlist_name => '' } ) ), [ landing => 'refused', undef, undef ], 'one that is sent without a name is';
    is_deeply last_of( start( $t, 'session-setup', { program_mode => 'create', program_name => '' } ) ), [ program => 'refused', $admin->id, undef ], 'as is any other start that sends an answer that will not do';
    post( $visitor, $signup, {} );
    is last_of($signup)->[1], 'refused', 'and an empty form after the start is refused';
    my %wait = ( waitlist_name => 'Ana', waitlist_email => 'no address', waitlist_tenant => 'Ana Clay' );
    post( $visitor, $signup, \%wait );
    is last_of($signup)->[1], 'refused', 'with no address';
    post( $visitor, $signup, { %wait, waitlist_email => 'ana@rec.test' } );
    is last_of($signup)->[1], 'stayed', 'one who waits has got what they asked for';
    post( $visitor, $signup, { %wait, waitlist_email => 'ana@rec.test' } );
    is last_of($signup)->[1], 'stayed', 'also when they ask twice';
    is find_run($signup)->data->{step_outcome}, undef, 'the run does not keep the word';

    subtest 'the page editor records what its page says' => sub {
        my $audiences = Test::Registry::Audiences->new( db => $db, slug => 'clayhouse' );
        my $in    = $dao->connect_schema('clayhouse')->db;
        my $t     = $audiences->client('tenant admin');
        my %HOST  = ( Host => $audiences->tenant_host );
        my $FRONT = 'tenant-storefront/program-listing';
        my $own   = "# Our own\n\n``` program-list\n```\n";
        $t->get_ok( Mojo::URL->new('/page-editor')->query( page => $FRONT ) => {%HOST} )->status_is(200);
        my $url = $t->tx->res->dom->at('form[data-page-form]')->attr('action');
        is last_of( $url, $in )->[1], 'stayed', 'opening it is no refusal';

        my $newest = sub { my $page = Registry::DAO::ThemePage->current( $in, $FRONT, Registry::Theme->newest ); return $page ? $page->id : '' };
        my %save   = ( do => 'save', page => $FRONT, source => $own, make_own => 1 );
        my @told;
        for my $case (
            [ 'without the box ticked' => refused => sub { +{ %save, make_own => '' } } ],
            [ 'with that and a mistake' => refused => sub { +{ %save, make_own => '', source => "# No list\n" } } ],
            [ 'with a mistake'         => refused => sub { +{ %save, source => "# No list\n" } } ],
            [ 'of no page'             => refused => sub { +{ %save, page => 'no/page' } } ],
            [ 'far too long'           => refused => sub { +{ %save, source => 'x' x 600_000 } } ],
            [ 'that is good'           => stayed  => sub { \%save } ],
            [ 'after somebody else'    => refused => sub { +{ %save, source => "$own\nMore\n" } } ],
            [ 'that changes nothing'   => stayed  => sub { +{ %save, opened => $newest->() } } ],
            [ 'that gets a hint'       => stayed  => sub { +{ %save, opened => $newest->(), source => "$own\n    in a box\n" } } ],
            [ 'of a version not there' => refused => sub { +{ do => 'put-back', page => $FRONT, revision => 'none' } } ],
            [ 'of a page not there'    => refused => sub { +{ do => 'put-back', page => 'no/page' } } ],
            [ 'back to the original'   => stayed  => sub { +{ do => 'start-again', page => $FRONT, opened => $newest->() } } ],
            [ 'to show the shipped'    => stayed  => sub { +{ do => 'use-shipped' } } ],
            [ 'that asks for nothing'  => stayed  => sub { +{} } ],
        ) {
            my ( $what, $outcome, $form ) = @$case;
            $t->post_ok( $url => {%HOST} => form => $form->() )->status_is(200);
            is last_of( $url, $in )->[1], $outcome, "a form $what: $outcome";
            my $is_alert = $t->tx->res->dom->at('[data-page-editor] .alert-error') ? 1 : 0;
            is $is_alert, $outcome eq 'refused' ? 1 : 0, 'which is what the page says';
            $t->element_exists( '[data-hints]', 'and the hint is there' ) if $what =~ /hint/;
            push @told, last_of( $url, $in )->[2];
        }
        is_deeply [ grep { $_ ne ( grep { $_->[0] eq 'tenant admin' } $audiences->audiences )[0][1]->id } @told ], [], 'each with the admin who sent it';

        my $rows = all_rows($in);
        $t->post_ok( '/page-editor/preview' => {%HOST} => form => { page => $FRONT, source => $own, as => 'visitor' } )->status_is(200);
        is all_rows($in), $rows, 'a preview is no step, and is not recorded';

        # More saves in a minute than the editor takes.
        local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
        local $Registry::Middleware::RateLimit::WINDOW_SECONDS = 600;    # no minute ends in the middle
        $t->post_ok( $url => {%HOST} => form => { %save, source => "# No list\n" } ) for 1 .. 20;
        for my $form ( \%save, { do => 'put-back', page => $FRONT, revision => $newest->() }, { do => 'start-again', page => $FRONT } ) {
            $t->post_ok( $url => {%HOST} => form => $form )->text_like( '[data-page-editor] .alert-error' => qr/too often within a minute/ );
            is last_of( $url, $in )->[1], 'refused', "a $form->{do} that must wait: refused";
        }
    };
};

# --- an earlier step ---------------------------------------------------------

subtest 'an earlier step answered again is recorded' => sub {
    my $t       = client($admin);
    my $list    = start( $t, 'location-management' );
    my $details = post( $t, step_url( $list, 'list-or-create' ), { action => 'new' } );
    my %HALL    = ( name => 'The hall', time_zone => 'America/New_York' );
    my $contact = post( $t, $details, \%HALL );
    like $contact, qr{/select-contact\z}, 'at the step that lets the details be answered again';

    is post( $t, $details, { %HALL, name => 'The big hall' } ), $contact, 'they are';
    is_deeply last_of($contact), [ 'location-details' => 'stayed', $admin->id, undef ], 'an earlier step answered again: the run stays where it is';
    is find_run($contact)->data->{location_pending}{name}, 'The big hall', 'with the new answer';
    is post( $t, $details, { %HALL, name => '' } ), $details, 'one that is refused is shown again';
    is_deeply last_of($contact), [ 'location-details' => 'refused', $admin->id, undef ], 'and recorded, though what it wrote is undone';

    my $twice = find_run($contact);
    my ( $result, $error, @said ) = broken( sub { my $r; my @d = death( sub { $r = $twice->revise( $db, $twice->next_step($db), 'location-details', { %HALL, name => '' } ) } ); return ( $r, @d ) } );
    is $error, undef, 'a refusal that cannot be recorded does not die';
    is_deeply $result->{errors}, ['Location name is required'], 'and says why';
    like "@said", qr/step location-details of workflow run \S+ as refused: .*the record is broken/s, 'which is logged';

    my $before = outcomes($contact);
    isnt find_run( post( $t, $list, { action => 'new' } ) )->id, find_run($contact)->id, 'another choice from the list begins a run of its own';
    is_deeply outcomes($contact), $before, 'and is not recorded in this one';

    # Two requests at once: this one read the run before the other moved it on.
    my $run = find_run($contact);
    my $at  = $run->next_step($db);
    $db->update( 'workflow_runs', { latest_step_id => $at->id }, { id => $run->id } );
    is $run->revise( $db, $at, 'location-details', { %HALL, name => 'Too late' }, { person => $admin->id } ), undef, 'nor once the run has moved on';
    is_deeply outcomes($contact), $before, 'which is not recorded either';

    # Signup, by somebody who has no account yet.
    $db->query(q{DELETE FROM registry.waitlist_entries});
    Registry::DAO::Resource->set_limit_units( $db, Registry::DAO::Resource->find( $db, { name => 'new studio signup' } )->id, 'tenant_signups', 1000 );
    my $visitor = client();
    my $profile = start( $visitor, 'tenant-signup' );
    my %PROFILE = ( name => 'First', subdomain => 'first', billing_email => 'first@rec.test' );
    my $users   = post( $visitor, $profile, \%PROFILE );
    my $review  = post( $visitor, $users, { admin_name => 'Ada', admin_email => 'ada@rec.test', admin_username => 'ada_rec', admin_user_type => 'admin' } );
    is post( $visitor, $profile, { %PROFILE, name => 'Second' } ), $review, 'the profile is edited from the review';
    is_deeply last_of($review), [ profile => 'stayed', undef, undef ], 'an earlier step answered again, by a visitor';
    $before = outcomes($review);
    is post( $visitor, step_url( $review, 'landing' ) ), $review, 'a step that cannot be answered again is not';
    is_deeply outcomes($review), $before, 'and not recorded';

    # One that dies.
    $run = find_run( post( $t, post( $t, step_url( start( $t, 'location-management' ), 'list-or-create' ), { action => 'new' } ), { %HALL, name => 'Shed' } ) );
    $at  = $run->next_step($db);
    ($error) = death( sub { $run->revise( $db, $at, 'location-details', { name => "nul \0 byte", time_zone => 'UTC' }, { person => $admin->id } ) } );
    ok $error, 'one that dies';
    is_deeply last_of($run), [ 'location-details' => 'failed', $admin->id, undef ], 'is recorded as failed';
    my $tx = $db->begin;
    is_deeply [ death( sub { $run->revise( $db, $at, 'location-details', { name => "nul \0 byte", time_zone => 'UTC' } ) } ) ], [$error], 'and in a transaction the error is the same';
    undef $tx;
    is_deeply last_of($run)->[2], $admin->id, 'but not recorded';
};

# --- jobs --------------------------------------------------------------------

subtest 'a job is recorded as itself' => sub {
    my $minion   = Test::Registry::Mojo->new('Registry')->app->minion;
    my $drive    = sub ($run) {
        my $id = $minion->enqueue( $JOB => [ { tenant => 'registry', run_id => $run->id } ] );
        $minion->perform_jobs( { id => $id } );
        return $minion->job($id)->info;
    };
    my $workflow = workflow_of( ['ask'], ['apply'], [ wait => requiring('decision') ], ['end'] );
    my $driven   = find_run( start( client( $user{admin} ), $workflow->slug ) );
    is $driven->data->{user_id}, $admin->id, 'the run is the admin\'s';
    is $drive->($driven)->{state}, 'finished', 'a job drives it';
    is_deeply outcomes($driven), [
        [ ask   => 'moved',   $admin->id, undef ],
        [ apply => 'moved',   undef,      $JOB ],
        [ wait  => 'refused', undef,      $JOB ],
    ], 'a job is itself, not whoever the run belongs to';

    my $dying = Registry::DAO::Workflow->create( $db, { name => 'Dying', slug => 'dying', description => 'dies' } );
    own_run_right( $db, $dying );
    $dying->add_step( $db, { slug => 'ask',  class => 'Registry::DAO::WorkflowStep' } );
    $dying->add_step( $db, { slug => 'make', class => 'Registry::DAO::WorkflowSteps::CreateWorkflow' } );
    my $run = $dying->new_run( $db, {} );
    $run->process( $db, $dying->first_step($db), {} );
    my $info = $drive->($run);
    is $info->{state}, 'failed', 'a step that dies fails the job';
    like $info->{result}, qr/Missing required field: name/, 'with its error';
    is_deeply last_of($run), [ make => 'failed', undef, $JOB ], 'and is recorded';
};

# --- errors ------------------------------------------------------------------

my sub is_same ( $error, $with ) { return ref $with ? ( refaddr($error) // 0 ) == refaddr($with) : $error eq $with }

subtest 'a step that dies leaves its error as it was' => sub {
    my $BY = { person => $admin->id };
    for my $how (qw( dies rejects )) {
        for my $with ( "the kiln is cold\n", Registry::Refusal->for_guard('user-creation') ) {
            my $what    = "$how, " . ( ref $with || 'a text' );
            my $run     = run_at_one();
            my $process = sub { settle( $run->process( $db, $ENDS, { how => $how, with => $with }, $BY ) ) };
            my ( $error, @warned ) = death($process);
            ok is_same( $error, $with ), "$what: the same error";
            is_deeply \@warned, [], "$what: and nothing else is said";
            is_deeply outcomes($run)->[1], [ two => 'failed', $admin->id, undef ], "$what: it is recorded";
            is find_run($run)->data->{written}, undef, "$what: though what the step wrote is undone";

            ( $error, @warned ) = broken( sub { death($process) } );
            ok is_same( $error, $with ), "$what: the same error when the record is broken";
            is scalar @warned, 1, "$what: which is said";
            like $warned[0], qr/step two of workflow run \S+ as failed: .*the record is broken/s, "$what: with the step and why";
            unlike $warned[0], qr/kiln/, "$what: and not what the step died of";
            is scalar outcomes($run)->@*, 2, "$what: and leaves no row";
        }
    }

    # What a step did is saved with its row or not at all.
    my $run = run_at_one();
    my ($error) = broken( sub { death( sub { $run->process( $db, $ENDS, { how => 'gives', with => { kept => 1 } } ) } ) } );
    like $error, qr/the record is broken/, 'a step that cannot be recorded dies';
    for my $as ( $run, find_run($run) ) {
        is $as->latest_step($db)->slug, 'one', 'the run is where it was';
        is $as->data->{kept}, undef, 'without the answer';
    }
    ($error) = death( sub { $run->process( $db, $ENDS, {}, {}, is_unanswerd => 1 ) } );
    like $error, qr/process has no option is_unanswerd/, 'nor is a slip in an option';

    # A refusal is told also when it cannot be recorded.
    for my $with ( { errors => ['5.00 is paid back'] }, { stay => 1, kept_too => 1, template_data => { errors => ['5.00 is paid back'] } } ) {
        my $answer;
        ( $error, my @said ) = broken( sub { death( sub { $answer = $run->process( $db, $ENDS, { how => 'gives', with => $with } ) } ) } );
        is $error, undef, 'a refusal that cannot be recorded does not die';
        is_deeply $answer->{errors} // $answer->{template_data}{errors}, ['5.00 is paid back'], 'and says why it refused';
        is scalar @said, 1, 'the record that is broken is logged';
        like $said[0], qr/step two of workflow run \S+ as refused: .*the record is broken/s, 'with the step';
    }
    is find_run($run)->data->{kept_too}, 1, 'what the step gave with it is saved';
    ($error) = broken( sub {
        my $tx = $db->begin;
        return death( sub { $run->process( $db, $ENDS, { how => 'gives', with => { errors => ['no'] } } ) } );
    } );
    like $error, qr/the record is broken/, 'in a transaction of the caller, which can save nothing more, it dies';

    # A promise that is never kept goes when nobody waits for it.
    my $pending = Mojo::Promise->new;
    $run->process( $db, $ENDS, { how => 'gives', with => $pending } );
    weaken $pending;
    is $pending, undef, 'a promise that never settles is freed';

    ($error) = death( sub { $run->process( $db, $ENDS, { how => 'gives', with => { kept => 1 } }, { persn => $admin->id } ) } );
    like $error, qr/by has no persn/, 'a slip in who did it is not passed over';
    is find_run($run)->latest_step($db)->slug, 'one', 'and does not move the run either';

    for my $said ( 'moved', 'failed', 'Refused', '', { not => 'a word' } ) {
        ($error) = death( sub { $run->process( $db, $ENDS, { how => 'gives', with => { stay => 1, step_outcome => $said } } ) } );
        like $error, qr/step two: step_outcome is refused or stayed/, 'a step cannot say another outcome: ' . ( ref $said || "'$said'" );
        is last_of($run)->[1], 'failed', 'that is a failure';
    }
    $run->process( $db, $ENDS, { how => 'gives', with => { stay => 1, step_outcome => 'refused', kept => 2 } } );
    is last_of($run)->[1], 'refused', 'one that it may say is taken';
    $run->process( $db, $ENDS, { how => 'gives', with => { errors => ['no'], step_outcome => 'stayed' } } );
    is last_of($run)->[1], 'stayed', 'before its errors';
    $run->process( $db, $ENDS, { how => 'gives', with => { stay => 1, template_data => { errors => [] } } } );
    is last_of($run)->[1], 'stayed', 'an empty list of errors refuses nothing';
    is_deeply find_run($run)->data, { kept => 2, kept_too => 1 }, 'and the word is not kept';
};

subtest 'inside a transaction that fails nothing is written' => sub {
    my $run    = run_at_one();
    my $before = all_rows();
    my $caller = sub (%step) {
        my $tx = $db->begin;
        $run->process( $db, $DAO_WORKFLOW->first_step($db), {} );
        $run->process( $db, $ENDS, \%step );
        $tx->commit;
    };
    is_deeply [ death( sub { $caller->( how => 'dies', with => "the kiln is cold\n" ) } ) ], ["the kiln is cold\n"], 'a caller who rolls back gets the first error, and no other';
    is all_rows(), $before, 'and no row';

    my ( $error, @warned ) = death( sub { $caller->( how => 'dies', with => "never\n", sql => 'SELECT 1/0' ) } );
    like $error, qr/division by zero/, 'the same when it is the database that refuses, and takes nothing more';
    is_deeply \@warned, [], 'without a word';
    is all_rows(), $before, 'and no row';

    $caller->( how => 'gives', with => {} );
    is all_rows(), $before + 2, 'one who commits has the rows';
};

# --- what is typed -----------------------------------------------------------

subtest 'a form cannot say how its step ended' => sub {
    my $t = client($admin);
    for my $name ( 'step_outcome', 'step_outcome[x]', 'step_outcome[0]' ) {
        my $url = start( $t, 'user-creation', { $name => 'refused' } );
        is_deeply last_of($url), [ landing => 'moved', $admin->id, undef ], "$name: at the start";
        post( $t, $url, { name => 'Bo', email => 'bo@rec.test', $name => 'refused' } );
        is_deeply last_of($url), [ info => 'moved', $admin->id, undef ], "$name: at a step that passes on what it gets";
        my $data = find_run($url)->data;
        is $data->{name}, 'Bo', "$name: the answer is in the run";
        is_deeply [ grep {/outcome/} keys %$data ], [], "$name: and the word is not";

        ( $url, my $offer ) = at_offer($t);
        post( $t, $url, { offer_name => '', $name => 'moved' } );
        is last_of($url)->[1], 'refused', "$name: nor does it make a refusal something else";
    }
    my $review = client();
    my $url    = start( $review, 'tenant-signup' );
    my $users  = post( $review, $url, { name => 'Third', subdomain => 'third', billing_email => 'third@rec.test' } );
    post( $review, $users, { admin_name => 'Ada', admin_email => 'ada3@rec.test', admin_username => 'ada_rec3', admin_user_type => 'admin' } );
    post( $review, $url, { name => 'Third again', step_outcome => 'refused' } );
    is_deeply last_of($url), [ profile => 'stayed', undef, undef ], 'nor when an earlier step is answered again';
    is find_run($url)->data->{step_outcome}, undef, 'and the run does not keep it';
};

subtest 'no answer is in the record' => sub {
    my $MARK = 'xyzzy';
    my $t    = client($admin);
    my %seen;
    my $note = sub ( $url, $step, $outcome ) {
        is_deeply last_of($url), [ $step, $outcome, $admin->id, undef ], "$step: $outcome";
        $seen{$outcome}++;
    };

    my $url = start( $t, 'user-creation', { name => $MARK } );
    post( $t, $url, { name => "$MARK name", email => "$MARK\@rec.test", "$MARK\[$MARK]" => $MARK } );
    $note->( $url, info => 'moved' );
    like to_text($url), qr/$MARK/, 'the run has it';

    my $details = post( $t, step_url( start( $t, 'location-management' ), 'list-or-create' ), { action => 'new' } );
    my %HALL    = ( name => "$MARK hall", time_zone => 'America/New_York' );
    my $contact = post( $t, $details, \%HALL );
    post( $t, $details, { %HALL, street_address => "$MARK street" } );
    $note->( $contact, 'location-details' => 'stayed' );
    post( $t, $details, { %HALL, capacity => $MARK } );
    $note->( $contact, 'location-details' => 'refused' );

    my $run = run_at_one( { name => $MARK } );
    my ($error) = death( sub { $run->process( $db, $ENDS, { how => 'dies', with => "$MARK is no name\n" }, { person => $admin->id } ) } );
    is $error, "$MARK is no name\n", 'a step dies of an answer';
    $note->( $run, two => 'failed' );

    is_deeply [ sort keys %seen ], [qw( failed moved refused stayed )], 'every outcome';
    is_deeply $db->query('SELECT s::text FROM workflow_run_steps s')->arrays->flatten->grep(qr/$MARK/i)->to_array, [], 'and no column of any row holds it';
};

# What a run holds, as text.
sub to_text ($url) {
    my ($id) = $url =~ m{/([0-9a-f-]{36})/};
    return $db->query( 'SELECT data::text FROM workflow_runs WHERE id = ?', $id )->array->[0];
}

done_testing;
