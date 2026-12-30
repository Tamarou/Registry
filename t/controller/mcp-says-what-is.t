#!/usr/bin/env perl
# ABOUTME: What somebody reads who follows the guide and sets a program up in conversation: each page and each answer is true.
# ABOUTME: What is not published, not saved or in the past is said to be so, in the browser too.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use utf8;
use lib qw( lib t/lib );

use Test::More;
use Test::Registry::Conversation;
use Test::Registry::DB;

my $test_db = Test::Registry::DB->new;
$ENV{DB_URL} = $test_db->uri;
local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $c  = Test::Registry::Conversation->new( dao => $test_db->db );
my $db = $c->db;

subtest 'a price that is published is not on sale before its program is' => sub {
    my $told = $c->talk( admin => $c->start( admin => 'session-setup' ), $c->program('Truth week') );
    is $told->{step}, 'complete', 'the price is published';
    my $text = sub { return $c->status( admin => $told )->{text} };
    my $no   = q{Families cannot choose it yet: the program "Program 1" is not published. A person publishes it on the dashboard: under Program Overview, choose All, then Publish at that program.};
    my $yes  = q{The program "Program 1" is published, so families can choose this price for each session it covers that is published too.};
    my $pay  = 'Families can pay only once your Stripe account is ready. A person sets that up under Payments.';
    my $says = sub ( $what, @lines ) {
        my $page = $text->();
        $c->browser('admin')->get_ok( "/session-setup/$told->{run}/complete" => $c->host('admin') )->status_is(200)
            ->tap( sub { my $seen = $_->tx->res->dom->at('#workflow-content')->all_text =~ s/\s+/ /gr; like $seen, qr/\Q$_\E/, "$what, in the browser" for @lines } );
        like $page, qr/\Q$_\E/, $what for @lines;
        my %is = map { $_ => 1 } @lines;
        unlike $page, qr/\Q$_\E/, '... and not the other' for grep { !$is{$_} } $no, $yes, $pay;
    };
    $says->( 'a draft, and no Stripe', $no, $pay );
    my $id = $db->query(q{SELECT id FROM projects WHERE name = 'Program 1'})->array->[0];
    $c->browser('admin')->get_ok( '/admin/dashboard/program_overview?range=all' => $c->host('admin') )->status_is(200)->element_exists( qq{form.publish-toggle[hx-post="/admin/programs/$id/status"]}, 'the button is there' );
    $db->query( q{UPDATE projects SET status = 'published' WHERE id = ?}, $id );
    $says->( 'published, and no Stripe', $yes, $pay );
    $db->query(q{UPDATE registry.tenants SET stripe_connect_account_id = 'acct_talks', stripe_charges_enabled = true, stripe_details_submitted = true WHERE slug = 'talks'});
    $says->( 'published, and Stripe is ready', $yes );
    $db->query( q{UPDATE projects SET status = 'draft' WHERE id = ?}, $id );
    $says->( 'a draft, and Stripe is ready', $no );
    $db->query(q{UPDATE registry.tenants SET stripe_connect_account_id = NULL WHERE slug = 'talks'});
};

subtest 'an earlier step that a later page corrects' => sub {
    my %attic = ( name => 'Attic', street_address => '1 Main St', city => 'Albany', state => 'NY', postal_code => '12207', capacity => 5, time_zone => 'America/New_York' );
    my $at    = $c->submit( admin => $c->start( admin => 'location-management' ), {}, option => 'Create New Location' );
    my $stop  = $c->submit( admin => $at, \%attic );
    is $stop->{step}, 'select-contact', 'the details are answered';
    my $link = "http://talks.localhost/location-management/$at->{run}/location-details";
    my $told = $c->submit( admin => $at, { capacity => 7 } );
    is_deeply $told->{errors}, [ 'Nothing was submitted: the run has passed the step "Details", and what was answered there cannot be changed from here. An earlier call may have given these answers already. '
        . "The person can still change it in Registry, before they answer the step \"Contact\": $link. Check with the person before you go on." ], 'it says how';
    is $told->{outcome}, 'stopped', 'and where the run stands';
    my $browser = $c->browser('admin');
    $browser->get_ok( $link =~ s{\Ahttp://[^/]+}{}r => $c->host('admin') )->status_is(200)->element_exists( 'input[name="capacity"][value="5"]', 'the link shows what was answered' );
    $browser->post_ok( $link =~ s{\Ahttp://[^/]+}{}r => $c->host('admin') => form => { %attic, capacity => 7 } )->status_is(302);
    is $db->query( q{SELECT data->'location_pending'->>'capacity' FROM workflow_runs WHERE id = ?}, $at->{run} )->array->[0], 7, 'and changes it';
};

done_testing;
