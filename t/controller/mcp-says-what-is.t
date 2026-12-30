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

done_testing;
