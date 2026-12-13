#!/usr/bin/env perl
# ABOUTME: Playwright test helper for passkey journeys: a platform admin, or a tenant's staff member with a loopback OAuth client.
# ABOUTME: Prints JSON with the email, a login token, and for a tenant its slug and the client id.
use 5.42.0;
use experimental 'signatures';
use lib qw(lib t/lib);

use Registry::DAO;
use Registry::DAO::User;
use Registry::DAO::Tenant;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::OAuthClient;
use Test::Registry::Connector qw( connector_tenant );
use JSON::PP qw(encode_json);

my $dao = Registry::DAO->new( url => $ENV{DB_URL} // die "DB_URL required\n" );
my $db  = $dao->db;

# Chromium and Firefox runs seed one database, so every name is unique.
my $ts = time() . '_' . $$;

sub token ( $db, $user_id ) {
    my ( undef, $plaintext ) = Registry::DAO::MagicLinkToken->generate( $db, { user_id => $user_id, purpose => 'login', expires_in => 24 } );
    return $plaintext;
}

if ( ( $ARGV[0] // '' ) eq 'tenant' ) {
    my $slug   = "pk$ts" =~ s/_/x/gr;
    my $member = connector_tenant( $dao, $slug );
    my $tdb    = $dao->connect_schema($slug)->db;
    my $client = Registry::DAO::OAuthClient->register( $tdb,
        { client_name => 'Claude', redirect_uris => ['http://127.0.0.1:3001/mcp-callback'] } );
    print encode_json( {
        tenant    => $slug,
        email     => $member->{staff}->email,
        user_id   => $member->{staff}->id,
        token     => token( $tdb, $member->{staff}->id ),
        client_id => $client->id,
    } );
    exit;
}

my $admin = Registry::DAO::User->create( $db, {
    username => "passkey_pw_$ts", email => "passkey_pw_${ts}\@test.com", name => 'Passkey User', user_type => 'admin',
} );
Registry::DAO::Tenant->platform($db)->add_user( $db, $admin, 0, $admin->user_type );
print encode_json( { email => $admin->email, user_id => $admin->id, token => token( $db, $admin->id ) } );
