#!/usr/bin/env perl
# ABOUTME: Every document tenant signup asks a person to agree to must exist and be served.
# ABOUTME: Reads the agreement on the review step and fetches each page it links.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::File;
use Mojo::DOM;
use Test::Registry::Mojo;
use Test::Registry::DB;

my $tdb = Test::Registry::DB->new;
my $t   = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $tdb->db } );

# The agreement as written in the template: the checkbox's label and the alert
# shown when it is left unticked.
my $page  = Mojo::File->new('templates/tenant-signup/review.html.ep')->slurp;
my $label = Mojo::DOM->new($page)->at('.terms-text') // die 'no agreement label on the review step';
my @links = $label->find('a[href]')->map( attr => 'href' )->each;

ok @links, 'the agreement links the documents it asks a person to accept';
for my $href (@links) {
    $t->get_ok($href)->status_is( 200, "$href exists, so a person can read what they agree to" );
}

my ($alert) = $page =~ /alert\('(Please accept[^']*)'\)/;
ok $alert, 'the unticked-box alert is found';
for my $named ( grep { $alert =~ /\Q$_\E/ } q{Terms of Service}, q{Privacy Policy} ) {
    like $label->all_text, qr/\Q$named\E/, "the alert names only what the agreement links: $named";
}

done_testing;
