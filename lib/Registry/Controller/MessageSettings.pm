# ABOUTME: /admin/messaging, where a tenant's admin sets whom its program and session messages reach:
# ABOUTME: the people paying, the attendees, or both. A sender may narrow it for one message on compose.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Controller::MessageSettings :isa(Registry::Controller) {
    use Registry::DAO::Message;
    use Registry::DAO::Tenant;

    # GET /admin/messaging: the setting, with the tenant's reach chosen.
    method edit {
        my $tenant = $self->_tenant or return;
        return $self->_form( 200, $tenant->message_reach // $Registry::DAO::Message::DEFAULT_REACH );
    }

    # POST /admin/messaging. A reach the DAO refuses is shown on the form and nothing is stored.
    method save {
        my $tenant = $self->_tenant or return;
        my $reach  = $self->param('reach') // '';
        eval { $tenant->set_message_reach( $self->dao('registry')->db, $reach ); 1 } or do {
            my $error = $@;
            die $error unless $error =~ /\Amessage reach must be one of/;
            return $self->_form( 400, $tenant->message_reach // $Registry::DAO::Message::DEFAULT_REACH,
                error => $error =~ s/ at \S+ line \d+\.?\s*\z//sr );
        };
        $self->flash( success => 'Messaging saved.' );
        return $self->redirect_to('admin_messaging');
    }

    method _tenant {
        my $tenant = Registry::DAO::Tenant->find( $self->dao('registry')->db, { slug => $self->tenant } );
        return $tenant if $tenant;
        $self->render( text => 'Tenant not found', status => 404 );
        return undef;
    }

    method _form ( $status, $reach, %opt ) {
        return $self->render(
            template => 'admin/messaging/index',
            status   => $status,
            reach    => $reach,
            reaches  => [@Registry::DAO::Message::REACHES],
            labels   => \%Registry::DAO::Message::REACH_LABEL,
            unreached => Registry::DAO::Message->held_without_account( $self->dao( $self->tenant )->db ),
            error    => $opt{error},
        );
    }
}

1;
