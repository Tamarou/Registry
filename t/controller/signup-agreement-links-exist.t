#!/usr/bin/env perl
# ABOUTME: Tenant signup takes agreement by the button: the sentence beside it names the Terms, and creating the studio accepts them.
# ABOUTME: Every document that sentence links must exist and be served, so nobody agrees to a page they cannot read.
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

my $dom     = Mojo::DOM->new( Mojo::File->new('templates/tenant-signup/review.html.ep')->slurp );
my $actions = $dom->at('.form-actions') // die 'no form actions on the review step';
my $notice  = $actions->at('.terms-text') // die 'no agreement sentence beside the button';

subtest 'agreement is taken by the button, not a checkbox' => sub {
    like $notice->all_text, qr/By creating your studio, you agree to the\s+Terms of Service/,
        'the sentence beside the button says what pressing it agrees to';
    ok !$dom->at('input[type="checkbox"][name="terms_accepted"]'), 'no checkbox stands between the person and the button';
    ok $actions->at('input[type="hidden"][name="terms_accepted"][value="1"]'), 'the button\'s form records the acceptance';
    ok !defined $actions->at('#create-studio')->attr('disabled'), 'the button is not disabled waiting for a tick';
};

subtest 'every document the agreement links exists' => sub {
    my @links = $notice->find('a[href]')->map( attr => 'href' )->each;
    ok @links, 'the sentence links what it asks a person to accept';
    $t->get_ok($_)->status_is( 200, "$_ exists, so a person can read what they agree to" ) for @links;
};

done_testing;
