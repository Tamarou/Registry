# ABOUTME: Test helpers for the Claude connector's OAuth tokens: ageing a rotation without sleeping.
# ABOUTME: Test-only, so nothing here reaches lib/.
use 5.42.0;
use warnings;

package Test::Registry::Connector;

use Digest::SHA qw( sha256_hex );
use Exporter 'import';
use Registry::DAO::OAuthToken;

our @EXPORT_OK = qw( rotated_seconds_ago );

# Sets the refresh token's rotated_at to now() - $seconds, in the caller's transaction,
# so the DAO's own now() comparison sees exactly that age.
sub rotated_seconds_ago ( $db, $refresh_plaintext, $seconds ) {
    my $token = Registry::DAO::OAuthToken->find( $db, { token_hash => sha256_hex($refresh_plaintext) } )
        or die 'rotated_seconds_ago: no such token';
    $token->update( $db, { rotated_at => \[ q{now() - interval '1 second' * ?}, $seconds ] } );
}

1;
