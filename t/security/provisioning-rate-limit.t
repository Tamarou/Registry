#!/usr/bin/env perl
# ABOUTME: Anonymous signup must not be an unbounded schema-clone and subdomain-claim machine.
# ABOUTME: One studio per IP per rolling 24 hours, a settable row; production only (#438).

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

# The limit is production-only: there is no adversary in a test or on a
# developer's machine, and both legitimately provision in bursts -- the
# Playwright suite shares one database across its whole run and would trip any
# honest number. Which means this file is the only place the guard is exercised,
# so it runs in production mode on purpose.
#
# Stripe keys have to be present for the same reason: process() fails closed in
# production when they are absent, and that refusal would mask this one.
BEGIN {
    $ENV{MOJO_MODE}                = 'production';
    # Registry refuses to start in production without one, correctly.
    $ENV{MOJO_SECRET}            //= 'rate-limit-test-secret-not-a-real-one';
    $ENV{STRIPE_SECRET_KEY}      //= 'sk_test_rate_limit_not_a_real_key';
    $ENV{STRIPE_PUBLISHABLE_KEY} //= 'pk_test_rate_limit_not_a_real_key';
}

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is isnt ok like unlike cmp_ok subtest diag )];
defer { done_testing };

use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowSteps::TenantPayment;
use Registry::DAO::PlatformSetting;

my $t_db = Test::Registry::DB->new;
my $dao  = $t_db->db;
my $db   = $dao->db;
$ENV{DB_URL} = $t_db->uri;

$dao->import_workflows(['workflows/tenant-signup.yml']);

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );
# Production marks the session cookie Secure, which the jar sends only over https.
$t->ua->server->url('https');
$dao->current_tenant('registry');

my $PER_IP_MSG = 'A tenant has already been created from this connection today. '
    . 'Please try again tomorrow, or contact support if you need more than one set up.';

my $step = Registry::DAO::WorkflowSteps::TenantPayment->new(
    id => 1, slug => 'review', workflow_id => 1, description => 'probe',
    class => 'Registry::DAO::WorkflowSteps::TenantPayment',
);
my $probe_run = Registry::DAO::Workflow->create( $db, {
    name => 'Limit Probe', slug => "limit-probe-$$",
    description => 'Holds a run whose address the probes change',
} )->new_run($db);

# What the step says to a signup from $ip right now, or undef.
sub verdict ($ip) {
    $probe_run->update_data( $db, { __remote_address => $ip } );
    return $step->_provisioning_rate_limited( $db, $probe_run );
}

# Standing in for earlier signups, which is legitimate: created_from_ip and
# created_at are written by shipped code (the subtests below prove it).
my $filler = 0;
sub seed ( $ip, $hours_ago = 0 ) {
    $filler++;
    $db->query(
        q{INSERT INTO registry.tenants (name, slug, created_from_ip, created_at)
          VALUES (?, ?, ?, now() - ? * interval '1 hour')},
        "Filler $filler", "filler_$filler", $ip, $hours_ago );
}

# A new day: every earlier signup is old news, and the setting is unset.
sub new_day {
    $db->query( q{UPDATE registry.tenants SET created_at = now() - interval '3 days'
                   } );
    $db->query( q{UPDATE registry.platform_settings SET value = NULL
                   WHERE key = 'signups_per_ip_per_day'} );
}

sub warnings_from ($code) {
    my @w;
    local $SIG{__WARN__} = sub { push @w, @_ };
    $code->();
    return @w;
}

# The guard has to be off outside production, or the e2e suite cannot run -- and
# a guard that is off everywhere it is tested is not tested at all. Both halves
# are asserted: this file forces production mode above, and the check below
# proves that is what makes the difference.
subtest 'the limit applies in production and nowhere else' => sub {
    new_day();
    seed('198.51.100.7');

    is verdict('198.51.100.7'), $PER_IP_MSG, 'a used-up address is refused in production';

    {
        local $ENV{MOJO_MODE} = 'development';
        ok !verdict('198.51.100.7'),
            'and not refused in development, where bursts are legitimate';
    }
};

subtest 'one studio per address per day; another address is unaffected' => sub {
    new_day();
    ok !verdict('198.51.100.1'), 'the first signup from an address is allowed';
    seed('198.51.100.1');
    is verdict('198.51.100.1'), $PER_IP_MSG, 'the second from the same address is refused';
    ok !verdict('198.51.100.2'), 'a different address is allowed';
};

subtest 'a studio created more than 24 hours ago does not count' => sub {
    new_day();
    seed( '198.51.100.3', 25 );
    ok !verdict('198.51.100.3'), 'an address that signed up 25 hours ago may sign up again';

    seed( '198.51.100.4', 23 );
    is verdict('198.51.100.4'), $PER_IP_MSG, 'but one that signed up 23 hours ago may not';
};

subtest 'the setting changes the number' => sub {
    new_day();
    Registry::DAO::PlatformSetting->set( $db, 'signups_per_ip_per_day', '2' );
    seed('192.0.2.9');
    ok !verdict('192.0.2.9'), 'a second from one address is allowed when the limit is 2';
    seed('192.0.2.9');
    is verdict('192.0.2.9'), $PER_IP_MSG, 'and the third is refused';

    new_day();
    Registry::DAO::PlatformSetting->set( $db, 'signups_per_ip_per_day', '0' );
    is verdict('192.0.2.50'), $PER_IP_MSG, '0 means no signups at all, not "not set"';
};

subtest 'a setting that is not a number warns and falls back to the default' => sub {
    new_day();
    Registry::DAO::PlatformSetting->set( $db, 'signups_per_ip_per_day', '1 or so' );

    my $got;
    my @w = warnings_from( sub { $got = verdict('203.0.113.1') } );
    ok !$got, 'it does not close signup: an address with no studio today is let through';
    is scalar @w, 1, 'with one warning' or diag @w;
    like $w[0], qr/signups_per_ip_per_day is '1 or so', which is not a number of tenants; using 1/,
        'that names the key, the value and the default';

    seed('203.0.113.1');
    @w = warnings_from( sub { $got = verdict('203.0.113.1') } );
    is $got, $PER_IP_MSG, 'and the default of 1 applies to an address that has one';
    is scalar @w, 1, 'warning again' or diag @w;
    new_day();
};

# Two signups from one address racing for its one place must not both count
# before either has inserted: inside a transaction the check holds an advisory lock until commit,
# so a second connection cannot take it (and so cannot count) until then.
subtest 'inside a transaction the check serializes signups' => sub {
    require Mojo::Pg;
    new_day();
    my $other = Mojo::Pg->new( $t_db->uri )->db;
    my $try   = q{SELECT pg_try_advisory_xact_lock(hashtext('registry.signup-limit:198.51.100.60')) AS got};

    my $tx = $db->begin;
    verdict('198.51.100.60');
    my $got = do { my $o = $other->begin; $other->query($try)->hash->{got} };
    ok !$got, 'another connection cannot take the signup lock while a check is in a transaction';
    undef $tx;    # leaving scope rolls back

    $got = do { my $o = $other->begin; $other->query($try)->hash->{got} };
    ok $got, 'and can once that transaction ends';
};

# Walks the whole funnel over HTTP and returns the review URL.
#
# %extra goes on the USERS step, not the review step. Run data is written from
# step RESULTS, and the plain steps echo their form data back -- so the users
# POST is the one that can put a key into the run for the commit to read. The
# review step returns only its own keys, which is why planting there proves
# nothing.
sub sign_up ( $name, %extra ) {
    $t->post_ok('/tenant-signup')->status_is(302);
    my $url = $t->tx->res->headers->location;
    $t->get_ok($url)->status_is(200);

    $t->post_ok( $url => form => {
        name => $name, billing_email => 'billing@rate.example',
    } )->status_is(302);
    $url = $t->tx->res->headers->location;
    $t->get_ok($url)->status_is(200);

    my $user = lc( $name =~ s/\W+/_/gr );
    $t->post_ok( $url => form => {
        admin_name      => "Admin $name",
        admin_email     => "$user\@rate.example",
        admin_username  => $user,
        admin_user_type => 'admin',
        %extra,
    } )->status_is(302);
    my $review = $t->tx->res->headers->location;
    $t->get_ok($review)->status_is(200);

    $t->post_ok( $review => form => { terms_accepted => 1, offer_version => platform_solo_offer_version_id($db) } );
    return $review;
}

sub tenant_row ($name) {
    return $db->query(
        # host(), not ::text: this Postgres renders an inet with its mask, so
        # ::text gives 127.0.0.1/32 and host() gives the address on its own.
        'SELECT slug, host(created_from_ip) AS ip FROM registry.tenants WHERE name = ?',
        $name )->hash;
}

# Test::Mojo connects over loopback, so this is the address every signup below
# is really coming from. Asserted against rather than merely "something", because
# "not the planted value" is satisfied by garbage too.
my $REAL_IP = '127.0.0.1';

subtest 'a provisioned tenant records the address it came from' => sub {
    new_day();
    sign_up('Rate Recorded Studio');

    my $row = tenant_row('Rate Recorded Studio');
    ok $row, 'the tenant was provisioned';
    is $row->{ip}, $REAL_IP, "and its address was recorded ($REAL_IP)"
        or diag 'nothing records created_from_ip, so nothing can be rate limited';
};

# The whole mechanism turns on the address being the server's, not the caller's.
subtest 'the address cannot be chosen by the client' => sub {
    my $planted = '203.0.113.9';
    new_day();

    # Both spellings: the flat key, and the bracketed form that used to survive
    # WorkflowRunner->server_owned and get rebuilt downstream by expand_form_params.
    sign_up( 'Rate Planted Studio',
        __remote_address         => $planted,
        '__remote_address[!=]'   => $planted,
    );

    my $row = tenant_row('Rate Planted Studio');
    ok $row, 'the tenant was provisioned';
    is $row->{ip}, $REAL_IP,
        'the connection address is recorded, not the one the client named';
};

subtest 'a second signup from one address is refused at the commit' => sub {
    new_day();
    sign_up('Rate First Studio');
    ok tenant_row('Rate First Studio'), 'the first studio is created';

    my $review = sign_up('Rate Refused Studio');
    ok !tenant_row('Rate Refused Studio'), 'no second tenant is created';

    # A refused step flashes its errors and redirects back, so the message is on
    # the page the applicant lands on rather than in the POST response.
    $t->status_is(302);
    $t->get_ok($review)->status_is(200)
      ->content_like( qr/A tenant has already been created from this connection today/,
          'and the applicant is told why, rather than seeing a dead button' );
};

$t_db->cleanup_test_database;
