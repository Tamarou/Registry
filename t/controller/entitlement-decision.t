#!/usr/bin/env perl
# ABOUTME: The entitlement-decision workflow over HTTP: an admin approves or declines a request, and the parked run goes on by itself.
# ABOUTME: Two admins deciding at once (two real connections, forked) give one decision, one notice and one queued job.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use POSIX ();
use Test::More;
use Mojo::IOLoop;
use Mojo::JSON qw( encode_json decode_json );
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Test::Registry::Mojo;
use Test::Registry::Offers qw( offer_terms );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::EntitlementRequest;
use Registry::DAO::Offer;
use Registry::DAO::Payment;
use Registry::DAO::Resource;
use Email::Sender::Simple;
use Registry::DAO::Notification;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::Service::Stripe;
use Mojo::Promise;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
my $SELLER = Test::Registry::Fixtures::platform_seller($db);

my $minion = Test::Registry::Mojo->new('Registry')->app->minion;
my $made   = 0;

sub member ( $role, $name = undef ) {
    my $n    = ++$made;
    my $user = Test::Registry::Fixtures::create_user( $dao, {
        username => "ed_${role}_$n", name => $name // "ED $role $n", email => "ed_${role}_$n\@decision.test",
        user_type => $role } );
    join_tenant( $dao, $user, $role );
    return $user;
}

sub client ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user ) if $user;
    return $t;
}

sub form_of ($t) { $t->tx->res->dom->at('#workflow-content form') }

my $teacher  = member('staff');
my $approval = { kind => 'full_until_cutoff', cutoff_hours => 24, approval => 'required' };

# $holder's seat in a class two days off, sold under a refund policy that
# needs an admin. The payment names no seller account, so a refund is
# recorded and nothing reaches Stripe.
sub booking ($holder) {
    my $class = $db->insert( 'projects', { name => 'Class ' . ++$made, slug => "ed-class-$made" },
        { returning => 'id' } )->hash->{id};
    my $room = $db->insert( 'locations', { time_zone => 'America/New_York', name => 'Room ' . ++$made, slug => "ed-room-$made" },
        { returning => 'id' } )->hash->{id};
    my $event = $db->insert( 'events', {
        project_id => $class, location_id => $room, teacher_id => $teacher->id,
        time => \"now() + interval '48 hours'", duration => 90, capacity => 4 }, { returning => 'id' } )->hash->{id};
    my $occurrence = Registry::DAO::Resource->for_occurrence( $db, $event );
    my $version = Registry::DAO::Offer->create( $db, { name => 'Wheel class ' . $made } )
        ->draft( $db, offer_terms( $occurrence->id, policies => { refund => $approval } ) )->publish($db);
    my $paid = Registry::DAO::Payment->create( $db, {
        user_id => $holder->id, amount_cents => 5000, status => 'completed',
        stripe_payment_intent_id => 'pi_ed_' . ++$made, metadata => { tenant_slug => $SELLER } } );
    my ( undef, $ends ) = $occurrence->occurrence_window($db);
    my $e = Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $holder->id, offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => $ends, resource_id => $occurrence->id, units => 1,
        payment_id => $paid->id, payment_share_cents => 3000 } );
    return ( $e, $paid );
}

# The holder asks for a refund over HTTP; the run parks at await-approval
# with a pending request. Returns the entitlement, payment, run and request.
sub parked () {
    my $holder = member('parent');
    my ( $e, $paid ) = booking($holder);
    my $t = client($holder);
    $t->get_ok( '/entitlement-refund?entitlement_id=' . $e->id )->status_is(200);
    $t->post_ok( form_of($t)->attr('action') => form => {} )->status_is(302);
    my ($run_id) = $t->tx->res->headers->location =~ m{/entitlement-refund/([0-9a-f-]{36})/};
    my $run = Registry::DAO::WorkflowRun->find( $db, { id => $run_id } );
    my $request = Registry::DAO::EntitlementRequest->for_run( $db, $run->id );
    return ( $e, $paid, $run, $request, $holder, $t );
}

# Opens the decision page for $request as $admin; returns the client.
sub decision_page ( $admin, $request ) {
    my $t = client($admin);
    $t->get_ok( '/entitlement-decision?request_id=' . $request->id )->status_is(200);
    return $t;
}

# Runs the queued jobs with Stripe's answers swapped in place: the charge is whole and every refund succeeds.
sub driven () {
    no warnings 'redefine';
    local *Registry::Service::Stripe::retrieve_payment_intent_async = sub ( $self, $intent, $params = {} ) {
        Mojo::Promise->resolve( { id => $intent, object => 'payment_intent', amount => 9000, latest_charge => {
            id => "ch_$intent", object => 'charge', payment_intent => $intent, amount => 9000, amount_refunded => 0 } } );
    };
    local *Registry::Service::Stripe::create_refund_async = sub ( $self, $params ) {
        Mojo::Promise->resolve( { id => 're_ed_' . ++$made, object => 'refund', amount => $params->{amount}, currency => 'usd',
            payment_intent => $params->{payment_intent}, status => 'succeeded', reason => $params->{reason} } );
    };
    $minion->perform_jobs;
}

sub refund_requested ( $paid, $e ) {
    ( Registry::DAO::Payment->find( $db, { id => $paid->id } )->metadata->{entitlement_refund_requests} // {} )->{ $e->id };
}

sub notices_to ( $user, $like ) {
    $db->query( q{SELECT count(*) FROM notifications WHERE user_id = ? AND subject LIKE ?}, $user->id, $like )->array->[0];
}

sub queued_drives () { $minion->jobs( { tasks => ['continue_workflow_run'] } )->total }

my $admin = member( 'admin', 'Ada Admin' );

subtest 'an approval continues the parked run to done' => sub {
    my ( $e, $paid, $run, $request ) = parked();
    is $request->state, 'pending', 'the refund waits for an admin';
    ok !$run->completed($db), 'and its run is parked';

    my $t = decision_page( $admin, $request );
    $t->content_like( qr/Wheel class/, 'the offer is shown' )->content_like( qr/\$30\.00/, 'with the amount the refund would return' );
    my $before = queued_drives();
    $t->post_ok( form_of($t)->attr('action') => form => { request_id => $request->id, decision => 'approve', note => 'Fine' } )
        ->status_is(302);
    is Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->state, 'approved', 'the request is approved';
    is queued_drives(), $before + 1, 'the parked run is queued to continue';
    ok !$run->completed($db), 'it does not move until the job runs';
    is refund_requested( $paid, $e ), undef, 'and nothing is refunded yet';

    driven();
    my $job = $minion->jobs( { tasks => ['continue_workflow_run'] } )->next;
    ok Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->completed($db), 'running the job takes the parked run to done'
        or diag explain $job;
    is_deeply refund_requested( $paid, $e ), { amount_cents => 3000, idempotency_key => 'refund:entitlement:' . $e->id . ':' . $paid->id . ':0:0' },
        'with the refund requested';
};

subtest 'the payer is notified once' => sub {
    my ( $e, $paid, $run, $request, $holder ) = parked();
    my $other = member( 'admin', 'Dee Admin' );
    my $t      = decision_page( $admin, $request );
    my $second = decision_page( $other, $request );    # a second admin's own run, page open before the first decides
    $t->post_ok( form_of($t)->attr('action') => form => { request_id => $request->id, decision => 'approve', note => '' } )
        ->status_is( 302, 'the first decision is taken' );
    is notices_to( $holder, 'Your request for % was approved' ), 1, 'the payer is told it was approved';
    $second->post_ok( form_of($second)->attr('action') => form => { request_id => $request->id, decision => 'approve', note => '' } )
        ->status_is( 200, 'the second is answered, not an error' )->content_like( qr/already decided by Ada Admin/ );
    is notices_to( $holder, 'Your request for %' ), 1, 'and tells nobody again';
    is $db->query( q{SELECT count(*) FROM notifications WHERE user_id = ? AND metadata->>'entitlement_request_id' = ?},
        $admin->id, $request->id )->array->[0], 1, 'the admins are told once too';
};

subtest 'a decline is told with its note and refunds nothing' => sub {
    my ( $e, $paid, $run, $request, $holder ) = parked();
    my $t = decision_page( $admin, $request );
    $t->post_ok( form_of($t)->attr('action') => form => { request_id => $request->id, decision => 'decline', note => '' } )
        ->status_is( 200, 'a decline without a note stays on the page' )->content_like( qr/Say why you decline/, 'and asks why' );
    is Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->state, 'pending', 'it stays pending';
    $t->post_ok( form_of($t)->attr('action') => form => { request_id => $request->id, decision => 'decline', note => 'Class is full' } )
        ->status_is(302);
    is notices_to( $holder, 'Your request for % was declined: Class is full' ), 1, 'the payer reads the note';
    driven();
    ok Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->completed($db), 'the parked run still goes to done';
    is refund_requested( $paid, $e ), undef, 'with nothing refunded';
};

subtest 'a link cannot decide a request' => sub {
    my ( $e, $paid, $run, $request, $holder ) = parked();
    my $before = queued_drives();
    # A parent can send an admin a link; opening it must only show the request.
    my $t = client($admin);
    $t->get_ok( '/entitlement-decision?request_id=' . $request->id . '&decision=approve&note=ok' )->status_is(200);
    is Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->state, 'pending', 'a GET with decision=approve decides nothing';
    is queued_drives(), $before, 'queues nothing';
    is notices_to( $holder, 'Your request for %' ), 0, 'and tells nobody';
    ok form_of($t), 'it shows the request and its form';
};

subtest 'one run opened on two requests never swaps them' => sub {
    my ( $e1, $p1, $r1, $a ) = parked();
    my ( $e2, $p2, $r2, $b ) = parked();
    my $t = client($admin);
    $t->get_ok( '/entitlement-decision?request_id=' . $a->id );
    $t->get_ok( '/entitlement-decision?request_id=' . $b->id );
    is form_of($t)->at('input[name=request_id]')->attr('value'), $b->id, 'the form is for the request shown last';
    $t->post_ok( form_of($t)->attr('action') => form => { request_id => $b->id, decision => 'decline', note => '' } )
        ->status_is(200)->content_like( qr/Say why you decline/ );
    is form_of($t)->at('input[name=request_id]')->attr('value'), $b->id, 'a refused post shows the same request again, not the other';
    $t->get_ok('/entitlement-decision');
    ok !form_of($t), 'a plain visit afterwards shows the queue, not a request left over from the run';
    $t->content_like( qr/Requests waiting for you/ );
    is Registry::DAO::EntitlementRequest->find( $db, { id => $a->id } )->state, 'pending', 'the other request is untouched';
};

subtest 'an admin told it was decided can go back to the queue' => sub {
    my ( $e, $paid, $run, $request ) = parked();
    my $second = member( 'admin', 'Cy Admin' );
    my $t = decision_page( $second, $request );
    my $action = form_of($t)->attr('action');
    $request->decide( $db, 'approved', $admin->id, undef );    # Ada decides while Cy's page is open
    $t->post_ok( $action => form => { request_id => $request->id, decision => 'approve', note => '' } )
        ->status_is(200)->content_like( qr/already decided by Ada Admin/ );
    $t->get_ok('/entitlement-decision')->content_like( qr/Requests waiting for you/, 'the queue is still there to go back to' );
    ok !form_of($t), 'and shows no request';
};

subtest 'a decision whose notice fails is not taken, so no run is stranded' => sub {
    my ( $e, $paid, $run, $request, $holder ) = parked();
    my $t = decision_page( $admin, $request );
    my $action = form_of($t)->attr('action');
    # A real failure in the notice: the database refuses the payer's row.
    $db->query( q{CREATE FUNCTION ed_refuse() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'no notices today'; END $$} );
    $db->query( q{CREATE TRIGGER ed_refuse BEFORE INSERT ON notifications FOR EACH ROW
                  WHEN (NEW.subject LIKE 'Your request for%') EXECUTE FUNCTION ed_refuse()} );
    my $before = queued_drives();
    $t->post_ok( $action => form => { request_id => $request->id, decision => 'approve', note => '' } );
    isnt $t->tx->res->code, 302, 'the decision is not reported as taken';
    is Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->state, 'pending', 'the request is still pending, not approved with nobody told';
    is queued_drives(), $before, 'and nothing was queued';
    $db->query('DROP TRIGGER ed_refuse ON notifications');
    $db->query('DROP FUNCTION ed_refuse()');

    my $retry = decision_page( $admin, $request );
    $retry->post_ok( form_of($retry)->attr('action') => form => { request_id => $request->id, decision => 'approve', note => '' } )->status_is(302);
    is queued_drives(), $before + 1, 'once the notice can be written, the decision is taken and the run queued';
    is notices_to( $holder, 'Your request for %' ), 1, 'with one notice';
};

subtest 'the note reaches the family, in the email body and not across lines of its subject' => sub {
    my ( $e, $paid, $run, $request, $holder ) = parked();
    my $t = decision_page( $admin, $request );
    $t->post_ok( form_of($t)->attr('action') => form => {
        request_id => $request->id, decision => 'decline', note => "Class is full.\r\nBcc: x\@evil.test\n  Try the next term" } )->status_is(302);
    my $notice = Registry::DAO::Notification->find( $db, { user_id => $holder->id } );
    unlike $notice->subject, qr/[\r\n]/, 'the subject has no line breaks';
    like $notice->subject, qr/declined: Class is full\. Bcc: x\@evil\.test Try the next term\z/, 'the note is in it, on one line';
    Email::Sender::Simple->default_transport->clear_deliveries;
    $notice->send_email($db);
    my ($sent) = Email::Sender::Simple->default_transport->deliveries;
    ok $sent, 'the notice was delivered';
    like $sent->{email}->get_body, qr/Try the next term/, 'the note is in the body the family reads';
    unlike $sent->{email}->get_body, qr/No content available/, 'not the empty fallback';
};

subtest 'a resume that cannot be queued is put before the admins, as a decision' => sub {
    my ( $e, $paid, $run, $request ) = parked();
    my $t = decision_page( $admin, $request );
    # A real failure: the database refuses the job row.
    my ($queue_schema) = $db->query( q{SELECT schemaname FROM pg_tables WHERE tablename = 'minion_jobs'} )->array->[0];
    $db->query( qq{CREATE FUNCTION $queue_schema.ed_queue_down() RETURNS trigger LANGUAGE plpgsql AS \$\$ BEGIN RAISE EXCEPTION 'queue is down'; END \$\$} );
    $db->query( qq{CREATE TRIGGER ed_queue_down BEFORE INSERT ON $queue_schema.minion_jobs FOR EACH ROW
                   WHEN (NEW.task = 'continue_workflow_run') EXECUTE FUNCTION $queue_schema.ed_queue_down()} );
    $t->post_ok( form_of($t)->attr('action') => form => { request_id => $request->id, decision => 'approve', note => '' } )->status_is(302);
    $db->query("DROP TRIGGER ed_queue_down ON $queue_schema.minion_jobs");
    $db->query("DROP FUNCTION $queue_schema.ed_queue_down()");
    is Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->state, 'approved', 'the decision stands';
    my ($told) = $db->query( q{SELECT subject, message FROM notifications WHERE user_id = ? AND metadata->>'workflow_run_id' = ?},
        $admin->id, $run->id )->hashes->each;
    is $told->{subject}, 'A decision was not carried on: finish it by hand', 'the admins are told, as a decision and not a checkout';
    like $told->{message}, qr/waiting on an admin's decision/, 'in words that fit';
};

subtest 'staff get 403 from entitlement-decision' => sub {
    my ( $e, $paid, $run, $request ) = parked();
    client( member('staff') )->get_ok( '/entitlement-decision?request_id=' . $request->id )->status_is(403);
    client( member('parent') )->get_ok('/entitlement-decision')->status_is(403);
    is Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->state, 'pending', 'nothing was decided';
};

subtest 'a request whose booking ended has nothing to decide' => sub {
    my ( $e, $paid, $run, $request, $holder ) = parked();
    my $open = decision_page( $admin, $request );    # the form was on screen when the booking ended
    $e->end( $db, 'refunded', 're_ed_ended' );
    my $before = queued_drives();
    decision_page( $admin, $request )->content_like( qr/This booking has ended; nothing to decide/, 'the page says so' )
        ->element_exists_not( '#workflow-content form', 'and offers no decision' );
    $open->post_ok( form_of($open)->attr('action') => form => { request_id => $request->id, decision => 'approve', note => '' } )
        ->status_is(200)->content_like( qr/This booking has ended; nothing to decide/, 'posting stays with the sentence' );
    is Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->state, 'moot', 'the request is moot, not decided';
    is Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->decided_by, undef, 'by nobody';
    is queued_drives(), $before + 1, 'the run waiting on it is queued to find out';
    is notices_to( $holder, 'Your request for %' ), 0, 'and nobody is told it was approved';
    driven();
    my $done = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } );
    ok $done->completed($db), 'the run goes to its end';
    like $done->data->{refund_refused}, qr/ended before the tenant decided/, 'refused, in words';
    is refund_requested( $paid, $e ), undef, 'with nothing refunded';
};

subtest 'a booking that ends while its request waits leaves the queue, and the family finds out' => sub {
    my ( $e, $paid, $run, $request, $holder ) = parked();
    $e->end( $db, 'refunded', 're_ed_ended2' );
    my $t = client($admin);
    my $before = queued_drives();
    $t->get_ok('/entitlement-decision')->status_is(200);
    ok !$t->tx->res->dom->at( 'a[href*="request_id=' . $request->id . '"]' ), 'it is not in the queue';
    is Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->state, 'moot', 'it is moot';
    is queued_drives(), $before + 1, 'and the family\'s parked run is queued without anyone clicking Check again';
    $t->get_ok('/entitlement-decision');
    is queued_drives(), $before + 1, 'opening the queue again queues nothing more';

    my $family = client($holder);
    $family->get_ok( '/entitlement-refund/' . $run->id . '/await-approval' )->status_is(200);
    $family->post_ok( form_of($family)->attr('action') => form => {} )->status_is(302);
    $family->get_ok( $family->tx->res->headers->location )->content_like( qr/ended before the tenant decided/, 'checking again tells them' );
    driven();
    like Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data->{refund_refused}, qr/ended before the tenant decided/,
        'and the queued job ends the run, refused';
    is refund_requested( $paid, $e ), undef, 'and nothing is refunded';
};

# The queue marks such a request moot, which it does once: a run that is not queued then waits for ever.
subtest 'the queue drives the runs it finds waiting for nothing, however it is shown' => sub {
    my sub ended () {
        my ( $e, $paid, $run, $request ) = parked();
        $e->end( $db, 'refunded', 're_ed_queue_' . ++$made );
        return ( $run, $request );
    }
    my sub is_driven ( $run, $what ) {
        is Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->state, 'moot', "$what: its request is moot";
        is scalar( grep { $_->{args}[0]{run_id} eq $run->id } $minion->backend->list_jobs( 0, 1000, { tasks => ['continue_workflow_run'] } )->{jobs}->@* ),
            1, "$what: and its run is queued once";
    }

    my ( undef, undef, undef, $request ) = parked();
    my $t      = decision_page( $admin, $request );
    my $decide = form_of($t)->attr('action');
    my ($run)  = ended();
    $t->post_ok( $decide => form => {} )->status_is(200)->content_like(qr/Choose a request to decide/);
    is_driven( $run, 'after a step that stays' );

    # A run that has yet to begin, whose first step leads to the queue.
    my $new = Registry::DAO::Workflow->find( $db, { slug => 'entitlement-decision' } )->new_run( $db, { started_by => 'staff' } );
    $new->update_data( $db, { user_id => $admin->id } );
    ($run) = ended();
    $t->post_ok( "/entitlement-decision/@{[ $new->id ]}/open" => { 'HX-Request' => 'true' } => form => {} )
        ->status_is(200)->content_like(qr/Requests waiting for you/);
    is_driven( $run, 'after the next step over HTMX' );
};

subtest 'a request whose run has finished is moot and frees the booking' => sub {
    my ( $e, $paid, $run, $request ) = parked();
    my $t = decision_page( $admin, $request );    # the form was on screen when the run finished
    $db->query( q{UPDATE workflow_runs SET data = data - 'refund_entitlement_id' WHERE id = ?}, $run->id );
    $t->post_ok( form_of($t)->attr('action') => form => { request_id => $request->id, decision => 'approve', note => '' } )
        ->status_is(200)->content_like( qr/no longer waiting on anything; nothing to decide/ );
    is Registry::DAO::EntitlementRequest->for_run( $db, $run->id )->state, 'moot', 'the request is moot';
    my $again = Registry::DAO::Workflow->find( $db, { slug => 'entitlement-refund' } )->new_run($db);
    ok eval { Registry::DAO::EntitlementRequest->open( $db, { entitlement_id => $e->id, kind => 'refund',
            workflow_run_id => $again->id, outcome => {}, requested_by => $admin->id } ); 1 },
        'the booking can have a new request' or diag $@;
};

subtest 'the queue lists pending requests, escaped, and decided ones drop off' => sub {
    my ( $e, $paid, $run, $request ) = parked();
    my $t = client($admin);
    $t->get_ok('/entitlement-decision')->status_is(200);
    ok $t->tx->res->dom->at( 'a[href*="request_id=' . $request->id . '"]' ), 'the pending request is linked';
    $db->update( 'offers', { name => '<b>Bold wheel</b>' }, { id => $db->select( 'entitlements', 'offer_id', { id => $e->id } )->hash->{offer_id} } );
    $t->get_ok('/entitlement-decision')->content_like( qr/&lt;b&gt;Bold wheel/, "the offer's name is shown escaped" )
        ->content_unlike( qr/<b>Bold wheel/, 'and never as markup' );
    $request->decide( $db, 'declined', $admin->id, 'no' );
    $t->get_ok('/entitlement-decision');
    ok !$t->tx->res->dom->at( 'a[href*="request_id=' . $request->id . '"]' ), 'a decided request is gone from the queue';
};

# Two admins post a decision for one request while a third connection holds
# its row, so both are waiting inside decide when it is let go.
sub race ( $request, @admins ) {
    my @readers;
    my @pids;
    for my $admin (@admins) {
        pipe( my $reads, my $writes ) or die "pipe: $!";
        my $pid = fork() // die "fork: $!";
        unless ($pid) {
            forget_inherited_handles();
            Mojo::IOLoop->reset;    # the parent's loop and sockets are not this process's
            close $reads;
            my $tb = Test::More->builder;
            $tb->output( \my $o );
            $tb->failure_output( \my $f );
            $tb->todo_output( \my $d );
            my $reply = eval {
                my $t = client($admin);
                $t->get_ok( '/entitlement-decision?request_id=' . $request->id );
                $t->post_ok( form_of($t)->attr('action') => form => {
                    request_id => $request->id, decision => 'approve', note => 'ok' } );
                { status => $t->tx->res->code, body => $t->tx->res->text, error => ( $t->tx->error // {} )->{message} };
            } // { error => "$@" };
            print $writes encode_json($reply);
            close $writes;
            POSIX::_exit(0);
        }
        close $writes;
        push @readers, $reads;
        push @pids,    $pid;
    }
    return ( \@pids, \@readers );
}

subtest 'the second of two concurrent admins is told it was decided' => sub {
    my ( $e, $paid, $run, $request, $holder ) = parked();
    my $second = member( 'admin', 'Bea Admin' );
    my $holder_db = Registry::DAO->new( url => $test_db->uri )->db;
    my $lock_tx   = $holder_db->begin;
    $holder_db->query( 'SELECT id FROM entitlement_requests WHERE id = ? FOR UPDATE', $request->id );
    my $locker = $holder_db->query('SELECT pg_backend_pid()')->array->[0];

    my $before = queued_drives();
    my ( $pids, $readers ) = race( $request, $admin, $second );
    my ( $waiting, $deadline ) = ( 0, time + 60 );
    until ( $waiting >= 2 || time > $deadline ) {
        select undef, undef, undef, 0.1;
        # The second waiter queues behind the first, not behind the lock itself.
        $waiting = $db->query( q{SELECT count(*) FROM pg_stat_activity
                                  WHERE datname = current_database() AND wait_event_type = 'Lock' AND pid <> ?}, $locker )->array->[0];
    }
    is $waiting, 2, 'both admins are waiting inside the decision';
    $lock_tx->commit;
    reap($_) for @$pids;
    my @replies = map { my $fh = $_; local $/; decode_json( readline($fh) ) } @$readers;

    ok !$_->{error}, 'no admin errored' or diag $_->{error} for @replies;
    my @won  = grep { ( $_->{status} // 0 ) == 302 } @replies;
    my @lost = grep { ( $_->{status} // 0 ) == 200 } @replies;
    is scalar @won,  1, 'one admin decided';
    is scalar @lost, 1, 'the other did not';
    my $now    = Registry::DAO::EntitlementRequest->for_run( $db, $run->id );
    my $winner = Registry::DAO::User->find( $db, { id => $now->decided_by } );
    like $lost[0]{body}, qr/This request was already decided by \Q@{[ $winner->name ]}\E/, 'the other is told who decided';
    is queued_drives(), $before + 1, 'the run is queued once';
    is notices_to( $holder, 'Your request for %' ), 1, 'the payer is told once';
    driven();
    ok Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->completed($db), 'and the run moves to done';
};

done_testing;
