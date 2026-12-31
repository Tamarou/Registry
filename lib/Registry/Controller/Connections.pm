# ABOUTME: Admin screen where a person sees the apps they have connected, such as Claude, with what each did as them, and disconnects them.
# ABOUTME: Only the signed-in person's own grants are listed or revocable.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Controller::Connections :isa(Registry::Controller) {
    use Registry::DAO::OAuthToken;
    use Registry::DAO::WorkflowRunStep;
    use Registry::MCP::Scopes;

    my $MOST_STEPS = 50;

    method index {
        my $me     = $self->stash('current_user');
        my $db     = $self->dao->db;
        my $grants = Registry::DAO::OAuthToken->grants_for_user( $db, $me->{id} );
        # What each may do today: one that an admin let make changes cannot while they are staff.
        my $did = sub ($client) { Registry::DAO::WorkflowRunStep->by_client( $db, { client_id => $client, person_id => $me->{id}, limit => $MOST_STEPS } ) };
        my $who = { role => $self->tenant_role, write => 1 };
        for my $g (@$grants) {
            my $had_write = Registry::MCP::Scopes->has_write( $g->{scopes} );
            $g->{scopes}       = Registry::MCP::Scopes->granted( $g->{scopes}, $who );
            $g->{steps}        = $did->( $g->{client_id} );
            $g->{writes_again} = $had_write && !Registry::MCP::Scopes->has_write( $g->{scopes} );
        }

        # What an app did stays to be seen after it is disconnected.
        my %is_connected = map { $_->{client_id} => 1 } @$grants;
        my @gone = grep { !$is_connected{ $_->{client_id} } } Registry::DAO::WorkflowRunStep->clients_of( $db, $me->{id} )->@*;
        $_->{steps} = $did->( $_->{client_id} ) for @gone;
        $self->render( template => 'admin/connections/index', grants => $grants, gone => \@gone );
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
