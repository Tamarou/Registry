#!/usr/bin/env perl
# ABOUTME: The studio signup's first page offers the waitlist when today's places are taken, and the review checks again.
# ABOUTME: Covers the waitlist form, a walk-in's refusal at the review, a mailed place link, and the per-address limit.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use experimental qw(defer signatures);
use Test::More import => [qw( done_testing is is_deeply isnt ok like unlike subtest )];
defer { done_testing };

use MIME::QuotedPrint qw( decode_qp );
use Email::Sender::Simple;
use Mojo::Log;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers;
use Test::Registry::Metering qw( signups_at );
use Registry::DAO::MeteringEvent;
use Registry::DAO::Resource;
use Registry::DAO::WaitlistEntry;
use Registry::Job::SendNotifications;

my $t_db = Test::Registry::DB->new;
my $dao  = $t_db->db;
my $db   = $dao->db;
$ENV{DB_URL} = $t_db->uri;

$dao->import_workflows( ['workflows/tenant-signup.yml'] );

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );
$dao->current_tenant('registry');

my $WAIT      = 'Registry::DAO::WaitlistEntry';
my $METER     = 'Registry::DAO::MeteringEvent';
my $signup_id = Registry::DAO::Resource->find( $db, { name => 'new studio signup' } )->id;
my $COPY      = q{We're welcoming a limited number of new studios each day. Leave your details and we'll email you when a place opens. You'll have 48 hours to use it.};
my $log       = Mojo::Log->new( level => 'fatal' );

sub remaining () { $METER->remaining( $db, undef, 'new studio signup', {} ) }
sub fill_today () { signups_at( $db, 'now', 10 ) }
# The operator sets today's limit so that $n places are free (the ledger is append-only).
sub set_free ($n) {
    my $used = $METER->allowance( $db, undef, 'new studio signup', {} )->{used};
    Registry::DAO::Resource->set_limit_units( $db, $signup_id, 'tenant_signups', $used + $n );
}
sub state_of ($email) { $db->query( 'SELECT state FROM waitlist_entries WHERE email = ?', $email )->array->[0] }
sub tenant_count ($name) { $db->query( 'SELECT count(*) FROM registry.tenants WHERE name = ?', $name )->array->[0] }

# The mailed link's token for $email, from the mail the drainer sends now.
sub place_token ($email) {
    Email::Sender::Simple->default_transport->clear_deliveries;
    Registry::Job::SendNotifications->send_for_tenant( $dao, 'registry', $log );
    for my $d ( reverse Email::Sender::Simple->default_transport->deliveries ) {
        next unless $d->{successes}[0] eq $email;
        my ($token) = decode_qp( $d->{email}->as_string ) =~ m{place=(\w+)};
        return $token if $token;
    }
    return undef;
}

# Starts a signup with $start (extra first-page fields) and walks it to the review page, which it returns.
sub walk_to_review ( $name, $start = {} ) {
    $t->post_ok( '/tenant-signup' => form => $start )->status_is(302);
    my $url = $t->tx->res->headers->location;
    $t->get_ok($url)->status_is(200);
    return $url unless $url =~ m{/profile\z};
    $t->post_ok( $url => form => { name => $name, billing_email => 'owner@wait.example' } )->status_is(302);
    $url = $t->tx->res->headers->location;
    $t->get_ok($url)->status_is(200);
    my $user = lc( $name =~ s/\W+/_/gr );
    $t->post_ok( $url => form => { admin_name => "Admin $name", admin_email => "$user\@wait.example",
        admin_username => $user, admin_user_type => 'admin' } )->status_is(302);
    my $review = $t->tx->res->headers->location;
    $t->get_ok($review)->status_is(200);
    return $review;
}
sub press_review ($review) {
    $t->post_ok( $review => form => { terms_accepted => 1, offer_version => platform_solo_offer_version_id($db) } );
}

subtest 'with places left the first page is the signup' => sub {
    $t->get_ok('/tenant-signup')->status_is(200)->element_exists_not('#signup-waitlist')->element_exists('h1');
};

subtest 'when today is full the first page is the waitlist form' => sub {
    fill_today();
    is remaining(), 0, 'today is full';
    $t->get_ok('/tenant-signup')->status_is(200)->text_is( '#signup-waitlist p', $COPY )->element_exists('h1')
      ->element_exists_not('.start-form', 'and the way into the signup is not offered');
    $t->post_ok( '/tenant-signup' => form => {
        waitlist_name => '  Ana  ', waitlist_email => "  ana\@x.test \t", waitlist_studio => ' Ana Ceramics ' } )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->status_is(200)->content_like( qr/on the waitlist/i );
    is $WAIT->waiting_count( $db, $signup_id ), 1, 'one person waits';
    my $e = $WAIT->find( $db, { email => 'ana@x.test' }, 'id' );
    ok $e, 'the email is stored without its whitespace' or return;
    is $e->name, 'Ana', 'and the name';
    is $e->studio_name, 'Ana Ceramics', 'and the studio name';
};

subtest 'a walk-in with no details is told, and goes no further' => sub {
    $t->post_ok('/tenant-signup')->status_is(302);
    like $t->tx->res->headers->location, qr{/landing\z}, 'still on the first page';
    $t->get_ok( $t->tx->res->headers->location )->status_is(200)->content_like( qr/Please enter your name\./ );
    is $WAIT->waiting_count( $db, $signup_id ), 1, 'nobody joined';
};

subtest 'the other fields are asked for in plain words' => sub {
    for my $case ( [ { waitlist_name => 'Di' }, qr/Please enter your email address\./ ],
                   [ { waitlist_name => 'Di', waitlist_email => 'di@x.test' }, qr/Please enter your studio&#39;s name\./ ],
                   [ { waitlist_name => 'Di', waitlist_email => 'not an address', waitlist_studio => 'S' }, qr/valid email address/ ] ) {
        $t->post_ok( '/tenant-signup' => form => $case->[0] )->status_is(302);
        $t->get_ok( $t->tx->res->headers->location )->status_is(200)->content_like( $case->[1] );
    }
    is $WAIT->waiting_count( $db, $signup_id ), 1, 'nobody joined';
};

subtest 'someone waiting keeps a free place from a walk-in' => sub {
    set_free(5);
    ok remaining() > 0, 'a place is free';
    $t->get_ok('/tenant-signup')->status_is(200)->element_exists('#signup-waitlist');
    $t->post_ok('/tenant-signup')->status_is(302);
    like $t->tx->res->headers->location, qr{/landing\z}, 'a walk-in does not start the signup';
};

subtest 'the link resumes the signup with its place held, and the signup uses it' => sub {
    is_deeply $WAIT->offer_signup_places( $db, $signup_id ), [ $WAIT->find( $db, { email => 'ana@x.test' }, 'id' )->id ], 'Ana is offered';
    my $token = place_token('ana@x.test');
    ok $token, 'the mail carries a token' or return;
    my $before = remaining();
    $t->get_ok("/tenant-signup?place=$token")->status_is(200)->element_exists('#signup-place-held')->element_exists_not('#signup-waitlist');
    my $review = walk_to_review( 'Ana Ceramics', { place => $token } );
    like $review, qr{/review\z}, 'the first page let her through';
    press_review($review);
    $t->status_is(302);
    is tenant_count('Ana Ceramics'), 1, 'her studio exists';
    is state_of('ana@x.test'), 'accepted', 'her place is accepted';
    is $db->query( 'SELECT tenant_id FROM waitlist_entries WHERE email = ?', 'ana@x.test' )->hash->{tenant_id},
        $db->query( q{SELECT id FROM registry.tenants WHERE name = 'Ana Ceramics'} )->array->[0], 'against her studio';
    is remaining(), $before, 'the signup used the offered place, not a new one';
    $t->get_ok("/tenant-signup?place=$token")->status_is(200)->element_exists_not('#signup-place-held', 'a used token holds nothing');
};

subtest 'a declined place is passed on from the first page' => sub {
    my $bo = $WAIT->join_signup( $db, { resource_id => $signup_id, name => 'Bo', email => 'bo@x.test', studio_name => 'Bo Studio' } );
    $WAIT->offer_signup_places( $db, $signup_id );
    my $token = place_token('bo@x.test');
    $t->post_ok( '/tenant-signup' => form => { place => $token, decline => 1 } )->status_is(302);
    is state_of('bo@x.test'), 'left', 'the place is given up';
    $t->get_ok("/tenant-signup?place=$token")->element_exists_not('#signup-place-held');
};

subtest 'the review refuses a walk-in who lost the race' => sub {
    $db->query( q{DELETE FROM waitlist_entries WHERE state IN ('waiting', 'offered')} );
    set_free(5);
    my $review = walk_to_review('Late Kiln');
    like $review, qr{/review\z}, 'the way in was open';
    set_free(0);
    press_review($review);
    $t->status_is(302)->header_like( Location => qr{/review\z} );
    $t->get_ok( $t->tx->res->headers->location )->status_is(200)->content_like( qr/places for new studios have just been taken\. Leave your details on the first page/ );
    is tenant_count('Late Kiln'), 0, 'no studio was made';
};

# A person waiting, offered a place, and the run they carry to the review page.
sub offered_run ( $n, $name ) {
    set_free(10);
    $WAIT->join_signup( $db, { resource_id => $signup_id, name => "Wait $n", email => "w$n\@x.test", studio_name => $name } );
    $WAIT->offer_signup_places( $db, $signup_id );
    my $token = place_token("w$n\@x.test");
    my $review = walk_to_review( $name, { place => $token } );
    like $review, qr{/review\z}, "$name reached the review with a place";
    return ( $review, $token );
}
my $TAKEN_RE = qr/places for new studios have just been taken\. Leave your details on the first page/;

subtest 'the review refuses a place a second run already used' => sub {
    my ( $first, $token ) = offered_run( 1, 'Twin One' );
    my $second = walk_to_review( 'Twin Two', { place => $token } );
    press_review($first);
    $t->status_is(302);
    is tenant_count('Twin One'), 1, 'the first run made its studio';
    press_review($second);
    $t->status_is(302)->header_like( Location => qr{/review\z} );
    $t->get_ok( $t->tx->res->headers->location )->status_is(200)->content_like($TAKEN_RE);
    is tenant_count('Twin Two'), 0, 'the second made none';
};

subtest 'the review refuses a place that lapsed while the run sat there' => sub {
    my ($review) = offered_run( 2, 'Slow Glaze' );
    $db->query( q{UPDATE waitlist_entries SET offer_expires_at = now() - interval '1 minute' WHERE email = 'w2@x.test'} );
    press_review($review);
    $t->status_is(302)->header_like( Location => qr{/review\z} );
    $t->get_ok( $t->tx->res->headers->location )->status_is(200)->content_like($TAKEN_RE);
    is tenant_count('Slow Glaze'), 0, 'no studio was made';
};

subtest 'the review refuses a place given up while the run sat there' => sub {
    my ($review) = offered_run( 3, 'Gone Glaze' );
    $WAIT->find( $db, { email => 'w3@x.test' }, 'id' )->decline_signup($db);
    press_review($review);
    $t->status_is(302)->header_like( Location => qr{/review\z} );
    $t->get_ok( $t->tx->res->headers->location )->status_is(200)->content_like($TAKEN_RE);
    is tenant_count('Gone Glaze'), 0, 'no studio was made';
};

subtest 'the signup resource is registry\'s even from another schema' => sub {
    require Registry::DAO::WorkflowSteps::SignupPlace;
    my $slug = $db->query( q{SELECT slug FROM registry.tenants WHERE name = 'Twin One'} )->array->[0];
    my $path = $db->query('SHOW search_path')->array->[0];
    $db->query( 'SET search_path TO ' . $db->dbh->quote_identifier($slug) . ', registry' );
    my $r = Registry::DAO::WorkflowSteps::SignupPlace->signup_resource($db);
    $db->query("SET search_path TO $path");
    is $r && $r->id, $signup_id, 'found in registry';
};

subtest 'the per-address limit still applies to a waitlisted person' => sub {
    set_free(5);
    $db->query( q{DELETE FROM waitlist_entries} );
    my $e = $WAIT->join_signup( $db, { resource_id => $signup_id, name => 'Cy', email => 'cy@x.test', studio_name => 'Cy Clay' } );
    $WAIT->offer_signup_places( $db, $signup_id );
    my $token = place_token('cy@x.test');
    # A studio already made from this address today.
    $db->query( q{INSERT INTO registry.tenants (name, slug, created_from_ip, created_at) VALUES ('Prior', 'prior_x', '127.0.0.1', now())} );
    local $ENV{MOJO_MODE}   = 'production';
    local $ENV{STRIPE_SECRET_KEY} = $ENV{STRIPE_SECRET_KEY} // 'sk_test_waitlist_not_a_real_key';
    my $review = walk_to_review( 'Cy Clay', { place => $token } );
    press_review($review);
    $t->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->content_like( qr/already been created from this connection/ );
    is tenant_count('Cy Clay'), 0, 'no studio was made';
    is state_of('cy@x.test'), 'offered', 'and the place is still hers';
};

$t_db->cleanup_test_database;
