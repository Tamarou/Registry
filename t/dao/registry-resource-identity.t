#!/usr/bin/env perl
# ABOUTME: A registry resource's name is unique, and any registry offer buying 'email sending' grants it.
# ABOUTME: Pins both rulings, as the platform's rights and allowances are found by resource name.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Offers qw( offer_terms );
use Mojo::JSON qw( true );
use Registry::DAO::Resource;
use Registry::DAO::Offer;
use Registry::DAO::Entitlement;
use Registry::DAO::Tenant;
use Registry::Job::SendNotifications;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

subtest 'registry resource names are unique' => sub {
    throws_ok { Registry::DAO::Resource->create( $db, { name => 'email sending', kind => 'unbounded' } ) }
        qr/resources_registry_name_key.*"email sending"/s, 'a second registry resource of the seeded name is refused';
    throws_ok { Registry::DAO::Resource->create( $db, { name => 'run:offer-publishing', kind => 'unbounded' } ) }
        qr/resources_registry_name_key/, 'so is a second run right';
    my $own = Registry::DAO::Resource->create( $db, { name => 'a new right', kind => 'unbounded' } );
    throws_ok { $db->query( q{UPDATE registry.resources SET name = 'payment processing' WHERE id = ?}, $own->id ) }
        qr/resources_registry_name_key/, 'renaming one onto a taken name is refused';
    lives_ok { $db->query( q{UPDATE registry.resources SET name = 'a renamed right' WHERE id = ?}, $own->id ) }
        'renaming one to a free name is not';
    is $db->query( q{SELECT count(*) FROM registry.resources WHERE name = 'email sending'} )->array->[0], 1,
        'and exactly one registry resource is the platform\'s email sending';

    Registry::DAO::Tenant->create( $db, { name => 'Twin House', slug => 'twin_house' } );
    $db->query( 'SELECT clone_schema(dest_schema => ?)', 'twin_house' );
    my $studio = Registry::DAO->new( url => $dao->url, schema => 'twin_house' )->db;
    lives_ok { Registry::DAO::Resource->create( $studio, { name => 'Seats', kind => 'unbounded' } ) for 1 .. 2 }
        'a studio may name two of its own resources alike';
    lives_ok { Registry::DAO::Resource->create( $studio, { name => 'email sending', kind => 'unbounded' } ) }
        'even as the platform\'s: it grants nothing, only registry rows count';
};

# A registry offer, other than the seeded one, buying 'email sending' with $policies; held by a new tenant.
my $n = 0;
sub tenant_with_email ( $allowances ) {
    my $slug   = 'mail_' . ++$n;
    my $tenant = Test::Registry::Fixtures::create_tenant( $db, { name => "Studio $slug", slug => $slug } );
    my ($email) = $db->select( 'registry.resources', 'id', { name => 'email sending' } )->arrays->flatten->each;
    my $version = Registry::DAO::Offer->create( $db, { name => "Mail offer $n" } )->draft( $db, offer_terms( $email,
        policies => { refund => { kind => 'none' }, ( $allowances ? ( allowances => $allowances ) : () ) } ) )->publish($db);
    Registry::DAO::Entitlement->create( $db, {
        holder_tenant_id => $tenant->id, offer_version_id => $version->id,
        payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z' } );
    return $dao->connect_schema($slug)->db;
}

subtest 'any registry offer buying email sending grants it' => sub {
    my $open = tenant_with_email(undef);
    ok !defined Registry::Job::SendNotifications->send_allowance( $open, 'mail_1' ),
        'one with no allowance lifts the cap';
    my $capped = tenant_with_email( [ { resource => 'email sending', labels => { bulk => true }, units => 7 } ] );
    is Registry::Job::SendNotifications->send_allowance( $capped, 'mail_2' ), 7,
        'one with an allowance sets the cap at that';
};

done_testing;
