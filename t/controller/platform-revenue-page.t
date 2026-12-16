#!/usr/bin/env perl
# ABOUTME: The platform revenue page's wording about what its total covers, and what it says of a tenant whose terms it cannot read.
# ABOUTME: Real pages over HTTP, real tenants and entitlements; nothing is stubbed.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::PricingProbe qw( give_tenant_terms with_tenant_plan without_rate_check );
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
# The platform screens are page workflows, served from registry's rows.
import_all_workflows($dao);
my $alex    = Registry::DAO::Tenant->platform($db)->primary_user($db);

Test::Registry::Fixtures::create_tenant( $db, { name => 'Clean Studio', slug => 'clean_studio' } );
give_tenant_terms( $db, 'clean_studio', { rate => '0.025' } );

my $t = Test::Registry::Mojo->new('Registry');
my @logged;
$t->app->log->unsubscribe('message');
$t->app->log->level('info');
$t->app->log->on( message => sub ( $log, $level, @lines ) { push @logged, "$level: @lines" } );
$t->app->helper( dao => sub { $dao } );
authenticate_as( $t, $alex );

subtest 'a page with nothing missing says every settled charge is accounted for' => sub {
    $t->get_ok('/platform-revenue')->status_is(200)
      ->content_like( qr/Every settled charge is accounted for\./,
          'refunded and refund-pending charges count, so "completed" would understate it' )
      ->content_unlike( qr/Every completed charge/, 'and the old wording is gone' );
};

subtest 'a tenant whose linked rate is malformed is flagged as unreadable terms' => sub {
    without_rate_check( $db, sub { with_tenant_plan( $db, 'clean_studio', { rate => '0.00125' }, sub {
        @logged = ();
        my $page = $t->get_ok('/platform-revenue')->status_is(200)->tx->res->dom;
        my $row  = $page->at('tr[data-slug="clean_studio"]');

        ok $row->at('[data-terms="unreadable"]'), 'the row carries the unreadable flag';
        like $row->all_text, qr/unreadable terms/, 'and says so in words';
        like $row->all_text, qr/4 decimal/, 'with the reason the resolver gave';
        unlike $row->all_text, qr/\bnone\b|no rate declared/,
            'rather than printing "none" or "no rate declared", which read as a real gap';
        ok !$row->at('[data-rate]'), 'and no rate is quoted for it';

        ok scalar( grep { /warn: .*clean_studio.*4 decimal/ } @logged ),
            'and it is logged as a warning naming the tenant and the reason' or diag explain \@logged;

        @logged = ();
        $t->get_ok('/platform-tenants')->status_is(200)
          ->content_like( qr/platform terms are unreadable: .*4 decimal/, 'the fleet shows it too' );
        ok scalar( grep { /warn: .*clean_studio.*4 decimal/ } @logged ),
            'and logs it' or diag explain \@logged;
    } ) } );
};

subtest 'a tenant with readable terms is not flagged' => sub {
    @logged = ();
    my $row = $t->get_ok('/platform-revenue')->tx->res->dom->at('tr[data-slug="clean_studio"]');
    ok !$row->at('[data-terms="unreadable"]'), 'no flag';
    ok $row->at('[data-rate="2.5"]'), 'the rate is shown';
    ok !scalar( grep { /unreadable/ } @logged ), 'and nothing is logged';
};

subtest 'a rate is quoted as the operator declared it, not as a float' => sub {
    for my $case ( [ '0.1234', '12.34' ], [ '0.07', '7' ] ) {
        my ( $rate, $pct ) = @$case;
        with_tenant_plan( $db, 'clean_studio', { rate => $rate }, sub {
            my $span = $t->get_ok('/platform-revenue')->tx->res->dom->at('tr[data-slug="clean_studio"] [data-rate]');
            is $span->attr('data-rate'), $pct,     "$rate is data-rate $pct, exactly";
            is $span->text,              "$pct%", "and reads $pct%, with no digits dropped";
        } );
    }
};

done_testing;
