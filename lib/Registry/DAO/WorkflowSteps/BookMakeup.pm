# ABOUTME: makeup-booking step: books the run's chosen make-up credit into an occurrence it can buy.
# ABOUTME: Entitlement->book_makeup decides under the locks; this step lists the choices and relays its refusal.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::BookMakeup :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use Registry::DAO::Entitlement;
    use Registry::DAO::Event;
    use Registry::DAO::Resource;

    # The run's credit, still open, or undef.
    sub _credit ( $class, $db, $run ) {
        my $id = $run->data->{makeup_credit_id} // '';
        return undef unless Registry::DAO::Entitlement->open_makeup_credits( $db, id => $id )->@*;
        return Registry::DAO::Entitlement->find( $db, { id => $id } );
    }

    # $form_data names occurrence_id; user_id, the acting staff member, is what the workflow controller adds.
    method process ( $db, $form_data, $run = undef ) {
        return { stay => 1 } unless exists $form_data->{occurrence_id};
        my $credit = __PACKAGE__->_credit( $db, $run )
            or return { stay => 1, errors => ['That make-up credit is not available'] };
        eval { $credit->book_makeup( $db, $form_data->{occurrence_id}, $form_data->{user_id} ); 1 }
            or do {
                die $@ unless $@ isa Registry::DAO::Entitlement::Refused;
                return { stay => 1, errors => [ $@->message =~ s/\n\z//r ] };
            };
        return { makeup_booked_occurrence_id => $form_data->{occurrence_id} };
    }

    method prepare_template_data ( $db, $run, $params = {} ) {
        my $credit = __PACKAGE__->_credit( $db, $run ) or return { credit => undef, occurrences => [] };
        my ($info) = Registry::DAO::Entitlement->open_makeup_credits( $db, id => $credit->id )->@*;
        return {
            credit      => $info,
            occurrences => [ map {
                my $event = Registry::DAO::Event->find( $db, { id => $_->event_id } );
                {
                    id    => $_->id,
                    class => $db->select( 'projects', 'name', { id => $event->project_id } )->array->[0],
                    start => $event->local_start($db),
                    free  => $_->free_units($db),
                }
            } $credit->makeup_occurrences($db)->@* ],
        };
    }
}

1;
