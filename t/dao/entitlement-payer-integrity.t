#!/usr/bin/env perl
# ABOUTME: An entitlement's payer is someone other than its holder, and a child's always names one.
# ABOUTME: Its period's bounds carry a UTC offset, so the session's time zone never decides when it starts.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Test::Registry::DB;
use Test::Registry::Offers qw( offer_terms );
use Registry::DAO::Resource;
use Registry::DAO::Offer;
use Registry::DAO::Entitlement;
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

Registry::DAO::Tenant->create( $db, { name => 'Payer House', slug => 'payer_house' } );
$db->query( 'SELECT clone_schema(dest_schema => ?)', 'payer_house' );
my $studio = Registry::DAO->new( url => $dao->url, schema => 'payer_house' )->db;

my $n = 0;
sub person ( $handle, $name = 'p' . ++$n ) {
    return $handle->insert( 'users', { username => "$name-" . ++$n }, { returning => 'id' } )->hash->{id};
}

sub child ( $handle, $parent_id ) {
    return $handle->insert( 'family_members',
        { family_id => $parent_id, child_name => 'Kit' . ++$n, birth_date => '2018-05-01' },
        { returning => 'id' } )->hash->{id};
}

sub version ( $handle ) {
    my $resource = Registry::DAO::Resource->create( $handle, { name => 'Seats ' . ++$n, kind => 'finite', capacity => 10 } );
    return Registry::DAO::Offer->create( $handle, { name => 'Offer ' . ++$n } )
        ->draft( $handle, offer_terms( $resource->id ) )->publish($handle);
}

sub entitle ( $handle, $version, %row ) {
    return Registry::DAO::Entitlement->create( $handle, {
        offer_version_id => $version->id, payment_plan_id => 'pay', starts_at => '2026-12-01T00:00:00Z', %row,
    } );
}

for my $where ( [ registry => $db ], [ payer_house => $studio ] ) {
    my ( $name, $handle ) = @$where;
    my $version = version($handle);

    subtest "$name: a child held entitlement names a payer" => sub {
        my $parent = person($handle);
        my $kid    = child( $handle, $parent );
        throws_ok { entitle( $handle, $version, holder_family_member_id => $kid ) }
            qr/entitlements_child_has_payer/, 'no payer is refused';
        lives_ok { entitle( $handle, $version, holder_family_member_id => $kid, payer_user_id => $parent ) }
            'a payer is accepted';
    };

    subtest "$name: the payer is never the holder" => sub {
        my $sam = person($handle);
        throws_ok { entitle( $handle, $version, holder_user_id => $sam, payer_user_id => $sam ) }
            qr/entitlements_payer_not_holder/, 'a person paying for themselves is refused';
        lives_ok { entitle( $handle, $version, holder_user_id => $sam ) } 'no payer is fine for a person';
        lives_ok { entitle( $handle, version($handle), holder_user_id => $sam, payer_user_id => person($handle) ) }
            'someone else paying is fine';
    };
}

subtest 'bounds without a UTC offset are refused' => sub {
    my $version = version($studio);
    my $sam     = person($studio);
    throws_ok { entitle( $studio, $version, holder_user_id => $sam, starts_at => '2026-12-01 00:00:00' ) }
        qr/starts_at.*offset/, 'a starts_at with no offset';
    throws_ok { entitle( $studio, $version, holder_user_id => $sam, ends_at => '2027-12-01T00:00:00' ) }
        qr/ends_at.*offset/, 'an ends_at with no offset';
    throws_ok { entitle( $studio, $version, holder_user_id => $sam, starts_at => undef ) }
        qr/starts_at/, 'a missing starts_at is still refused';
    throws_ok { entitle( $studio, $version, holder_user_id => $sam, starts_at => '2026-12-01' ) }
        qr/starts_at.*offset/, 'a date alone is not a time with an offset (its -01 is a day)';
    my $e;
    lives_ok { $e = entitle( $studio, $version, holder_user_id => $sam, ends_at => '2027-12-01 00:00:00+10' ) }
        'a numeric offset is accepted';
    lives_ok { entitle( $studio, version($studio), holder_user_id => $sam, starts_at => 'now', ends_at => '2027-12-01T00:00:00Z' ) }
        'now and Z are accepted';

    throws_ok { Registry::DAO::Entitlement->in_effect_at( $studio, '2026-12-05 00:00:00' ) }
        qr/offset/, 'in_effect_at refuses a time with no offset';
    lives_ok { Registry::DAO::Entitlement->in_effect_at( $studio, '2026-12-05T00:00:00Z' ) } 'and takes one with';
    throws_ok { $e->is_in_effect( $studio, '2026-12-05 00:00:00' ) }
        qr/offset/, 'is_in_effect refuses a time with no offset';
    lives_ok { $e->is_in_effect( $studio, '2026-12-05T00:00:00+00:00' ) } 'and takes one with';
    lives_ok { $e->is_in_effect($studio) } 'no time means now';
};

done_testing;
