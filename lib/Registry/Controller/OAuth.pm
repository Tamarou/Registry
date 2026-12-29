# ABOUTME: The OAuth endpoints a tenant offers to the Claude connector: its two metadata documents and dynamic client registration.
# ABOUTME: Every document names the origin it was fetched from (RFC 8414, RFC 9728), and an as-tenant switch cannot move it.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Controller::OAuth :isa(Registry::Controller) {
    use Registry::DAO::OAuthClient;
    use Mojo::JSON qw( decode_json );
    use Mojo::URL;
    use Registry::DAO::OAuthAuthorizationCode;
    use Registry::DAO::OAuthToken;
    use Registry::DAO::Tenant;
    use Registry::MCP;
    use Registry::MCP::Scopes;

    my @FIELDS = qw( response_type client_id redirect_uri code_challenge code_challenge_method state scope resource );

    method _public ($doc) {
        $self->res->headers->access_control_allow_origin('*');
        $self->res->headers->cache_control('no-store');
        $self->render( json => $doc );
    }

    method protected_resource {
        my $origin = $self->connector_origin;
        $self->_public( Registry::MCP->server->oauth_metadata(
            resource                 => "$origin/mcp",
            authorization_servers    => [$origin],
            bearer_methods_supported => ['header'],
            scopes_supported         => [ Registry::MCP::Scopes->all ],
        ) );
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
            scopes_supported                          => [ Registry::MCP::Scopes->all ],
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

    method _error_page ( $status, $sentence ) {
        $self->render( template => 'oauth/error', status => $status, sentence => $sentence );
    }

    method _redirect_with ( $uri, %q ) {
        my $url = Mojo::URL->new($uri);
        $url->query( [ map { $_ => $q{$_} } grep { defined $q{$_} } qw( code error state ) ] );
        $self->redirect_to( $url->to_string );
    }

    # Everything GET and POST must agree on. $write is true when the person chose that the app may make changes. Returns
    # { params, client, tenant, resource, scopes, has_choice } when the request is good, where has_choice says whether this
    # person may choose that, { page => [ $status, $sentence ] } when it must not be redirected anywhere, or
    # { error => $code, redirect_uri, state } when the client may be told.
    method _authorize_request ( $src, $write = 0 ) {
        my %all = map { $_ => $src->every_param($_) } @FIELDS;
        my %in  = map { $_ => $all{$_}[-1] } @FIELDS;
        # RFC 6749 3.1: a parameter must not repeat. These two decide where we may redirect, so no guessing.
        return { page => [ 400, 'This request is not valid.' ] } if @{ $all{client_id} } > 1 || @{ $all{redirect_uri} } > 1;
        my $db     = $self->dao->db;
        my $client = Registry::DAO::OAuthClient->find_client( $db, $in{client_id} );
        return { page => [ 400, 'This app is not registered here.' ] } unless $client;
        return { page => [ 400, 'This app did not register that return address.' ] } unless $client->allows_redirect( $in{redirect_uri} );

        my $resource = $self->connector_origin . '/mcp';
        my $asked    = Registry::MCP::Scopes->asked( $in{scope} );
        my $error =
              grep( { @{ $src->every_param($_) } > 1 } @FIELDS, qw( decision access ) )              ? 'invalid_request'
            : ( $in{response_type} // '' ) ne 'code'                                        ? 'unsupported_response_type'
            : ( $in{code_challenge_method} // '' ) ne 'S256' || !length( $in{code_challenge} // '' ) ? 'invalid_request'
            : !$asked                                                                        ? 'invalid_scope'
            : defined $in{resource} && length $in{resource} && $in{resource} ne $resource    ? 'invalid_request'
            :                                                                                  undef;
        return { error => $error, redirect_uri => $in{redirect_uri}, state => $in{state} } if $error;

        my $tenant = Registry::DAO::Tenant->find( $self->dao('registry')->db, { slug => $self->tenant } )
            or return { page => [ 400, 'This tenant cannot be found.' ] };
        my $role = $self->tenant_role;
        return { params => \%in, client => $client, tenant => $tenant, resource => $resource,
            scopes     => Registry::MCP::Scopes->granted( $asked, { role => $role, write => $write } ),
            has_choice => Registry::MCP::Scopes->has_write( Registry::MCP::Scopes->granted( $asked, { role => $role, write => 1 } ) ) };
    }

    # Shared by GET and POST: a signed-in staff member or admin, else the page or redirect to send.
    method _consenting_person {
        my $user = $self->stash('current_user') // return undef;
        return $user if ( $self->tenant_role // '' ) =~ /\A(?:admin|staff)\z/;
        my $tenant = Registry::DAO::Tenant->find( $self->dao('registry')->db, { slug => $self->tenant } );
        $self->_error_page( 403, 'Only staff and administrators of ' . ( $tenant ? $tenant->name : $self->tenant ) . ' can connect apps.' );
        return 0;
    }

    # Whether an earlier connection of the app of $r to this person can make changes today. A new answer does not end it.
    method _has_earlier_writer ( $user, $r ) {
        my $who = { role => $self->tenant_role, write => 1 };
        return scalar grep {
            $r->{client}->has_grant( $_, $r->{params}{redirect_uri} )
                && Registry::MCP::Scopes->has_write( Registry::MCP::Scopes->granted( $_->{scopes}, $who ) )
        } Registry::DAO::OAuthToken->grants_for_user( $self->dao->db, $user->{id} )->@*;
    }

    method authorize {
        $self->res->headers->cache_control('no-store');
        my $user = $self->_consenting_person;
        return if defined $user && !$user;
        unless ($user) {
            my $to = Mojo::Util::url_escape( $self->req->url->to_string );
            return $self->redirect_to("/auth/login?return_to=$to");
        }
        my $r = $self->_authorize_request( $self->req->query_params );
        return $self->_error_page( @{ $r->{page} } ) if $r->{page};
        return $self->_redirect_with( $r->{redirect_uri}, error => $r->{error}, state => $r->{state} ) if $r->{error};
        $self->render(
            template => 'oauth/consent', client => $r->{client}, tenant => $r->{tenant}, person => $user, has_choice => $r->{has_choice},
            answers_go_to => $r->{client}->answers_go_to( $r->{params}{redirect_uri} ),
            has_earlier_writer => $self->_has_earlier_writer( $user, $r ),
            fields => [ map { [ $_ => $r->{params}{$_} ] } grep { defined $r->{params}{$_} } @FIELDS ],
            words => [ Registry::MCP::Scopes->words( $r->{scopes},
                Registry::DAO::Tenant->can_see_finances( $self->dao('registry')->db, $self->tenant, $user->{id} ) ) ],
        );
    }

    method decide {
        $self->res->headers->cache_control('no-store');
        my $user = $self->_consenting_person;
        return if defined $user && !$user;
        return $self->redirect_to('/auth/login') unless $user;
        my $body = $self->req->body_params;
        my $r    = $self->_authorize_request( $body, ( $body->param('access') // '' ) eq 'write' );
        return $self->_error_page( @{ $r->{page} } ) if $r->{page};
        return $self->_redirect_with( $r->{redirect_uri}, error => $r->{error}, state => $r->{state} ) if $r->{error};
        my ( $p, $decision ) = ( $r->{params}, $body->param('decision') // '' );
        return $self->_redirect_with( $p->{redirect_uri}, error => 'access_denied', state => $p->{state} ) if $decision eq 'deny';
        return $self->_redirect_with( $p->{redirect_uri}, error => 'invalid_request', state => $p->{state} ) unless $decision eq 'approve';
        my $code = Registry::DAO::OAuthAuthorizationCode->issue( $self->dao->db, {
            client_id => $r->{client}->id, user_id => $user->{id}, tenant_id => $r->{tenant}->id,
            redirect_uri => $p->{redirect_uri}, code_challenge => $p->{code_challenge},
            scopes => $r->{scopes}, resource => $r->{resource},
        } );
        $self->_redirect_with( $p->{redirect_uri}, code => $code, state => $p->{state} );
    }

    # RFC 6749 5.1: every token response, success or error, is uncacheable.
    method _token_response ( $status, $body ) {
        $self->res->headers->cache_control('no-store');
        $self->res->headers->header( Pragma => 'no-cache' );
        $self->render( status => $status, json => $body );
    }

    # Clients are public: only a client_id identifies one, and presenting a secret is an error (RFC 6749 5.2).
    method _public_client ($p) {
        return undef if length( $p->param('client_secret') // '' ) || $self->req->headers->authorization;
        return Registry::DAO::OAuthClient->find_client( $self->dao->db, $p->param('client_id') );
    }

    # RFC 6749 5.2: a 401 for a request that tried HTTP authentication names the scheme it refused.
    method _invalid_client ($sentence) {
        $self->res->headers->www_authenticate('Basic realm="oauth"') if $self->req->headers->authorization;
        $self->_token_response( 401, { error => 'invalid_client', error_description => $sentence } );
    }

    method _refused ($e) {
        die $e unless ref $e && $e isa Registry::DAO::OAuthClient::Refused;
        $self->_token_response( 400, { error => $e->error, error_description => $e->description } );
    }

    method token {
        my $p     = $self->req->body_params;
        my $grant = $p->param('grant_type') // '';
        return $self->_token_response( 400, { error => 'unsupported_grant_type', error_description => 'Use authorization_code or refresh_token.' } )
            unless $grant eq 'authorization_code' || $grant eq 'refresh_token';
        my $client = $self->_public_client($p)
            or return $self->_invalid_client('This app is not registered here, or sent a credential it does not have.');
        my $db     = $self->dao->db;
        my $tenant = Registry::DAO::Tenant->find( $self->dao('registry')->db, { slug => $self->tenant } )
            or return $self->_token_response( 400, { error => 'invalid_request', error_description => 'This tenant cannot be found.' } );
        my %who    = ( client_id => $client->id, tenant_id => $tenant->id );

        if ( $grant eq 'refresh_token' ) {
            my $pair = eval { Registry::DAO::OAuthToken->rotate( $db, $p->param('refresh_token'), \%who ) };
            return $self->_refused($@) unless $pair;
            return $self->_token_response( 200, $pair );
        }

        # Redeem and issue share one transaction, so a replayed code revokes the pair it bought. A refusal commits
        # too: that revocation is the point of it.
        my $tx   = $db->begin;
        my $pair = eval {
            my $code = Registry::DAO::OAuthAuthorizationCode->redeem( $db, $p->param('code'), {
                %who, redirect_uri => $p->param('redirect_uri'), code_verifier => $p->param('code_verifier'), resource => $p->param('resource'),
            } );
            Registry::DAO::OAuthToken->issue_pair( $db, { %who, %$code } );
        };
        my $err = $@;
        # Only a refusal commits (a replay's revocation must stick); any other failure rolls the redemption back so the client can retry.
        $tx->commit if $pair || $err isa Registry::DAO::OAuthClient::Refused;
        return $pair ? $self->_token_response( 200, $pair ) : $self->_refused($err);
    }

    # RFC 7009: an unknown token is not an error; only an unknown client is.
    method revoke {
        my $p      = $self->req->body_params;
        my $client = $self->_public_client($p)
            or return $self->_invalid_client('This app is not registered here.');
        Registry::DAO::OAuthToken->revoke_presented( $self->dao->db, $p->param('token'), $client->id );
        $self->res->headers->cache_control('no-store');
        $self->res->headers->header( Pragma => 'no-cache' );
        $self->render( text => '', status => 200 );
    }
}

1;
