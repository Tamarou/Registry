# ABOUTME: A public OAuth client that registered itself (RFC 7591), such as claude.ai or Claude Code.
# ABOUTME: Judges its metadata and redirect URIs, matches redirects exactly, and prunes clients that never got used.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::DAO::OAuthClient :isa(Registry::DAO::Object) {
    use Mojo::URL;
    use Socket qw( AF_INET6 inet_ntop inet_pton );
    use DateTime::Format::Pg;

    field $id :param :reader;
    field $client_name :param :reader;
    field $redirect_uris :param :reader;
    field $created_at :param :reader;

    sub table { 'oauth_clients' }

    my $UUID = qr/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i;

    # What takes no room or looks like a space: those that Unicode says to ignore, the blank pattern of Braille and a blank note.
    my $UNSEEN = qr/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Default_Ignorable_Code_Point}\x{2800}\x{1D159}]/;

    sub refuse ( $error, $sentence ) { Registry::DAO::OAuthClient::Refused->throw( $error, $sentence ) }

    my $BYTE = qr/(?:25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])/;

    # The host to which a browser goes for $url, in small letters and with other alphabets as xn--, which is how the
    # redirect writes them. It is undef for one that a browser may read otherwise than Mojo::URL does, or not at all: to a
    # browser a backslash ends the host, and 0x7f.1 is 127.0.0.1.
    sub _host_of ($url) {
        my $host = lc( $url->ihost // '' );
        if ( $host =~ /\A\[([0-9a-f:.]+)\]\z/ ) {
            my $address = inet_pton( AF_INET6, $1 ) // return undef;
            return '[' . inet_ntop( AF_INET6, $address ) . ']';
        }
        return undef unless $host =~ /\A[a-z0-9_-]+(?:\.[a-z0-9_-]+)*\.?\z/;
        return undef if $host =~ /(?:\A|\.)(?:[0-9]+|0x[0-9a-f]*)\.?\z/ && $host !~ /\A$BYTE(?:\.$BYTE){3}\z/;
        return $host;
    }

    # https with a host, or http on a loopback host (RFC 8252), in every mode;
    # never userinfo or a fragment.
    sub _trusted_redirect ($uri) {
        return 0 unless defined $uri && length $uri && length $uri <= 2000 && $uri !~ /[\s\x00-\x1f\x7f]/;
        my $url = Mojo::URL->new($uri);
        return 0 if defined $url->userinfo || defined $url->fragment;
        my $port = $url->port;
        return 0 if defined $port && ( $port !~ /\A[0-9]{1,5}\z/ || $port < 1 || $port > 65535 );
        my $host = _host_of($url) // return 0;
        return 1 if $url->protocol eq 'https';
        return $url->protocol eq 'http' && ( $host eq 'localhost' || $host eq '127.0.0.1' ) ? 1 : 0;
    }

    sub register ( $class, $db, $meta ) {
        $db = $db->db if $db isa Registry::DAO;
        refuse( invalid_client_metadata => 'Registration needs a client_name.' ) unless ref $meta eq 'HASH';

        my $name = $meta->{client_name} // '';
        $name = '' if ref $name;
        $name = trim($name);
        refuse( invalid_client_metadata => 'client_name must be 1 to 200 characters that can be seen.' )
            if length $name > 200 || $name =~ $UNSEEN || $name !~ /[\p{L}\p{N}\p{P}\p{S}]/;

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

    # Judged again, because it may have been registered when less was refused.
    method allows_redirect ($uri) {
        return _trusted_redirect($uri) && grep { $_ eq $uri } @$redirect_uris;
    }

    # Where an answer to $uri, which is one that it may redirect to, is sent, in words for a person: the host, with its port
    # when that is not the usual one. Everything on a loopback address is on the computer of whoever is reading.
    method answers_go_to ($uri) {
        my $url  = Mojo::URL->new($uri);
        my $host = _host_of($url);
        return 'an app on this computer' if $host =~ /\A(?:(?:.+\.)?localhost\.?|127\.[0-9.]+|\[::1\])\z/;
        my $port = $url->port // 443;
        return $port == 443 ? $host : "$host:" . ( $port + 0 );
    }

    # Whether $grant, one of OAuthToken->grants_for_user, is of the app that asks for an answer to $uri: of this client, or of
    # one with its name whose answers go to the same place, because an app may register again each time it connects.
    method has_grant ( $grant, $uri ) {
        return 1 if $grant->{client_id} eq $id;
        return 0 if $grant->{client_name} ne $client_name;
        my $place = $self->answers_go_to($uri);
        return ( grep { _trusted_redirect($_) && $self->answers_go_to($_) eq $place } $grant->{redirect_uris}->@* ) ? 1 : 0;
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
