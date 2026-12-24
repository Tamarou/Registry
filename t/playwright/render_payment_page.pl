#!/usr/bin/env perl
# ABOUTME: Prints a real payment page with Stripe's form on it, for browser tests that have no Stripe key: the running server shows
# ABOUTME: that form only after Stripe makes a payment. Usage: <template> <app address> <stripe account> <client secret> [fragment]
use 5.42.0;
use warnings;
use lib qw(lib);

my ( $template, $address, $account, $secret, $fragment ) = @ARGV;
die "usage: $0 <template> <app address> <stripe account> <client secret> [fragment]\n" unless $secret;
die "DB_URL required\n" unless $ENV{DB_URL};

# A dummy, set before the app loads: no key from the environment ever reaches the page.
BEGIN { $ENV{STRIPE_PUBLISHABLE_KEY} = 'pk_test_dummy' }

use Mojo::DOM;
use Mojo::URL;
use Mojo::Util qw( encode );
use Registry;

my $app = Registry->new;
my $dao = $app->dao;
my $db  = $dao->db;

my ($slug) = split m{/}, $template;
my $workflow = $dao->find( Workflow => { slug => $slug } ) or die "no workflow $slug\n";
my $run = $workflow->new_run($db);
$run->update_data( $db, { owed_payment => { description => 'One seat', amount_cents => 5000 } } );

# The request came to the app's own address, so the address Stripe returns to is there as well.
my $c = $app->build_controller;
$c->req->url->base( Mojo::URL->new($address) );
$c->req->headers->host( Mojo::URL->new($address)->host_port );

my $html = $c->render_to_string(
    template    => $template,
    workflow    => $slug,
    run         => $run,
    action      => '/',
    change_hold => { charge_cents => 5000 },
    step_data   => { show_stripe_form => 1, stripe_account => $account, client_secret => $secret },
);
# What the layout wraps, as an HTMX swap would bring it.
$html = Mojo::DOM->new($html)->at('#workflow-content')->content if ( $fragment // '' ) eq 'fragment';
print encode( 'UTF-8', $html );
