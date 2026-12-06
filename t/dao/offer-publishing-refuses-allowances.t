#!/usr/bin/env perl
# ABOUTME: Republishing through offer-publishing is refused for an offer whose published version carries allowances or meters.
# ABOUTME: The workflow has no screen for them, so a new version would silently drop them; nothing is published.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( import_all_workflows join_tenant publish_offer );
use Registry::DAO::Offer;
use Registry::DAO::OfferVersion;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
import_all_workflows($dao);
Test::Registry::Fixtures::create_tenant( $dao, { name => 'Clay Studio', slug => 'clay_studio' } );
my $tdao = $dao->connect_schema('clay_studio');
my $tdb  = $tdao->db;
import_all_workflows($tdao);
my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'clay_admin', name => 'Clay Admin', email => 'admin@clay.test', user_type => 'admin' } );
join_tenant( $dao, $admin, 'admin', 'clay_studio' );

my $n = 0;
my %PRICE = ( 'offer-price' => { price_cents => 2500, currency => 'USD', units_per_acceptance => 1, per_booking_cap => 1 } );
# A published offer whose current version carries $extra: more terms than the workflow has screens for.
sub offer_with ( %extra ) {
    my $resource = Test::Registry::Fixtures::create_resource( $tdb, { name => 'Seats ' . ++$n, kind => 'finite', capacity => 10 } );
    my $v1 = publish_offer( $dao, 'clay_studio', $admin,
        { %PRICE, 'offer-basics' => { resource_id => $resource->id, offer_name => "Offer $n" } } );
    my $policies = { $v1->policies->%*, ( $extra{allowances} ? ( allowances => [ { resource => $resource->name, units => 5 } ] ) : () ) };
    my $v2 = Registry::DAO::OfferVersion->draft( $tdb, $v1->offer_id, {
        resource_id => $resource->id, policies => $policies,
        ( map { $_ => $v1->$_ } qw( price_cents currency units_per_acceptance per_booking_cap ) ),
        payment_plans => [ { id => 'one_time', kind => 'one_time' } ],
        meters        => $extra{meters} ? [ { meter_key => 'email_sends', unit_price_cents => 0 } ] : [],
    } )->publish($tdb);
    return ( $resource, $v2 );
}

for my $case ( [ allowances => 'an allowance' ], [ meters => 'a meter' ] ) {
    my ( $kind, $what ) = @$case;
    subtest "an offer with $what is not republished" => sub {
        my ( $resource, $v2 ) = offer_with( $kind => 1 );
        my $version = sub { Registry::DAO::Offer->find( $tdb, { id => $v2->offer_id } )->current_version($tdb)->id };
        my $count   = sub { $tdb->query( 'SELECT count(*) FROM offer_versions WHERE offer_id = ?', $v2->offer_id )->array->[0] };
        my $before  = $count->();
        eval { publish_offer( $dao, 'clay_studio', $admin,
            { %PRICE, 'offer-basics' => { resource_id => $resource->id, offer_id => $v2->offer_id } } ) };
        like $@, qr/allowances or meters that this workflow cannot edit/, 'it is refused, saying why';
        is $version->(), $v2->id, 'its published version is unchanged';
        is $count->(), $before, 'and no version was drafted';
    };
}

subtest 'an offer with neither is republished as before' => sub {
    my $resource = Test::Registry::Fixtures::create_resource( $tdb, { name => 'Plain seats', kind => 'finite', capacity => 10 } );
    my $v1 = publish_offer( $dao, 'clay_studio', $admin,
        { %PRICE, 'offer-basics' => { resource_id => $resource->id, offer_name => 'Plain' } } );
    my $v2 = publish_offer( $dao, 'clay_studio', $admin,
        { %PRICE, 'offer-basics' => { resource_id => $resource->id, offer_id => $v1->offer_id } } );
    is $v2->version, $v1->version + 1, 'a new version is published';
};

done_testing;
