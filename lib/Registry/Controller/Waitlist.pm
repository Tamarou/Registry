# ABOUTME: Families follow, accept and decline waitlist offers on the queue; only an entry's payer can see or act on it.
# ABOUTME: Accept goes on to the offer's checkout run; decline gives the seat to the next child at once. No SQL here: the DAO does it.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::Controller::Waitlist :isa(Registry::Controller) {
    use Registry::DAO::WaitlistEntry;

    # The signed-in payer's entry named by the route, or undef: anyone else's
    # entry, an unknown or malformed id and a signed-out visitor all look the
    # same, so nothing about an entry leaks.
    method _entry () {
        my $user = $self->stash('current_user') or return undef;
        return Registry::DAO::WaitlistEntry->find_for_payer( $self->dao->db, $self->param('id'), $user->{id} );
    }

    method _not_found () { $self->render( status => 404, text => 'Waitlist entry not found' ) }

    method _notice ( $status, $message ) {
        $self->render( template => 'waitlist/expired', status => $status, entry => undef, message => $message );
    }

    # The offer to accept or decline, or where the entry stands now.
    method show () {
        my $entry = $self->_entry or return $self->_not_found;
        my $summary = $entry->summary( $self->dao->db );
        return $self->render( template => 'waitlist/offer', entry => $summary ) if $entry->state eq 'offered';
        $self->render( template => 'waitlist/expired', entry => $summary, message => undef );
    }

    # Accepting an offer goes on to its checkout run, where the family pays; nothing is booked here.
    method accept () {
        my $entry = $self->_entry or return $self->_not_found;
        return $self->_notice( 409, 'There is no open offer for this child.' ) unless $entry->state eq 'offered';
        $self->redirect_to(
            $self->url_for( 'workflow_step', workflow => 'session-checkout', run => $entry->workflow_run_id, step => 'cart' ) );
    }

    # Declining gives the seat back and offers it to the next child at once.
    method decline () {
        my $entry = $self->_entry or return $self->_not_found;
        $self->render_later;
        $entry->decline_p( $self->dao->db )->then(
            sub (@) { $self->_notice( 200, 'You have declined the offer. The place has gone to the next child in line.' ) },
            sub ($err) {
                return $self->reply->exception($err) unless ref $err && $err->isa('Registry::DAO::Entitlement::Refused');
                $self->_notice( 409, $err->message =~ s/\s+\z//r );
            },
        );
    }

    # The signed-in family's own entries, with their place in line or their offer's end.
    method parent_status () {
        my $user = $self->stash('current_user');
        return $self->render( status => 401, text => 'Unauthorized' ) unless $user;
        $self->stash( waitlist_entries => Registry::DAO::WaitlistEntry->summaries_for_payer( $self->dao->db, $user->{id} ) );
        $self->render( template => 'waitlist/parent_status' );
    }
}
