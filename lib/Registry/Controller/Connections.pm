# ABOUTME: Admin screen where a person sees the apps they have connected, such as Claude, and disconnects them.
# ABOUTME: Only the signed-in person's own grants are listed or revocable.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Controller::Connections :isa(Registry::Controller) {
    use Registry::DAO::OAuthToken;
    use Registry::MCP::Scopes;    # for the template

    method index {
        my $me = $self->stash('current_user');
        $self->render(
            template => 'admin/connections/index',
            grants   => Registry::DAO::OAuthToken->grants_for_user( $self->dao->db, $me->{id} ),
        );
    }

    # POST /admin/connections/:grant_id/revoke
    method revoke {
        my $db     = $self->dao->db;
        my $me     = $self->stash('current_user');
        my $id     = $self->param('grant_id');
        my ($mine) = grep { $_->{grant_id} eq $id } @{ Registry::DAO::OAuthToken->grants_for_user( $db, $me->{id} ) };

        if ( $mine && Registry::DAO::OAuthToken->revoke_grant( $db, $id, $me->{id} ) ) {
            $self->flash( success => "$mine->{client_name} is disconnected." );
        }
        else {
            $self->flash( error => 'That connection was not found.' );
        }
        return $self->redirect_to('admin_connections');
    }
}

1;
