# ABOUTME: makeup-booking step: staff search a child by name and choose one of the make-up credits that child can still spend.
# ABOUTME: Refuses any id that is not an open credit now, so a posted id is never trusted.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::ChooseMakeupCredit :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use Registry::DAO::Entitlement;

    my $UUID = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;

    method process ( $db, $form_data, $run = undef ) {
        # A run's start submits only what the link carried: show the search.
        return { stay => 1 } unless exists $form_data->{credit_id};
        my $id = $form_data->{credit_id};
        return { stay => 1, errors => ['That make-up credit is not available'] }
            unless defined $id && !ref $id && $id =~ $UUID
            && Registry::DAO::Entitlement->open_makeup_credits( $db, id => $id )->@*;
        return { makeup_credit_id => $id };
    }

    method prepare_template_data ( $db, $run, $params = {} ) {
        my $name = $params->{q};
        $name = '' if ref $name;
        return { q => $name // '', credits => Registry::DAO::Entitlement->open_makeup_credits( $db, name => $name // '' ) };
    }
}

1;
