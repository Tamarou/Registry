# ABOUTME: A public OAuth client that registered itself (RFC 7591), such as claude.ai or Claude Code.
# ABOUTME: Judges its metadata and redirect URIs, matches redirects exactly, and prunes clients that never got used.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::DAO::OAuthClient :isa(Registry::DAO::Object) {
    use Mojo::URL;
    use DateTime::Format::Pg;

    field $id :param :reader;
    field $client_name :param :reader;
    field $redirect_uris :param :reader;
    field $created_at :param :reader;

    sub table { 'oauth_clients' }

    my $UUID = qr/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i;

    sub refuse ( $error, $sentence ) { Registry::DAO::OAuthClient::Refused->throw( $error, $sentence ) }

    # https with a host, or http on a loopback host (RFC 8252), in every mode;
    # never userinfo or a fragment.
    sub _trusted_redirect ($uri) {
        return 0 unless defined $uri && length $uri && length $uri <= 2000 && $uri !~ /[\s\x00-\x1f\x7f]/;
        my $url = Mojo::URL->new($uri);
        return 0 if defined $url->userinfo || defined $url->fragment;
        my $port = $url->port;
        return 0 if defined $port && ( $port < 1 || $port > 65535 );
        my $host = $url->host;
        return 0 unless length( $host // '' );
        return 1 if $url->protocol eq 'https';
        return $url->protocol eq 'http' && ( $host eq 'localhost' || $host eq '127.0.0.1' ) ? 1 : 0;
    }

    sub register ( $class, $db, $meta ) {
        $db = $db->db if $db isa Registry::DAO;
        refuse( invalid_client_metadata => 'Registration needs a client_name.' ) unless ref $meta eq 'HASH';

        my $name = $meta->{client_name} // '';
        $name = '' if ref $name;
        $name =~ s/\A\s+|\s+\z//g;
        refuse( invalid_client_metadata => 'client_name must be 1 to 200 characters, without control characters.' )
            if length $name < 1 || length $name > 200 || $name =~ /[\p{Cc}\p{Cf}]/;

        my $uris = $meta->{redirect_uris};
        refuse( invalid_redirect_uri => 'redirect_uris must list 1 to 10 URIs.' )
            unless ref $uris eq 'ARRAY' && @$uris >= 1 && @$uris <= 10;
        for my $uri (@$uris) {
            refuse( invalid_redirect_uri => 'Each redirect URI must be https, or http on localhost or 127.0.0.1, with no fragment or credentials.' )
                unless !ref $uri && _trusted_redirect($uri);
        }

        for my $field ( [ grant_types => [qw( authorization_code refresh_token )] ], [ response_types => ['code'] ] ) {
            my ( $key, $allowed ) = @$field;
            next unless exists $meta->{$key};
            my %ok = map { $_ => 1 } @$allowed;
            refuse( invalid_client_metadata => "$key may only name: @$allowed." )
                unless ref $meta->{$key} eq 'ARRAY' && !grep { ref $_ || !$ok{$_} } $meta->{$key}->@*;
        }

        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        # An unused client is one that never got a code or a token.
        $db->query( q{
            DELETE FROM oauth_clients c
             WHERE c.created_at < now() - interval '24 hours'
               AND NOT EXISTS (SELECT 1 FROM oauth_authorization_codes WHERE client_id = c.id)
               AND NOT EXISTS (SELECT 1 FROM oauth_tokens WHERE client_id = c.id)
        } );
        my $client = $class->create( $db, { client_name => $name, redirect_uris => [@$uris] } );
        $tx->commit if $tx;
        return $client;
    }

    sub find_client ( $class, $db, $client_id ) {
        return undef unless defined $client_id && !ref $client_id && $client_id =~ $UUID;
        return $class->find( $db, { id => $client_id } );
    }

    method allows_redirect ($uri) {
        return defined $uri && grep { $_ eq $uri } @$redirect_uris;
    }

    method as_registration () {
        return {
            client_id                  => $id,
            client_id_issued_at        => DateTime::Format::Pg->parse_timestamptz($created_at)->epoch,
            client_name                => $client_name,
            redirect_uris              => $redirect_uris,
            grant_types                => [qw( authorization_code refresh_token )],
            response_types             => ['code'],
            token_endpoint_auth_method => 'none',
        };
    }
}

package Registry::DAO::OAuthClient::Refused {
    use Mojo::Base 'Mojo::Exception', -signatures;

    sub error       ($self) { $self->{error} }
    sub description ($self) { $self->{description} }

    sub throw ( $class, $error, $sentence ) {
        my $e = $class->new($sentence)->trace;
        @$e{qw( error description )} = ( $error, $sentence );
        die $e;
    }
}

1;
