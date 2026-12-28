#!/usr/bin/env perl
# ABOUTME: The metering milestone's acceptance test: studios sign up under a daily limit and a waitlist, their mail and runs are recorded,
# ABOUTME: the bulk allowance is refused, held and lifted, and every use reaches Stripe once, through the real workflows and jobs.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Email::Sender::Simple;
use JSON::PP ();
use MIME::QuotedPrint qw( decode_qp );
use Mojo::Promise;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows platform_solo_offer_version_id );
use Test::Registry::Metering qw( events_for backfilled_event next_day );
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Test::Registry::SoloVersion qw( solo_current_id );
use Registry;
use Registry::DAO::Entitlement;
use Registry::DAO::Family;
use Registry::DAO::MeteringEvent;
use Registry::DAO::OfferVersion;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::TenantDomain;
use Registry::DAO::User;
use Registry::DAO::WaitlistEntry;

# Many screens from a few clients in a few minutes: lift the per-IP limit, as the other screen walks do.
$Registry::Middleware::RateLimit::GENERAL_LIMIT = $Registry::Middleware::RateLimit::AUTH_LIMIT = 100_000;

local $ENV{STRIPE_SECRET_KEY} = 'sk_test_placeholder_metering_acceptance';

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $app = Test::Registry::Mojo->new('Registry')->app;
$app->log->level('fatal');
sub run_task ($task) {
    my $id = $app->minion->enqueue($task);
    $app->minion->perform_jobs_in_foreground( { id => $id } );
    return $app->minion->job($id)->info;
}
sub client ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user ) if $user;
    return $t;
}

my $METER     = 'Registry::DAO::MeteringEvent';
my $WAIT      = 'Registry::DAO::WaitlistEntry';
my $registry  = Registry::DAO::Tenant->find( $db, { slug => 'registry' } );
my $alex      = Registry::DAO::Tenant->platform($db)->primary_user($db);
my $signup_id = Registry::DAO::Resource->find( $db, { name => 'new studio signup' } )->id;
my $LIMITED   = q{We're welcoming a limited number of new tenants each day. Leave your details and we'll email you when a place opens. You'll have 48 hours to use it.};
my $VERIFY    = 'Verify your domain to remove the limit.';

sub signup_used () { $METER->allowance( $db, undef, 'new studio signup', {} )->{used} }
sub tenant_named ($name) { Registry::DAO::Tenant->find( $db, { name => $name } ) }
sub mail_drain () {
    run_task('send_notifications');
    return [ map { { to => $_->{successes}[0], body => decode_qp( $_->{email}->as_string ) } }
             Email::Sender::Simple->default_transport->deliveries ];
}
sub entitlement_of ($tenant) {
    my @held = Registry::DAO::Entitlement->held_by( $db, $tenant->id );
    return $held[0];
}

# The signup, as a visitor makes it: the first page (with $start's fields), the studio, the admin, and the review.
# Returns the review's response location.
sub sign_up ( $t, $name, $start = {} ) {
    $t->post_ok( '/tenant-signup' => form => $start )->status_is(302);
    my $url = $t->tx->res->headers->location;
    $t->get_ok($url)->status_is(200);
    return $url unless $url =~ m{/profile\z};
    $t->post_ok( $url => form => { name => $name, billing_email => 'owner@acceptance.example' } )->status_is(302);
    $url = $t->tx->res->headers->location;
    $t->get_ok($url)->status_is(200);
    my $user = lc( $name =~ s/\W+/_/gr );
    $t->post_ok( $url => form => { admin_name => "Admin $name", admin_email => "$user\@acceptance.example",
        admin_username => $user, admin_user_type => 'admin' } )->status_is(302);
    my $review = $t->tx->res->headers->location;
    $t->get_ok($review)->status_is(200);
    $t->post_ok( $review => form => { terms_accepted => 1, offer_version => platform_solo_offer_version_id($db) } )->status_is(302);
    return $review;
}
sub admin_of ($tenant) { Registry::DAO::User->find( $db, { username => lc( $tenant->name =~ s/\W+/_/gr ) } ) }

# A studio's own signed-in client, speaking on its own host.
my %studio;    # name => { tenant, admin, host, db, t }
sub studio ($name) {
    return $studio{$name} //= do {
        my $tenant = tenant_named($name) or die "no studio $name";
        my $admin  = admin_of($tenant);
        { tenant => $tenant, admin => $admin, host => { Host => $tenant->slug . '.localhost' },
          db => $dao->connect_schema( $tenant->slug )->db, t => client($admin) };
    };
}

my ( $ALPHA, $BETA, $CY, $DI ) = ( 'Alpha Clay', 'Beta Kiln', 'Cy Glaze', 'Di Slip' );

subtest 'alex sets the daily signup limit to two on the usage view' => sub {
    my $t = client($alex);
    $t->post_ok( "/platform/usage/limits/$signup_id/tenant_signups" => form => { units => 2 } )->status_is(302);
    $t->get_ok('/platform-usage')->status_is(200)
      ->text_like( 'tr[data-limit-resource="new studio signup"][data-limit-meter="tenant_signups"] .units', qr/^2$/ );
    is $METER->remaining( $db, undef, 'new studio signup', {} ), 2, 'two places today';
};

subtest 'two studios sign up; the third visitor meets the waitlist form and joins it' => sub {
    like sign_up( client(), $_ ), qr{/review\z}, "$_ signs up" for $ALPHA, $BETA;
    ok tenant_named($_), "$_ exists" for $ALPHA, $BETA;
    is signup_used(), 2, 'today is full';

    my $cy = client();
    $cy->get_ok('/tenant-signup')->status_is(200)->text_is( '#signup-waitlist p', $LIMITED )->element_exists('h1')
       ->element_exists_not( '.start-form', 'and the way in is not offered' );
    for my $who ( [ $CY, 'cy@acceptance.example' ], [ $DI, 'di@acceptance.example' ] ) {
        client()->post_ok( '/tenant-signup' => form => { waitlist_name => $who->[0], waitlist_email => $who->[1],
            waitlist_tenant => $who->[0] } )->status_is(302);
    }
    is $WAIT->waiting_count( $db, $signup_id ), 2, 'two people wait';
    ok !tenant_named($_), "nothing is provisioned for $_" for $CY, $DI;
    is signup_used(), 2, 'and today is still two';
    my $mail = mail_drain();
    is scalar( grep { $_->{to} eq 'cy@acceptance.example' } @$mail ), 1, 'the waiting visitor is mailed';
};

my $token;
subtest 'the next day the sweep offers the place to the waiting visitor first' => sub {
    next_day($db);
    is signup_used(), 0, 'a new day';
    my $info = run_task('waitlist_offers');
    is $info->{state}, 'finished', 'the sweep finished' or diag explain $info;
    is scalar $info->{result}{signup_offered}{registry}->@*, 2, 'both who waited are offered, oldest first';
    is signup_used(), 2, 'their places count as taken';

    ( $token ) = map { $_->{body} =~ m{place=(\w+)} } grep { $_->{to} eq 'cy@acceptance.example' } reverse mail_drain()->@*;
    ok $token, 'the offer carries a link' or return;

    client()->get_ok('/tenant-signup')->status_is(200)->element_exists('#signup-waitlist', 'a walk-in sees the waitlist form');

    my $t = client();
    $t->get_ok("/tenant-signup?place=$token")->status_is(200)->element_exists('#signup-place-held');
    like sign_up( $t, $CY, { place => $token } ), qr{/review\z}, 'the offered visitor signs up';
    ok tenant_named($CY), "$CY exists";
    is $db->query( q{SELECT state FROM waitlist_entries WHERE email = 'cy@acceptance.example'} )->array->[0], 'accepted', 'on the place held for it';
    is $db->query( q{SELECT tenant_id FROM waitlist_entries WHERE email = 'cy@acceptance.example'} )->array->[0], tenant_named($CY)->id,
        'recorded against the new studio';
    is signup_used(), 2, 'today\'s count is unchanged by it';
};

subtest 'each new studio holds solo v5 and its emails and runs are recorded' => sub {
    my $solo = solo_current_id($db);
    for my $name ( $ALPHA, $BETA, $CY ) {
        my $e = entitlement_of( tenant_named($name) );
        is $e->offer_version_id, $solo, "$name holds Solo's current version";
        is_deeply [ sort map { $_->{meter_key} } $e->offer_version($db)->meters($db)->@* ], [qw( email_sends workflow_runs )], 'with both meters';
        is $METER->allowance( $db, $e, 'email sending', { bulk => JSON::PP::true } )->{units}, 200, 'and the 200 bulk allowance';
    }

    # The signup's own emails are registry's use of its Platform email sending, not the studio's.
    my $link = client();
    $link->post_ok( '/auth/magic/request' => form => { email => 'alpha_clay@acceptance.example' } )->status_is(200);
    my @mine = grep { $_->{resource_name} eq 'email sending' } events_for( $db, holder_tenant_id => $registry->id, meter_key => 'email_sends' )->@*;
    my %type = map { $_->{labels}{type} => 1 } @mine;
    ok $type{$_}, "registry recorded a $_ email" for qw( signup_waitlist_joined signup_place_offered magic_link_login );
    is_deeply [ grep { !$_->{entitlement_id} } @mine ], [], 'each on registry\'s Platform email sending';

    # A studio's own email is the studio's.
    my $a = studio($ALPHA);
    $a->{t}->post_ok( '/auth/magic/request' => $a->{host} => form => { email => 'alpha_clay@acceptance.example' } )->status_is(200);
    my ($own) = grep { $_->{labels}{type} eq 'magic_link_login' } events_for( $db, holder_tenant_id => $a->{tenant}->id )->@*;
    is $own->{entitlement_id}, entitlement_of( $a->{tenant} )->id, 'a studio\'s sign-in link is on its own Solo';

    my $b = studio($BETA);
    $b->{t}->post_ok( '/auth/magic/request' => $b->{host} => form => { email => 'beta_kiln@acceptance.example' } )->status_is(200);

    # The admin's dashboard is a staff run on the studio's Solo, a visitor's storefront run is anonymous.
    for my $name ( $ALPHA, $BETA ) {
        my $s = studio($name);
        $s->{t}->get_ok( '/admin-dashboard' => $s->{host} )->status_is(200);
        client()->get_ok( '/session-checkout' => $s->{host} )->status_is(200);
        my @runs = events_for( $db, holder_tenant_id => $s->{tenant}->id, meter_key => 'workflow_runs' )->@*;
        my ($dash)  = grep { $_->{labels}{workflow} eq 'admin-dashboard' } @runs;
        my ($store) = grep { $_->{labels}{workflow} eq 'session-checkout' } @runs;
        is $dash->{labels}{started_by}, 'staff', "$name\'s dashboard run is staff's";
        is $dash->{resource_name}, 'run:admin-dashboard', 'on the run right';
        is $dash->{entitlement_id}, entitlement_of( $s->{tenant} )->id, 'against its Solo v5';
        is $store->{labels}{started_by}, 'anonymous', 'a visitor\'s storefront run is anonymous';
        is $store->{entitlement_id}, entitlement_of( $s->{tenant} )->id, 'also on its Solo v5';
    }
};

# Alpha's families: ten, each paying for a child in a session, four of them in a second.
my ( $alpha, @payers, $session_ten, $session_four );
sub dashboard_line ($s) {
    $s->{t}->get_ok( '/admin-dashboard' => $s->{host} )->status_is(200);
    my $line = $s->{t}->tx->res->dom->at('#bulk-allowance');
    return $line ? $line->all_text =~ s/\s+/ /gr =~ s/^ | $//gr : '';
}
sub compose ( $session, %o ) {
    $alpha->{t}->post_ok( '/messages' => { %{ $alpha->{host} }, Accept => 'text/html' } => form => {
        scope => 'session', session_id => $session->id, message_type => 'announcement', subject => 'News', body => 'Hello', %o } );
}
sub count ( $table, $where = '1 = 1' ) { $alpha->{db}->query("SELECT count(*) FROM $table WHERE $where")->array->[0] }

subtest 'the studio\'s announcement is refused at compose past the allowance' => sub {
    $alpha = studio($ALPHA);
    my $adb = $alpha->{db};
    $session_ten  = make_session($adb);
    $session_four = make_session($adb);
    my ( $v_ten, $v_four ) = ( session_offer( $adb, $session_ten ), session_offer( $adb, $session_four ) );
    for my $n ( 1 .. 10 ) {
        my $payer = Test::Registry::Fixtures::create_user( $adb, { username => "fam_$n", name => "Family $n", email => "fam$n\@acceptance.example", user_type => 'parent' } );
        my $child = Registry::DAO::Family->add_child( $adb, $payer->id, { child_name => "Kid $n", birth_date => '2018-01-01', grade => '3',
            medical_info => {}, emergency_contact => { name => 'Parent', phone => '555' } } );
        book_child( $adb, $session_ten, $v_ten, $payer->id, $child->id );
        book_child( $adb, $session_four, $v_four, $payer->id, $child->id ) if $n <= 4;
        push @payers, $payer;
    }

    # 195 bulk uses, through real sends.
    require Registry::DAO::Notification;
    my $sent = 0;
    for my $n ( 1 .. 195 ) {
        my $note = Registry::DAO::Notification->create( $adb, { user_id => $payers[ $n % 10 ]->id, type => 'message_announcement',
            channel => 'email', subject => "Note $n", message => 'body' } );
        $sent++ if $note->send_email($adb);
    }
    is $sent, 195, 'each was sent';
    is dashboard_line($alpha), "195 of 200 bulk emails used. $VERIFY", 'the dashboard says how much is used';

    my ( $messages, $queued ) = ( count('messages'), count( 'notifications', 'sent_at IS NULL' ) );
    compose( $session_ten, send_now => 1 );
    $alpha->{t}->status_is(302);
    $alpha->{t}->get_ok( '/messages' => $alpha->{host} )->status_is(200)
      ->text_like( '.alert p' => qr/\QThis message goes to 10 families and you have 5 bulk emails left. Verify your domain to send without a limit.\E/ )
      ->element_exists('.alert a[href="/admin/domains"]');
    is count('messages'), $messages, 'no message was made';
    is count( 'notifications', 'sent_at IS NULL' ), $queued, 'and nothing is queued';
    is dashboard_line($alpha), "195 of 200 bulk emails used. $VERIFY", 'the count has not moved';
};

my $scheduled;
subtest 'a scheduled announcement holds allowance until staff cancel it' => sub {
    compose( $session_four, scheduled_for => '2031-01-01T09:00:00.000Z' );
    $alpha->{t}->status_is(302);
    ($scheduled) = $alpha->{db}->query( q{SELECT id FROM messages WHERE scheduled_for IS NOT NULL} )->array->@*;
    ok $scheduled, 'it is scheduled';
    is dashboard_line($alpha), "199 of 200 bulk emails used. $VERIFY", 'its four families hold their share';

    $alpha->{t}->get_ok( '/messages' => $alpha->{host} )->status_is(200)->element_exists( qq{form[action="/messages/$scheduled/cancel"]} );
    $alpha->{t}->post_ok( "/messages/$scheduled/cancel" => $alpha->{host} )->status_is(302);
    is dashboard_line($alpha), "195 of 200 bulk emails used. $VERIFY", 'cancelling returns the line to 195';

    my $uses = events_for( $db, holder_tenant_id => $alpha->{tenant}->id, meter_key => 'email_sends' )->@*;
    $alpha->{db}->update( 'messages', { scheduled_for => \q{now() - interval '1 hour'} }, { id => $scheduled } );
    run_task('send_notifications');
    is count( 'message_recipients', "message_id = '$scheduled'" ), 4, 'its recipients were only ever a reservation';
    is scalar( events_for( $db, holder_tenant_id => $alpha->{tenant}->id, meter_key => 'email_sends' )->@* ), $uses, 'nothing was sent when it fell due';
    ok !defined $alpha->{db}->select( 'messages', 'sent_at', { id => $scheduled } )->hash->{sent_at}, 'and it is not marked sent';
};

subtest 'a verified domain lifts the allowance' => sub {
    my $counting = sub { scalar grep { $_->{labels}{counts_toward_allowance} } events_for( $db, holder_tenant_id => $alpha->{tenant}->id, meter_key => 'email_sends' )->@* };
    is $counting->(), 195, 'before: 195 uses count';
    Registry::DAO::TenantDomain->create( $db, { tenant_id => $alpha->{tenant}->id, domain => 'alpha-clay.example.com' } )->mark_verified($db);

    compose( $session_ten, send_now => 1 );
    $alpha->{t}->status_is(302);
    $alpha->{t}->get_ok( '/messages' => $alpha->{host} )->content_unlike(qr/Verify your domain to send without a limit/);
    is count( 'messages', 'sent_at IS NOT NULL' ), 1, 'the same message is sent';
    run_task('send_notifications');
    is scalar( grep { $_->{labels}{type} eq 'message_announcement' } events_for( $db, holder_tenant_id => $alpha->{tenant}->id, meter_key => 'email_sends' )->@* ),
        195 + 10, 'its ten emails are recorded';
    is $counting->(), 195, 'but none counts toward the allowance';
    is dashboard_line($alpha), '', 'and the dashboard line is gone';
};

subtest 'the uses reach stripe through the stand-in' => sub {
    my ( @meters, @prices, @customers, @subs, @posted, @accounts );
    no warnings 'redefine';
    my ( $p, $c, $s ) = ( 0, 0, 0 );
    local *Registry::Service::Stripe::list_billing_meters_async  = sub { Mojo::Promise->resolve( { data => [] } ) };
    local *Registry::Service::Stripe::create_billing_meter_async = sub ( $self, $q ) {
        push @meters, {%$q}; Mojo::Promise->resolve( { id => 'mtr_' . $q->{event_name}, status => 'active' } ) };
    local *Registry::Service::Stripe::list_prices_async          = sub { Mojo::Promise->resolve( { data => [] } ) };    # no price holds the lookup key yet
    local *Registry::Service::Stripe::create_price_async         = sub ( $self, $q ) { push @prices, {%$q}; Mojo::Promise->resolve( { id => 'price_' . ++$p } ) };
    local *Registry::Service::Stripe::search_customers_async     = sub { Mojo::Promise->resolve( { data => [] } ) };    # Stripe holds no customer or subscription yet
    local *Registry::Service::Stripe::list_subscriptions_async   = sub { Mojo::Promise->resolve( { data => [], has_more => 0 } ) };
    local *Registry::Service::Stripe::create_customer_async      = sub ( $self, $q ) { push @customers, {%$q}; Mojo::Promise->resolve( { id => 'cus_' . ++$c } ) };
    local *Registry::Service::Stripe::create_subscription_async  = sub ( $self, $q ) {
        push @subs, {%$q}; Mojo::Promise->resolve( { id => 'sub_' . ++$s, status => 'active' } ) };
    local *Registry::Service::Stripe::create_meter_event_async   = sub ( $self, $q ) {
        push @posted, {%$q}; push @accounts, $self->stripe_account // 'platform'; Mojo::Promise->resolve( { identifier => $q->{identifier} } ) };

    my @studio_ids = map { tenant_named($_)->id } $ALPHA, $BETA, $CY;
    # History, never billed: one backfilled with no grant, and one backfilled against the studio's own.
    backfilled_event( $db, $studio{$ALPHA}{tenant}->slug, 'email_sends', 'email sending' );
    $db->insert( 'registry.metering_events', {
        entitlement_id => entitlement_of( $studio{$ALPHA}{tenant} )->id, holder_tenant_id => $studio{$ALPHA}{tenant}->id,
        resource_id => $db->query( q{SELECT id FROM registry.resources WHERE name = 'email sending'} )->array->[0],
        meter_key => 'email_sends', quantity => 1, labels => { -json => {} }, source_kind => 'notification',
        source_id => $db->query('SELECT gen_random_uuid()')->array->[0], backfilled => 1 } );
    my @all = events_for($db)->@*;
    my %studio_id = map { $_ => 1 } @studio_ids;
    my @due = grep { $studio_id{ $_->{holder_tenant_id} } && $_->{entitlement_id} && !$_->{backfilled} } @all;
    ok scalar @due > 200, 'the studios have used a good deal';
    ok scalar( grep { $_->{holder_tenant_id} eq $registry->id } @all ), 'and registry has uses of its own';

    my $info = run_task('report_meter_events');
    is $info->{state}, 'finished', 'a report before any subscription finished' or diag explain $info;
    is scalar @posted, 0, 'nothing is posted before the studios have a subscription';

    $info = run_task('meter_billing_setup');
    is $info->{state}, 'finished', 'billing setup finished' or diag explain $info;
    is_deeply [ sort map { $_->{event_name} } @meters ], [qw( email_sends workflow_runs )], 'two meters';
    is scalar @prices, 2 * ( Registry::DAO::OfferVersion->find( $db, { id => solo_current_id($db) } )->version - 4 ), 'a price for each of the two meters on each Solo from v5 on';
    ok !grep( { $_->{unit_amount} != 0 } @prices ), 'each $0';
    is_deeply [ sort map { $_->{'metadata[slug]'} } @customers ], [ sort map { tenant_named($_)->slug } $ALPHA, $BETA, $CY ], 'one Customer per studio';
    is scalar @subs, 3, 'one subscription each';
    ok !grep( { /payment/ } map { keys %$_ } @subs ), 'with no payment method';
    is_deeply [ sort map { $_->{'metadata[entitlement_id]'} } @subs ], [ sort map { entitlement_of( tenant_named($_) )->id } $ALPHA, $BETA, $CY ],
        'each on its studio\'s entitlement';

    $info = run_task('report_meter_events');
    is $info->{state}, 'finished', 'forwarding finished' or diag explain $info;
    my %want = map { $_->{id} => 1 } @due;
    is_deeply [ sort map { $_->{identifier} } @posted ], [ sort keys %want ], 'every studio use is posted once, by its id';
    is_deeply \@accounts, [ ('platform') x @posted ], 'on the platform account';
    my %customer_of = map { $_->id => $_->stripe_customer_id } map { tenant_named($_) } $ALPHA, $BETA, $CY;
    my %holder_of = map { $_->{id} => $_->{holder_tenant_id} } @all;
    ok !grep( { $_->{'payload[stripe_customer_id]'} ne $customer_of{ $holder_of{ $_->{identifier} } } } @posted ), 'each for its own studio\'s Customer';
    my %posted = map { $_->{identifier} => 1 } @posted;
    ok !grep( { $posted{ $_->{id} } } grep { $_->{holder_tenant_id} eq $registry->id || $_->{backfilled} } @all ),
        'registry\'s own and backfilled uses are never posted';

    my $count = @posted;
    run_task('report_meter_events');
    run_task('meter_billing_setup');
    is scalar @posted, $count, 'a second run posts nothing';
    is scalar @subs, 3, 'and makes no more subscriptions';
};

subtest 'another studio is isolated' => sub {
    my ( $one, $two ) = ( studio($ALPHA), studio($BETA) );
    is dashboard_line($two), "0 of 200 bulk emails used. $VERIFY", 'beta\'s dashboard is untouched by alpha\'s mail';
    is $METER->allowance( $db, entitlement_of( $two->{tenant} ), 'email sending', { bulk => JSON::PP::true } )->{used}, 0, 'its allowance is its own';
    is dashboard_line($one), '', 'and alpha\'s verified domain is alpha\'s alone';

    my $t = client($alex);
    $t->get_ok('/platform-usage')->status_is(200);
    for my $s ( $one, $two ) {
        my $slug = $s->{tenant}->slug;
        for my $meter (qw( email_sends workflow_runs )) {
            my $total = scalar events_for( $db, holder_tenant_id => $s->{tenant}->id, meter_key => $meter )->@*;
            $t->text_like( qq{tr[data-slug="$slug"][data-meter="$meter"] .total}, qr/^\Q$total\E$/, "$slug $meter: $total" );
        }
    }
    my ( $ca, $cb ) = map { Registry::DAO::Tenant->find( $db, { id => $_->{tenant}->id } )->stripe_customer_id } $one, $two;
    ok $ca && $cb && $ca ne $cb, 'each has its own Customer';
    my ( $sa, $sb ) = map { entitlement_of( $_->{tenant} )->stripe_subscription_id } $one, $two;
    ok $sa && $sb && $sa ne $sb, 'and its own subscription';
};

$test_db->cleanup_test_database;
done_testing;
