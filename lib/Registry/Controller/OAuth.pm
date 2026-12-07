# ABOUTME: The OAuth endpoints a tenant offers to the Claude connector: its two metadata documents and dynamic client registration.
# ABOUTME: Every document names the origin it was fetched from (RFC 8414, RFC 9728), and an as-tenant switch cannot move it.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Controller::OAuth :isa(Registry::Controller) {
    use Registry::DAO::OAuthClient;
    use Mojo::JSON qw( decode_json );

    # shortcut: Task 11 builds these from Registry::MCP->server->oauth_metadata, and the call here goes.
    method _public ($doc) {
        $self->res->headers->access_control_allow_origin('*');
        $self->res->headers->cache_control('no-store');
        $self->render( json => $doc );
    }

    method protected_resource {
        my $origin = $self->connector_origin;
        $self->_public( {
            resource                 => "$origin/mcp",
            authorization_servers    => [$origin],
            scopes_supported         => ['registry:read'],
            bearer_methods_supported => ['header'],
        } );
    }

    method authorization_server {
        my $origin = $self->connector_origin;
        $self->_public( {
            issuer                                    => $origin,
            authorization_endpoint                    => "$origin/oauth/authorize",
            token_endpoint                            => "$origin/oauth/token",
            registration_endpoint                     => "$origin/oauth/register",
            revocation_endpoint                       => "$origin/oauth/revoke",
            response_types_supported                  => ['code'],
            grant_types_supported                     => [qw( authorization_code refresh_token )],
            code_challenge_methods_supported          => ['S256'],
            token_endpoint_auth_methods_supported     => ['none'],
            revocation_endpoint_auth_methods_supported => ['none'],
            scopes_supported                          => ['registry:read'],
        } );
    }

    method _refuse ($sentence) {
        $self->render( status => 400, json => { error => 'invalid_client_metadata', error_description => $sentence } );
    }

    # RFC 7591: 201 with the client, or 400 with an error code and a sentence.
    method register {
        my $body = $self->req->body;
        return $self->_refuse( 'The body must be at most 64 KiB.' ) if length $body > 65_536;
        my $meta = eval { decode_json($body) };
        return $self->_refuse('The body must be a JSON object.') unless ref $meta eq 'HASH';
        my $client = eval { Registry::DAO::OAuthClient->register( $self->dao->db, $meta ) };
        if ( my $e = $@ ) {
            die $e unless ref $e && $e isa Registry::DAO::OAuthClient::Refused;
            return $self->render( status => 400, json => { error => $e->error, error_description => $e->description } );
        }
        $self->render( status => 201, json => $client->as_registration );
    }
}

1;
