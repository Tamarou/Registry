# ABOUTME: An OAuth access or refresh token for the Claude connector, stored as a hash and tied to a grant.
# ABOUTME: Refresh tokens rotate with a 30 second grace for a lost response; any later reuse revokes the whole grant.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::DAO::OAuthToken :isa(Registry::DAO::Object) {
    use Crypt::URandom qw(urandom);
    use MIME::Base64 qw(encode_base64url);
    use Digest::SHA qw(sha256_hex);
    use Registry::DAO::OAuthClient;

    field $id :param :reader;
    field $token_hash :param :reader;
    field $kind :param :reader;
    field $grant_id :param :reader;
    field $client_id :param :reader;
    field $user_id :param :reader;
    field $tenant_id :param :reader;
    field $scopes :param :reader;
    field $resource :param :reader;
    field $expires_at :param :reader;
    field $rotated_at :param :reader = undef;
    field $revoked_at :param :reader = undef;
    field $last_used_at :param :reader = undef;
    field $created_at :param :reader;

    sub table { 'oauth_tokens' }

    my $UUID = qr/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i;

    sub refuse () { Registry::DAO::OAuthClient::Refused->throw( invalid_grant => 'The token is not valid.' ) }

    sub _uuid ($v) { defined $v && !ref $v && $v =~ $UUID }

    sub issue_pair ( $class, $db, $args ) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my %pair = ( token_type => 'Bearer', expires_in => 3600, scope => join ' ', $args->{scopes}->@* );
        for my $k ( [ access => 'roa_', q{now() + interval '1 hour'} ], [ refresh => 'ror_', q{now() + interval '30 days'} ] ) {
            my ( $kind, $prefix, $ttl ) = @$k;
            my $plaintext = $prefix . encode_base64url( urandom(32) );
            $class->create( $db, {
                token_hash => sha256_hex($plaintext), kind => $kind, expires_at => \$ttl,
                map { $_ => $args->{$_} } qw( grant_id client_id user_id tenant_id scopes resource ),
            } );
            $pair{"${kind}_token"} = $plaintext;
        }
        $tx->commit if $tx;
        return { access_token => delete $pair{access_token}, refresh_token => delete $pair{refresh_token}, %pair };
    }

    sub authenticate ( $class, $db, $plaintext, $tenant_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return undef unless defined $plaintext && !ref $plaintext && _uuid($tenant_id);
        my $row = $db->query( q{
            UPDATE oauth_tokens SET last_used_at = now()
             WHERE token_hash = ? AND kind = 'access' AND revoked_at IS NULL AND expires_at > now() AND tenant_id = ?
            RETURNING *
        }, sha256_hex($plaintext), $tenant_id )->expand->hash;
        return $row ? $class->new( $row->%* ) : undef;
    }

    # The person behind any token row with this plaintext, whatever its state. For counting requests only; it authenticates nothing.
    sub owner_of ( $class, $db, $plaintext ) {
        $db = $db->db if $db isa Registry::DAO;
        return undef unless defined $plaintext && !ref $plaintext;
        my $row = $db->query( 'SELECT user_id FROM oauth_tokens WHERE token_hash = ?', sha256_hex($plaintext) )->hash;
        return $row ? $row->{user_id} : undef;
    }

    # Every path that issues into or revokes a grant takes this first, so none acts on a snapshot a rival is about to outdate.
    # It is held to the end of the transaction, so the caller must be in one.
    sub lock_grant ( $class, $db, $grant_id ) {
        $db->query( q{SELECT pg_advisory_xact_lock(hashtextextended('oauth-grant:' || ?::text, 0))}, $grant_id );
    }

    sub _revoke_grant ( $db, $grant_id ) {
        $db->query( q{UPDATE oauth_tokens SET revoked_at = now() WHERE grant_id = ? AND revoked_at IS NULL}, $grant_id )->rows;
    }

    sub rotate ( $class, $db, $plaintext, $who ) {
        $db = $db->db if $db isa Registry::DAO;
        refuse() unless defined $plaintext && !ref $plaintext && _uuid( $who->{client_id} ) && _uuid( $who->{tenant_id} );

        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        # A grant's rotations take turns: a lock on one token row would not stop a retry of R0 racing the exchange of R1.
        # Nothing about the grant is read until the lock is held, so in_grace and exchanged below see every commit before it.
        my $grant = $db->query( q{SELECT grant_id FROM oauth_tokens WHERE token_hash = ? AND kind = 'refresh'}, sha256_hex($plaintext) )->array;
        refuse() unless $grant;
        $class->lock_grant( $db, $grant->[0] );
        my $old = $db->query( q{
            SELECT *, expires_at > now() AS live,
                   rotated_at IS NOT NULL AND now() < rotated_at + interval '30 seconds' AS in_grace,
                   EXISTS (SELECT 1 FROM oauth_tokens o WHERE o.grant_id = t.grant_id AND o.kind = 'refresh'
                              AND o.id <> t.id AND o.rotated_at >= t.rotated_at) AS exchanged
              FROM oauth_tokens t WHERE token_hash = ? AND kind = 'refresh' FOR UPDATE
        }, sha256_hex($plaintext) )->expand->hash;

        refuse()
            unless $old && $old->{live} && !$old->{revoked_at}
            && $old->{client_id} eq $who->{client_id} && $old->{tenant_id} eq $who->{tenant_id};

        my $won = !$old->{rotated_at} && $db->query(
            q{UPDATE oauth_tokens SET rotated_at = now() WHERE id = ? AND rotated_at IS NULL AND revoked_at IS NULL RETURNING id},
            $old->{id} )->hash;
        if ( !$won && !( $old->{in_grace} && !$old->{exchanged} ) ) {
            _revoke_grant( $db, $old->{grant_id} );    # a reuse: the whole grant goes, and the revocation is kept
            $tx->commit if $tx;
            refuse();
        }

        # Retire the pair the last exchange bought. Rotated refresh tokens stay unrevoked: presenting one is how a reuse is seen.
        $db->query( q{UPDATE oauth_tokens SET revoked_at = now() WHERE grant_id = ? AND revoked_at IS NULL AND rotated_at IS NULL},
            $old->{grant_id} );
        my $pair = $class->issue_pair( $db, { map { $_ => $old->{$_} } qw( grant_id client_id user_id tenant_id scopes resource ) } );
        $tx->commit if $tx;
        return $pair;
    }

    sub revoke_presented ( $class, $db, $plaintext, $client_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return 0 unless defined $plaintext && !ref $plaintext && _uuid($client_id);
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my $row = $db->query( q{SELECT grant_id FROM oauth_tokens WHERE token_hash = ? AND client_id = ?},
            sha256_hex($plaintext), $client_id )->hash;
        $class->lock_grant( $db, $row->{grant_id} ) if $row;
        _revoke_grant( $db, $row->{grant_id} ) if $row;
        $tx->commit if $tx;
        return $row ? 1 : 0;
    }

    sub revoke_grant ( $class, $db, $grant_id, $user_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return 0 unless _uuid($grant_id) && _uuid($user_id);
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        $class->lock_grant( $db, $grant_id );
        my $n = $db->query( q{UPDATE oauth_tokens SET revoked_at = now() WHERE grant_id = ? AND user_id = ? AND revoked_at IS NULL},
            $grant_id, $user_id )->rows;
        $tx->commit if $tx;
        return $n;
    }

    sub grants_for_user ( $class, $db, $user_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return [] unless _uuid($user_id);
        # A rotated refresh token has a successor, so each grant lists once.
        return $db->query( q{
            SELECT t.grant_id, t.client_id, c.client_name, c.redirect_uris, t.scopes,
                   (SELECT min(created_at) FROM oauth_tokens WHERE grant_id = t.grant_id) AS connected_at,
                   (SELECT max(last_used_at) FROM oauth_tokens WHERE grant_id = t.grant_id) AS last_used_at
              FROM oauth_tokens t JOIN oauth_clients c ON c.id = t.client_id
             WHERE t.user_id = ? AND t.kind = 'refresh' AND t.revoked_at IS NULL AND t.rotated_at IS NULL AND t.expires_at > now()
             ORDER BY connected_at DESC
        }, $user_id )->expand->hashes->to_array;
    }
}

1;
