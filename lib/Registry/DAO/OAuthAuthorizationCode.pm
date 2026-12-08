# ABOUTME: A one-time OAuth authorization code (60 s, PKCE S256) that a client redeems for a grant.
# ABOUTME: Redeeming consumes the code in one UPDATE; replaying a consumed code revokes the grant it started.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::DAO::OAuthAuthorizationCode :isa(Registry::DAO::Object) {
    use Carp qw(croak);
    use Crypt::URandom qw(urandom);
    use MIME::Base64 qw(encode_base64url);
    use Digest::SHA qw(sha256 sha256_hex);
    use Registry::DAO::OAuthClient;
    use Registry::DAO::OAuthToken;

    field $id :param :reader;
    field $code_hash :param :reader;
    field $client_id :param :reader;
    field $user_id :param :reader;
    field $tenant_id :param :reader;
    field $redirect_uri :param :reader;
    field $code_challenge :param :reader;
    field $scopes :param :reader;
    field $resource :param :reader;
    field $expires_at :param :reader;
    field $consumed_at :param :reader = undef;
    field $created_at :param :reader;

    sub table { 'oauth_authorization_codes' }

    sub refuse ( $error, $sentence ) { Registry::DAO::OAuthClient::Refused->throw( $error, $sentence ) }

    sub issue ( $class, $db, $args ) {
        $db = $db->db if $db isa Registry::DAO;
        # A plain challenge (the verifier itself) has this shape too; redeem refuses it, as sha256(verifier) never equals it.
        refuse( invalid_request => 'code_challenge must be a base64url SHA-256 (S256).' )
            unless defined $args->{code_challenge} && $args->{code_challenge} =~ /\A[A-Za-z0-9_-]{43}\z/;
        my $plaintext = 'roc_' . encode_base64url( urandom(32) );
        $class->create( $db, {
            code_hash => sha256_hex($plaintext),
            ( map { $_ => $args->{$_} } qw( client_id user_id tenant_id redirect_uri code_challenge scopes resource ) ),
            expires_at => \q{now() + interval '60 seconds'},
        } );
        return $plaintext;
    }

    sub redeem ( $class, $db, $plaintext, $args ) {
        $db = $db->db if $db isa Registry::DAO;
        my $verifier = $args->{code_verifier};
        refuse( invalid_grant => 'The code verifier is malformed.' )
            unless defined $verifier && !ref $verifier && $verifier =~ /\A[A-Za-z0-9\-._~]{43,128}\z/;
        refuse( invalid_grant => 'The code is not valid.' ) unless defined $plaintext && !ref $plaintext;

        # The grant's first tokens are issued in the caller's transaction, so a replay cannot miss them.
        croak 'redeem needs a transaction opened by its caller' if $db->dbh->{AutoCommit};
        # Every condition is in the one UPDATE, so a mismatch consumes nothing and two racing callers cannot both win.
        my $row = $db->query( q{
            UPDATE oauth_authorization_codes SET consumed_at = now()
             WHERE code_hash = ? AND consumed_at IS NULL AND expires_at > now()
               AND client_id::text = ? AND redirect_uri = ? AND tenant_id::text = ? AND code_challenge = ?
               AND (?::text IS NULL OR resource = ?)
            RETURNING id, user_id, scopes, resource
        }, sha256_hex($plaintext), ( map { $_ // '' } @$args{qw( client_id redirect_uri tenant_id )} ),
           encode_base64url( sha256($verifier) ), ( $args->{resource} ) x 2 )->hash;
        if ($row) {
            return { grant_id => $row->{id}, map { $_ => $row->{$_} } qw( user_id scopes resource ) };
        }

        # A replay with wrong parameters made while the first exchange is still uncommitted finds no consumed row, so it
        # revokes nothing. That is acceptable: such a caller does not hold the parameters, so it cannot redeem either.
        # A consumed code presented again: whoever holds its tokens lost them.
        my $replayed = $db->query( q{SELECT id FROM oauth_authorization_codes WHERE code_hash = ? AND consumed_at IS NOT NULL},
            sha256_hex($plaintext) )->array;
        if ($replayed) {
            Registry::DAO::OAuthToken->lock_grant( $db, $replayed->[0] );
            $db->query( q{UPDATE oauth_tokens SET revoked_at = now() WHERE grant_id = ? AND revoked_at IS NULL}, $replayed->[0] );
        }
        refuse( invalid_grant => 'The code is not valid.' );
    }
}

1;
